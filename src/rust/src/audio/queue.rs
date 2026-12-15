use super::enums::RepeatMode;
use super::signals::AudioSignals;
use crate::audio::cache::UrlCache;
use crate::audio::progress::TrackProgress;
use crate::audio::stream_manager::StreamManager;
use crate::http::ApiService;
use crate::util::reactive::Signal;
use crate::util::track::{CleanId, extract_ids};
use im::Vector;
use parking_lot::Mutex;
use std::collections::{HashSet, VecDeque};
use std::sync::Arc;
use tracing::error;

use yandex_music::model::{
    album::Album, artist::Artist, playlist::Playlist, rotor::session::Session, track::Track,
};

use crate::audio::fetcher::{
    FetchState, WAVE_VISIBLE_TRACKS, WaveExtensionHandles, WaveTrackEvent, WaveTrackOutcome,
    is_usable_wave_session,
};
use crate::audio::history::{HistoryEntry, HistoryState};
use crate::audio::prefetcher::UrlPrefetcher;
use crate::audio::shuffle::ShuffleState;

const URL_PREFETCH_WINDOW: usize = 5;
// Keep a reasonably sized playback window ahead of the current item.  The
// fetcher loads 50 tracks at a time, so starting a request with ten items left
// gives the request enough time to complete without making initial playlist
// loading wait for the whole playlist.
const FETCH_THRESHOLD: usize = 10;

/// Constructors for wave finish/skip feedback events.
/// `skip_wave_track` and `wave_finish_track` differed only in
/// `outcome`/`track_length`; both delegate here now.
mod wave_feedback {
    use super::Track;
    use super::WaveTrackEvent;
    use super::WaveTrackOutcome;

    pub(super) fn build_event(
        track: &Track,
        outcome: WaveTrackOutcome,
        batch_id: Option<String>,
        total_played: std::time::Duration,
        track_length: Option<std::time::Duration>,
    ) -> WaveTrackEvent {
        WaveTrackEvent {
            track_id: super::as_wave_seed(track),
            batch_id,
            outcome,
            total_played,
            track_length,
        }
    }
}

/// Pure fetch/prewarm decisions for `QueueManager`.
/// Orchestration (locks, signals, network triggers) stays in the thin
/// methods below; only branch conditions and window math live here so
/// they are testable without signals/streaming state.
mod fetch_policy {
    use super::HistoryState;
    use super::Track;
    use super::Vector;
    use super::WaveTrackEvent;

    pub(super) const MAX_HISTORY_SEEDS: usize = 20;

    pub(super) fn history_seeds(history: &HistoryState) -> Vec<String> {
        let mut seeds: Vec<_> = history.entries().rev()
            .filter(|entry| !entry.id.starts_with("local-"))
            .filter_map(|entry| entry.track.as_ref())
            .take(MAX_HISTORY_SEEDS)
            .map(|track| match &track.album_id {
                Some(album) => format!("{}:{}", track.id, album),
                None => track.id.clone(),
            })
            .collect();
        seeds.reverse();
        seeds
    }

    pub(super) fn playlist_needs_topup(
        is_wave: bool,
        current: usize,
        queue_len: usize,
        threshold: usize,
    ) -> bool {
        !is_wave && current + 1 + threshold >= queue_len
    }

    pub(super) fn advance_needs_playlist_topup(
        is_wave: bool,
        index: usize,
        queue_len: usize,
        threshold: usize,
        is_fetching: bool,
    ) -> bool {
        !is_wave && index + threshold + 1 >= queue_len && !is_fetching
    }

    pub(super) fn wave_buffer_needs_topup(remaining: usize, is_fetching: bool) -> bool {
        remaining <= 1 && !is_fetching
    }

    // Pure split of `update_prefetch_interest`: window ids + next track.
    // Filtering against ready prewarm sessions stays with the caller
    // because it needs `StreamManager`.
    pub(super) fn prefetch_window(
        queue: &Vector<Track>,
        index: usize,
        window: usize,
    ) -> (Option<String>, Vec<String>, Option<Track>) {
        let current_id = queue.get(index).map(|t| t.id.clone());
        let next = queue.get(index + 1).cloned();
        let ids = (0..window)
            .filter_map(|i| queue.get(index + i))
            .map(|t| t.id.clone())
            .collect();
        (current_id, ids, next)
    }

    // Pure merge for failed page feedbacks: drop retries for tracks that
    // already have a queued event, prepend the rest.
    pub(super) fn merge_failed_feedbacks(
        pending: Vec<WaveTrackEvent>,
        failed: Vec<WaveTrackEvent>,
    ) -> Vec<WaveTrackEvent> {
        let pending_ids: std::collections::HashSet<&str> =
            pending.iter().map(|event| event.track_id.as_str()).collect();
        let mut fresh: Vec<WaveTrackEvent> = failed
            .into_iter()
            .filter(|event| !pending_ids.contains(event.track_id.as_str()))
            .collect();
        fresh.extend(pending);
        fresh
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum PlaybackContext {
    Playlist(Playlist),
    Artist(Artist),
    Album(Album),
    Track(Box<Track>),
    Wave(Session),
    Standalone,
}

struct PlaybackPolicy;

impl PlaybackPolicy {
    fn try_advance(current: usize, queue_len: usize) -> Option<usize> {
        let next = current + 1;
        if next < queue_len { Some(next) } else { None }
    }

    fn repeat_wrap_index(repeat: RepeatMode, queue_len: usize) -> Option<usize> {
        if repeat == RepeatMode::All && queue_len > 0 {
            Some(0)
        } else {
            None
        }
    }

    fn prev_index(current: usize, queue_len: usize, repeat: RepeatMode) -> Option<usize> {
        if current > 0 {
            Some(current - 1)
        } else if repeat == RepeatMode::All && queue_len > 0 {
            Some(queue_len - 1)
        } else {
            None
        }
    }
}

#[derive(Clone)]
struct QueueSignals {
    inner: AudioSignals,
}

impl QueueSignals {
    fn new(inner: AudioSignals) -> Self {
        inner.set_queue(Vector::new(), 0);
        inner.set_repeat_mode(RepeatMode::None);
        inner.set_shuffled(false);
        Self { inner }
    }

    fn queue(&self) -> Vector<Track> {
        self.inner.queue.with(|q| q.clone())
    }

    fn index(&self) -> usize {
        self.inner.queue_index.get()
    }

    fn repeat_mode(&self) -> RepeatMode {
        self.inner.repeat_mode.get()
    }

    fn is_shuffled(&self) -> bool {
        self.inner.is_shuffled.get()
    }

    fn set_queue(&self, queue: Vector<Track>) {
        let len = queue.len();
        self.inner.queue.set(queue);
        self.inner.queue_length.set(len);
    }

    fn set_index(&self, index: usize) {
        self.inner.queue_index.set(index);
    }

    fn set_repeat_mode(&self, mode: RepeatMode) {
        self.inner.repeat_mode.set(mode);
    }

    fn set_shuffled(&self, shuffled: bool) {
        self.inner.is_shuffled.set(shuffled);
    }

    fn set_wave_seeds(&self, seeds: Vec<String>) {
        self.inner.current_wave_seeds.set(seeds);
    }

    fn wave_seeds(&self) -> Vec<String> {
        self.inner.current_wave_seeds.get()
    }

    fn raw_queue_handle(&self) -> Signal<Vector<Track>> {
        self.inner.queue.clone()
    }

    fn raw_queue_length_handle(&self) -> Signal<usize> {
        self.inner.queue_length.clone()
    }
}

pub struct QueueManager {
    api: Arc<ApiService>,
    library: Option<Arc<tokio::sync::RwLock<crate::audio::state::SystemState>>>,

    pub stream_manager: Arc<StreamManager>,
    url_prefetcher: UrlPrefetcher,

    signals: QueueSignals,

    playback_context: Arc<Mutex<PlaybackContext>>,

    shuffle: ShuffleState,

    fetch: FetchState,

    wave_buffer: VecDeque<Track>,
    // Tracks already played in this wave, including those ahead after going back.
    wave_played: HashSet<String>,
    wave_feedbacks: Vec<WaveTrackEvent>,
    wave_feedback_sent: bool,
    history_save: Option<tokio::sync::watch::Sender<HistoryState>>,
    track_progress: Arc<TrackProgress>,
    /// Bumped on every load()/clear() to invalidate stale background tasks
    /// (wave_by_seed session creation).
    generation: Arc<std::sync::atomic::AtomicU64>,
}

impl QueueManager {
    pub fn new(
        api: Arc<ApiService>,
        url_cache: UrlCache,
        stream_manager: Arc<StreamManager>,
        signals: AudioSignals,
        track_progress: Arc<TrackProgress>,
    ) -> Self {
        let url_prefetcher = UrlPrefetcher::new(api.clone(), url_cache.clone());

        Self {
            api,
            library: None,
            stream_manager,
            url_prefetcher,
            signals: QueueSignals::new(signals),
            playback_context: Arc::new(Mutex::new(PlaybackContext::Standalone)),
            shuffle: ShuffleState::inactive(),
            fetch: FetchState::new(),
            wave_buffer: VecDeque::new(),
            wave_played: HashSet::new(),
            wave_feedbacks: Vec::new(),
            wave_feedback_sent: false,
            history_save: None,
            track_progress,
            generation: Arc::new(std::sync::atomic::AtomicU64::new(0)),
        }
    }

    pub async fn init_history(&mut self, db: Arc<tokio::sync::Mutex<crate::db::AppDatabase>>) {
        const KEY: &str = "playback_history_v1";
        const LEGACY_KEY: &str = "recent_wave_tracks_v1";
        let history = {
            let mut db = db.lock().await;
            match db.load_setting::<Vec<HistoryEntry>>(KEY).await {
                Ok(Some(saved)) => HistoryState::from_saved(saved),
                Ok(None) => {
                    let legacy = db.load_setting::<Vec<(String, bool)>>(LEGACY_KEY).await;
                    match legacy {
                        Ok(Some(entries)) => {
                            let ids: Vec<_> = entries.iter().map(|(id, _)| id.clone()).collect();
                            let metadata = db.get_track_metadata(&ids).await.unwrap_or_default();
                            let history = HistoryState::from_legacy(entries, metadata);
                            let entries: Vec<_> = history.entries().collect();
                            match db.save_setting(KEY, &entries).await {
                                Ok(()) => {
                                    if let Err(error) = db.delete_setting(LEGACY_KEY).await {
                                        error!(?error, "legacy_history_cleanup_failed");
                                    }
                                }
                                Err(error) => error!(?error, "playback_history_migration_failed"),
                            }
                            history
                        }
                        Ok(None) => HistoryState::default(),
                        Err(error) => {
                            error!(?error, "legacy_history_load_failed");
                            HistoryState::default()
                        }
                    }
                }
                Err(error) => {
                    error!(?error, "playback_history_load_failed");
                    HistoryState::default()
                }
            }
        };
        let (tx, mut rx) = tokio::sync::watch::channel(history.clone());
        self.signals.inner.history.set(history);
        tokio::spawn(async move {
            while rx.changed().await.is_ok() {
                let history = rx.borrow_and_update().clone();
                let entries: Vec<_> = history.entries().collect();
                if let Err(error) = db.lock().await.save_setting(KEY, &entries).await {
                    error!(?error, "playback_history_save_failed");
                }
            }
        });
        self.history_save = Some(tx);
    }

    pub(super) fn record_history(&mut self, track: &Track, skipped: bool) {
        if self.in_wave() && !skipped {
            self.wave_played.insert(track.id.clone());
        }
        let mut history = self.signals.inner.history.get();
        history.record_track(track, skipped);
        if let Some(tx) = &self.history_save {
            tx.send_replace(history.clone());
        }
        self.signals.inner.history.set(history);
    }

    pub fn set_library(&mut self, library: Arc<tokio::sync::RwLock<crate::audio::state::SystemState>>) {
        self.library = Some(library);
    }

    async fn filter_wave_tracks(
        &self,
        tracks: Vector<Track>,
        exclude_recent: bool,
        keep: impl Fn(&Track) -> bool,
    ) -> Vector<Track> {
        let history = self.signals.inner.history.get();
        let blocked: HashSet<_> = if exclude_recent {
            history.blocked_ids().collect()
        } else {
            HashSet::new()
        };
        let tracks = tracks.into_iter()
            .filter(|track| keep(track) || !blocked.contains(track.id.to_base_id()))
            .collect();
        let Some(library) = &self.library else { return tracks; };
        let library = library.read().await;
        let seeds = self.signals.wave_seeds();
        filter_wave_likes(tracks, &library.liked, &seeds, keep)
    }

    async fn prune_wave_likes(&mut self) {
        if !self.in_wave() { return; }
        let mut queue = self.signals.queue();
        let future = queue.split_off((self.signals.index() + 1).min(queue.len()));
        // Going back puts already-played tracks ahead of the cursor again.
        // Keep them in order even though they now appear in listening history.
        queue.extend(self.filter_wave_tracks(future, true, |track| {
            self.wave_played.contains(&track.id)
        }).await);
        let buffer: Vector<Track> = self.wave_buffer.drain(..).collect();
        self.wave_buffer = self.filter_wave_tracks(buffer, true, |_| false).await.into_iter().collect();
        while queue.len().saturating_sub(self.signals.index() + 1) < WAVE_VISIBLE_TRACKS {
            let Some(track) = self.wave_buffer.pop_front() else { break; };
            queue.push_back(track);
        }
        self.signals.set_queue(queue);
    }

    pub fn wave_context(&self) -> Option<Session> {
        self.fetch.wave_session_clone()
    }

    pub fn in_wave(&self) -> bool {
        matches!(*self.playback_context.lock(), PlaybackContext::Wave(_))
    }

    pub async fn load(
        &mut self,
        context: PlaybackContext,
        tracks: Vector<Track>,
        start_index: usize,
    ) -> Option<Track> {
        self.load_inner(context, tracks, start_index, false).await
    }

    async fn load_inner(
        &mut self,
        context: PlaybackContext,
        tracks: Vector<Track>,
        mut start_index: usize,
        keep_current: bool,
    ) -> Option<Track> {
        let fallback_tracks = if matches!(&context, PlaybackContext::Wave(_)) { tracks.clone() } else { Vector::new() };
        let tracks = if matches!(&context, PlaybackContext::Wave(_)) {
            let current = keep_current.then(|| self.signals.inner.current_track_id.get()).flatten();
            self.filter_wave_tracks(tracks, true, |track| {
                current.as_deref().is_some_and(|id| id.to_base_id() == track.id.to_base_id())
            }).await
        } else { tracks };
        let keep_shuffle = self.signals.is_shuffled()
            && !matches!(&context, PlaybackContext::Wave(_));
        self.fetch.reset();
        self.url_prefetcher.reset();
        self.generation
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);

        *self.playback_context.lock() = context;
        self.shuffle.reset();
        self.wave_played.clear();
        self.wave_buffer.clear();
        self.wave_feedbacks.clear();
        self.wave_feedback_sent = false;
        self.signals.set_shuffled(false);

        if start_index >= tracks.len() {
            start_index = 0;
        }

        let wave_seed = {
            let ctx = self.playback_context.lock();
            match &*ctx {
                PlaybackContext::Playlist(playlist) => {
                    self.signals.set_wave_seeds(Vec::new());
                    let all_track_ids = playlist
                        .tracks
                        .as_ref()
                        .map(extract_ids)
                        .unwrap_or_default();

                    // `tracks` is the fetched prefix; keep the full prefix so
                    // Prev can go back to tracks before start_index.
                    let loaded_count = tracks.len().min(all_track_ids.len());
                    if let Err(error) = self
                        .fetch
                        .set_pending_ids(all_track_ids.into_iter().skip(loaded_count).collect())
                    {
                        error!(?error, "pending_ids_update_failed");
                        return None;
                    }

                    self.signals.set_queue(tracks);
                    self.signals.set_index(start_index);
                    None
                }

                PlaybackContext::Artist(_)
                | PlaybackContext::Album(_)
                | PlaybackContext::Standalone => {
                    self.signals.set_wave_seeds(Vec::new());
                    self.signals.set_queue(tracks);
                    self.signals.set_index(start_index);
                    None
                }

                PlaybackContext::Wave(session) => {
                    let visible_count = 1 + WAVE_VISIBLE_TRACKS;
                    let visible: Vector<Track> =
                        tracks.iter().take(visible_count).cloned().collect();
                    let hidden: Vec<Track> = tracks.into_iter().skip(visible_count).collect();

                    self.signals.set_queue(visible);
                    self.signals.set_index(0);
                    for t in hidden {
                        self.wave_buffer.push_back(t);
                    }
                    self.fetch.set_wave_session(session.clone());
                    None
                }

                PlaybackContext::Track(seed_track) => {
                    self.signals.set_wave_seeds(vec![format!(
                        "track:{}:{}",
                        seed_track.id,
                        seed_track.title.as_deref().unwrap_or("Unknown")
                    )]);
                    let mut initial_queue = Vector::new();
                    initial_queue.push_back((**seed_track).clone());
                    self.signals.set_queue(initial_queue);

                    let needs_init = seed_track.track_source.as_ref().is_none_or(|s| s != "UGC");
                    if needs_init {
                        Some((**seed_track).clone())
                    } else {
                        None
                    }
                }
            }
        };

        if let Some(seed_track) = wave_seed {
            self.wave_by_seed(&seed_track);
        }

        if self.in_wave() && self.signals.queue().is_empty() {
            // Entire pages can consist of likes. Keep the session and ask for
            // more without inventing skip/dislike feedback for unseen tracks.
            let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(5);
            for _ in 0..4 {
                self.trigger_fetch();
                if tokio::time::timeout_at(deadline, self.consume_fetch_result()).await.is_err() { break; }
                if !self.signals.queue().is_empty() { break; }
            }
        }
        if self.in_wave() && self.signals.queue().is_empty() && !fallback_tracks.is_empty() {
            self.wave_append_inner(fallback_tracks.into_iter().collect(), false).await;
        }
        if keep_shuffle { self.toggle_shuffle(); }
        let start = self.signals.index();
        let track = self.signals.queue().get(start).cloned();
        if track.is_some() {
            self.update_prefetch_interest();
        }
        track
    }

    pub async fn load_track_wave(
        &mut self,
        context: PlaybackContext,
        tracks: Vector<Track>,
        current: Track,
    ) {
        use crate::util::track::CleanId;
        let mut queue = Vector::new();
        queue.push_back(current.clone());
        queue.extend(tracks.into_iter().filter(|t| t.id.to_base_id() != current.id.to_base_id()));
        self.load_inner(context, queue, 0, true).await;
        self.wave_played.insert(current.id);
        // The seed is already playing and was not started by this radio session.
        self.wave_feedback_sent = true;
    }

    fn wave_by_seed(&self, seed_track: &Track) {
        let track_id = seed_track.id.clone();
        let generation = self.generation.load(std::sync::atomic::Ordering::Relaxed);
        let generation_ref = self.generation.clone();

        let api = self.api.clone();
        let library = self.library.clone();
        let handles = WaveExtensionHandles {
            queue: self.signals.raw_queue_handle(),
            queue_length: self.signals.raw_queue_length_handle(),
            wave_session: self.fetch.wave_session_arc(),
            wave_batch_ids: self.fetch.wave_batch_ids_arc(),
            playback_context: self.playback_context.clone(),
            generation,
            generation_ref,
        };

        tokio::spawn(async move {
            let Ok(session) = api.create_session(vec![format!("track:{track_id}")]).await else {
                return;
            };

            let additional: Vector<Track> =
                session.sequence.iter().map(|s| s.track.clone()).collect();

            let additional = if let Some(library) = library {
                let library = library.read().await;
                filter_wave_likes(additional, &library.liked, &[], |_| false)
            } else { additional };
            handles.apply(additional, session);
        });
    }

    /// Next track after a natural end: under `RepeatMode::Single` the
    /// current track is returned again so it replays from the start.
    pub async fn get_next_track(&mut self) -> Option<Track> {
        self.next_track(false).await
    }

    /// Next track for a user-initiated skip: advances past the current
    /// track even when `RepeatMode::Single` is active.
    pub async fn skip_track(&mut self) -> Option<Track> {
        self.next_track(true).await
    }

    async fn next_track(&mut self, user_skip: bool) -> Option<Track> {
        if self.signals.queue().is_empty() {
            return None;
        }

        if self.in_wave()
            && self
                .fetch_wave_session_clone()
                .is_some_and(|s| s.terminated)
        {
            self.recreate_wave_session().await;
        }

        if !user_skip && self.signals.repeat_mode() == RepeatMode::Single {
            return self.signals.queue().get(self.signals.index()).cloned();
        }

        self.poll_fetch().await;

        let current = self.signals.index();
        let queue_len = self.signals.queue().len();
        let is_wave = self.in_wave();

        if fetch_policy::playlist_needs_topup(is_wave, current, queue_len, FETCH_THRESHOLD) {
            self.trigger_fetch();
        }

        if let Some(track) = self.try_advance_or_fetch(current).await {
            return Some(track);
        }

        if let Some(wrap) = PlaybackPolicy::repeat_wrap_index(
            self.signals.repeat_mode(),
            self.signals.queue().len(),
        ) {
            return self.advance_to(wrap);
        }

        None
    }

    pub fn get_previous_track(&mut self) -> Option<Track> {
        let prev = PlaybackPolicy::prev_index(
            self.signals.index(),
            self.signals.queue().len(),
            self.signals.repeat_mode(),
        )?;
        self.advance_to(prev)
    }

    async fn try_advance_or_fetch(&mut self, current: usize) -> Option<Track> {
        self.prune_wave_likes().await;
        let queue_len = self.signals.queue().len();
        if let Some(next) = PlaybackPolicy::try_advance(current, queue_len) {
            return self.advance_to(next);
        }

        // Bounded wait: never park the audio actor on a ~30s network fetch.
        // On timeout the fetch stays in flight and poll_fetch() reaps it;
        // the caller treats None as queue end for now.
        if self.in_wave() && !self.fetch.is_fetching() { self.trigger_fetch(); }
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(5);
        let mut fallback_tracks = Vec::new();
        for _ in 0..4 {
            if self.fetch.is_fetching()
                && let Some((new_tracks, session, failed_feedbacks)) = self
                    .fetch
                    .await_task_timeout(deadline.saturating_duration_since(tokio::time::Instant::now()))
                    .await
            {
                self.requeue_failed_wave_feedbacks(failed_feedbacks);
                if let Some(session) = session {
                    // Page response: keep the created session stable, only
                    // remember which batch delivered these tracks.
                    self.fetch
                        .remember_wave_batch(&session.batch_id, &new_tracks);
                }
                if !new_tracks.is_empty() {
                    fallback_tracks = new_tracks.clone();
                    self.wave_append(new_tracks).await;
                    let queue_len = self.signals.queue().len();
                    if let Some(next) = PlaybackPolicy::try_advance(current, queue_len) {
                        return self.advance_to(next);
                    }
                }
            }
            if !self.in_wave() || tokio::time::Instant::now() >= deadline { break; }
            self.trigger_fetch();
        }
        if !fallback_tracks.is_empty() {
            self.wave_append_inner(fallback_tracks, false).await;
            if let Some(next) = PlaybackPolicy::try_advance(current, self.signals.queue().len()) {
                return self.advance_to(next);
            }
        }
        None
    }

    pub async fn skip_wave_track(&mut self) -> Option<Track> {
        if self.in_wave()
            && self
                .fetch_wave_session_clone()
                .is_some_and(|s| s.terminated)
        {
            self.recreate_wave_session().await;
        }
        if self.in_wave() && !self.wave_feedback_sent {
            if let Some(track) = self.signals.queue().get(self.signals.index()).cloned() {
                self.record_history(&track, true);
                self.wave_feedbacks.push(wave_feedback::build_event(
                    &track,
                    WaveTrackOutcome::Skipped,
                    self.fetch.wave_batch_for(&track.id),
                    self.track_progress.current_position(),
                    None,
                ));
                self.wave_feedback_sent = true;
            }
            let replaying = self.signals.queue().get(self.signals.index() + 1)
                .is_some_and(|track| self.wave_played.contains(&track.id));
            if !replaying {
                self.wave_buffer.clear();
            }
            if !self.fetch.is_fetching() {
                self.trigger_fetch();
            }
        }

        let current = self.signals.index();
        self.try_advance_or_fetch(current).await
    }

    pub fn wave_finish_track(&mut self) {
        if !self.in_wave() || self.wave_feedback_sent {
            return;
        }
        if let Some(track) = self.signals.queue().get(self.signals.index()).cloned() {
            let id = as_wave_seed(&track);
            if self.wave_feedbacks.iter().any(|e| e.track_id == id) {
                self.wave_feedback_sent = true;
                return;
            }
            self.record_history(&track, false);
            self.wave_feedbacks.push(wave_feedback::build_event(
                &track,
                WaveTrackOutcome::Finished,
                self.fetch.wave_batch_for(&track.id),
                self.track_progress.current_position(),
                track
                    .duration
                    .or_else(|| Some(self.track_progress.total_duration())),
            ));
            self.wave_feedback_sent = true;
        }
    }

    pub fn refresh_wave_queue(&mut self) {
        if !self.in_wave() {
            return;
        }
        self.wave_buffer.clear();
        let current_index = self.signals.index();
        let mut queue = self.signals.queue();
        let replay = queue.split_off((current_index + 1).min(queue.len()));
        queue.extend(replay.into_iter().filter(|track| self.wave_played.contains(&track.id)));
        self.signals.set_queue(queue);

        if !self.fetch.is_fetching() {
            self.trigger_fetch();
        }
    }

    fn advance_to(&mut self, index: usize) -> Option<Track> {
        self.signals.set_index(index);
        self.wave_feedback_sent = false;
        let track = self.signals.queue().get(index).cloned()?;

        if self.in_wave() {
            let queue_len = self.signals.queue().len();
            let is_at_visible_tail = index + 1 >= queue_len;

            if is_at_visible_tail && let Some(next) = self.wave_buffer.pop_front() {
                let mut q = self.signals.queue();
                q.push_back(next);
                self.signals.set_queue(q);
            }

            let remaining = self.wave_buffer.len();
            if fetch_policy::wave_buffer_needs_topup(remaining, self.fetch.is_fetching()) {
                self.trigger_fetch();
            }
        }

        // `advance_to` is also used by direct queue controls (for example
        // shuffle/next), not only by `get_next_track`.  Keep the lazy playlist
        // window topped up for those paths as well.
        if fetch_policy::advance_needs_playlist_topup(
            self.in_wave(),
            index,
            self.signals.queue().len(),
            FETCH_THRESHOLD,
            self.fetch.is_fetching(),
        ) {
            self.trigger_fetch();
        }

        self.update_prefetch_interest();
        Some(track)
    }

    pub fn queue_track(&mut self, track: Track) {
        let mut queue = self.signals.queue();
        let current_index = self.signals.index();

        let insert_at = if queue.is_empty() {
            0
        } else {
            current_index + 1
        };

        if insert_at <= queue.len() {
            queue.insert(insert_at, track);
            self.signals.set_queue(queue);
            self.shuffle.record_inserted(insert_at);
        }
        self.update_prefetch_interest();
    }

    pub fn play_next(&mut self, track: Track) {
        self.queue_track(track);
    }

    pub fn remove_track(&mut self, index: usize) {
        let mut queue = self.signals.queue();
        if index >= queue.len() {
            return;
        }
        queue.remove(index);
        self.signals.set_queue(queue);
        self.shuffle.record_removed(index);

        let current_index = self.signals.index();
        if index < current_index {
            self.signals.set_index(current_index.saturating_sub(1));
        } else if index == current_index {
            let len = self.signals.queue().len();
            if len == 0 {
                self.signals.set_index(0);
            } else if current_index >= len {
                self.signals.set_index(len - 1);
            }
        }
        self.update_prefetch_interest();
    }

    pub fn clear(&mut self) {
        self.fetch.reset();
        self.url_prefetcher.reset();
        self.generation
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        self.signals.set_queue(Vector::new());
        self.signals.set_index(0);
        self.signals.set_repeat_mode(RepeatMode::None);
        self.signals.set_shuffled(false);
        self.signals.set_wave_seeds(Vec::new());
        self.signals.inner.set_stream_info(None);

        self.shuffle.reset();
        self.wave_played.clear();
        self.wave_buffer.clear();
        self.wave_feedbacks.clear();
        self.wave_feedback_sent = false;
        *self.playback_context.lock() = PlaybackContext::Standalone;

        self.update_prefetch_interest();
    }

    fn fetch_wave_session_clone(&self) -> Option<Session> {
        self.fetch.wave_session_clone()
    }

    fn trigger_fetch(&mut self) {
        if self.fetch.is_fetching() {
            return;
        }

        if !self.fetch.pending_track_ids.is_empty() {
            if let Err(error) = self.fetch.trigger_playlist_batch(self.api.clone()) {
                error!(?error, "playlist_fetch_trigger_failed");
            }
            return;
        }

        if let Some(session) = self.fetch_wave_session_clone() {
            if session.terminated {
                // Dead session: paging/feedback on it is rejected by the
                // server. Recreate happens in the async next/skip paths
                // (sync context can't await create_session); don't spam
                // doomed page requests or lose feedbacks here.
                return;
            }
            if !is_usable_wave_session(&session) {
                // No radio_session_id (and preservation had nothing to keep):
                // trigger_wave_batch would just drop our finish/skip events
                // with MissingWaveSession, so don't take them.
                error!("wave_fetch_trigger_failed_no_session_id");
                return;
            }
            let history_seeds = self.build_wave_history_seeds();
            let pending_feedback = std::mem::take(&mut self.wave_feedbacks);
            if let Err(error) =
                self.fetch
                    .trigger_wave_batch(self.api.clone(), history_seeds, pending_feedback)
            {
                error!(?error, "wave_fetch_trigger_failed");
            }
        }
    }

    /// Recreate a terminated wave session with the same seeds so a custom
    /// station survives instead of falling back to `user:onyourwave`.
    /// Buffered tracks stay playable; stale finish/skip events belong to the
    /// dead batch and are dropped so they can't 400 the new session.
    pub async fn apply_wave_preferences(&mut self, session: Session) -> bool {
        if !self.in_wave() || !is_usable_wave_session(&session) || session.sequence.is_empty() {
            return false;
        }
        let tracks = session.sequence.iter().map(|item| item.track.clone()).collect();
        let mut queue = self.signals.queue();
        queue.truncate(self.signals.index() + 1);
        self.fetch.reset();
        self.url_prefetcher.reset();
        self.generation.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        self.wave_buffer.clear();
        self.wave_feedbacks.clear();
        // The current song started in the previous session. Do not attribute
        // its finish feedback to the newly created session.
        self.wave_feedback_sent = true;
        *self.playback_context.lock() = PlaybackContext::Wave(session.clone());
        self.fetch.set_wave_session(session);
        self.signals.set_queue(queue);
        self.wave_append(tracks).await;
        true
    }

    async fn recreate_wave_session(&mut self) {
        if self.fetch.is_fetching() {
            return;
        }
        let seeds = self.signals.wave_seeds();
        let seeds = if seeds.is_empty() {
            vec!["user:onyourwave".to_string()]
        } else {
            seeds
        };
        let clean: Vec<String> = seeds.iter().map(|s| clean_wave_seed(s)).collect();
        match self.api.create_session(clean).await {
            Ok(session) => {
                let tracks: Vec<Track> = session.sequence.iter().map(|s| s.track.clone()).collect();
                if tracks.is_empty() {
                    error!("wave_session_recreate_empty");
                    return;
                }
                self.fetch.set_wave_session(session);
                self.wave_feedbacks.clear();
                self.wave_append(tracks).await;
            }
            Err(e) => error!(error = %e, "wave_session_recreate_failed"),
        }
    }

    /// `queue` for the next `/tracks` page mirrors the original client: the
    /// played history (oldest → newest, capped) — NOT the upcoming queue or
    /// the prefetch buffer. Sending future tracks as `queue` confuses the
    /// recommender and contributes to wave resets.
    fn build_wave_history_seeds(&self) -> Vec<String> {
        fetch_policy::history_seeds(&self.signals.inner.history.get())
    }

    /// Prepend failed page feedbacks so they are retried with the next page.
    /// Events for tracks that already have a queued event are dropped (the
    /// original client dedups finish/skip per track the same way).
    fn requeue_failed_wave_feedbacks(&mut self, failed: Vec<WaveTrackEvent>) {
        if failed.is_empty() {
            return;
        }
        self.wave_feedbacks =
            fetch_policy::merge_failed_feedbacks(std::mem::take(&mut self.wave_feedbacks), failed);
    }

    /// Per-track `batchId` for immediate (`/feedback`) wave feedbacks.
    pub fn wave_batch_for_track(&self, track: &Track) -> Option<String> {
        self.fetch.wave_batch_for(&track.id)
    }

    /// Same as above for call sites that only have a raw track id.
    pub fn wave_batch_for_id(&self, track_id: &str) -> Option<String> {
        self.fetch.wave_batch_for(track_id)
    }

    pub async fn poll_fetch(&mut self) {
        self.prune_wave_likes().await;
        if self.fetch.is_finished() {
            self.consume_fetch_result().await;
        }
    }

    async fn consume_fetch_result(&mut self) -> bool {
        let Some((tracks, session, failed_feedbacks)) = self.fetch.await_task().await else {
            return false;
        };
        self.requeue_failed_wave_feedbacks(failed_feedbacks);

        if let Some(session) = session {
            // Page response, not a new session: the created session stays
            // stable, only per-track batch attribution is updated.
            self.fetch.remember_wave_batch(&session.batch_id, &tracks);
        }

        if tracks.is_empty() {
            return false;
        }

        self.wave_append(tracks).await;
        true
    }

    async fn wave_append(&mut self, tracks: Vec<Track>) {
        self.wave_append_inner(tracks, true).await;
    }

    async fn wave_append_inner(&mut self, tracks: Vec<Track>, exclude_recent: bool) {
        let tracks: Vec<Track> = if self.in_wave() {
            self.filter_wave_tracks(tracks.into_iter().collect(), exclude_recent, |_| false).await.into_iter().collect()
        } else { tracks };
        if self.in_wave() {
            let mut known_ids: std::collections::HashSet<String> =
                self.signals.queue().iter().skip(self.signals.index()).map(|t| crate::util::track::CleanId::to_base_id(&t.id).to_string()).collect();
            known_ids.extend(self.wave_buffer.iter().map(|t| crate::util::track::CleanId::to_base_id(&t.id).to_string()));

            for track in tracks {
                if !known_ids.insert(crate::util::track::CleanId::to_base_id(&track.id).to_string()) {
                    continue;
                }
                let current_index = self.signals.index();
                let queue_len = self.signals.queue().len();
                let visible_ahead = queue_len.saturating_sub(current_index + 1);

                if visible_ahead < WAVE_VISIBLE_TRACKS {
                    let mut q = self.signals.queue();
                    q.push_back(track);
                    self.signals.set_queue(q);
                } else {
                    self.wave_buffer.push_back(track);
                }
            }
        } else {
            let mut queue = self.signals.queue();
            queue.extend(tracks);
            self.signals.set_queue(queue);
        }

        self.update_prefetch_interest();
    }

    fn update_prefetch_interest(&self) {
        let queue = self.signals.queue();
        if queue.is_empty() {
            return;
        }

        let current_index = self.signals.index();
        let (current_id, candidate_ids, next_track) =
            fetch_policy::prefetch_window(&queue, current_index, URL_PREFETCH_WINDOW);

        self.stream_manager.update_prewarm_interest(current_id.as_deref(), next_track);

        // Division of labor with prewarm above: a ready decode session
        // already resolved + cached this track's URL, so don't spend a URL
        // batch slot on it. (In-flight prewarm is NOT excluded: if it fails,
        // the URL prefetch is the fallback that keeps the start fast.)
        let needed: Vec<String> = candidate_ids
            .into_iter()
            .filter(|id| !self.stream_manager.has_prewarm_ready(id))
            .collect();

        self.url_prefetcher.update(needed, current_id);
    }

    pub fn toggle_repeat_mode(&mut self) {
        let new_mode = match self.signals.repeat_mode() {
            RepeatMode::None => RepeatMode::All,
            RepeatMode::All => RepeatMode::Single,
            RepeatMode::Single => RepeatMode::None,
        };
        self.signals.set_repeat_mode(new_mode);
        self.signals.inner.changed.send_replace(());
    }

    pub fn toggle_shuffle(&mut self) {
        if self.signals.is_shuffled() {
            let current_index = self.signals.index();
            if let Some((original_queue, restored_index)) = self.shuffle.disable(current_index) {
                self.signals.set_queue(original_queue);
                self.signals.set_index(restored_index);
            }
            self.signals.set_shuffled(false);
        } else {
            let queue = self.signals.queue();
            let current_index = self.signals.index();
            let (shuffled_queue, new_index) = self.shuffle.enable(queue, current_index);
            self.signals.set_queue(shuffled_queue);
            self.signals.set_index(new_index);
            self.signals.set_shuffled(true);
        }
        self.signals.inner.changed.send_replace(());
        self.update_prefetch_interest();
    }
}

pub fn as_wave_seed(track: &Track) -> String {
    if let Some(album_id) = track.albums.first().and_then(|a| a.id.as_ref()) {
        format!("{}:{}", track.id, album_id)
    } else {
        track.id.clone()
    }
}

/// Only explicit likes are excluded; playlist membership and artist/album
/// likes never count as track likes. The seed already playing is preserved.
fn filter_wave_likes(
    tracks: Vector<Track>,
    liked: &crate::audio::liked::LikedCache,
    seeds: &[String],
    keep: impl Fn(&Track) -> bool,
) -> Vector<Track> {
    let include_likes = seeds.iter().any(|seed| seed == "personal:collection");
    tracks.into_iter().filter(|track| {
        !liked.is_disliked(&track.id) && (include_likes ||
            keep(track) || !liked.is_liked(&track.id))
    }).collect()
}

/// Normalize a wave seed for the rotor API: a `track:id:title` UI seed
/// becomes the `track:id` the API expects; anything else passes through.
pub(crate) fn clean_wave_seed(seed: &str) -> String {
    if seed.starts_with("track:") {
        seed.split(':').take(2).collect::<Vec<_>>().join(":")
    } else {
        seed.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::audio::cache::UrlCache;
    use crate::audio::signals::AudioSignals;
    use crate::storage::cache::TrackCache;
    use crate::util::track::test_track;

    async fn manager() -> QueueManager {
        let api = Arc::new(
            crate::http::ApiService::new("test-token".to_string(), Some(12345))
                .await
                .expect("api builds offline"),
        );
        let url_cache = UrlCache::new();
        let track_cache = Arc::new(TrackCache::new(None));
        let stream_manager = Arc::new(StreamManager::new(
            api.clone(),
            url_cache.clone(),
            track_cache,
        ));
        QueueManager::new(
            api,
            url_cache,
            stream_manager,
            AudioSignals::new(),
            Arc::new(TrackProgress::default()),
        )
    }

    #[test]
    fn dislikes_override_wave_likes_and_current_seed() {
        let mut liked = crate::audio::liked::LikedCache::default();
        liked.set_liked_ids(vec!["blocked".into()]);
        liked.set_dislike_status("blocked:album", true);
        let tracks: Vector<Track> = ["blocked:other", "allowed"].into_iter().map(test_track).collect();
        for seeds in [vec![], vec!["personal:collection".into()]] {
            let filtered = filter_wave_likes(tracks.clone(), &liked, &seeds, |track| track.id.to_base_id() == "blocked");
            assert_eq!(filtered.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["allowed"]);
        }
        liked.set_dislike_status("blocked", false);
        assert_eq!(filter_wave_likes(tracks, &liked, &[], |track| track.id.to_base_id() == "blocked").len(), 2);
    }

    #[test]
    fn wave_likes_filter_normalizes_ids_and_keeps_only_explicit_opt_in() {
        let mut liked = crate::audio::liked::LikedCache::default();
        liked.set_liked_ids(vec!["liked:album".into()]);
        liked.set_artist_like_status("artist", true);
        liked.set_album_like_status(42, true);
        liked.set_playlist_like_status(1, 2, true);
        let tracks: Vector<Track> = ["liked", "liked:other", "new", "playlist-only"]
            .into_iter().map(test_track).collect();
        for station in ["user:onyourwave", "track:42", "artist:42", "mood:energetic", "personal:hits"] {
            let filtered = filter_wave_likes(tracks.clone(), &liked, &[station.into()], |_| false);
            assert_eq!(filtered.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["new", "playlist-only"]);
        }
        assert_eq!(filter_wave_likes(tracks.clone(), &liked,
            &["mood:energetic".into(), "personal:collection".into()], |_| false).len(), 4);
        assert_eq!(filter_wave_likes(tracks, &liked, &[], |track| track.id.to_base_id() == "liked").len(), 4);
    }

    #[tokio::test]
    async fn wave_likes_filter_prunes_future_and_buffer_without_interrupting_current() {
        let mut q = manager().await;
        let library = Arc::new(tokio::sync::RwLock::new(crate::audio::state::SystemState::default()));
        library.write().await.liked.set_liked_ids(vec!["t0".into(), "t1".into(), "t3".into()]);
        q.set_library(library.clone());
        *q.playback_context.lock() = PlaybackContext::Wave(serde_json::from_value(serde_json::json!({
            "batchId":"new", "pumpkin":false, "radioSessionId":"radio",
            "sequence":[], "terminated":false
        })).unwrap());
        q.signals.set_queue(standalone(3));
        q.wave_buffer.push_back(test_track("t3"));
        q.wave_buffer.push_back(test_track("t4"));
        q.prune_wave_likes().await;
        assert_eq!(q.signals.queue().iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["t0", "t2", "t4"]);
        assert_eq!(q.signals.queue().back().unwrap().id, "t4");
        assert!(q.wave_buffer.is_empty());
        library.write().await.liked.set_like_status("t2", true);
        q.prune_wave_likes().await;
        assert_eq!(q.signals.queue().len(), 2);
        q.load(PlaybackContext::Standalone, standalone(3), 1).await;
        assert_eq!(q.signals.queue().len(), 3);
        assert_eq!(q.signals.index(), 1);
    }

    #[tokio::test]
    async fn wave_back_and_forward_replays_tracks_in_order() {
        let mut q = manager().await;
        // A track from another playback context remains subject to history filtering.
        q.record_history(&test_track("t3"), false);
        *q.playback_context.lock() = PlaybackContext::Wave(
            serde_json::from_value(serde_json::json!({
                "batchId": "new", "pumpkin": false, "radioSessionId": "radio",
                "sequence": [], "terminated": false
            })).unwrap(),
        );
        q.signals.set_queue(standalone(5));
        q.record_history(&test_track("t0"), false);
        for id in ["t1", "t2"] {
            let track = q.get_next_track().await.unwrap();
            assert_eq!(track.id, id);
            q.record_history(&track, false);
        }

        assert_eq!(q.get_previous_track().unwrap().id, "t1");
        assert_eq!(q.get_previous_track().unwrap().id, "t0");
        q.poll_fetch().await;
        assert_eq!(q.skip_wave_track().await.unwrap().id, "t1");
        assert_eq!(q.get_next_track().await.unwrap().id, "t2");
        assert_eq!(q.get_next_track().await.unwrap().id, "t4");
    }

    #[tokio::test]
    async fn wave_likes_filter_applies_to_initial_page_and_topups() {
        let mut q = manager().await;
        let library = Arc::new(tokio::sync::RwLock::new(crate::audio::state::SystemState::default()));
        library.write().await.liked.set_liked_ids(vec!["t0:album".into(), "t2".into()]);
        q.set_library(library);
        let session: Session = serde_json::from_value(serde_json::json!({
            "batchId":"new", "pumpkin":false, "radioSessionId":"radio",
            "sequence":[], "terminated":false
        })).unwrap();
        q.signals.inner.set_current_track(Some(test_track("t0")));
        assert_eq!(q.load(PlaybackContext::Wave(session.clone()), standalone(4), 0).await.unwrap().id, "t1");
        q.wave_append(vec![test_track("t2"), test_track("fresh")]).await;
        assert!(!q.signals.queue().iter().any(|t| t.id == "t2"));
        assert!(q.signals.queue().iter().any(|t| t.id == "fresh"));
        q.load_track_wave(PlaybackContext::Wave(session.clone()), standalone(4), test_track("t0")).await;
        assert_eq!(q.signals.queue().front().unwrap().id, "t0");
        assert!(!q.signals.queue().iter().any(|t| t.id == "t2"));
        q.signals.set_wave_seeds(vec!["personal:collection".into()]);
        assert_eq!(q.load(PlaybackContext::Wave(session), standalone(4), 0).await.unwrap().id, "t0");
    }

    fn standalone(n: usize) -> Vector<Track> {
        (0..n).map(|i| test_track(&format!("t{i}"))).collect()
    }

    #[tokio::test]
    async fn track_wave_keeps_playhead_and_pause_state_and_excludes_seed_duplicates() {
        for playing in [true, false] {
            let mut q = manager().await;
            q.load(PlaybackContext::Standalone, standalone(3), 1).await;
            q.signals.inner.set_current_track(Some(test_track("t1")));
            q.signals.inner.update_progress(42000, 180000);
            q.signals.inner.set_playing(playing);
            let session: Session = serde_json::from_value(serde_json::json!({
                "batchId":"new", "pumpkin":false, "radioSessionId":"radio",
                "sequence":[], "terminated":false
            })).unwrap();
            let recommendations = [test_track("fresh"), test_track("t1:album"), test_track("next")]
                .into_iter().collect();
            q.load_track_wave(PlaybackContext::Wave(session), recommendations, test_track("t1")).await;
            assert_eq!(q.signals.index(), 0);
            assert_eq!(q.signals.inner.current_track.get().unwrap().id, "t1");
            assert_eq!(q.signals.inner.position_ms.get(), 42000);
            assert_eq!(q.signals.inner.is_playing.get(), playing);
            assert_eq!(q.signals.queue().iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
                vec!["t1", "fresh", "next"]);
            assert!(q.wave_feedback_sent);
            assert!(q.in_wave());
        }
    }

    #[tokio::test]
    async fn ai_preference_refresh_keeps_current_song_and_position() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 1).await;
        let old_session: Session = serde_json::from_value(serde_json::json!({
            "batchId":"old", "pumpkin":false, "radioSessionId":"old-session",
            "sequence":[], "terminated":false
        })).unwrap();
        *q.playback_context.lock() = PlaybackContext::Wave(old_session.clone());
        q.fetch.set_wave_session(old_session.clone());
        q.signals.inner.set_current_track(Some(test_track("t1")));
        q.signals.inner.update_progress(42000, 180000);
        q.signals.inner.set_playing(true);
        let mut new_session = old_session;
        new_session.radio_session_id = Some("new-session".into());
        new_session.batch_id = "new".into();
        new_session.sequence = vec![yandex_music::model::rotor::session::SequenceItem {
            liked:false, track:test_track("fresh"), item_type:"track".into(),
            track_parameters: yandex_music::model::track::TrackParameters {
                bpm:100, energy:0.5, hue:0.5, user_collection_hue:0,
            },
        }];
        assert!(q.apply_wave_preferences(new_session).await);
        assert_eq!(q.signals.index(), 1);
        assert_eq!(q.signals.inner.current_track.get().unwrap().id, "t1");
        assert_eq!(q.signals.inner.position_ms.get(), 42000);
        assert!(q.signals.inner.is_playing.get());
        assert_eq!(q.signals.queue().iter().map(|track| track.id.as_str()).collect::<Vec<_>>(), vec!["t0", "t1", "fresh"]);
        assert!(q.wave_feedback_sent);
    }

    #[tokio::test]
    async fn visible_list_next_then_previous_returns_selected_song() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(4), 1).await;
        assert_eq!(q.get_previous_track().unwrap().id, "t0");
        // Reload at the selected position, then advance naturally.
        q.load(PlaybackContext::Standalone, standalone(4), 1).await;
        let next = q.get_next_track().await;
        assert_eq!(next.unwrap().id, "t2");
        assert_eq!(q.get_previous_track().unwrap().id, "t1");
    }

    #[tokio::test]
    async fn load_keeps_prefix_so_prev_works_from_middle() {
        let mut q = manager().await;
        let first = q
            .load(PlaybackContext::Standalone, standalone(5), 2)
            .await
            .expect("load returns start track");
        assert_eq!(first.id, "t2");
        // Regression test for slice_from: tracks before start_index survive.
        let prev = q.get_previous_track().expect("prev exists");
        assert_eq!(prev.id, "t1");
        let next = q.get_next_track().await.expect("next exists");
        assert_eq!(next.id, "t2");
    }

    #[tokio::test]
    async fn next_advances_and_ends_at_tail() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 0).await;
        assert_eq!(q.get_next_track().await.unwrap().id, "t1");
        assert_eq!(q.get_next_track().await.unwrap().id, "t2");
        assert!(q.get_next_track().await.is_none());
    }

    #[tokio::test]
    async fn repeat_all_wraps_around() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(2), 1).await;
        q.toggle_repeat_mode(); // None -> All
        assert_eq!(q.get_next_track().await.unwrap().id, "t0");
    }

    #[tokio::test]
    async fn repeat_single_replays_on_natural_end() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 1).await;
        q.toggle_repeat_mode(); // None -> All
        q.toggle_repeat_mode(); // All -> Single
        assert_eq!(q.get_next_track().await.unwrap().id, "t1");
    }

    #[tokio::test]
    async fn skip_advances_under_repeat_single() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 1).await;
        q.toggle_repeat_mode(); // None -> All
        q.toggle_repeat_mode(); // All -> Single
        assert_eq!(q.skip_track().await.unwrap().id, "t2");
    }

    #[tokio::test]
    async fn skip_at_tail_under_repeat_single_ends_queue() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(2), 1).await;
        q.toggle_repeat_mode(); // None -> All
        q.toggle_repeat_mode(); // All -> Single
        assert!(q.skip_track().await.is_none());
    }

    #[tokio::test]
    async fn remove_current_track_stays_navigable() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 1).await;
        q.remove_track(1); // remove "t1" under the cursor
        // Cursor clamps into range: prev/next must not panic or dangle.
        let prev = q.get_previous_track().expect("prev exists");
        assert_eq!(prev.id, "t0");
        assert!(q.get_next_track().await.is_some());
    }

    #[tokio::test]
    async fn clear_empties_queue() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(3), 0).await;
        q.clear();
        assert!(q.get_next_track().await.is_none());
        assert!(q.get_previous_track().is_none());
    }

    #[tokio::test]
    async fn shuffle_roundtrip_restores_walk_order() {
        let mut q = manager().await;
        q.load(PlaybackContext::Standalone, standalone(4), 0).await;
        q.toggle_shuffle();
        q.toggle_shuffle();
        assert_eq!(q.get_next_track().await.unwrap().id, "t1");
        assert_eq!(q.get_next_track().await.unwrap().id, "t2");
    }

    #[tokio::test]
    async fn wave_recent_filter_and_fallback_still_block_dislikes() {
        let mut q = manager().await;
        let library = Arc::new(tokio::sync::RwLock::new(crate::audio::state::SystemState::default()));
        library.write().await.liked.set_dislike_status("blocked", true);
        q.set_library(library);
        q.record_history(&test_track("recent:1"), false);
        let tracks: Vector<Track> = ["recent:2", "blocked", "fresh"].into_iter().map(test_track).collect();
        let filtered = q.filter_wave_tracks(tracks.clone(), true, |_| false).await;
        assert_eq!(filtered.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["fresh"]);
        let fallback = q.filter_wave_tracks(tracks, false, |_| false).await;
        assert_eq!(fallback.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["recent:2", "fresh"]);
    }

    #[tokio::test]
    async fn wave_history_seeds_are_played_in_order() {
        let mut q = manager().await;
        for i in 0..5 {
            q.record_history(&test_track(&format!("t{i}")), false);
        }
        // Playback order (oldest -> newest), no future/buffered tracks.
        let seeds = q.build_wave_history_seeds();
        assert_eq!(seeds, vec!["t0", "t1", "t2", "t3", "t4"]);
    }

    #[tokio::test]
    async fn wave_history_seeds_cap_at_20_newest() {
        let mut q = manager().await;
        for i in 0..25 {
            q.record_history(&test_track(&format!("t{i}")), false);
        }
        let seeds = q.build_wave_history_seeds();
        assert_eq!(seeds.len(), 20);
        assert_eq!(seeds[0], "t5");
        assert_eq!(seeds[19], "t24");
    }

    #[tokio::test]
    async fn failed_wave_feedbacks_requeue_without_duplicates() {
        use crate::audio::fetcher::{WaveTrackEvent, WaveTrackOutcome};
        use std::time::Duration;

        let mut q = manager().await;
        let event = |id: &str| WaveTrackEvent {
            track_id: id.to_string(),
            batch_id: Some("b1".to_string()),
            total_played: Duration::ZERO,
            track_length: None,
            outcome: WaveTrackOutcome::Finished,
        };
        q.wave_feedbacks.push(event("t1"));
        // t1 already queued -> dropped; t2 prepended for retry.
        q.requeue_failed_wave_feedbacks(vec![event("t1"), event("t2")]);
        let ids: Vec<_> = q
            .wave_feedbacks
            .iter()
            .map(|e| e.track_id.as_str())
            .collect();
        assert_eq!(ids, vec!["t2", "t1"]);
    }

    #[tokio::test]
    async fn wave_batch_attribution_prefers_serving_page() {
        let q = manager().await;
        // Session batch fallback for never-served tracks tested in fetcher;
        // here a serving page overrides it per track.
        q.fetch.remember_wave_batch("page-2", &[test_track("t1")]);
        assert_eq!(
            q.wave_batch_for_track(&test_track("t1")).as_deref(),
            Some("page-2")
        );
    }
}
