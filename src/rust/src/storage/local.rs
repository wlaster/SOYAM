use crate::api::models::{AppError, SimpleTrackDto, TrackArtistDto};
use crate::app::AppContext;
use crate::storage::db::TrackMetadata;
use lofty::{
    file::{AudioFile, TaggedFileExt},
    tag::Accessor,
};
use std::{path::PathBuf, sync::LazyLock};

type Entry = (String, TrackMetadata);
pub(crate) static FILES: LazyLock<tokio::sync::Mutex<Vec<Entry>>> =
    LazyLock::new(|| tokio::sync::Mutex::new(Vec::new()));

pub(crate) async fn resolve(id: &str) -> Option<(PathBuf, String)> {
    let entries = FILES.lock().await;
    let (path, _) = entries.iter().find(|(_, track)| track.id == id)?;
    let path = PathBuf::from(path);
    let ext = path.extension()?.to_str()?.to_lowercase();
    Some((path, if ext == "m4a" { "aac".into() } else { ext }))
}

fn read_track(path: String) -> Option<Entry> {
    let file = std::path::Path::new(&path);
    let ext = file.extension()?.to_str()?.to_lowercase();
    if !matches!(ext.as_str(), "mp3" | "flac" | "m4a") || !file.is_file() {
        return None;
    }
    let audio = lofty::read_from_path(file).ok()?;
    let tag = audio.primary_tag().or_else(|| audio.first_tag());
    let title = tag
        .and_then(|t| t.title())
        .map(|s| s.into_owned())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| {
            file.file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned()
        });
    let artists = tag
        .and_then(|t| t.artist())
        .map(|name| TrackArtistDto {
            id: String::new(),
            name: name.into_owned(),
        })
        .into_iter()
        .collect();
    let track = TrackMetadata {
        id: format!("local-{:032x}", rand::random::<u128>()),
        title,
        artists,
        album: tag.and_then(|t| t.album()).map(|s| s.into_owned()),
        duration_ms: audio.properties().duration().as_millis() as u64,
        version: None,
        album_id: None,
        cover_url: None,
        is_explicit: None,
    };
    Some((path, track))
}

pub(crate) async fn update(
    ctx: &AppContext,
    paths: Vec<String>,
    remove: Option<String>,
) -> Result<Vec<SimpleTrackDto>, AppError> {
    let mut added = Vec::new();
    if !paths.is_empty() {
        added = tokio::task::spawn_blocking(move || {
            paths.into_iter().filter_map(read_track).collect::<Vec<_>>()
        })
        .await
        .map_err(|e| AppError::Unknown(e.to_string()))?;
    }
    let mut files = FILES.lock().await;
    let mut next = files.clone();
    if let Some(id) = remove {
        next.retain(|(_, track)| track.id != id);
    }
    let mut known: std::collections::HashSet<String> =
        next.iter().map(|(path, _)| path.clone()).collect();
    next.extend(
        added
            .into_iter()
            .filter(|(path, _)| known.insert(path.clone())),
    );
    if next.len() != files.len() || next.iter().zip(files.iter()).any(|(a, b)| a.1.id != b.1.id) {
        let mut db = ctx.core.db.lock().await;
        db.save_setting("local_music_v1", &next).await?;
        *files = next;
    }
    Ok(files
        .iter()
        .map(|(_, track)| crate::api::library::metadata_to_dto(track.clone(), false, false))
        .collect())
}
