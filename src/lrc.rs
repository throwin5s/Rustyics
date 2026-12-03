//! Lyric lines, the compact wire format the Swift app passes across the FFI,
//! and the `.lrc` file format.

use std::cmp::Ordering;
use std::fmt::Write as _;

/// One lyric line: its start time in seconds, or `None` while it is untimed.
#[derive(Debug, Clone, PartialEq)]
pub struct Line {
    pub start: Option<f64>,
    pub text: String,
}

/// Text arrives from a text field, so it may hold tabs or newlines that would
/// break the wire format. A lyric line never needs either.
fn clean(text: &str) -> String {
    text.replace(['\t', '\n', '\r'], " ").trim().to_string()
}

/// A byte-order mark is not whitespace, so `trim` leaves it in front of the
/// first line and its timestamp is never read. Files saved by a Windows editor
/// often carry one.
fn without_bom(text: &str) -> &str {
    text.strip_prefix('\u{feff}').unwrap_or(text)
}

/// Wire format: one lyric per line, `start<TAB>text`, untimed lines carrying -1.
pub fn parse_doc(doc: &str) -> Vec<Line> {
    doc.lines()
        .filter(|line| !line.is_empty())
        .map(|raw| {
            let (start, text) = match raw.split_once('\t') {
                Some((start, text)) => (start.parse::<f64>().ok(), text),
                None => (None, raw),
            };
            Line {
                start: start.filter(|value| *value >= 0.0),
                text: clean(text),
            }
        })
        .filter(|line| !line.text.is_empty() || line.start.is_some())
        .collect()
}

pub fn format_doc(lines: &[Line]) -> String {
    let mut out = String::new();
    for line in lines {
        let start = line.start.map(|value| value.max(0.0)).unwrap_or(-1.0);
        let _ = writeln!(out, "{start:.3}\t{}", clean(&line.text));
    }
    out
}

/// Splits plain lyrics into lines and spreads them evenly across `start..end`.
/// A track with no length yet (or a zero-length range) gets four seconds a line.
pub fn space(plain: &str, start: f64, end: f64) -> String {
    let texts: Vec<String> = plain
        .lines()
        .map(clean)
        .filter(|text| !text.is_empty())
        .collect();
    if texts.is_empty() {
        return String::new();
    }
    let begin = start.max(0.0);
    let finish = if end > begin + 0.5 {
        end
    } else {
        begin + 4.0 * texts.len() as f64
    };
    let slot = (finish - begin) / texts.len() as f64;
    let lines: Vec<Line> = texts
        .into_iter()
        .enumerate()
        .map(|(index, text)| Line {
            start: Some(begin + index as f64 * slot),
            text,
        })
        .collect();
    format_doc(&lines)
}

/// `mm:ss.xx` as an `.lrc` tag inside brackets.
fn timecode(seconds: f64) -> String {
    let centis = (seconds.max(0.0) * 100.0).round() as u64;
    format!(
        "{:02}:{:02}.{:02}",
        centis / 6000,
        (centis / 100) % 60,
        centis % 100
    )
}

/// `m:ss` or `m:ss.xx` for the app's labels and timestamp chips.
pub fn format_time(seconds: f64, hundredths: bool) -> String {
    let centis = (seconds.max(0.0) * 100.0).round() as u64;
    let (minutes, secs, rest) = (centis / 6000, (centis / 100) % 60, centis % 100);
    if hundredths {
        format!("{minutes}:{secs:02}.{rest:02}")
    } else {
        format!("{minutes}:{secs:02}")
    }
}

/// Writes a `.lrc` file: the metadata tags, then every timed line in order.
/// Untimed lines are left out, since a `.lrc` file has nowhere to put them.
pub fn to_lrc(lines: &[Line], title: &str, artist: &str, offset_ms: i64) -> String {
    let mut out = String::new();
    let (title, artist) = (clean(title), clean(artist));
    if !title.is_empty() {
        let _ = writeln!(out, "[ti:{title}]");
    }
    if !artist.is_empty() {
        let _ = writeln!(out, "[ar:{artist}]");
    }
    if offset_ms != 0 {
        let _ = writeln!(out, "[offset:{offset_ms:+}]");
    }
    let mut timed: Vec<&Line> = lines
        .iter()
        .filter(|line| line.start.is_some() && !line.text.is_empty())
        .collect();
    timed.sort_by(|a, b| a.start.partial_cmp(&b.start).unwrap_or(Ordering::Equal));
    for line in timed {
        let _ = writeln!(out, "[{}] {}", timecode(line.start.unwrap_or(0.0)), line.text);
    }
    out
}

/// The metadata tags an `.lrc` file carries: the names the app writes back out,
/// and the offset a player applies. Missing tags stay `None`.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Tags {
    pub title: Option<String>,
    pub artist: Option<String>,
    /// `None` when the file has no `[offset:]` tag, `Some(0)` when it has one
    /// that sets zero.
    pub offset_ms: Option<i64>,
}

/// Reads `[ti:]`, `[ar:]` and `[offset:]` from a `.lrc` file. The app keeps these
/// beside the lines, because the wire format carries lines only.
pub fn tags(text: &str) -> Tags {
    let mut tags = Tags::default();
    for raw in without_bom(text).lines() {
        let Some(rest) = raw.trim().strip_prefix('[') else { continue };
        let Some(close) = rest.find(']') else { continue };
        let Some((key, value)) = rest[..close].split_once(':') else { continue };
        let value = clean(value);
        if value.is_empty() {
            continue;
        }
        match key.trim().to_ascii_lowercase().as_str() {
            "ti" if tags.title.is_none() => tags.title = Some(value),
            "ar" if tags.artist.is_none() => tags.artist = Some(value),
            "offset" => tags.offset_ms = value.parse().ok(),
            _ => {}
        }
    }
    tags
}

/// Reads `[mm:ss.xx]`, `[mm:ss:xx]` and `[mm:ss]` into seconds.
fn parse_timestamp(inner: &str) -> Option<f64> {
    let parts: Vec<&str> = inner.split(':').collect();
    match parts.len() {
        2 => {
            let minutes: f64 = parts[0].trim().parse().ok()?;
            let seconds: f64 = parts[1].trim().parse().ok()?;
            Some(minutes * 60.0 + seconds)
        }
        3 => {
            let minutes: f64 = parts[0].trim().parse().ok()?;
            let seconds: f64 = parts[1].trim().parse().ok()?;
            let centis: f64 = parts[2].trim().parse().ok()?;
            Some(minutes * 60.0 + seconds + centis / 100.0)
        }
        _ => None,
    }
}

/// Reads a `.lrc` file into the wire format. Metadata tags are dropped, and a
/// line carrying several timestamps becomes one timed line per timestamp.
pub fn from_lrc(text: &str) -> String {
    let mut lines: Vec<Line> = Vec::new();
    for raw in without_bom(text).lines() {
        let mut rest = raw.trim();
        let mut stamps: Vec<f64> = Vec::new();
        while let Some(after) = rest.strip_prefix('[') {
            let Some(close) = after.find(']') else { break };
            match parse_timestamp(&after[..close]) {
                Some(seconds) => {
                    stamps.push(seconds);
                    rest = &after[close + 1..];
                }
                // `[ti:...]`, `[ar:...]`, `[offset:...]`: no line here.
                None => break,
            }
        }
        if stamps.is_empty() {
            continue;
        }
        let lyric = clean(rest);
        if lyric.is_empty() {
            continue;
        }
        for start in stamps {
            lines.push(Line {
                start: Some(start),
                text: lyric.clone(),
            });
        }
    }
    lines.sort_by(|a, b| a.start.partial_cmp(&b.start).unwrap_or(Ordering::Equal));
    format_doc(&lines)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn doc_round_trip_keeps_untimed_lines() {
        let doc = "-1.000\tA line with no time\n12.340\tA timed line\n";
        let lines = parse_doc(doc);
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].start, None);
        assert_eq!(lines[1].start, Some(12.34));
        assert_eq!(format_doc(&lines), "-1.000\tA line with no time\n12.340\tA timed line\n");
    }

    #[test]
    fn doc_strips_separators_from_text() {
        let lines = parse_doc("1.000\ttab\there\n");
        assert_eq!(lines[0].text, "tab here");
    }

    #[test]
    fn space_spreads_lines_evenly() {
        let lines = parse_doc(&space("one\ntwo\n\nthree\n", 0.0, 90.0));
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0].start, Some(0.0));
        assert_eq!(lines[1].start, Some(30.0));
        assert_eq!(lines[2].start, Some(60.0));
    }

    #[test]
    fn lrc_writes_header_then_sorted_lines() {
        let lines = vec![
            Line { start: Some(65.5), text: "second".into() },
            Line { start: Some(3.25), text: "first".into() },
            Line { start: None, text: "untimed".into() },
        ];
        let lrc = to_lrc(&lines, "Song", "Someone", -100);
        assert_eq!(
            lrc,
            "[ti:Song]\n[ar:Someone]\n[offset:-100]\n[00:03.25] first\n[01:05.50] second\n"
        );
    }

    #[test]
    fn lrc_reads_multiple_stamps_and_skips_tags() {
        let lrc = "[ti:Song]\n[00:10.00][00:40.00]chorus\n[01:05.50]outro\n";
        let lines = parse_doc(&from_lrc(lrc));
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0].start, Some(10.0));
        assert_eq!(lines[1].start, Some(40.0));
        assert_eq!(lines[2].text, "outro");
    }

    #[test]
    fn lrc_reads_colon_centiseconds() {
        let lines = parse_doc(&from_lrc("[00:07:50]line\n"));
        assert_eq!(lines[0].start, Some(7.5));
    }

    #[test]
    fn lrc_reads_through_a_byte_order_mark() {
        let lines = parse_doc(&from_lrc("\u{feff}[00:01.00] first\n[00:02.00] second\n"));
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].start, Some(1.0));
        assert_eq!(lines[0].text, "first");
    }

    #[test]
    fn tags_carry_title_artist_and_offset() {
        let found = tags("[ti:My Song]\n[ar:Someone]\n[offset:-120]\n[00:01.00] line\n");
        assert_eq!(found.title.as_deref(), Some("My Song"));
        assert_eq!(found.artist.as_deref(), Some("Someone"));
        assert_eq!(found.offset_ms, Some(-120));
        assert_eq!(tags("[offset:+120]\n").offset_ms, Some(120));
        assert_eq!(tags("[offset:0]\n").offset_ms, Some(0));
        assert_eq!(tags("[offset:abc]\n").offset_ms, None);
        assert_eq!(tags("\u{feff}[00:01.00] line\n"), Tags::default());
    }

    #[test]
    fn time_labels() {
        assert_eq!(format_time(0.0, false), "0:00");
        assert_eq!(format_time(65.24, false), "1:05");
        assert_eq!(format_time(65.25, true), "1:05.25");
        assert_eq!(format_time(-3.0, true), "0:00.00");
    }
}
