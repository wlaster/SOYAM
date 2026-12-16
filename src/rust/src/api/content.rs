use crate::api::models::{
    AlbumDetailsDto, AppError, ArtistDetailsDto, LyricsProviderSettingDto, LyricsResultDto,
    PlaylistDetailsDto, SearchResultsDto, SimpleAlbumDto, SimpleArtistDto, SimplePlaylistDto,
    SimpleTrackDto, StationCategoryDto, StationItemDto, TrackDetailsDto, format_cover,
};
use crate::app::AppContext;
use crate::lyrics::providers::genius::BrowserFetch;
use crate::lyrics::{LyricsQuery, ParsedLine, ProviderId, fetch_from_provider, lrc, to_lines_dto};
use crate::storage::cache::HttpCache;
use crate::util::track::CleanId;
use flutter_rust_bridge::DartFnFuture;
use foldhash::HashMapExt;
use futures::StreamExt;
use futures::stream::FuturesUnordered;
use std::collections::HashMap;
use std::sync::Arc;
use std::sync::OnceLock;
use std::time::Duration;
use tokio::sync::Mutex;
use yandex_music::model::info::lyrics::LyricsFormat;

const MAX_CONCURRENT_DOWNLOADS: usize = 3;
static BULK_DOWNLOAD_QUEUE: OnceLock<Mutex<()>> = OnceLock::new();
static DOWNLOAD_CLIENT: std::sync::LazyLock<reqwest::Client> = std::sync::LazyLock::new(|| {
    crate::util::tls::builder()
        .http1_only()
        .gzip(false)
        .brotli(false)
        .connect_timeout(Duration::from_secs(10))
        .read_timeout(Duration::from_secs(30))
        .timeout(Duration::from_secs(300))
        .build()
        .expect("download client")
});
/// Stream a download response to `part_path` without buffering the whole
/// track in RAM (FLAC tracks are tens of MB).
async fn stream_response_to_file(
    mut response: reqwest::Response,
    part_path: &std::path::Path,
) -> Result<(), AppError> {
    use tokio::io::AsyncWriteExt;
    if let Some(parent) = part_path.parent() {
        tokio::fs::create_dir_all(parent)
            .await
            .map_err(|e| AppError::Unknown(e.to_string()))?;
    }
    let mut file = tokio::fs::File::create(part_path)
        .await
        .map_err(|e| AppError::Unknown(e.to_string()))?;
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|e| AppError::Unknown(e.to_string()))?
    {
        file.write_all(&chunk)
            .await
            .map_err(|e| AppError::Unknown(e.to_string()))?;
    }
    file.flush()
        .await
        .map_err(|e| AppError::Unknown(e.to_string()))?;
    Ok(())
}

async fn download_file_with_retry(url: &str, path: &std::path::Path) -> Result<(), AppError> {
    let mut last_error = None;
    for _ in 0..3 {
        let result = async {
            let response = DOWNLOAD_CLIENT.get(url)
                .header(reqwest::header::ACCEPT_ENCODING, "identity")
                .send().await.map_err(|e| AppError::Unknown(format!("Соединение с сервером файла: {e}")))?
                .error_for_status().map_err(|e| AppError::Unknown(format!("Сервер файла: {e}")))?;
            stream_response_to_file(response, path).await?;
            let size = tokio::fs::metadata(path).await?.len();
            if size == 0 { return Err(AppError::Unknown("Сервер вернул пустой файл".into())); }
            Ok(())
        }.await;
        match result {
            Ok(()) => return Ok(()),
            Err(error) => {
                last_error = Some(error);
                let _ = tokio::fs::remove_file(path).await;
            }
        }
    }
    Err(last_error.expect("three download attempts"))
}

async fn download_track_file(
    api: &crate::http::ApiService,
    track_id: &str,
    url: &str,
    codec: &str,
    path: &std::path::Path,
) -> Result<(), AppError> {
    match download_file_with_retry(url, path).await {
        Ok(()) => Ok(()),
        Err(primary_error) => {
            // The legacy endpoint has independently signed MP3 CDN links.
            // Never write MP3 bytes into an AAC/FLAC destination.
            if codec.contains("mp3") {
                if let Ok((fallback, _)) = api.fetch_legacy_mp3_url(track_id.to_string()).await {
                    return download_file_with_retry(&fallback, path).await;
                }
            }
            Err(primary_error)
        }
    }
}

async fn get_liked_snapshot(
    ctx: &AppContext,
) -> (foldhash::HashSet<String>, foldhash::HashSet<String>) {
    ctx.audio.state.read().await.liked.snapshot()
}

macro_rules! map_results {
    ($opt:expr, $f:expr) => {
        $opt.map(|l| l.results.into_iter().map($f).collect())
            .unwrap_or_default()
    };
}

fn linked_track_id(query: &str) -> Option<String> {
    let query = query.trim();
    let url = reqwest::Url::parse(query).or_else(|_| reqwest::Url::parse(&format!("https://{query}"))).ok()?;
    if url.scheme() != "https"
        || !matches!(url.host_str(), Some("music.yandex.ru" | "music.yandex.com"))
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return None;
    }

    let is_id = |id: &str| id.parse::<u64>().is_ok_and(|value| value > 0)
        && id.bytes().all(|byte| byte.is_ascii_digit());
    let path: Vec<_> = url.path().strip_prefix('/')?.trim_end_matches('/').split('/').collect();
    match path.as_slice() {
        ["track", id] if is_id(id) => Some((*id).into()),
        ["album", album, "track", id] if is_id(album) && is_id(id) => Some((*id).into()),
        _ => None,
    }
}

pub async fn search(ctx: &AppContext, query: String) -> Option<SearchResultsDto> {
    let (liked, disliked) = get_liked_snapshot(ctx).await;
    if let Some(id) = linked_track_id(&query) {
        let tracks = ctx.core.api.fetch_tracks(vec![id.clone()]).await.ok()?;
        return Some(SearchResultsDto {
            linked_track_id: Some(id.clone()),
            tracks: tracks.into_iter()
                .find(|track| track.id.to_base_id() == id)
                .map(|track| SimpleTrackDto::from_yandex_owned(track, &liked, &disliked))
                .into_iter()
                .collect(),
            albums: vec![],
            artists: vec![],
            playlists: vec![],
        });
    }
    let variants = crate::util::text::search_variants(&query);
    let extras = variants.iter().skip(1).map(|term| async move {
        tokio::time::timeout(Duration::from_millis(1500), ctx.core.api.search(term))
            .await.ok()?.ok()
    });
    let (primary, extra) = tokio::join!(ctx.core.api.search(&query), futures::future::join_all(extras));
    let mut results = primary.ok().into_iter().chain(extra.into_iter().flatten()).map(|results| SearchResultsDto {
        linked_track_id: None,
        tracks: map_results!(results.tracks, |t| {
            SimpleTrackDto::from_yandex(&t, &liked, &disliked)
        }),
        albums: map_results!(results.albums, SimpleAlbumDto::from_yandex),
        artists: map_results!(results.artists, SimpleArtistDto::from_yandex),
        playlists: map_results!(results.playlists, SimplePlaylistDto::from_yandex),
    });
    let mut combined = results.next()?;
    for extra in results {
        for t in extra.tracks {
            if !combined.tracks.iter().any(|item| item.id == t.id) { combined.tracks.push(t); }
        }
        for a in extra.artists {
            if !combined.artists.iter().any(|item| item.id == a.id) { combined.artists.push(a); }
        }
        for a in extra.albums {
            if !combined.albums.iter().any(|item| item.id == a.id) { combined.albums.push(a); }
        }
        for p in extra.playlists {
            if !combined.playlists.iter().any(|item| (item.uid, item.kind) == (p.uid, p.kind)) {
                combined.playlists.push(p);
            }
        }
    }
    if variants.len() > 1 {
        let rank = |s: &str| variants.iter().position(|v| v == &s.to_lowercase()).unwrap_or(variants.len());
        combined.tracks.sort_by_key(|t| rank(&t.title));
        combined.artists.sort_by_key(|a| rank(&a.name));
        combined.albums.sort_by_key(|a| rank(&a.title));
        combined.playlists.sort_by_key(|p| rank(&p.title));
    }
    Some(combined)
}

pub async fn get_download_format(ctx: &AppContext) -> Result<String, AppError> {
    Ok(ctx.core.db.lock().await.load_setting::<String>("download_format").await?
        .filter(|f| matches!(f.as_str(), "mp3" | "flac")).unwrap_or_else(|| "auto".into()))
}

pub async fn set_download_format(ctx: &AppContext, format: String) -> Result<(), AppError> {
    if !matches!(format.as_str(), "auto" | "mp3" | "flac") {
        return Err(AppError::Unknown("Неизвестный формат загрузки".into()));
    }
    ctx.core.db.lock().await.save_setting("download_format", &format).await?;
    Ok(())
}

pub async fn set_download_path(ctx: &AppContext, path: String) -> Result<(), AppError> {
    ctx.core.db.lock().await.save_download_path(&path).await?;
    Ok(())
}

pub async fn get_download_path(ctx: &AppContext) -> Result<Option<String>, AppError> {
    ctx.core.db.lock().await.load_download_path().await
}

enum DownloadDestination {
    Cache,
    Files {
        directory: std::path::PathBuf,
        prefix: String,
        format: String,
    },
}

#[derive(Clone)]
enum DownloadBatchTarget {
    Cache,
    Files {
        directory: std::path::PathBuf,
        width: usize,
        format: String,
    },
}

impl DownloadBatchTarget {
    fn destination(&self, index: usize) -> DownloadDestination {
        match self {
            Self::Cache => DownloadDestination::Cache,
            Self::Files { directory, width, format } => DownloadDestination::Files {
                format: format.clone(),
                directory: directory.clone(),
                prefix: format!("{:0width$} - ", index + 1, width = width),
            },
        }
    }
}

async fn get_download_directory(ctx: &AppContext) -> Result<std::path::PathBuf, AppError> {
    ctx.core
        .db
        .lock()
        .await
        .load_download_path()
        .await
        .ok()
        .flatten()
        .map(std::path::PathBuf::from)
        .or_else(|| {
            directories::UserDirs::new().and_then(|u| u.download_dir().map(|p| p.to_path_buf()))
        })
        .ok_or_else(|| AppError::Unknown("Could not find download directory".into()))
}

fn sanitize_path_component(value: &str, fallback: &str) -> String {
    let sanitized: String = value
        .chars()
        .map(|c| match c {
            '?' | '/' | '\\' | '*' | '"' | '<' | '>' | '|' | ':' => '_',
            _ => c,
        })
        .collect();
    let sanitized = sanitized.trim().trim_matches('.');
    if sanitized.is_empty() {
        fallback.to_string()
    } else {
        sanitized.to_string()
    }
}

async fn download_track_to_destination(
    ctx: &AppContext,
    track_id: String,
    destination: DownloadDestination,
) -> Result<String, AppError> {
    let api = &ctx.core.api;
    let (liked, disliked) = get_liked_snapshot(ctx).await;

    let track = api
        .fetch_tracks(vec![track_id.clone()])
        .await?
        .into_iter()
        .next()
        .ok_or_else(|| AppError::NotFound(format!("Track {}", track_id)))?;

    // Downloaded files are kept forever, so embed the highest-quality cover
    // available rather than whatever fixed preset display DTOs use.
    let orig_cover_url = format_cover(crate::api::models::get_any_cover(&track), "orig");
    let mut dto = SimpleTrackDto::from_yandex_owned(track, &liked, &disliked);
    dto.cover_url = orig_cover_url;

    let format = match &destination {
        DownloadDestination::Cache => "auto",
        DownloadDestination::Files { format, .. } => format.as_str(),
    };
    let (url, codec) = api.fetch_file_in_format(track_id.clone(), format).await
        .map_err(|e| AppError::Unknown(format!("Получение ссылки для скачивания: {e}")))?;

    let ext = if codec.contains("flac") {
        "flac"
    } else if codec.contains("aac") {
        "m4a"
    } else {
        "mp3"
    };

    let to_cache = matches!(&destination, DownloadDestination::Cache);
    let dest_path = if to_cache {
        let mut dir = ctx.core.track_cache.get_cache_dir().to_path_buf();
        dir.push(format!("{}.{}", track_id, ext));
        dir
    } else {
        let artist_name = dto
            .artists
            .first()
            .map(|a| a.name.as_str())
            .unwrap_or("Unknown Artist");

        let (directory, prefix) = match destination {
            DownloadDestination::Files { directory, prefix, .. } => (directory, prefix),
            DownloadDestination::Cache => unreachable!(),
        };
        let safe_base_name =
            sanitize_path_component(&format!("{} - {}", artist_name, dto.title), "Unknown Track");

        let mut dir = directory;
        dir.push(format!("{}{}.{}", prefix, safe_base_name, ext));
        dir
    };

    if to_cache {
        // Another task may have finished while we waited for the lock.
        if dest_path.exists()
            && let Ok(meta) = tokio::fs::metadata(&dest_path).await
            && meta.len() > 0
        {
            return Ok(dest_path.to_string_lossy().into_owned());
        }

        let part_path = dest_path.with_extension(format!(
            "{}.part",
            dest_path
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("bin")
        ));
        download_track_file(api, &track_id, &url, &codec, &part_path).await?;
        tokio::fs::rename(&part_path, &dest_path)
            .await
            .map_err(|e| AppError::Unknown(e.to_string()))?;

        if let Some(mut url) = dto.cover_url {
            if url.starts_with("//") {
                url.insert_str(0, "https:");
            }
            if let Ok(http_path) = ctx.core.http_cache.get_file(&url).await {
                let _ = ctx.core.track_cache.save_cover(&url, &http_path).await;
            }
        }
        return Ok(dest_path.to_string_lossy().into_owned());
    }

    // Keep temporary files on the destination filesystem and preserve the
    // extension for Lofty's format detection. Publish only after tagging.
    let staging = dest_path.with_file_name(format!(".soyam-{:016x}.{ext}", rand::random::<u64>()));
    let container = staging.with_extension("m4a_tmp");
    let result: Result<(), AppError> = async {
        download_track_file(api, &track_id, &url, &codec, &staging).await?;
        let file = staging.clone();
        let source = container.clone();
        tokio::task::spawn_blocking(move || crate::util::flac::prepare_audio_file(&file, &source, ext)
            .map_err(|e| AppError::Unknown(format!("Проверка формата {ext}: {e}"))))
            .await.map_err(|e| AppError::Unknown(e.to_string()))??;
        embed_metadata(&staging, dto, ctx.core.http_cache.clone()).await
            .map_err(|e| AppError::Unknown(format!("Не удалось записать теги: {e}")))?;
        tokio::fs::rename(&staging, &dest_path).await?;
        Ok(())
    }.await;
    let _ = tokio::fs::remove_file(&container).await;
    if result.is_err() {
        let _ = tokio::fs::remove_file(&staging).await;
    }
    result?;
    Ok(dest_path.to_string_lossy().into_owned())
}

async fn download_tracks_with_target(
    ctx: &AppContext,
    track_ids: Vec<String>,
    target: DownloadBatchTarget,
) -> Vec<(usize, Result<String, AppError>)> {
    use futures::stream::{self, StreamExt};

    let mut locks = HashMap::new();
    stream::iter(track_ids.into_iter().enumerate())
        .map(|(index, track_id)| {
            let ctx = ctx.clone();
            let destination = target.destination(index);
            let lock = matches!(&destination, DownloadDestination::Cache).then(|| {
                locks.entry(track_id.clone()).or_insert_with(|| Arc::new(Mutex::new(()))).clone()
            });
            async move {
                let _guard = match lock {
                    Some(lock) => Some(lock.lock_owned().await),
                    None => None,
                };
                ctx.send_event(crate::api::simple::AppEvent::TrackDownloadStarted(
                    track_id.clone(),
                ));
                let result =
                    download_track_to_destination(&ctx, track_id.clone(), destination).await;
                match &result {
                    Ok(_) => ctx.send_event(crate::api::simple::AppEvent::TrackDownloadFinished(
                        track_id,
                    )),
                    Err(error) => {
                        ctx.send_event(crate::api::simple::AppEvent::TrackDownloadFailed(
                            track_id,
                            error.to_string(),
                        ))
                    }
                }
                (index, result)
            }
        })
        .buffer_unordered(MAX_CONCURRENT_DOWNLOADS)
        .collect()
        .await
}

pub async fn download_tracks(
    ctx: &AppContext,
    track_ids: Vec<String>,
    to_cache: bool,
    collection_name: Option<String>,
) -> Result<Vec<String>, AppError> {
    if track_ids.is_empty() {
        return Ok(Vec::new());
    }

    // Serialize independent bulk jobs so a second playlist download cannot
    // compete with the first one for bandwidth. Individual files remain
    // limited by MAX_CONCURRENT_DOWNLOADS inside the job.
    let _bulk_guard = BULK_DOWNLOAD_QUEUE
        .get_or_init(|| Mutex::new(()))
        .lock()
        .await;

    let target = if to_cache {
        DownloadBatchTarget::Cache
    } else {
        let mut directory = get_download_directory(ctx).await?;
        if let Some(collection_name) = collection_name {
            directory.push(sanitize_path_component(
                &collection_name,
                "Downloaded Collection",
            ));
            tokio::fs::create_dir_all(&directory).await?;
        }
        DownloadBatchTarget::Files {
            format: get_download_format(ctx).await?,
            directory,
            width: track_ids.len().to_string().len(),
        }
    };

    let mut results = download_tracks_with_target(ctx, track_ids, target).await;
    results.sort_by_key(|(index, _)| *index);

    let mut paths = Vec::with_capacity(results.len());
    let mut first_error = None;
    for (_, result) in results {
        match result {
            Ok(path) => paths.push(path),
            Err(error) if first_error.is_none() => first_error = Some(error),
            Err(_) => {}
        }
    }

    first_error.map_or(Ok(paths), Err)
}

pub async fn delete_downloaded_track(ctx: &AppContext, track_id: String) -> Result<(), AppError> {
    ctx.core
        .track_cache
        .delete_track(&track_id)
        .await
        .map_err(|e| AppError::Unknown(e.to_string()))?;
    Ok(())
}

pub async fn get_downloaded_track_ids(ctx: &AppContext) -> Vec<String> {
    ctx.core.track_cache.get_all_track_ids().await
}

async fn embed_metadata(
    path: &std::path::Path,
    dto: SimpleTrackDto,
    cache: Arc<HttpCache>,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    use lofty::config::{ParseOptions, WriteOptions};
    use lofty::file::TaggedFileExt;
    use lofty::picture::{MimeType, Picture, PictureType};
    use lofty::probe::Probe;
    use lofty::tag::{Accessor, Tag, TagExt};

    let path_buf = path.to_path_buf();
    let title = dto.title;
    let album = dto.album;
    let artists = {
        let mut s = String::new();
        for (i, artist) in dto.artists.into_iter().enumerate() {
            if i > 0 {
                s.push_str(", ");
            }
            s.push_str(&artist.name);
        }
        s
    };

    let cover_bytes = if let Some(mut url) = dto.cover_url {
        if url.starts_with("//") {
            url.insert_str(0, "https:");
        }
        if let Ok(path) = cache.get_file(&url).await {
            tokio::fs::read(path).await.ok()
        } else {
            None
        }
    } else {
        None
    };

    tokio::task::spawn_blocking(move || {
        let mut tagged_file = Probe::open(&path_buf)?
            .options(ParseOptions::new().read_properties(false))
            .read()?;

        tagged_file.clear();
        let primary_tag_type = tagged_file.primary_tag_type();
        tagged_file.insert_tag(Tag::new(primary_tag_type));
        let tag = tagged_file.primary_tag_mut().ok_or("Формат не поддерживает теги")?;

        tag.set_title(title);
        tag.set_artist(artists);
        if let Some(album) = album {
            tag.set_album(album);
        }

        if let Some(bytes) = cover_bytes {
            tag.push_picture(
                Picture::unchecked(bytes)
                    .mime_type(MimeType::Jpeg)
                    .pic_type(PictureType::CoverFront)
                    .build(),
            );
        }

        tag.save_to_path(&path_buf, WriteOptions::default())?;
        Ok::<(), Box<dyn std::error::Error + Send + Sync>>(())
    })
    .await??;

    Ok(())
}

pub async fn get_track_details(
    ctx: &AppContext,
    track_id: String,
) -> Result<TrackDetailsDto, AppError> {
    let track = ctx
        .core
        .api
        .fetch_tracks(vec![track_id.clone()])
        .await?
        .into_iter()
        .next()
        .ok_or_else(|| AppError::NotFound(format!("Track {}", track_id)))?;
    Ok(TrackDetailsDto::from_yandex(track))
}

pub async fn get_album_details(ctx: &AppContext, album_id: u32) -> Option<AlbumDetailsDto> {
    let (liked, disliked) = get_liked_snapshot(ctx).await;
    let album = ctx.core.api.fetch_album_with_tracks(album_id).await.ok()?;
    Some(AlbumDetailsDto::from_yandex(album, &liked, &disliked))
}

pub async fn get_artist_details(
    ctx: &AppContext,
    artist_id: String,
    page: u32,
    page_size: u32,
) -> Option<ArtistDetailsDto> {
    let (liked, disliked) = get_liked_snapshot(ctx).await;
    let (artist_res, tracks_res) = tokio::join!(
        ctx.core.api.fetch_artist(artist_id.clone()),
        ctx.core
            .api
            .fetch_artist_tracks_paginated(artist_id.clone(), page, page_size)
    );

    let ((mut artist, monthly_listeners), (tracks, pager)) = (artist_res.ok()?, tracks_res.ok()?);
    if page == 0 { crate::api::artist_stats::remember_artist_page(&artist_id, &artist, &tracks); }

    let mapped_tracks = tracks
        .into_iter()
        .map(|t| SimpleTrackDto::from_yandex(&t, &liked, &disliked))
        .collect();

    // Albums are only needed for the first page; subsequent pages just append tracks.
    let albums = if page == 0 {
        ctx.core
            .api
            .fetch_artist_albums(artist_id.clone(), 0, page_size)
            .await
            .map(|albums| {
                albums
                    .into_iter()
                    .map(SimpleAlbumDto::from_yandex)
                    .collect()
            })
            .unwrap_or_default()
    } else {
        Vec::new()
    };

    Some(ArtistDetailsDto {
        id: artist_id,
        name: artist.name.take().unwrap_or_default(),
        cover_url: format_cover(artist.cover.and_then(|mut c| c.uri.take()), "600x600"),
        tracks: mapped_tracks,
        total_tracks: pager.total,
        albums,
        likes_count: artist.likes_count,
        monthly_listeners,
    })
}

pub async fn get_playlist_details(
    ctx: &AppContext,
    _uid: i64,
    kind: u32,
    query: Option<String>,
) -> Option<PlaylistDetailsDto> {
    let mut playlist = ctx.core.api.fetch_playlist(kind).await.ok()?;
    let tracks_enum = playlist
        .tracks
        .take()
        .unwrap_or_else(|| yandex_music::model::playlist::PlaylistTracks::Full(vec![]));
    // Server order is preserved: ids are taken in payload order, DTOs are
    // built by the unified helper (DB metadata + fetch_tracks(50) top-up +
    // LikedCache snapshot — same source as liked_tracks_stream).
    let tracks_vec = crate::util::track::fetch_full_tracks(&ctx.core.api, tracks_enum).await;
    let mut mapped_tracks =
        crate::api::library::build_track_dtos_from_server_tracks(ctx, tracks_vec).await;

    // Same lowercase-contains title/artists/album filter as the liked stream.
    if let Some(q) = query
        .as_ref()
        .filter(|q| !q.trim().is_empty())
        .map(|q| q.to_lowercase())
    {
        let variants = crate::util::text::search_variants(&q);
        mapped_tracks.retain(|d| variants.iter().any(|term| crate::api::library::track_dto_matches_query(d, term)));
    }

    let mut dto = PlaylistDetailsDto::from_yandex(playlist);
    dto.tracks = mapped_tracks;
    Some(dto)
}

pub async fn get_favorite_playlist_details(
    ctx: &AppContext,
    query: Option<String>,
) -> Option<PlaylistDetailsDto> {
    crate::api::library::get_favorite_playlist_details(ctx, query).await
}

pub async fn fetch_wave_stations(ctx: &AppContext) -> Vec<StationCategoryDto> {
    let stations = ctx.core.api.fetch_stations().await.unwrap_or_default();
    let mut grouped: foldhash::HashMap<String, Vec<StationItemDto>> = foldhash::HashMap::new();

    for rotor in stations {
        let station = rotor.station;
        let mut item_type = station.id.item_type;
        let seed = format!("{}:{}", item_type, station.id.tag);

        let cat_key = if item_type == "mix" {
            "Моя волна".to_string()
        } else {
            std::mem::take(&mut item_type)
        };

        grouped.entry(cat_key).or_default().push(StationItemDto {
            label: station.name,
            seed,
        });
    }

    // Keep the existing category order based on API keys, before translating titles.
    let mut groups: Vec<_> = grouped.into_iter().collect();
    groups.retain(|(key, _)| key != "author" && !key.starts_with("mix-by-"));
    groups.sort_by(|(a, _), (b, _)| match (a.as_str(), b.as_str()) {
        ("Моя волна", "Моя волна") => std::cmp::Ordering::Equal,
        ("Моя волна", _) => std::cmp::Ordering::Less,
        (_, "Моя волна") => std::cmp::Ordering::Greater,
        _ => a.cmp(b),
    });
    let cats = groups.into_iter().map(|(key, mut items)| {
        for item in &mut items {
            item.label = station_label(&item.label);
        }
        items.sort_by(|a, b| a.label.cmp(&b.label));
        StationCategoryDto { title: station_category_title(&key).to_string(), items }
    }).collect();
    cats
}

fn station_category_title(key: &str) -> &str {
    match key {
        "activity" => "Занятия",
        "editorial" => "Подборки",
        "epoch" => "Эпохи",
        "genre" => "Жанры",
        "local-language" => "Языки",
        "micro-genre" => "Поджанры",
        "mood" => "Настроение",
        "personal" => "Для вас",
        "tempo" => "Темп",
        _ => key,
    }
}

fn station_label(label: &str) -> String {
    static MIX: OnceLock<regex::Regex> = OnceLock::new();
    MIX.get_or_init(|| regex::Regex::new(r"(?i)\b(?:микс|mix)\b[:\s–—-]*").unwrap())
        .replace_all(label, "").trim().to_string()
}

// ---- Lyrics ----

const ENABLED_KEY: &str = "lyrics_provider_enabled";

/// Hard ceiling on a single provider's lookup, so one slow/hanging source
/// can't stall the whole fallback chain (and the "Текст отсутствует" (no lyrics) empty
/// state in the UI) indefinitely.
const PROVIDER_TIMEOUT: Duration = Duration::from_secs(10);

async fn resolve_enabled(ctx: &AppContext) -> HashMap<String, bool> {
    ctx.core
        .db
        .lock()
        .await
        .load_setting::<HashMap<String, bool>>(ENABLED_KEY)
        .await
        .ok()
        .flatten()
        .unwrap_or_default()
}

fn is_enabled(enabled: &HashMap<String, bool>, provider: ProviderId) -> bool {
    enabled.get(provider.key()).copied().unwrap_or(true)
}

fn warn_provider_timeout(ctx: &AppContext, provider: ProviderId) {
    ctx.send_event(crate::api::simple::AppEvent::Notification(
        "Текст песни".to_string(),
        format!(
            "Источник «{}» не ответил вовремя, пробуем следующий",
            provider.display_name()
        ),
    ));
}

async fn fetch_yandex_lyrics(
    ctx: &AppContext,
    track_id: &str,
    format: LyricsFormat,
) -> Option<Vec<ParsedLine>> {
    let raw = ctx.core.api.fetch_lyrics(track_id.to_string(), format).await.ok()??;
    let lines = lrc::parse(&raw);
    lines.iter().any(|line| !line.text.trim().is_empty()).then_some(lines)
}

async fn fetch_provider(
    ctx: &AppContext,
    provider: ProviderId,
    track_id: &str,
    query: Option<&LyricsQuery>,
    yandex_format: Option<LyricsFormat>,
    browser: &BrowserFetch<'_>,
) -> Option<Vec<ParsedLine>> {
    if provider != ProviderId::Yandex {
        return fetch_from_provider(provider, query?, Some(browser)).await;
    }
    if let Some(format) = yandex_format {
        return fetch_yandex_lyrics(ctx, track_id, format).await;
    }
    let lrc = fetch_yandex_lyrics(ctx, track_id, LyricsFormat::LRC).await;
    if lrc.as_deref().is_some_and(has_timed_lyrics) {
        return lrc;
    }
    fetch_yandex_lyrics(ctx, track_id, LyricsFormat::TEXT).await.or(lrc)
}

async fn fetch_provider_timed(
    ctx: &AppContext,
    provider: ProviderId,
    track_id: &str,
    query: Option<&LyricsQuery>,
    yandex_format: Option<LyricsFormat>,
    browser: &BrowserFetch<'_>,
) -> Option<(ProviderId, Vec<ParsedLine>)> {
    let timeout = if provider == ProviderId::Genius {
        Duration::from_secs(24)
    } else {
        PROVIDER_TIMEOUT
    };
    match tokio::time::timeout(
        timeout,
        fetch_provider(ctx, provider, track_id, query, yandex_format, browser),
    )
    .await
    {
        Ok(lines) => {
            let lines = lines.filter(|lines| lines.iter().any(|l| !l.text.trim().is_empty()));
            tracing::info!(
                source = provider.key(),
                found = lines.is_some(),
                "lyrics lookup finished"
            );
            lines.map(|lines| (provider, lines))
        }
        Err(_) => {
            warn_provider_timeout(ctx, provider);
            None
        }
    }
}

fn has_timed_lyrics(lines: &[ParsedLine]) -> bool {
    lines
        .iter()
        .any(|line| line.start >= 0.0 && !line.text.trim().is_empty())
}

/// Timed lyrics win over any plain response from the same batch.
async fn select_lyrics_results<F>(
    mut pending: FuturesUnordered<F>,
    mut fallback: Option<(ProviderId, Vec<ParsedLine>)>,
) -> Option<(ProviderId, Vec<ParsedLine>)>
where F: std::future::Future<Output = Option<(ProviderId, Vec<ParsedLine>)>> {
    while let Some(result) = pending.next().await {
        if let Some((provider, lines)) = result {
            if has_timed_lyrics(&lines) {
                return Some((provider, lines));
            }
            if fallback.is_none() {
                fallback = Some((provider, lines));
            }
        }
    }
    fallback
}

async fn build_query(ctx: &AppContext, track_id: &str) -> Option<LyricsQuery> {
    // Playing tracks already have all search metadata. A separate Yandex
    // request must not prevent independent lyrics sites from being queried.
    let track = if let Some(track) = ctx
        .audio
        .signals
        .current_track
        .get()
        .filter(|track| track.id.to_base_id() == track_id.to_base_id())
    {
        track
    } else {
        let fetch = ctx.core.api.fetch_tracks(vec![track_id.to_string()]);
        tokio::time::timeout(PROVIDER_TIMEOUT, fetch)
            .await
            .ok()?
            .ok()?
            .into_iter()
            .next()?
    };

    Some(LyricsQuery {
        id: track_id.to_string(),
        title: track.title.clone().unwrap_or_default(),
        artist: track
            .artists
            .iter()
            .filter_map(|a| a.name.clone())
            .collect::<Vec<_>>()
            .join(", "),
        duration: track.duration.map(|d| d.as_secs() as i32).unwrap_or(-1),
        album: track.albums.first().and_then(|a| a.title.clone()),
    })
}

/// Explicit source selection bypasses automatic fallback, so the user can
/// retry a particular provider. Auto prefers real timing over plain lyrics.
pub async fn get_lyrics(
    ctx: &AppContext,
    track_id: String,
    source: Option<String>,
    fetch_genius_page: impl Fn(String) -> DartFnFuture<Option<String>> + Send + Sync,
) -> Option<LyricsResultDto> {
    if let Some(key) = source {
        let provider = ProviderId::from_key(&key)?;
        if !is_enabled(&resolve_enabled(ctx).await, provider) {
            return None;
        }
        let query = if provider == ProviderId::Yandex {
            None
        } else {
            build_query(ctx, &track_id).await
        };
        return fetch_provider_timed(ctx, provider, &track_id, query.as_ref(), None, &fetch_genius_page)
            .await
            .map(|(provider, lines)| to_result(provider, lines));
    }
    let enabled = resolve_enabled(ctx).await;
    let yandex_enabled = is_enabled(&enabled, ProviderId::Yandex);
    let mut plain = None;
    if yandex_enabled {
        let result = fetch_provider_timed(ctx, ProviderId::Yandex, &track_id, None, Some(LyricsFormat::LRC), &fetch_genius_page).await;
        if let Some((provider, lines)) = result {
            if has_timed_lyrics(&lines) {
                return Some(to_result(provider, lines));
            }
            plain = Some((provider, lines));
        }
    }

    let synced_sources = [ProviderId::LrcLib, ProviderId::BetterLyrics, ProviderId::YouLyPlus];
    let plain_sources = [ProviderId::LyricsOvh, ProviderId::Genius];
    let needs_query = synced_sources.iter().chain(&plain_sources).any(|&p| is_enabled(&enabled, p));
    let query = if needs_query { build_query(ctx, &track_id).await } else { None };
    let pending = synced_sources.into_iter()
        .filter(|&p| is_enabled(&enabled, p))
        .map(|p| fetch_provider_timed(ctx, p, &track_id, query.as_ref(), None, &fetch_genius_page))
        .collect();
    if let Some((provider, lines)) = select_lyrics_results(pending, plain).await {
        // Hybrid providers already returned usable text. Avoid repeating a
        // network lookup when there is a result ready to display.
        return Some(to_result(provider, lines));
    }

    let mut pending: FuturesUnordered<_> = plain_sources.into_iter()
        .filter(|&p| is_enabled(&enabled, p))
        .map(|p| fetch_provider_timed(ctx, p, &track_id, query.as_ref(), None, &fetch_genius_page))
        .collect();
    if yandex_enabled {
        pending.push(fetch_provider_timed(ctx, ProviderId::Yandex, &track_id, None, Some(LyricsFormat::TEXT), &fetch_genius_page));
    }
    while let Some(result) = pending.next().await {
        if let Some((provider, lines)) = result {
            return Some(to_result(provider, lines));
        }
    }
    None
}

fn to_result(provider: ProviderId, lines: Vec<ParsedLine>) -> LyricsResultDto {
    LyricsResultDto {
        lines: to_lines_dto(lines),
        provider_name: provider.display_name().to_string(),
    }
}

pub async fn get_lyrics_provider_settings(ctx: &AppContext) -> Vec<LyricsProviderSettingDto> {
    let enabled = resolve_enabled(ctx).await;

    ProviderId::ALL
        .into_iter()
        .map(|p| LyricsProviderSettingDto {
            id: p.key().to_string(),
            name: p.display_name().to_string(),
            enabled: is_enabled(&enabled, p),
        })
        .collect()
}

pub async fn set_lyrics_provider_enabled(
    ctx: &AppContext,
    id: String,
    is_enabled_flag: bool,
) -> Result<(), AppError> {
    let Some(_) = ProviderId::from_key(&id) else {
        return Err(AppError::NotFound(format!("Unknown lyrics provider: {id}")));
    };
    let mut enabled = resolve_enabled(ctx).await;
    enabled.insert(id, is_enabled_flag);
    ctx.core
        .db
        .lock()
        .await
        .save_setting(ENABLED_KEY, &enabled)
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_yandex_track_links_as_exact_searches() {
        for link in [
            "https://music.yandex.ru/album/76/track/32?utm_source=share",
            "https://music.yandex.com/track/32/",
            "music.yandex.ru/track/32",
        ] {
            assert_eq!(linked_track_id(link).as_deref(), Some("32"));
        }
        for query in [
            "Imagine Dragons",
            "https://music.yandex.ru.example/track/32",
            "https://music.yandex.ru/album/76",
            "https://music.yandex.ru/album/invalid/track/32",
            "https://user@music.yandex.ru/track/32",
        ] {
            assert_eq!(linked_track_id(query), None);
        }
    }

    #[test]
    fn station_titles_are_translated_and_mix_word_is_removed() {
        assert_eq!(station_category_title("epoch"), "Эпохи");
        assert_eq!(station_category_title("micro-genre"), "Поджанры");
        assert_eq!(station_label("Микс: Рок"), "Рок");
        assert_eq!(station_label("Рок микс"), "Рок");
        assert_eq!(station_label("Mix tempo"), "tempo");
        assert_eq!(station_label("Ремиксы"), "Ремиксы");
    }

    #[tokio::test]
    async fn automatic_lyrics_continues_after_failure_and_prefers_timing() {
        let results = FuturesUnordered::new();
        results.push(std::future::ready(None));
        results.push(std::future::ready(Some((ProviderId::Genius, lrc::parse("plain text")))));
        results.push(std::future::ready(Some((ProviderId::LrcLib, lrc::parse("[00:01.00]timed text")))));
        let (provider, lines) = select_lyrics_results(results, None).await.unwrap();
        assert_eq!(provider, ProviderId::LrcLib);
        assert!(has_timed_lyrics(&lines));
    }

    #[tokio::test]
    async fn automatic_lyrics_uses_plain_when_other_sources_fail() {
        let results = FuturesUnordered::new();
        results.push(std::future::ready(None));
        results.push(std::future::ready(Some((ProviderId::Genius, lrc::parse("plain text")))));
        let (provider, lines) = select_lyrics_results(results, None).await.unwrap();
        assert_eq!(provider, ProviderId::Genius);
        assert!(!has_timed_lyrics(&lines));
    }

    #[tokio::test]
    async fn download_retries_truncated_body_without_leaving_partial_bytes() {
        use std::io::{Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/track", listener.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            for attempt in 0..3 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut request = [0; 2048];
                let size = stream.read(&mut request).unwrap();
                assert!(String::from_utf8_lossy(&request[..size]).contains("accept-encoding: identity"));
                if attempt < 2 {
                    stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\nbad").unwrap();
                } else {
                    stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nID3ok").unwrap();
                }
            }
        });
        let path = std::env::temp_dir().join(format!("yayma-download-retry-{}.part", std::process::id()));
        download_file_with_retry(&url, &path).await.unwrap();
        assert_eq!(tokio::fs::read(&path).await.unwrap(), b"ID3ok");
        tokio::fs::remove_file(path).await.unwrap();
        server.join().unwrap();
    }

    #[test]
    fn yandex_respects_explicit_disable() {
        let mut settings = HashMap::new();
        settings.insert(ProviderId::Yandex.key().to_string(), false);
        assert!(!is_enabled(&settings, ProviderId::Yandex));
    }

    #[test]
    fn other_providers_default_enabled_when_unset() {
        let settings = HashMap::new();
        assert!(is_enabled(&settings, ProviderId::LrcLib));
    }

    #[test]
    fn other_providers_respect_explicit_disable() {
        let mut settings = HashMap::new();
        settings.insert(ProviderId::LrcLib.key().to_string(), false);
        assert!(!is_enabled(&settings, ProviderId::LrcLib));
    }

    #[test]
    fn plain_text_and_blank_timestamps_do_not_qualify_as_synced() {
        assert!(!has_timed_lyrics(&lrc::parse("Plain lyrics")));
        assert!(!has_timed_lyrics(&lrc::parse("[00:02.00]")));
        assert!(has_timed_lyrics(&lrc::parse("[00:02.00]Singing")));
    }
}

pub async fn local_music(ctx: &AppContext, paths: Vec<String>, remove: Option<String>) -> Result<Vec<SimpleTrackDto>, AppError> {
    crate::storage::local::update(ctx, paths, remove).await
}

pub async fn is_track_link(query: String) -> bool {
    linked_track_id(&query).is_some()
}

#[flutter_rust_bridge::frb(sync)]
pub fn search_variants(query: String) -> Vec<String> {
    crate::util::text::search_variants(&query)
}
