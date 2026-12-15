use crate::audio::util::{construct_sink, setup_device_config};
use rodio::{MixerDeviceSink, Player, Source};
use std::num::NonZero;
use std::sync::Arc;

struct EngineState {
    _stream: MixerDeviceSink,
    sink: Arc<Player>,
    outgoing: Option<(Arc<Player>, f32)>,
    volume: f32,
    sample_rate: NonZero<u32>,
    channels: NonZero<u16>,
}

impl EngineState {
    fn finish_transition(&mut self) {
        if let Some((old, _)) = self.outgoing.take() {
            old.stop();
        }
        self.sink.set_volume(self.volume);
    }

    fn update_mix(&mut self) {
        if let Some((old, duration)) = &self.outgoing {
            let t = self.sink.get_pos().as_secs_f32() / duration;
            if t < 1.0 && !old.empty() {
                old.set_volume(self.volume * (1.0 - t));
                self.sink.set_volume(self.volume * t);
                return;
            }
        }
        self.finish_transition();
    }
}

pub struct PlaybackEngine {
    state: parking_lot::RwLock<Option<EngineState>>,
    tx: tokio::sync::mpsc::Sender<crate::audio::commands::AudioMessage>,
}

impl PlaybackEngine {
    pub fn new(
        tx: tokio::sync::mpsc::Sender<crate::audio::commands::AudioMessage>,
    ) -> Result<Self, Box<dyn std::error::Error + Send + Sync>> {
        let engine = Self {
            state: parking_lot::RwLock::new(None),
            tx,
        };
        engine.recreate(None)?;
        Ok(engine)
    }

    pub fn recreate(
        &self,
        device_name: Option<&str>,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        let (device, stream_config, sample_format) = setup_device_config(device_name)?;
        let sample_rate = NonZero::new(stream_config.sample_rate).ok_or_else(|| {
            Box::<dyn std::error::Error + Send + Sync>::from("device reported a sample rate of 0")
        })?;
        let channels = NonZero::new(stream_config.channels).ok_or_else(|| {
            Box::<dyn std::error::Error + Send + Sync>::from("device reported 0 channels")
        })?;

        let tx_clone = self.tx.clone();
        let error_callback = move |err: rodio::cpal::StreamError| {
            match err {
                // cpal already recovers an xrun internally (prepare/try_recover), so
                // recreating the stream here would only drop audio — and on VMs where
                // underruns are constant, turn every glitch into an endless recreate loop.
                rodio::cpal::StreamError::BufferUnderrun => {
                    tracing::debug!("Audio stream underrun (recovered by cpal)");
                }
                err => {
                    tracing::error!("Audio stream error: {:?}", err);
                    let _ = tx_clone.try_send(crate::audio::commands::AudioMessage::RecreateStream);
                }
            }
        };

        let (stream, sink) = construct_sink(device, &stream_config, sample_format, error_callback)?;

        *self.state.write() = Some(EngineState {
            _stream: stream,
            sink: Arc::new(sink),
            outgoing: None,
            volume: 1.0,
            sample_rate,
            channels,
        });
        Ok(())
    }

    pub fn play_source<S>(self: &Arc<Self>, source: S, end_ms: u64)
    where
        S: Source<Item = f32> + Send + 'static,
    {
        if let Some(state) = self.state.write().as_mut() {
            if end_ms > 0 {
                state.finish_transition();
                let remaining = end_ms.saturating_sub(state.sink.get_pos().as_millis() as u64);
                let next = Arc::new(Player::connect_new(state._stream.mixer()));
                let old = std::mem::replace(&mut state.sink, next.clone());
                if remaining > 0 && !old.empty() {
                    state.outgoing = Some((old, remaining as f32 / 1000.0));
                    next.set_volume(0.0);
                    let engine = Arc::downgrade(self);
                    tokio::spawn(async move {
                        loop {
                            tokio::time::sleep(std::time::Duration::from_millis(15)).await;
                            let Some(engine) = engine.upgrade() else { break };
                            let mut guard = engine.state.write();
                            let Some(state) = guard.as_mut() else { break };
                            if !Arc::ptr_eq(&state.sink, &next) || state.outgoing.is_none() { break; }
                            state.update_mix();
                        }
                    });
                } else {
                    old.stop();
                    next.set_volume(state.volume);
                }
            }
            let resampled = rodio::source::UniformSourceIterator::new(
                source,
                state.channels,
                state.sample_rate,
            );
            state.sink.append(resampled);
        }
    }

    pub fn set_volume(&self, volume: f32) {
        if let Some(state) = self.state.write().as_mut() {
            state.volume = volume;
            state.update_mix();
        }
    }

    pub fn pause(&self) {
        if let Some(state) = self.state.read().as_ref() {
            state.sink.pause();
            if let Some((old, _)) = &state.outgoing { old.pause(); }
        }
    }

    pub fn play(&self) {
        if let Some(state) = self.state.read().as_ref() {
            state.sink.play();
            if let Some((old, _)) = &state.outgoing { old.play(); }
        }
    }

    pub fn stop(&self) {
        if let Some(state) = self.state.write().as_mut() {
            state.finish_transition();
            state.sink.stop();
        }
    }

    pub fn is_empty(&self) -> bool {
        self.state
            .read()
            .as_ref()
            .map(|s| s.sink.empty())
            .unwrap_or(true)
    }

    pub fn pos(&self) -> std::time::Duration {
        self.state
            .read()
            .as_ref()
            .map(|s| s.sink.get_pos())
            .unwrap_or_default()
    }

    pub fn try_seek(
        &self,
        pos: std::time::Duration,
    ) -> std::result::Result<(), rodio::source::SeekError> {
        if let Some(state) = self.state.write().as_mut() {
            state.finish_transition();
            state.sink.try_seek(pos)
        } else {
            Err(rodio::source::SeekError::NotSupported {
                underlying_source: "Stream not initialized",
            })
        }
    }
}
