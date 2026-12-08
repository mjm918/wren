//! Files, pictures and voice messages: sending and downloading.

use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use matrix_sdk::{
    attachment::{AttachmentInfo, BaseAudioInfo, BaseFileInfo, BaseImageInfo, BaseVideoInfo},
    media::{MediaFormat, MediaRequestParameters},
    ruma::{
        events::room::{message::TextMessageEventContent, MediaSource},
        OwnedMxcUri, UInt,
    },
};
use matrix_sdk_ui::timeline::AttachmentConfig;

use crate::{
    error::{Result, WrenError},
    WrenCore,
};

/// The loudest value of a waveform sample.
const WAVEFORM_MAX: u16 = 1024;

impl WrenCore {
    /// Send a file from disk. Pictures, videos and audio files are sent as
    /// such (by file type), everything else as a plain file. Encrypted in
    /// encrypted rooms.
    ///
    /// The message shows up in the timeline at once as "sending"; the upload
    /// runs in the background.
    pub async fn send_file(
        &self,
        room_id: &str,
        path: &str,
        caption: Option<String>,
    ) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            let path = PathBuf::from(path);
            let size = file_size(&path).await?;

            let mime = mime_guess::from_path(&path).first_or_octet_stream();
            let size = UInt::new(size);
            let info = match mime.type_() {
                mime::IMAGE => {
                    let (width, height) = match image_size(&path).await {
                        Some((w, h)) => (Some(UInt::from(w)), Some(UInt::from(h))),
                        None => (None, None),
                    };
                    AttachmentInfo::Image(BaseImageInfo {
                        width,
                        height,
                        size,
                        ..Default::default()
                    })
                }
                mime::VIDEO => AttachmentInfo::Video(BaseVideoInfo {
                    size,
                    ..Default::default()
                }),
                mime::AUDIO => AttachmentInfo::Audio(BaseAudioInfo {
                    size,
                    ..Default::default()
                }),
                _ => AttachmentInfo::File(BaseFileInfo { size }),
            };
            let caption = caption
                .filter(|text| !text.trim().is_empty())
                .map(TextMessageEventContent::plain);
            let config = AttachmentConfig {
                info: Some(info),
                caption,
                ..Default::default()
            };

            timeline
                .send_attachment(path, mime, config)
                .use_send_queue()
                .await?;
            Ok(())
        })
        .await
    }

    /// Send a recorded voice message: an `m.audio` message with the voice
    /// marker and the audio details (length and waveform, MSC3245/MSC1767).
    ///
    /// `waveform` holds loudness samples from 0 to 1024; bigger values are
    /// cut to 1024.
    pub async fn send_voice(
        &self,
        room_id: &str,
        path: &str,
        duration_ms: u64,
        waveform: Vec<u16>,
    ) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let timeline = session.timeline(room_id).await?;
            session.check_member_devices(timeline.room()).await;
            let path = PathBuf::from(path);
            let size = file_size(&path).await?;

            // The message kind follows the file type, so it has to be audio.
            let guess = mime_guess::from_path(&path).first_or_octet_stream();
            let mime = if guess.type_() == mime::AUDIO {
                guess
            } else {
                "audio/ogg".parse().map_err(WrenError::other)?
            };
            let info = AttachmentInfo::Voice(BaseAudioInfo {
                duration: Some(Duration::from_millis(duration_ms)),
                size: UInt::new(size),
                waveform: Some(waveform.iter().map(|v| waveform_sample(*v)).collect()),
            });
            let config = AttachmentConfig {
                info: Some(info),
                ..Default::default()
            };

            timeline
                .send_attachment(path, mime, config)
                .use_send_queue()
                .await?;
            Ok(())
        })
        .await
    }

    /// Download (and decrypt) a file and return where it is on disk.
    ///
    /// `source_json` is the opaque string from a message (`source_json` or
    /// `mxc_or_source_json`); a bare `mxc://` address works too. Files are
    /// kept in the `media` folder inside the data folder, so a second call
    /// for the same file returns at once.
    pub async fn download_media(
        &self,
        source_json: &str,
        file_name_hint: Option<String>,
    ) -> Result<String> {
        crate::boxed(async move {
            let session = self.session()?;
            let source = parse_media_source(source_json)?;
            let uri = match &source {
                MediaSource::Plain(uri) => uri.clone(),
                MediaSource::Encrypted(file) => file.url.clone(),
            };

            let dir = self
                .media_dir()
                .join(safe_name(uri.as_str().trim_start_matches("mxc://"), "x"));
            let path = dir.join(safe_name(file_name_hint.as_deref().unwrap_or(""), "file"));
            if tokio::fs::try_exists(&path).await.unwrap_or(false) {
                return Ok(path.to_string_lossy().into_owned());
            }

            let request = MediaRequestParameters {
                source,
                format: MediaFormat::File,
            };
            let bytes = session
                .client
                .media()
                .get_media_content(&request, false)
                .await?;

            tokio::fs::create_dir_all(&dir).await?;
            let partial = dir.join(format!(".{}.part", random_suffix()?));
            tokio::fs::write(&partial, &bytes).await?;
            if let Err(error) = tokio::fs::rename(&partial, &path).await {
                let _ = tokio::fs::remove_file(&partial).await;
                return Err(error.into());
            }
            Ok(path.to_string_lossy().into_owned())
        })
        .await
    }
}

async fn file_size(path: &Path) -> Result<u64> {
    let meta = tokio::fs::metadata(path)
        .await
        .map_err(|_| WrenError::not_found(format!("the file {}", path.display())))?;
    if !meta.is_file() {
        return Err(WrenError::invalid(format!(
            "{} is not a file",
            path.display()
        )));
    }
    Ok(meta.len())
}

/// One waveform sample as the fraction (0 to 1) the SDK wants. Dividing by
/// 1024 is exact, so the number comes back unchanged on the other side.
fn waveform_sample(value: u16) -> f32 {
    f32::from(value.min(WAVEFORM_MAX)) / f32::from(WAVEFORM_MAX)
}

fn parse_media_source(source_json: &str) -> Result<MediaSource> {
    let text = source_json.trim();
    if text.starts_with("mxc://") {
        return Ok(MediaSource::Plain(OwnedMxcUri::from(text)));
    }
    serde_json::from_str::<MediaSource>(text)
        .map_err(|_| WrenError::invalid("this is not a media source"))
}

/// Make any text safe to use as one file or folder name.
fn safe_name(text: &str, fallback: &str) -> String {
    /// File systems allow 255 bytes; stay well below.
    const MAX_BYTES: usize = 150;

    let cleaned: String = text.chars().map(clean_char).collect();
    let cleaned = cleaned.trim_matches(['.', ' ', '_']);
    if cleaned.is_empty() {
        return fallback.to_owned();
    }
    if cleaned.len() <= MAX_BYTES {
        return cleaned.to_owned();
    }
    // Too long: cut the name but keep a short ending like ".pdf".
    let (stem, ext) = match cleaned.rsplit_once('.') {
        Some((stem, ext)) if ext.len() <= 10 && !stem.is_empty() => (stem, Some(ext)),
        _ => (cleaned, None),
    };
    let budget = MAX_BYTES - ext.map_or(0, |e| e.len() + 1);
    let mut out = String::new();
    for c in stem.chars() {
        if out.len() + c.len_utf8() > budget {
            break;
        }
        out.push(c);
    }
    if let Some(ext) = ext {
        out.push('.');
        out.push_str(ext);
    }
    out
}

fn clean_char(c: char) -> char {
    if c.is_alphanumeric() || matches!(c, '.' | '-' | '_' | ' ' | '(' | ')') {
        c
    } else {
        '_'
    }
}

fn random_suffix() -> Result<String> {
    let mut bytes = [0u8; 8];
    getrandom::fill(&mut bytes).map_err(WrenError::other)?;
    Ok(crate::secret_store::hex_encode(&bytes))
}

/// Width and height of a PNG, GIF or JPEG file, read from its header.
async fn image_size(path: &Path) -> Option<(u32, u32)> {
    use tokio::io::AsyncReadExt;
    let mut file = tokio::fs::File::open(path).await.ok()?;
    // JPEG sizes can sit behind big metadata blocks, so read a fair bit.
    let mut head = vec![0u8; 256 * 1024];
    let mut filled = 0;
    while filled < head.len() {
        match file.read(&mut head[filled..]).await {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(_) => return None,
        }
    }
    head.truncate(filled);
    image_size_from_header(&head)
}

fn image_size_from_header(data: &[u8]) -> Option<(u32, u32)> {
    let be32 = |at: usize| Some(u32::from_be_bytes(data.get(at..at + 4)?.try_into().ok()?));
    let be16 = |at: usize| {
        Some(u32::from(u16::from_be_bytes(
            data.get(at..at + 2)?.try_into().ok()?,
        )))
    };
    let le16 = |at: usize| {
        Some(u32::from(u16::from_le_bytes(
            data.get(at..at + 2)?.try_into().ok()?,
        )))
    };

    // PNG: signature, then the IHDR chunk with width and height.
    if data.starts_with(b"\x89PNG\r\n\x1a\n") && data.get(12..16) == Some(b"IHDR") {
        return Some((be32(16)?, be32(20)?));
    }
    // GIF: "GIF87a" / "GIF89a", then width and height (little endian).
    if data.starts_with(b"GIF87a") || data.starts_with(b"GIF89a") {
        return Some((le16(6)?, le16(8)?));
    }
    // JPEG: walk the segments until a "start of frame" one.
    if data.starts_with(&[0xFF, 0xD8]) {
        let mut at = 2;
        loop {
            // Skip fill bytes.
            while *data.get(at)? == 0xFF && *data.get(at + 1)? == 0xFF {
                at += 1;
            }
            if *data.get(at)? != 0xFF {
                return None;
            }
            let marker = *data.get(at + 1)?;
            let is_frame = matches!(marker, 0xC0..=0xCF) && !matches!(marker, 0xC4 | 0xC8 | 0xCC);
            if is_frame {
                return Some((be16(at + 7)?, be16(at + 5)?));
            }
            // Markers without a length.
            if matches!(marker, 0xD0..=0xD9 | 0x01) {
                at += 2;
                continue;
            }
            let length = usize::try_from(be16(at + 2)?).ok()?;
            if length < 2 {
                return None;
            }
            at += 2 + length;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn waveform_round_trip_is_exact() {
        for value in [0u16, 1, 7, 512, 1000, 1023, 1024] {
            let back = (waveform_sample(value).clamp(0.0, 1.0) * 1024.0) as u16;
            assert_eq!(back, value);
        }
        // Too big is cut.
        assert_eq!(waveform_sample(5000), 1.0);
    }

    #[test]
    fn media_source_parsing() {
        let plain = parse_media_source(r#"{"url":"mxc://localhost/abc"}"#).unwrap();
        assert!(matches!(plain, MediaSource::Plain(uri) if uri == "mxc://localhost/abc"));
        let bare = parse_media_source(" mxc://localhost/abc ").unwrap();
        assert!(matches!(bare, MediaSource::Plain(_)));
        assert!(matches!(
            parse_media_source("nope"),
            Err(WrenError::InvalidInput { .. })
        ));
    }

    #[test]
    fn names_are_made_safe() {
        assert_eq!(safe_name("report.pdf", "file"), "report.pdf");
        assert_eq!(safe_name("../../etc/passwd", "file"), "etc_passwd");
        assert_eq!(safe_name("a/b\\c:d", "file"), "a_b_c_d");
        assert_eq!(safe_name("", "file"), "file");
        assert_eq!(safe_name("..", "file"), "file");
        assert_eq!(safe_name("localhost/AbC123", "x"), "localhost_AbC123");
        assert!(!safe_name("../x", "file").contains('/'));
        assert!(safe_name(&"a".repeat(500), "file").len() <= 150);
        let long = format!("{}.pdf", "ä".repeat(300));
        let cut = safe_name(&long, "file");
        assert!(cut.len() <= 150 && cut.ends_with(".pdf"));
    }

    #[test]
    fn png_gif_jpeg_sizes() {
        // PNG 3x2.
        let mut png = b"\x89PNG\r\n\x1a\n".to_vec();
        png.extend_from_slice(&[0, 0, 0, 13]);
        png.extend_from_slice(b"IHDR");
        png.extend_from_slice(&3u32.to_be_bytes());
        png.extend_from_slice(&2u32.to_be_bytes());
        assert_eq!(image_size_from_header(&png), Some((3, 2)));

        // GIF 5x4.
        let mut gif = b"GIF89a".to_vec();
        gif.extend_from_slice(&5u16.to_le_bytes());
        gif.extend_from_slice(&4u16.to_le_bytes());
        assert_eq!(image_size_from_header(&gif), Some((5, 4)));

        // JPEG 640x480 with an APP0 block before the frame header.
        let mut jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00];
        jpeg.extend_from_slice(&[0xFF, 0xC0, 0x00, 0x11, 0x08]);
        jpeg.extend_from_slice(&480u16.to_be_bytes());
        jpeg.extend_from_slice(&640u16.to_be_bytes());
        assert_eq!(image_size_from_header(&jpeg), Some((640, 480)));

        assert_eq!(image_size_from_header(b"not an image"), None);
        assert_eq!(image_size_from_header(&[0xFF, 0xD8, 0xFF]), None);
    }
}
