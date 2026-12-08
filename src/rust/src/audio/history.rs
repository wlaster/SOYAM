use im::Vector;
use serde::{Deserialize, Serialize};
use yandex_music::model::track::Track;

use crate::api::library::metadata_to_dto;
use crate::api::models::SimpleTrackDto;
use crate::storage::db::TrackMetadata;
use crate::util::track::CleanId;

const MAX_HISTORY_ENTRIES: usize = 1_000;
const SKIPPED_BLOCK_WINDOW: usize = 100;

#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct HistoryEntry {
    pub(crate) id: String,
    skipped: bool,
    pub(crate) track: Option<SimpleTrackDto>,
}

#[derive(Clone, Default)]
pub(crate) struct HistoryState {
    entries: Vector<HistoryEntry>,
}

impl HistoryState {
    pub(crate) fn from_saved(mut entries: Vec<HistoryEntry>) -> Self {
        let start = entries.len().saturating_sub(MAX_HISTORY_ENTRIES);
        Self {
            entries: entries.drain(start..).collect(),
        }
    }

    pub(crate) fn from_legacy(entries: Vec<(String, bool)>, metadata: Vec<TrackMetadata>) -> Self {
        let mut metadata: std::collections::HashMap<_, _> = metadata
            .into_iter()
            .map(|track| (track.id.to_base_id().to_owned(), track))
            .collect();
        let mut history = Self::default();
        for (id, skipped) in entries {
            let id = id.to_base_id().to_owned();
            let track = metadata
                .remove(&id)
                .map(|track| metadata_to_dto(track, false, false));
            history.record(HistoryEntry { id, skipped, track });
        }
        history
    }

    pub(crate) fn entries(&self) -> impl DoubleEndedIterator<Item = &HistoryEntry> {
        self.entries.iter()
    }

    pub(crate) fn blocked_ids(&self) -> impl Iterator<Item = &str> {
        self.entries
            .iter()
            .rev()
            .enumerate()
            .filter(|(age, entry)| !entry.skipped || *age < SKIPPED_BLOCK_WINDOW)
            .map(|(_, entry)| entry.id.as_str())
    }

    pub(crate) fn record_track(&mut self, track: &Track, skipped: bool) {
        let empty = std::collections::HashSet::<String>::new();
        self.record(HistoryEntry {
            id: track.id.to_base_id().to_owned(),
            skipped,
            track: Some(SimpleTrackDto::from_yandex(track, &empty, &empty)),
        });
    }

    fn record(&mut self, entry: HistoryEntry) {
        if let Some(index) = self.entries.iter().position(|old| old.id == entry.id) {
            self.entries.remove(index);
        }
        if self.entries.len() >= MAX_HISTORY_ENTRIES {
            self.entries.pop_front();
        }
        self.entries.push_back(entry);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::track::test_track;

    #[test]
    fn keeps_only_the_latest_thousand_unique_tracks() {
        let mut history = HistoryState::from_legacy(vec![("old".into(), false)], vec![]);
        for i in 0..MAX_HISTORY_ENTRIES {
            history.record_track(&test_track(&format!("t{i}")), false);
        }
        history.record_track(&test_track("t0:123"), false);
        assert_eq!(history.entries().count(), MAX_HISTORY_ENTRIES);
        assert_eq!(history.entries().next().unwrap().id, "t1");
        assert_eq!(history.entries().next_back().unwrap().id, "t0");

        let saved = serde_json::to_string(&history.entries().collect::<Vec<_>>()).unwrap();
        let restored = HistoryState::from_saved(serde_json::from_str(&saved).unwrap());
        assert_eq!(restored.entries().count(), MAX_HISTORY_ENTRIES);
        assert_eq!(
            restored
                .entries()
                .next_back()
                .unwrap()
                .track
                .as_ref()
                .unwrap()
                .id,
            "t0:123"
        );
    }

    #[test]
    fn skipped_tracks_stop_blocking_after_a_hundred_newer_entries() {
        let mut history = HistoryState::from_legacy(vec![("old".into(), true)], vec![]);
        for i in 0..SKIPPED_BLOCK_WINDOW - 1 {
            history.record_track(&test_track(&format!("t{i}")), false);
        }
        assert!(history.blocked_ids().any(|id| id == "old"));
        history.record_track(&test_track("new"), false);
        assert!(!history.blocked_ids().any(|id| id == "old"));
        assert_eq!(history.entries().count(), SKIPPED_BLOCK_WINDOW + 1);
    }
}
