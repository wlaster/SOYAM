use super::migration::{merge_foreign_tables, stash_foreign_tables};
use crate::api::models::{AppError, TrackArtistDto};
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;
use std::path::PathBuf;

/// All DB failures surface as `AppError::DbError` via the
/// `From<rusqlite::Error>` impl, so callers using `?` into `AppError`
/// keep the correct category (previously a boxed error mapped to ApiError).
type DbResult<T> = Result<T, AppError>;

/// Default TTL for cached images: 7 days in seconds
pub(crate) const DEFAULT_CACHE_TTL_SECS: i64 = 7 * 24 * 60 * 60;

pub struct AppDatabase {
    conn: Connection,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct TrackMetadata {
    pub id: String,
    pub title: String,
    pub version: Option<String>,
    pub artists: Vec<TrackArtistDto>,
    pub album: Option<String>,
    pub album_id: Option<String>,
    pub cover_url: Option<String>,
    pub duration_ms: u64,
    pub is_explicit: Option<bool>,
}

const CREATE_APP_SETTINGS: &str = "CREATE TABLE IF NOT EXISTS app_settings (
    key TEXT PRIMARY KEY,
    value TEXT
)";

const CREATE_LIKED_TRACKS: &str = "CREATE TABLE IF NOT EXISTS liked_tracks (
    track_id TEXT PRIMARY KEY
)";

const CREATE_CACHE_METADATA: &str = "CREATE TABLE IF NOT EXISTS cache_metadata (
    url TEXT PRIMARY KEY,
    file_path TEXT NOT NULL,
    size INTEGER NOT NULL,
    last_access_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL DEFAULT 0,
    etag TEXT
)";

const CREATE_TRACK_METADATA: &str = "CREATE TABLE IF NOT EXISTS track_metadata (
    track_id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    version TEXT,
    album TEXT,
    album_id TEXT,
    cover_url TEXT,
    duration_ms INTEGER NOT NULL,
    is_explicit INTEGER
)";

const CREATE_TRACK_ARTISTS: &str = "CREATE TABLE IF NOT EXISTS track_metadata_artists (
    track_id TEXT NOT NULL,
    artist_id TEXT NOT NULL,
    name TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (track_id, position),
    FOREIGN KEY (track_id) REFERENCES track_metadata(track_id) ON DELETE CASCADE
)";

const CREATE_INDEXES: &[&str] = &[
    "CREATE INDEX IF NOT EXISTS idx_cache_last_access ON cache_metadata(last_access_at)",
    "CREATE INDEX IF NOT EXISTS idx_cache_expires_at ON cache_metadata(expires_at)",
    "CREATE INDEX IF NOT EXISTS idx_track_artists_id ON track_metadata_artists(track_id)",
    "CREATE INDEX IF NOT EXISTS idx_track_artists_name ON track_metadata_artists(name)",
    "CREATE INDEX IF NOT EXISTS idx_metadata_search_title ON track_metadata(title)",
];

impl AppDatabase {
    pub async fn init(base_path: Option<PathBuf>) -> DbResult<Self> {
        // Sync SQLite I/O (open + one-time migration) must not stall the executor.
        tokio::task::block_in_place(|| {
            // Same file the toasty backend used, so in-place migration is possible.
            let db_path = if let Some(path) = base_path {
                std::fs::create_dir_all(&path).ok();
                path.join("yamusic_v2.db")
            } else if let Some(proj_dirs) =
                directories::ProjectDirs::from("com", "yamusic", "yamusic")
            {
                let data_dir = proj_dirs.data_dir();
                std::fs::create_dir_all(data_dir).ok();
                data_dir.join("yamusic_v2.db")
            } else {
                PathBuf::from("yamusic_v2.db")
            };

            let conn = Connection::open(&db_path)?;

            // Performance optimizations (same as the pre-toasty backend).
            conn.pragma_update(None, "journal_mode", "WAL")?;
            conn.pragma_update(None, "synchronous", "NORMAL")?;
            conn.pragma_update(None, "cache_size", -30000)?; // ~30MB cache
            conn.pragma_update(None, "temp_store", "MEMORY")?;
            conn.pragma_update(None, "foreign_keys", "ON")?;

            // Phase 1: move foreign tables aside so CREATE below can't
            // silently reuse a wrong schema under our names.
            stash_foreign_tables(&conn);

            for m in [
                CREATE_APP_SETTINGS,
                CREATE_LIKED_TRACKS,
                CREATE_CACHE_METADATA,
                CREATE_TRACK_METADATA,
                CREATE_TRACK_ARTISTS,
            ] {
                conn.execute(m, [])?;
            }
            let has_explicit = conn.prepare("PRAGMA table_info(track_metadata)")?
                .query_map([], |row| row.get::<_, String>(1))?
                .collect::<Result<Vec<_>, _>>()?.iter().any(|name| name == "is_explicit");
            if !has_explicit {
                conn.execute("ALTER TABLE track_metadata ADD COLUMN is_explicit INTEGER", [])?;
            }
            for idx in CREATE_INDEXES {
                conn.execute(idx, [])?;
            }

            // Phase 3: merge the stashed leftovers into the fresh schema.
            merge_foreign_tables(&conn);

            let mut db = Self { conn };
            // Old positive flags could have been inherited from the album.
            // Refresh them once through the normal missing-metadata path.
            let explicit_scope: Option<String> = db.conn.query_row(
                "SELECT value FROM app_settings WHERE key = 'track_explicit_scope'",
                [], |row| row.get(0),
            ).optional()?;
            if explicit_scope.as_deref() != Some("1") {
                let tx = db.conn.transaction()?;
                tx.execute("UPDATE track_metadata SET is_explicit = NULL WHERE is_explicit = 1", [])?;
                tx.execute("INSERT OR REPLACE INTO app_settings(key, value) VALUES ('track_explicit_scope', '1')", [])?;
                tx.commit()?;
            }
            db.import_liked_from_settings();
            Ok(db)
        })
    }

    /// One-time import: toasty kept liked tracks as a JSON array in settings.
    /// Moves them into the dedicated table, then removes the key.
    fn import_liked_from_settings(&mut self) {
        let raw: Option<String> = self
            .conn
            .query_row(
                "SELECT value FROM app_settings WHERE key = 'liked_tracks'",
                [],
                |r| r.get(0),
            )
            .optional()
            .unwrap_or(None)
            .flatten();
        let Some(raw) = raw else { return };
        let ids: Vec<String> = match serde_json::from_str(&raw) {
            Ok(v) => v,
            Err(e) => {
                tracing::warn!("Failed to parse legacy liked_tracks setting: {}", e);
                return;
            }
        };
        if ids.is_empty() {
            let _ = self
                .conn
                .execute("DELETE FROM app_settings WHERE key = 'liked_tracks'", []);
            return;
        }
        let tx = match self.conn.transaction() {
            Ok(tx) => tx,
            Err(e) => {
                tracing::warn!("Liked tracks import failed: {}", e);
                return;
            }
        };
        let mut ok = true;
        for id in &ids {
            if tx
                .execute(
                    "INSERT OR IGNORE INTO liked_tracks (track_id) VALUES (?1)",
                    params![id],
                )
                .is_err()
            {
                ok = false;
                break;
            }
        }
        if ok {
            ok = tx
                .execute("DELETE FROM app_settings WHERE key = 'liked_tracks'", [])
                .is_ok()
                && tx.commit().is_ok();
        }
        if !ok {
            tracing::warn!("Liked tracks import failed, keeping settings copy");
        }
    }

    pub async fn save_auth_token(&mut self, token: &str, user_id: u64) -> DbResult<()> {
        // Same JSON shape the toasty backend wrote: ["token", uid].
        self.save_setting("auth_token", &(token.to_string(), user_id))
            .await
    }

    pub async fn load_auth_token(&mut self) -> DbResult<Option<(String, u64)>> {
        let raw = self.load_app_setting("auth_token").await?;
        match raw {
            None => Ok(None),
            Some(v) => {
                // Toasty-era format: JSON array.
                if let Ok(parsed) = serde_json::from_str::<(String, u64)>(&v) {
                    return Ok(Some(parsed));
                }
                // Pre-toasty format: "token:uid".
                if let Some((tok, uid)) = v.rsplit_once(':')
                    && let Ok(uid) = uid.parse::<u64>()
                {
                    return Ok(Some((tok.to_string(), uid)));
                }
                tracing::warn!("Unrecognized auth_token format, dropping");
                Ok(None)
            }
        }
    }

    pub async fn delete_auth_token(&mut self) -> DbResult<()> {
        self.conn
            .execute("DELETE FROM app_settings WHERE key = 'auth_token'", [])?;
        Ok(())
    }

    pub async fn delete_setting(&mut self, key: &str) -> DbResult<()> {
        self.conn
            .execute("DELETE FROM app_settings WHERE key = ?1", params![key])?;
        Ok(())
    }

    pub async fn update_cache_metadata(
        &mut self,
        url: &str,
        file_path: &str,
        size: u64,
        etag: Option<&str>,
    ) -> DbResult<()> {
        let now = chrono::Utc::now().timestamp();
        let expires_at = now + DEFAULT_CACHE_TTL_SECS;
        self.conn.execute(
            "INSERT INTO cache_metadata (url, file_path, size, last_access_at, created_at, expires_at, etag)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(url) DO UPDATE SET
             file_path = excluded.file_path,
             last_access_at = excluded.last_access_at,
             size = excluded.size,
             etag = excluded.etag,
             expires_at = excluded.expires_at",
            params![url, file_path, size as i64, now, now, expires_at, etag],
        )?;
        Ok(())
    }

    pub async fn get_cache_metadata(
        &mut self,
        url: &str,
    ) -> DbResult<Option<(String, Option<String>, bool)>> {
        let row: Option<(String, Option<String>, i64)> = self
            .conn
            .query_row(
                "SELECT file_path, etag, expires_at FROM cache_metadata WHERE url = ?1",
                params![url],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        match row {
            None => Ok(None),
            Some((path, etag, expires_at)) => {
                let now = chrono::Utc::now().timestamp();
                let is_expired = now >= expires_at;
                if !is_expired {
                    let new_expires = now + DEFAULT_CACHE_TTL_SECS;
                    let _ = self.conn.execute(
                        "UPDATE cache_metadata SET last_access_at = ?1, expires_at = ?2 WHERE url = ?3",
                        params![now, new_expires, url],
                    );
                }
                Ok(Some((path, etag, is_expired)))
            }
        }
    }

    pub async fn prune_expired(&mut self) -> DbResult<Vec<String>> {
        let now = chrono::Utc::now().timestamp();
        let mut stmt = self
            .conn
            .prepare("SELECT file_path FROM cache_metadata WHERE expires_at <= ?1")?;
        let paths: Vec<String> = stmt
            .query_map(params![now], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        if !paths.is_empty() {
            self.conn.execute(
                "DELETE FROM cache_metadata WHERE expires_at <= ?1",
                params![now],
            )?;
        }
        Ok(paths)
    }

    pub async fn prune_cache(&mut self, max_size_bytes: i64) -> DbResult<Vec<String>> {
        // Full-table scan + deletes: keep off the async executor.
        tokio::task::block_in_place(|| {
            let current_size: i64 = self.conn.query_row(
                "SELECT COALESCE(SUM(size), 0) FROM cache_metadata",
                [],
                |r| r.get(0),
            )?;
            if current_size <= max_size_bytes {
                return Ok(vec![]);
            }

            let target_size = (max_size_bytes as f64 * 0.8) as i64;
            let mut to_delete: Vec<(String, String)> = Vec::new();
            let mut deleted_size = 0i64;

            let mut stmt = self.conn.prepare(
                "SELECT url, file_path, size FROM cache_metadata ORDER BY last_access_at ASC",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                if current_size - deleted_size <= target_size {
                    break;
                }
                let url: String = row.get(0)?;
                let path: String = row.get(1)?;
                let size: i64 = row.get(2)?;
                to_delete.push((url, path));
                deleted_size += size;
            }
            drop(rows);

            let mut paths = Vec::with_capacity(to_delete.len());
            for (url, path) in to_delete {
                match self
                    .conn
                    .execute("DELETE FROM cache_metadata WHERE url = ?1", params![url])
                {
                    Ok(1..) => paths.push(path),
                    Ok(0) => tracing::warn!(
                        "prune_cache: row already gone for {}, keeping file list consistent",
                        url
                    ),
                    Err(e) => tracing::warn!("prune_cache: failed to delete {}: {}", url, e),
                }
            }
            Ok(paths)
        })
    }

    pub async fn get_cache_size(&mut self) -> DbResult<i64> {
        Ok(self.conn.query_row(
            "SELECT COALESCE(SUM(size), 0) FROM cache_metadata",
            [],
            |r| r.get(0),
        )?)
    }

    pub async fn clear_cache_metadata(&mut self) -> DbResult<()> {
        self.conn.execute("DELETE FROM cache_metadata", [])?;
        Ok(())
    }

    pub async fn save_playback_state(
        &mut self,
        track_id: &str,
        position_ms: u64,
        is_playing: bool,
    ) -> DbResult<()> {
        self.save_setting(
            "playback_state",
            &(track_id.to_string(), position_ms, is_playing),
        )
        .await
    }

    pub async fn load_playback_state(&mut self) -> DbResult<Option<(String, u64, bool)>> {
        self.load_setting("playback_state").await
    }

    pub async fn save_download_path(&mut self, path: &str) -> DbResult<()> {
        self.save_setting("download_path", &path.to_string()).await
    }

    pub async fn load_download_path(&mut self) -> DbResult<Option<String>> {
        self.load_setting("download_path").await
    }

    pub async fn save_liked_tracks(&mut self, track_ids: &[String]) -> DbResult<()> {
        let tx = self.conn.transaction()?;
        Self::replace_liked_tracks(&tx, track_ids)?;
        // A fallback full pull has no matching server revision.
        tx.execute("DELETE FROM app_settings WHERE key = 'liked_tracks_revision'", [])?;
        tx.commit()?;
        Ok(())
    }

    fn replace_liked_tracks(tx: &rusqlite::Transaction<'_>, track_ids: &[String]) -> DbResult<()> {
        tx.execute("DELETE FROM liked_tracks", [])?;
        {
            let mut stmt =
                tx.prepare("INSERT OR IGNORE INTO liked_tracks (track_id) VALUES (?1)")?;
            for id in track_ids {
                stmt.execute(params![id])?;
            }
        }
        Ok(())
    }

    pub async fn save_liked_snapshot(
        &mut self,
        track_ids: &[String],
        disliked_ids: &[String],
        revision: u64,
    ) -> DbResult<()> {
        let dislikes = serde_json::to_string(disliked_ids)
            .map_err(|error| AppError::DbError(error.to_string()))?;
        let revision = revision.to_string();
        let tx = self.conn.transaction()?;
        Self::replace_liked_tracks(&tx, track_ids)?;
        for (key, value) in [("disliked_track_ids", dislikes), ("liked_tracks_revision", revision)] {
            tx.execute(
                "INSERT INTO app_settings (key, value) VALUES (?1, ?2)
                 ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                params![key, value],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub async fn load_liked_tracks(&mut self) -> DbResult<Vec<String>> {
        let mut stmt = self.conn.prepare("SELECT track_id FROM liked_tracks")?;
        let ids: Vec<String> = stmt
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    pub async fn add_liked_track(&mut self, track_id: &str) -> DbResult<()> {
        self.conn.execute(
            "INSERT OR IGNORE INTO liked_tracks (track_id) VALUES (?1)",
            params![track_id],
        )?;
        Ok(())
    }

    pub async fn remove_liked_track(&mut self, track_id: &str) -> DbResult<()> {
        self.conn.execute(
            "DELETE FROM liked_tracks WHERE track_id = ?1",
            params![track_id],
        )?;
        Ok(())
    }

    pub async fn upsert_track_metadata(&mut self, metadata: TrackMetadata) -> DbResult<()> {
        self.upsert_track_metadata_batch(&[metadata]).await
    }

    pub async fn upsert_track_metadata_batch(&mut self, metadata: &[TrackMetadata]) -> DbResult<()> {
        if metadata.is_empty() {
            return Ok(());
        }
        let tx = self.conn.transaction()?;
        {
            let mut upsert = tx.prepare(
            "INSERT INTO track_metadata (track_id, title, version, album, album_id, cover_url, duration_ms, is_explicit)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT(track_id) DO UPDATE SET
             title = excluded.title,
             version = excluded.version,
             album = excluded.album,
             album_id = excluded.album_id,
             cover_url = excluded.cover_url,
             duration_ms = excluded.duration_ms,
             is_explicit = excluded.is_explicit")?;
            let mut delete_artists = tx.prepare("DELETE FROM track_metadata_artists WHERE track_id = ?1")?;
            let mut insert_artist = tx.prepare(
            "INSERT INTO track_metadata_artists (track_id, artist_id, name, position)
             VALUES (?1, ?2, ?3, ?4)")?;
            for item in metadata {
                upsert.execute(params![
                    item.id, item.title, item.version, item.album, item.album_id,
                    item.cover_url, item.duration_ms as i64, item.is_explicit
                ])?;
                delete_artists.execute(params![item.id])?;
                for (i, artist) in item.artists.iter().enumerate() {
                    insert_artist.execute(params![item.id, artist.id, artist.name, i as i64])?;
                }
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub async fn get_track_metadata(
        &mut self,
        track_ids: &[String],
    ) -> DbResult<Vec<TrackMetadata>> {
        // Chunked multi-row reads: keep off the async executor.
        tokio::task::block_in_place(|| {
            if track_ids.is_empty() {
                return Ok(vec![]);
            }

            // Chunked to stay under the SQLite variable limit (999).
            let mut by_id: HashMap<String, TrackMetadata> = HashMap::new();
            for chunk in track_ids.chunks(900) {
                let placeholders = chunk.iter().map(|_| "?").collect::<Vec<_>>().join(",");
                let query = format!(
                    "SELECT track_id, title, version, album, album_id, cover_url, duration_ms, is_explicit
                 FROM track_metadata WHERE track_id IN ({})",
                    placeholders
                );
                let mut stmt = self.conn.prepare(&query)?;
                let rows = stmt.query_map(rusqlite::params_from_iter(chunk), |row| {
                    Ok(TrackMetadata {
                        id: row.get(0)?,
                        title: row.get(1)?,
                        version: row.get(2)?,
                        artists: Vec::new(),
                        album: row.get(3)?,
                        album_id: row.get(4)?,
                        cover_url: row.get(5)?,
                        duration_ms: row.get::<_, i64>(6)? as u64,
                        is_explicit: row.get(7)?,
                    })
                })?;
                for t in rows {
                    let t = t?;
                    by_id.insert(t.id.clone(), t);
                }

                let artist_query = format!(
                    "SELECT track_id, artist_id, name
                 FROM track_metadata_artists
                 WHERE track_id IN ({})
                 ORDER BY track_id, position ASC",
                    placeholders
                );
                let mut artist_stmt = self.conn.prepare(&artist_query)?;
                let artist_rows =
                    artist_stmt.query_map(rusqlite::params_from_iter(chunk), |row| {
                        Ok((
                            row.get::<_, String>(0)?,
                            TrackArtistDto {
                                id: row.get(1)?,
                                name: row.get(2)?,
                            },
                        ))
                    })?;
                for res in artist_rows {
                    let (tid, artist) = res?;
                    if let Some(track) = by_id.get_mut(&tid) {
                        track.artists.push(artist);
                    }
                }
            }

            // Restore the requested order, skip unknown ids.
            let mut results = Vec::new();
            for id in track_ids {
                if let Some(t) = by_id.get(id) {
                    results.push(t.clone());
                }
            }
            Ok(results)
        })
    }

    pub async fn save_equalizer(&mut self, enabled: bool, bands: &[f32]) -> DbResult<()> {
        self.save_setting("equalizer", &(enabled, bands)).await
    }

    pub async fn load_equalizer(&mut self) -> DbResult<Option<(bool, Vec<f32>)>> {
        self.load_setting("equalizer").await
    }

    pub async fn save_effect(&mut self, id: &str, enabled: bool, params: &[f32]) -> DbResult<()> {
        self.save_setting(&format!("effect_{}", id), &(enabled, params))
            .await
    }

    pub async fn load_effect(&mut self, id: &str) -> DbResult<Option<(bool, Vec<f32>)>> {
        self.load_setting(&format!("effect_{}", id)).await
    }

    pub async fn save_setting<T: serde::Serialize>(
        &mut self,
        key: &str,
        value: &T,
    ) -> DbResult<()> {
        match serde_json::to_string(value) {
            Ok(val) => self.save_app_setting(key, &val).await,
            Err(e) => {
                tracing::error!("Failed to serialize setting '{}': {}", key, e);
                Ok(())
            }
        }
    }

    pub async fn load_setting<T: serde::de::DeserializeOwned>(
        &mut self,
        key: &str,
    ) -> DbResult<Option<T>> {
        let val = self.load_app_setting(key).await?;
        match val {
            Some(v) => match serde_json::from_str(&v) {
                Ok(parsed) => Ok(Some(parsed)),
                Err(e) => {
                    tracing::warn!("Failed to parse setting '{}': {}", key, e);
                    Ok(None)
                }
            },
            None => Ok(None),
        }
    }

    pub async fn load_all_settings(&mut self) -> DbResult<HashMap<String, String>> {
        // Full-table scan at startup: keep off the async executor.
        tokio::task::block_in_place(|| {
            let mut stmt = self.conn.prepare("SELECT key, value FROM app_settings")?;
            let map: HashMap<String, String> = stmt
                .query_map([], |row| {
                    rusqlite::Result::Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?
                .into_iter()
                .collect();
            Ok(map)
        })
    }

    pub async fn save_app_setting(&mut self, key: &str, value: &str) -> DbResult<()> {
        self.conn.execute(
            "INSERT INTO app_settings (key, value) VALUES (?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    async fn load_app_setting(&mut self, key: &str) -> DbResult<Option<String>> {
        Ok(self
            .conn
            .query_row(
                "SELECT value FROM app_settings WHERE key = ?1",
                params![key],
                |r| r.get(0),
            )
            .optional()?)
    }
}

#[cfg(test)]
mod explicit_cache_hotfix_tests {
    use super::*;

    fn memory_db() -> AppDatabase {
        let conn = Connection::open_in_memory().unwrap();
        for sql in [CREATE_APP_SETTINGS, CREATE_LIKED_TRACKS, CREATE_TRACK_METADATA, CREATE_TRACK_ARTISTS] {
            conn.execute(sql, []).unwrap();
        }
        AppDatabase { conn }
    }

    fn metadata(id: &str, title: &str) -> TrackMetadata {
        TrackMetadata {
            id: id.into(), title: title.into(), version: None,
            artists: vec![TrackArtistDto { id: "artist".into(), name: "Name".into() }],
            album: None, album_id: None, cover_url: None, duration_ms: 1000,
            is_explicit: Some(false),
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn snapshot_rolls_back_tracks_dislikes_and_revision_on_failure() {
        let mut db = memory_db();
        db.save_liked_snapshot(&["old".into()], &["old-dislike".into()], 1).await.unwrap();
        db.conn.execute_batch("CREATE TRIGGER fail_revision BEFORE UPDATE ON app_settings WHEN NEW.key = 'liked_tracks_revision' BEGIN SELECT RAISE(ABORT, 'forced'); END;").unwrap();
        assert!(db.save_liked_snapshot(&["new".into()], &["new-dislike".into()], 2).await.is_err());
        assert_eq!(db.load_liked_tracks().await.unwrap(), vec!["old"]);
        assert_eq!(db.load_setting::<Vec<String>>("disliked_track_ids").await.unwrap().unwrap(), vec!["old-dislike"]);
        assert_eq!(db.load_setting::<u64>("liked_tracks_revision").await.unwrap(), Some(1));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn fallback_pull_clears_revision_with_the_tracks() {
        let mut db = memory_db();
        db.save_liked_snapshot(&["old".into()], &[], 1).await.unwrap();
        db.save_liked_tracks(&["new".into()]).await.unwrap();
        assert_eq!(db.load_liked_tracks().await.unwrap(), vec!["new"]);
        assert_eq!(db.load_setting::<u64>("liked_tracks_revision").await.unwrap(), None);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn metadata_batch_rolls_back_and_preserves_duplicate_order() {
        let mut db = memory_db();
        db.upsert_track_metadata_batch(&[metadata("a", "old"), metadata("b", "other")]).await.unwrap();
        db.conn.execute_batch("CREATE TRIGGER fail_metadata BEFORE UPDATE ON track_metadata WHEN NEW.title = 'bad' BEGIN SELECT RAISE(ABORT, 'forced'); END;").unwrap();
        assert!(db.upsert_track_metadata_batch(&[metadata("a", "changed"), metadata("b", "bad")]).await.is_err());
        let rows = db.get_track_metadata(&["a".into(), "b".into(), "a".into(), "missing".into()]).await.unwrap();
        assert_eq!(rows.iter().map(|m| m.id.as_str()).collect::<Vec<_>>(), ["a", "b", "a"]);
        assert_eq!(rows[0].title, "old");
        assert_eq!(rows[2].artists[0].id, "artist");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn repeated_metadata_across_sql_chunks_does_not_duplicate_artists() {
        let mut db = memory_db();
        db.upsert_track_metadata_batch(&[metadata("a", "title")]).await.unwrap();
        let rows = db.get_track_metadata(&vec!["a".into(); 901]).await.unwrap();
        assert_eq!(rows.len(), 901);
        assert!(rows.iter().all(|m| m.artists.len() == 1));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn large_metadata_batches_preserve_order_and_updates() {
        let mut db = memory_db();
        let items: Vec<_> = (0..1200).map(|i| metadata(&format!("id-{i}"), "initial")).collect();
        for chunk in items.chunks(200) {
            db.upsert_track_metadata_batch(chunk).await.unwrap();
        }
        db.upsert_track_metadata_batch(&[metadata("id-1199", "updated")]).await.unwrap();
        let mut ids: Vec<_> = (0..1200).rev().map(|i| format!("id-{i}")).collect();
        ids.push("id-1199".into());
        let rows = db.get_track_metadata(&ids).await.unwrap();
        assert_eq!(rows.len(), ids.len());
        assert!(rows.iter().zip(&ids).all(|(row, id)| &row.id == id));
        assert_eq!(rows.first().unwrap().title, "updated");
        assert_eq!(rows.last().unwrap().title, "updated");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn old_cache_migrates_and_explicit_flag_survives_reopening() {
        let path = std::env::temp_dir().join(format!("soyam-explicit-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&path).unwrap();
        let conn = Connection::open(path.join("yamusic_v2.db")).unwrap();
        conn.execute("CREATE TABLE track_metadata (track_id TEXT PRIMARY KEY, title TEXT NOT NULL, version TEXT, album TEXT, album_id TEXT, cover_url TEXT, duration_ms INTEGER NOT NULL, is_explicit INTEGER)", []).unwrap();
        conn.execute("INSERT INTO track_metadata(track_id,title,duration_ms,is_explicit) VALUES ('11','Old',1000,1)", []).unwrap();
        drop(conn);
        let mut db = AppDatabase::init(Some(path.clone())).await.unwrap();
        let mut metadata = db.get_track_metadata(&["11".into()]).await.unwrap().remove(0);
        assert_eq!(metadata.is_explicit, None);
        metadata.is_explicit = Some(true);
        db.upsert_track_metadata(metadata).await.unwrap();
        drop(db);
        let mut db = AppDatabase::init(Some(path.clone())).await.unwrap();
        let rows = db.get_track_metadata(&["11".into()]).await.unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].is_explicit, Some(true));
        drop(db);
        std::fs::remove_dir_all(path).unwrap();
    }
}
