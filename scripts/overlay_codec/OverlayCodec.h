#ifndef AWI_OVERLAY_CODEC_H
#define AWI_OVERLAY_CODEC_H

#include <stdint.h>
#include <CoreVideo/CoreVideo.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One serial decoder per installed Molob original. The caller owns the buffer. */
void *awi_overlay_open(const char *path);
void awi_overlay_close(void *decoder);
/* 1 = frame with zero-based microsecond timestamp, 0 = verified end, -1 = error. */
int awi_overlay_next(void *decoder, CVPixelBufferRef buffer, int64_t *timestampUS);
int awi_overlay_width(void *decoder);
int awi_overlay_height(void *decoder);
int64_t awi_overlay_frame_us(void *decoder);

#ifdef __cplusplus
}
#endif
#endif
