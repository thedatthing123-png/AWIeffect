#include "OverlayCodec.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/mathematics.h>
#include <libavutil/mem.h>
#include <libswscale/swscale.h>

enum { IO_BYTES = 65536, MAX_PACKET = 8 * 1024 * 1024, MAX_FRAMES = 2400 };

/* The library checks pack membership. Match the originals by size, then check
   the actual container, single video stream, decoded format and frame count.
   Both ASF headers advertise double the measured presentation cadence. */
typedef struct {
    int64_t bytes;
    int width, height, frames;
    AVRational period;
    enum AVCodecID codec;
} Profile;

static const Profile originals[] = {
    {   1614506, 1280,  720,  150, {   1,    30 }, AV_CODEC_ID_VC1      },
    {  17786287, 1280,  720, 1551, {   1,    25 }, AV_CODEC_ID_VC1      },
    { 118203160, 1920, 1080,   19, {   1,    30 }, AV_CODEC_ID_RAWVIDEO },
    { 199074080, 1920, 1080,   32, {1001, 24000 }, AV_CODEC_ID_RAWVIDEO }
};

typedef struct {
    int fd, count, draining, failed;
    const Profile *profile;
    AVIOContext *io;
    AVFormatContext *format;
    AVCodecContext *codec;
    AVPacket *packet;
    AVFrame *frame;
    struct SwsContext *scale;
} Decoder;

static int local_read(void *opaque, uint8_t *data, int size) {
    Decoder *d = opaque;
    if (size <= 0 || size > MAX_PACKET) return AVERROR(EINVAL);
    ssize_t n;
    do { n = read(d->fd, data, (size_t)size); } while (n < 0 && errno == EINTR);
    return n < 0 ? AVERROR(errno) : n == 0 ? AVERROR_EOF : (int)n;
}

static int64_t local_seek(void *opaque, int64_t offset, int whence) {
    Decoder *d = opaque;
    whence &= ~AVSEEK_FORCE;
    if (whence == AVSEEK_SIZE) return d->profile->bytes;
    if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) return AVERROR(EINVAL);
    off_t result = lseek(d->fd, offset, whence);
    return result < 0 ? AVERROR(errno) : result;
}

static int deny_open(AVFormatContext *s, AVIOContext **pb, const char *url,
                     int flags, AVDictionary **options) {
    (void)s; (void)pb; (void)url; (void)flags; (void)options;
    return AVERROR(EACCES);
}

void awi_overlay_close(void *decoder) {
    Decoder *d = decoder;
    if (!d) return;
    sws_freeContext(d->scale);
    av_frame_free(&d->frame);
    av_packet_free(&d->packet);
    avcodec_free_context(&d->codec);
    avformat_close_input(&d->format);
    if (d->io) av_freep(&d->io->buffer);
    avio_context_free(&d->io);
    if (d->fd >= 0) close(d->fd);
    free(d);
}

void *awi_overlay_open(const char *path) {
    if (!path || path[0] != '/') return NULL;
    const char *ext = strrchr(path, '.');
    if (!ext || (strcasecmp(ext, ".avi") && strcasecmp(ext, ".wmv"))) return NULL;
    Decoder *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    struct stat st;
    if (d->fd < 0 || fstat(d->fd, &st) || !S_ISREG(st.st_mode) ||
        st.st_size <= 0 || st.st_size > 256 * 1024 * 1024) goto fail;
    for (size_t i = 0; i < sizeof(originals) / sizeof(originals[0]); ++i)
        if (st.st_size == originals[i].bytes) d->profile = &originals[i];
    const Profile *p = d->profile;
    if (!p || p->frames > MAX_FRAMES) goto fail;
    const int avi = p->codec == AV_CODEC_ID_RAWVIDEO;
    if (strcasecmp(ext, avi ? ".avi" : ".wmv")) goto fail;

    const AVInputFormat *input = av_find_input_format(avi ? "avi" : "asf");
    const AVCodec *codec = avcodec_find_decoder(p->codec);
    if (!input || !codec) goto fail;
    uint8_t *bytes = av_malloc(IO_BYTES);
    if (!bytes) goto fail;
    d->io = avio_alloc_context(bytes, IO_BYTES, 0, d, local_read, NULL, local_seek);
    if (!d->io) { av_free(bytes); goto fail; }
    d->format = avformat_alloc_context();
    if (!d->format) goto fail;
    d->format->pb = d->io;
    d->format->flags |= AVFMT_FLAG_CUSTOM_IO;
    d->format->io_open = deny_open;
    d->format->max_streams = 1;
    d->format->max_index_size = 1024 * 1024;
    /* These headers carry the stream parameters. Skip find_stream_info's
       speculative decoder and packet cache so our limits apply from frame 0. */
    if (avformat_open_input(&d->format, NULL, input, NULL) < 0 ||
        d->format->nb_streams != 1) goto fail;
    AVStream *stream = d->format->streams[0];
    const AVCodecParameters *par = stream->codecpar;
    if (par->codec_type != AVMEDIA_TYPE_VIDEO || par->codec_id != p->codec ||
        par->width != p->width || par->height != p->height ||
        par->extradata_size < 0 || par->extradata_size > IO_BYTES ||
        (avi && par->bits_per_coded_sample != 24)) goto fail;

    d->codec = avcodec_alloc_context3(codec);
    d->packet = av_packet_alloc();
    d->frame = av_frame_alloc();
    if (!d->codec || !d->packet || !d->frame ||
        avcodec_parameters_to_context(d->codec, par) < 0) goto fail;
    d->codec->thread_count = 1;
    d->codec->max_pixels = (int64_t)p->width * (p->height + 64);
    d->codec->pkt_timebase = stream->time_base;
    if (avcodec_open2(d->codec, codec, NULL) < 0) goto fail;
    return d;
fail:
    awi_overlay_close(d);
    return NULL;
}

int awi_overlay_width(void *decoder) {
    return decoder ? ((Decoder *)decoder)->profile->width : 0;
}

int awi_overlay_height(void *decoder) {
    return decoder ? ((Decoder *)decoder)->profile->height : 0;
}

int64_t awi_overlay_frame_us(void *decoder) {
    return decoder ? av_rescale_q(1, ((Decoder *)decoder)->profile->period, AV_TIME_BASE_Q) : 0;
}

static int receive_frame(Decoder *d) {
    for (;;) {
        int result = avcodec_receive_frame(d->codec, d->frame);
        if (result == 0) return 1;
        if (result == AVERROR_EOF)
            return d->draining && d->count == d->profile->frames ? 0 : -1;
        if (result != AVERROR(EAGAIN) || d->draining) return -1;
        result = av_read_frame(d->format, d->packet);
        if (result == AVERROR_EOF) {
            if (d->io->error < 0 && d->io->error != AVERROR_EOF) return -1;
            d->draining = 1;
            if (avcodec_send_packet(d->codec, NULL) < 0) return -1;
            continue;
        }
        if (result < 0) return -1;
        if (d->format->nb_streams != 1 || d->packet->stream_index != 0 ||
            d->packet->size <= 0 || d->packet->size > MAX_PACKET ||
            (d->packet->flags & AV_PKT_FLAG_CORRUPT)) result = -1;
        else result = avcodec_send_packet(d->codec, d->packet);
        av_packet_unref(d->packet);
        if (result < 0) return -1;
    }
}

static int copy_frame(Decoder *d, CVPixelBufferRef buffer) {
    AVFrame *f = d->frame;
    const Profile *p = d->profile;
    const int raw = p->codec == AV_CODEC_ID_RAWVIDEO;
    if (d->count >= p->frames || f->width != p->width || f->height != p->height ||
        f->format != (raw ? AV_PIX_FMT_BGR24 : AV_PIX_FMT_YUV420P) ||
        (f->flags & AV_FRAME_FLAG_CORRUPT)) return -1;
    if (!d->scale) {
        d->scale = sws_getContext(p->width, p->height, f->format, p->width, p->height,
                                  AV_PIX_FMT_BGRA, SWS_BILINEAR, NULL, NULL, NULL);
        if (!d->scale) return -1;
        if (!raw) {
            const int *matrix = sws_getCoefficients(f->colorspace == AVCOL_SPC_BT709
                                                   ? SWS_CS_ITU709 : SWS_CS_DEFAULT);
            if (sws_setColorspaceDetails(d->scale, matrix, f->color_range == AVCOL_RANGE_JPEG,
                                         matrix, 1, 0, 1 << 16, 1 << 16) < 0) return -1;
        }
    }
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) return -1;
    uint8_t *dst[4] = { CVPixelBufferGetBaseAddress(buffer) };
    size_t stride = CVPixelBufferGetBytesPerRow(buffer);
    int rows = -1;
    if (dst[0] && stride >= (size_t)p->width * 4 && stride <= INT_MAX &&
        CVPixelBufferGetDataSize(buffer) >= stride * (size_t)p->height) {
        int lines[4] = { (int)stride };
        rows = sws_scale(d->scale, (const uint8_t *const *)f->data, f->linesize,
                         0, p->height, dst, lines);
    }
    CVReturn unlocked = CVPixelBufferUnlockBaseAddress(buffer, 0);
    return rows == p->height && unlocked == kCVReturnSuccess ? 1 : -1;
}

int awi_overlay_next(void *decoder, CVPixelBufferRef buffer, int64_t *timestampUS) {
    Decoder *d = decoder;
    if (!d || d->failed || !buffer || !timestampUS ||
        CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA ||
        CVPixelBufferIsPlanar(buffer) ||
        CVPixelBufferGetWidth(buffer) != (size_t)d->profile->width ||
        CVPixelBufferGetHeight(buffer) != (size_t)d->profile->height) return -1;
    int result = receive_frame(d);
    if (result == 1) {
        result = copy_frame(d, buffer);
        av_frame_unref(d->frame);
        if (result == 1)
            *timestampUS = av_rescale_q(d->count++, d->profile->period, AV_TIME_BASE_Q);
    }
    if (result < 0) d->failed = 1;
    return result;
}
