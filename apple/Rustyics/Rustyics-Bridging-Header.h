#ifndef RUSTYICS_BRIDGING_HEADER_H
#define RUSTYICS_BRIDGING_HEADER_H

#include <stdint.h>

/// The Rust core, built from ../../src by the project's "Build Rust core"
/// phase into ../../target/release/librustyics_core.a.
///
/// Strings come back allocated and must be handed to ry_free. Waveform
/// accumulators are opaque handles freed with ry_peaks_free.

char *ry_space_lines(const char *plain, double start, double end);
char *ry_to_lrc(const char *doc, const char *title, const char *artist, int32_t offset_ms);
char *ry_from_lrc(const char *lrc);
char *ry_lrc_tags(const char *lrc);
void ry_format_time(double seconds, int32_t hundredths, char *buffer, int32_t capacity);

void *ry_peaks_new(int64_t total_frames, int32_t buckets);
void ry_peaks_push(void *peaks, const float *const *planes, int32_t channels, int32_t frames);
int32_t ry_peaks_render(const void *peaks, float *out, int32_t capacity);
void ry_peaks_free(void *peaks);

char *ry_version(void);
void ry_free(char *value);

#endif
