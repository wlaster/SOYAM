use crate::app::AppContext;
use crate::audio::commands::AudioMessage;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU8, Ordering};

pub(crate) static CROSSFADE_SECONDS: AtomicU8 = AtomicU8::new(0);
pub(crate) static NORMALIZATION: AtomicU8 = AtomicU8::new(0);

pub(crate) fn parse_setting<T: serde::de::DeserializeOwned>(
    settings: &HashMap<String, String>,
    key: &str,
) -> Option<T> {
    settings
        .get(key)
        .and_then(|value| serde_json::from_str(value).ok())
}

pub async fn load_persisted_settings(ctx: &AppContext) {
    let settings = {
        let mut db = ctx.core.db.lock().await;
        db.load_all_settings().await.unwrap_or_default()
    };

    CROSSFADE_SECONDS.store(parse_setting::<u8>(&settings, "crossfade_seconds").unwrap_or(0).min(12), Ordering::Relaxed);
    NORMALIZATION.store(parse_setting::<u8>(&settings, "normalization").unwrap_or(0).min(3), Ordering::Relaxed);
    *crate::storage::local::FILES.lock().await = parse_setting(&settings, "local_music_v1").unwrap_or_default();
    let device = parse_setting::<String>(&settings, "audio_device").filter(|s| !s.is_empty());
    ctx.audio.signals.selected_device.set(device.clone());
    let volume = parse_setting::<u8>(&settings, &volume_key(device.as_deref()))
        .or_else(|| parse_setting(&settings, "volume")).unwrap_or(100).min(100);
    let _ = ctx.audio.tx.send(AudioMessage::SetVolume(volume)).await;

    if let Some(quality) =
        parse_setting::<crate::api::models::AudioQuality>(&settings, "audio_quality")
    {
        ctx.core.api.set_quality(quality);
    }

    ALLOW_ADULT_CONTENT.store(parse_setting::<bool>(&settings, "allow_adult_content").unwrap_or(true), std::sync::atomic::Ordering::Relaxed);

    let vibe_enabled = parse_setting::<bool>(&settings, "vibe_animation_enabled").unwrap_or(true);
    ctx.audio.signals.vibe_enabled.set(vibe_enabled);

    if device.is_some() {
        let _ = ctx.audio.tx.send(AudioMessage::RecreateStream).await;
    }

    let (eq_info, other_effects) = {
        let guard = ctx.audio.effect_handles.read();

        let eq_info = guard.get("eq").map(|_eq| true);

        let mut others = Vec::new();
        for id in guard.keys() {
            if matches!(id.as_str(), "eq" | "monitor" | "fade") {
                continue;
            }
            others.push(id.clone());
        }

        (eq_info, others)
    };

    if eq_info.is_some()
        && let Some((enabled, bands)) = parse_setting::<(bool, Vec<f32>)>(&settings, "equalizer")
    {
        let guard = ctx.audio.effect_handles.read();
        if let Some(eq) = guard.get("eq") {
            eq.set_enabled(enabled);
            for (i, &gain) in bands.iter().enumerate() {
                eq.set_param(i, gain);
            }
        }
    }

    for id in other_effects {
        if let Some((enabled, params)) =
            parse_setting::<(bool, Vec<f32>)>(&settings, &format!("effect_{id}"))
        {
            let guard = ctx.audio.effect_handles.read();
            if let Some(handle) = guard.get(&id) {
                handle.set_enabled(enabled);
                for (i, &val) in params.iter().enumerate() {
                    handle.set_param(i, val);
                }
            }
        }
    }
}

pub(crate) static ALLOW_ADULT_CONTENT: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);

pub(crate) fn is_adult_track(track: &yandex_music::model::track::Track) -> bool {
    track.explicit == Some(true) || track.content_warning.as_deref().is_some_and(|v| v.eq_ignore_ascii_case("explicit"))
}

#[cfg(test)]
mod adult_content_tests {
    use super::is_adult_track;
    #[test]
    fn filters_explicit_flags_and_warning_but_keeps_clean_tracks() {
        let mut track = crate::util::track::test_track("adult-filter");
        assert!(!is_adult_track(&track));
        track.albums = vec![serde_json::from_value(serde_json::json!({
            "id": 1, "title": "Album", "explicit": true, "contentWarning": "explicit"
        })).unwrap()];
        assert!(!is_adult_track(&track));
        track.explicit = Some(true);
        assert!(is_adult_track(&track));
        track.explicit = Some(false);
        track.content_warning = Some("explicit".into());
        assert!(is_adult_track(&track));
        track.content_warning = Some("clean".into());
        assert!(!is_adult_track(&track));
    }
}

pub(crate) fn volume_key(device: Option<&str>) -> String {
    match device {
        Some(name) => format!("output_volume_named_{name}"),
        None => "output_volume_default".into(),
    }
}
