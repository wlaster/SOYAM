use std::fs::File;
use std::io::{BufWriter, Read, Write};
use std::path::Path;
use symphonia::core::codecs::CODEC_TYPE_FLAC;
use symphonia::core::codecs::{CODEC_TYPE_AAC, CODEC_TYPE_MP3};
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

type AudioResult = Result<(), Box<dyn std::error::Error + Send + Sync>>;

/// Check the actual container and first audio packet before tagging.
pub(crate) fn prepare_audio_file(file: &Path, source: &Path, ext: &str) -> AudioResult {
    let mut header = [0u8; 8];
    File::open(file)?.read_exact(&mut header)?;
    if ext == "flac" && !header.starts_with(b"fLaC") {
        std::fs::rename(file, source)?;
        extract_native_flac(source, file)?;
        File::open(file)?.read_exact(&mut header)?;
    }
    let expected = match ext {
        "flac"
            if header.starts_with(b"fLaC")
                && header[4] & 0x7f == 0
                && header[5..] == [0, 0, 34] =>
        {
            CODEC_TYPE_FLAC
        }
        "mp3" => CODEC_TYPE_MP3,
        "m4a" if &header[4..] == b"ftyp" => CODEC_TYPE_AAC,
        _ => return Err("Неверный заголовок аудиофайла".into()),
    };
    let mut hint = Hint::new();
    hint.with_extension(ext);
    let stream = MediaSourceStream::new(Box::new(File::open(file)?), Default::default());
    let mut reader = symphonia::default::get_probe()
        .format(
            &hint,
            stream,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )?
        .format;
    let track_id = reader
        .tracks()
        .iter()
        .find(|track| track.codec_params.codec == expected)
        .ok_or("Кодек не соответствует формату файла")?
        .id;
    loop {
        let packet = reader.next_packet()?;
        if packet.track_id() == track_id && !packet.data.is_empty() {
            return Ok(());
        }
    }
}

/// Extracts Native FLAC from an MP4 container
fn extract_native_flac(input_path: &Path, output_path: &Path) -> AudioResult {
    let file = File::open(input_path)?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    hint.with_extension("m4a");

    let probe = symphonia::default::get_probe();

    let mut format = probe
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )?
        .format;

    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec == CODEC_TYPE_FLAC)
        .ok_or("FLAC track not found in the container")?;

    let track_id = track.id;

    // STREAMINFO block is mandatory for Native FLAC. In MP4, it is stored in extra_data (34 bytes).
    let extra_data = track
        .codec_params
        .extra_data
        .as_ref()
        .ok_or("Missing FLAC STREAMINFO (extra_data)")?;

    if extra_data.len() != 34 {
        return Err("Некорректный блок FLAC STREAMINFO".into());
    }
    let out_file = File::create(output_path)?;
    let mut writer = BufWriter::new(out_file);

    writer.write_all(b"fLaC")?;

    // Write STREAMINFO metadata block header
    // FLAC Metadata Block header format:
    // 1 bit: "last block" (1)
    // 7 bits: block type (0 for STREAMINFO)
    // 24 bits: block data length
    let length = extra_data.len() as u32;
    let mut header = [0u8; 4];
    header[0] = 0x80; // Last block flag | Type 0 (StreamInfo)
    header[1] = ((length >> 16) & 0xFF) as u8;
    header[2] = ((length >> 8) & 0xFF) as u8;
    header[3] = (length & 0xFF) as u8;

    writer.write_all(&header)?;
    writer.write_all(extra_data)?;

    // Read packets from MP4 and write them as is (FLAC frames)
    let mut frames = 0u64;
    loop {
        let packet = match format.next_packet() {
            Ok(packet) => packet,
            Err(symphonia::core::errors::Error::IoError(error))
                if error.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(error) => return Err(error.into()),
        };
        if packet.track_id() == track_id {
            frames += packet.dur();
            writer.write_all(&packet.data)?;
        }
    }

    if frames == 0 {
        return Err("Нет аудиоданных FLAC".into());
    }
    writer.flush()?;
    Ok(())
}
