//! The C surface the Swift app links against.
//!
//! Every string handed back is a heap C string the caller must return with
//! `ry_free`, and every entry point catches panics: unwinding into Swift
//! would take the app down with it.

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

use crate::lrc;
use crate::peaks::Peaks;

fn read(value: *const c_char) -> String {
    if value.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(value) }
        .to_string_lossy()
        .into_owned()
}

fn hand(value: String) -> *mut c_char {
    match CString::new(value.replace('\0', "")) {
        Ok(text) => text.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

fn answer<F: FnOnce() -> String>(body: F) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(text) => hand(text),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Splits plain lyrics and spreads the lines evenly across `start..end`.
#[no_mangle]
pub unsafe extern "C" fn ry_space_lines(plain: *const c_char, start: f64, end: f64) -> *mut c_char {
    let plain = read(plain);
    answer(move || lrc::space(&plain, start, end))
}

/// Writes a `.lrc` file from the wire format, with the metadata tags.
#[no_mangle]
pub unsafe extern "C" fn ry_to_lrc(
    doc: *const c_char,
    title: *const c_char,
    artist: *const c_char,
    offset_ms: c_int,
) -> *mut c_char {
    let (doc, title, artist) = (read(doc), read(title), read(artist));
    answer(move || lrc::to_lrc(&lrc::parse_doc(&doc), &title, &artist, offset_ms as i64))
}

/// Reads a `.lrc` file into the wire format.
#[no_mangle]
pub unsafe extern "C" fn ry_from_lrc(lrc_text: *const c_char) -> *mut c_char {
    let lrc_text = read(lrc_text);
    answer(move || lrc::from_lrc(&lrc_text))
}

/// The file's tags as `title<TAB>artist<TAB>offset_ms`: empty when missing, and
/// the offset is empty when the file has no `[offset:]` tag.
#[no_mangle]
pub unsafe extern "C" fn ry_lrc_tags(lrc_text: *const c_char) -> *mut c_char {
    let lrc_text = read(lrc_text);
    answer(move || {
        let tags = lrc::tags(&lrc_text);
        format!(
            "{}\t{}\t{}",
            tags.title.unwrap_or_default(),
            tags.artist.unwrap_or_default(),
            tags.offset_ms
                .map(|offset| offset.to_string())
                .unwrap_or_default()
        )
    })
}

/// Writes `m:ss` or `m:ss.xx` into `buffer`, which must hold a NUL terminator.
#[no_mangle]
pub unsafe extern "C" fn ry_format_time(
    seconds: f64,
    hundredths: c_int,
    buffer: *mut c_char,
    capacity: c_int,
) {
    if buffer.is_null() || capacity < 2 {
        return;
    }
    let text = lrc::format_time(seconds, hundredths != 0);
    let bytes = text.as_bytes();
    let length = bytes.len().min(capacity as usize - 1);
    std::ptr::copy_nonoverlapping(bytes.as_ptr() as *const c_char, buffer, length);
    *buffer.add(length) = 0;
}

/// Starts a peak accumulator for a file of `total_frames` frames.
#[no_mangle]
pub extern "C" fn ry_peaks_new(total_frames: i64, buckets: c_int) -> *mut c_void {
    let count = buckets.clamp(1, 65536) as usize;
    Box::into_raw(Box::new(Peaks::new(total_frames, count))) as *mut c_void
}

/// Feeds one chunk of decoded, deinterleaved float samples to the accumulator.
#[no_mangle]
pub unsafe extern "C" fn ry_peaks_push(
    handle: *mut c_void,
    planes: *const *const f32,
    channels: c_int,
    frames: c_int,
) {
    if handle.is_null() || planes.is_null() || channels < 1 || frames < 1 {
        return;
    }
    let accumulator = &mut *(handle as *mut Peaks);
    let planes = std::slice::from_raw_parts(planes, channels as usize);
    let mut views: Vec<&[f32]> = Vec::with_capacity(planes.len());
    for &plane in planes {
        if plane.is_null() {
            return;
        }
        views.push(std::slice::from_raw_parts(plane, frames as usize));
    }
    accumulator.push(&views, frames as usize);
}

/// Fills `out` with normalised peaks. Returns how many were written, or -1.
#[no_mangle]
pub unsafe extern "C" fn ry_peaks_render(
    handle: *const c_void,
    out: *mut f32,
    capacity: c_int,
) -> c_int {
    if handle.is_null() || out.is_null() || capacity < 1 {
        return -1;
    }
    let accumulator = &*(handle as *const Peaks);
    accumulator.render(std::slice::from_raw_parts_mut(out, capacity as usize)) as c_int
}

#[no_mangle]
pub unsafe extern "C" fn ry_peaks_free(handle: *mut c_void) {
    if !handle.is_null() {
        drop(Box::from_raw(handle as *mut Peaks));
    }
}

#[no_mangle]
pub unsafe extern "C" fn ry_free(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[no_mangle]
pub extern "C" fn ry_version() -> *mut c_char {
    hand(format!("rustyics-core {}", env!("CARGO_PKG_VERSION")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tags_cross_the_ffi_with_an_empty_offset_when_missing() {
        let text = CString::new("[ti:Song]\n[ar:Someone]\n[00:01.00] line\n").unwrap();
        let raw = unsafe { ry_lrc_tags(text.as_ptr()) };
        assert!(!raw.is_null());
        let answer = unsafe { CStr::from_ptr(raw) }.to_str().unwrap().to_owned();
        unsafe { ry_free(raw) };
        assert_eq!(answer, "Song\tSomeone\t");
    }
}
