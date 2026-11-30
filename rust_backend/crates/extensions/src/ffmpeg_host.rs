use crate::files::ExtensionFiles;
use crate::runtime::{Control, ExtensionServices};
use cap_std::fs::OpenOptions;
use rquickjs::{Ctx, Function, Object, Value};
use std::io::Read;
use std::sync::Arc;

pub(crate) fn register<'js>(
    ctx: &Ctx<'js>,
    host: &Object<'js>,
    control: Arc<Control>,
    services: &ExtensionServices,
) -> rquickjs::Result<()> {
    host.set("rawFfmpegStub", services.raw_ffmpeg_stub)?;
    let Some(files) = &services.files else {
        return Ok(());
    };
    let info_files = Arc::clone(files);
    let info_control = Arc::clone(&control);
    host.set(
        "mediaInfo",
        Function::new(ctx.clone(), move |ctx: Ctx<'js>, path: String| {
            let check = || info_control.check().map_err(|e| e.to_string());
            let result = media_info(&info_files, &path, &check);
            let object = Object::new(ctx.clone())?;
            match result {
                Ok(quality) => {
                    object.set("success", true)?;
                    object.set("bit_depth", quality.bit_depth)?;
                    object.set("sample_rate", quality.sample_rate)?;
                    object.set("total_samples", quality.total_samples)?;
                    object.set(
                        "duration",
                        quality.total_samples as f64 / quality.sample_rate as f64,
                    )?;
                    object.set("codec", quality.codec)?;
                }
                Err(error) => {
                    object.set("success", false)?;
                    object.set("error", error)?;
                }
            }
            Ok::<_, rquickjs::Error>(object)
        })?,
    )?;
    let files = Arc::clone(files);
    let registry = Arc::clone(&services.ffmpeg);
    let id = services.extension_id.clone();
    host.set(
        "mediaConvert",
        Function::new(
            ctx.clone(),
            move |input: String, output: String, options: Value<'js>| {
                let result = (|| {
                    let input_path = files
                        .resolve(&input)
                        .map_err(|e| format!("invalid input path: {e}"))?;
                    // Pin the demuxer from the file's own magic bytes so FFmpeg
                    // never auto-detects a playlist (HLS, concat, ...) that could
                    // pull in files outside the sandbox or network URLs.
                    let format = {
                        let mut file = input_path
                            .open(OpenOptions::new().read(true))
                            .map_err(|e| format!("failed to open input: {e}"))?;
                        let mut header = [0u8; 12];
                        let read = read_header(&mut file, &mut header)
                            .map_err(|e| format!("failed to read input: {e}"))?;
                        input_format(&header[..read]).ok_or("unsupported input format")?
                    };
                    let input = input_path
                        .native_display()
                        .map_err(|e| format!("invalid input path: {e}"))?;
                    let output = files
                        .resolve(&output)
                        .and_then(|path| path.native_display())
                        .map_err(|e| format!("invalid output path: {e}"))?;
                    let arguments =
                        conversion_arguments(&input, format, &output, options.as_object())?;
                    let budget = control.resolution();
                    let _pause = budget.as_ref().map(|budget| budget.enter(false));
                    registry.execute(&id, arguments, input, output, &control)
                })();
                match result {
                    Ok(result) => serde_json::to_string(&result).expect("FFmpeg result JSON"),
                    Err(error) => serde_json::json!({"success":false,"error":error}).to_string(),
                }
            },
        )?,
    )?;
    Ok(())
}

fn media_info(
    files: &ExtensionFiles,
    path: &str,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<spotiflac_core::media::AudioQuality, String> {
    let path = files.resolve(path)?;
    let mut file = path
        .open(OpenOptions::new().read(true))
        .map_err(|e| format!("failed to open file: {e}"))?;
    spotiflac_core::media::probe_quality(&mut file, check)
}

fn read_header(file: &mut impl Read, buffer: &mut [u8]) -> std::io::Result<usize> {
    let mut filled = 0;
    while filled < buffer.len() {
        match file.read(&mut buffer[filled..]) {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(filled)
}

/// Maps an audio file's magic bytes to the FFmpeg demuxer allowed to read it.
/// Anything else (text playlists, concat scripts, ...) is rejected.
fn input_format(header: &[u8]) -> Option<&'static str> {
    if header.starts_with(b"fLaC") {
        Some("flac")
    } else if header.starts_with(b"OggS") {
        Some("ogg")
    } else if header.len() >= 12 && &header[..4] == b"RIFF" && &header[8..12] == b"WAVE" {
        Some("wav")
    } else if header.len() >= 8 && &header[4..8] == b"ftyp" {
        Some("mov")
    } else if header.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
        Some("matroska")
    } else if header.starts_with(b"ID3") {
        Some("mp3")
    } else if header.len() >= 2 && header[0] == 0xFF && header[1] & 0xF6 == 0xF0 {
        // ADTS sync word with layer bits 00.
        Some("aac")
    } else if header.len() >= 2 && header[0] == 0xFF && header[1] & 0xE0 == 0xE0 {
        Some("mp3")
    } else {
        None
    }
}

fn conversion_arguments(
    input: &str,
    format: &str,
    output: &str,
    options: Option<&Object<'_>>,
) -> Result<Vec<String>, String> {
    let mut arguments = vec![
        "-hide_banner".into(),
        "-nostdin".into(),
        "-protocol_whitelist".into(),
        "file".into(),
        "-f".into(),
        format.into(),
        "-i".into(),
        input.into(),
    ];
    if let Some(options) = options {
        for (key, flag) in [("codec", "-c:a"), ("bitrate", "-b:a")] {
            let value: Value = options.get(key).map_err(|e| e.to_string())?;
            if let Some(value) = value.as_string() {
                let value = value.to_string().map_err(|e| e.to_string())?;
                if key == "codec" {
                    if !matches!(
                        value.as_str(),
                        "aac"
                            | "alac"
                            | "copy"
                            | "flac"
                            | "libmp3lame"
                            | "libopus"
                            | "opus"
                            | "pcm_s16le"
                            | "pcm_s24le"
                    ) {
                        return Err("unsupported audio codec".into());
                    }
                } else {
                    let digits = value.strip_suffix(['k', 'K', 'm', 'M']).unwrap_or(&value);
                    if digits.is_empty()
                        || digits.len() > 8
                        || digits.starts_with('0')
                        || !digits.bytes().all(|byte| byte.is_ascii_digit())
                    {
                        return Err("invalid audio bitrate".into());
                    }
                }
                arguments.extend([flag.into(), value]);
            }
        }
        for (key, message) in [
            ("sample_rate", "invalid sample rate"),
            ("channels", "invalid channel count"),
        ] {
            let value: Value = options.get(key).map_err(|e| e.to_string())?;
            if let Some(value) = value.as_number() {
                // Goja exports integral JS Numbers as int64; the old host only
                // accepts float64 here. Preserve its ignored integer options.
                // Every remaining float is fractional, non-finite, or outside
                // Goja's integer range, and fails the host's range/integer check.
                if !value.is_finite()
                    || value.fract() != 0.0
                    || (value == 0.0 && value.is_sign_negative())
                    || !(-9_007_199_254_740_992.0..=9_007_199_254_740_992.0).contains(&value)
                {
                    return Err(message.into());
                }
            }
        }
    }
    arguments.extend(["-y".into(), output.into()]);
    Ok(arguments)
}

#[cfg(test)]
mod tests {
    use super::input_format;

    #[test]
    fn input_format_accepts_audio_and_rejects_playlists() {
        assert_eq!(input_format(b"fLaC\0\0\0\x22"), Some("flac"));
        assert_eq!(input_format(b"OggS\0\x02"), Some("ogg"));
        assert_eq!(input_format(b"RIFF\0\0\0\0WAVE"), Some("wav"));
        assert_eq!(input_format(b"\0\0\0\x20ftypM4A "), Some("mov"));
        assert_eq!(input_format(&[0x1A, 0x45, 0xDF, 0xA3]), Some("matroska"));
        assert_eq!(input_format(b"ID3\x04"), Some("mp3"));
        assert_eq!(input_format(&[0xFF, 0xFB, 0x90]), Some("mp3"));
        assert_eq!(input_format(&[0xFF, 0xF1, 0x50]), Some("aac"));
        assert_eq!(input_format(b"#EXTM3U\n"), None);
        assert_eq!(input_format(b"ffconcat version 1.0"), None);
        assert_eq!(input_format(b""), None);
    }
}
