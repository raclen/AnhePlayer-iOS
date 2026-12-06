#include "AnheEQDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define AEQ_BANDS 10
#define AEQ_CHANNELS 8
static const double frequencies[AEQ_BANDS] = {31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
typedef struct { uint32_t version; int enabled; float preamp, gains[AEQ_BANDS]; } AeqSettings;
typedef struct { double b0, b1, b2, a1, a2; } AeqFilter;
struct AeqControl {
    atomic_uint refs, sequence, enabled, preamp, gains[AEQ_BANDS];
};
struct AeqProcessor {
    atomic_uint refs, applied_version;
    atomic_int status;
    AeqControl *control;
    AeqSettings current, pending;
    int has_pending, format, flat;
    uint32_t channels;
    double rate, wet, ramp, gain;
    AeqFilter filters[AEQ_BANDS];
    double z1[AEQ_CHANNELS][AEQ_BANDS], z2[AEQ_CHANNELS][AEQ_BANDS];
};
static uint32_t float_bits(float value) { uint32_t bits; memcpy(&bits, &value, sizeof(bits)); return bits; }
static float bits_float(uint32_t bits) { float value; memcpy(&value, &bits, sizeof(value)); return value; }

AeqControl *aeq_control_create(void) {
    AeqControl *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    atomic_init(&c->refs, 1); atomic_init(&c->sequence, 0);
    atomic_init(&c->enabled, 0); atomic_init(&c->preamp, float_bits(0));
    for (int i = 0; i < AEQ_BANDS; i++) atomic_init(&c->gains[i], float_bits(0));
    if (!atomic_is_lock_free(&c->sequence) || !atomic_is_lock_free(&c->gains[0])) { free(c); return NULL; }
    return c;
}
void aeq_control_release(AeqControl *c) {
    if (c && atomic_fetch_sub_explicit(&c->refs, 1, memory_order_acq_rel) == 1) free(c);
}
uint32_t aeq_control_set(AeqControl *c, int enabled, float preamp, const float *gains, uint32_t count) {
    if (!c || !gains || count != AEQ_BANDS || !isfinite(preamp) || preamp < -24 || preamp > 0) return 0;
    for (int i = 0; i < AEQ_BANDS; i++) if (!isfinite(gains[i]) || fabsf(gains[i]) > 12) return 0;
    /* 仅主线程写入。读端最多尝试两次，不等待写端，不在渲染回调中加锁。 */
    atomic_fetch_add_explicit(&c->sequence, 1, memory_order_acq_rel);
    atomic_store_explicit(&c->enabled, enabled != 0, memory_order_relaxed);
    atomic_store_explicit(&c->preamp, float_bits(preamp), memory_order_relaxed);
    for (int i = 0; i < AEQ_BANDS; i++) atomic_store_explicit(&c->gains[i], float_bits(gains[i]), memory_order_relaxed);
    return atomic_fetch_add_explicit(&c->sequence, 1, memory_order_release) + 1;
}
static int read_settings(AeqControl *c, AeqSettings *s) {
    for (int attempt = 0; attempt < 2; attempt++) {
        unsigned first = atomic_load_explicit(&c->sequence, memory_order_acquire);
        if (first & 1) continue;
        s->enabled = atomic_load_explicit(&c->enabled, memory_order_relaxed);
        s->preamp = bits_float(atomic_load_explicit(&c->preamp, memory_order_relaxed));
        for (int i = 0; i < AEQ_BANDS; i++) s->gains[i] = bits_float(atomic_load_explicit(&c->gains[i], memory_order_relaxed));
        atomic_thread_fence(memory_order_acquire);
        unsigned last = atomic_load_explicit(&c->sequence, memory_order_acquire);
        if (first == last) { s->version = last; return 1; }
    }
    return 0;
}
AeqProcessor *aeq_processor_create(AeqControl *c) {
    if (!c) return NULL;
    AeqProcessor *p = calloc(1, sizeof(*p));
    if (!p) return NULL;
    atomic_init(&p->refs, 1); atomic_init(&p->status, AEQ_WAITING); atomic_init(&p->applied_version, 0);
    atomic_fetch_add_explicit(&c->refs, 1, memory_order_relaxed); p->control = c;
    return p;
}
void aeq_processor_release(AeqProcessor *p) {
    if (p && atomic_fetch_sub_explicit(&p->refs, 1, memory_order_acq_rel) == 1) { aeq_control_release(p->control); free(p); }
}
void aeq_processor_reset(AeqProcessor *p) {
    if (!p) return;
    memset(p->z1, 0, sizeof(p->z1)); memset(p->z2, 0, sizeof(p->z2)); p->wet = 0;
}
static void install_settings(AeqProcessor *p, AeqSettings s) {
    p->current = s; p->has_pending = 0; p->gain = pow(10, s.preamp / 20.0); p->flat = s.preamp == 0;
    aeq_processor_reset(p);
    for (int i = 0; i < AEQ_BANDS; i++) {
        AeqFilter *f = &p->filters[i]; *f = (AeqFilter){1, 0, 0, 0, 0};
        if (s.gains[i] != 0) p->flat = 0;
        if (s.gains[i] == 0 || frequencies[i] >= p->rate * 0.45) continue;
        double a = pow(10, s.gains[i] / 40.0), w = 6.283185307179586 * frequencies[i] / p->rate;
        double alpha = sin(w) / (2 * 1.4142135623730951), cosine = cos(w), a0 = 1 + alpha / a;
        *f = (AeqFilter){(1 + alpha * a) / a0, -2 * cosine / a0, (1 - alpha * a) / a0,
                        -2 * cosine / a0, (1 - alpha / a) / a0};
    }
    atomic_store_explicit(&p->applied_version, s.version, memory_order_release);
}
void aeq_processor_prepare(AeqProcessor *p, double rate, uint32_t channels, int format) {
    if (!p) return;
    if (!isfinite(rate) || rate < 8000 || rate > 384000 || channels == 0 || channels > AEQ_CHANNELS
        || format < AEQ_FLOAT32 || format > AEQ_INT32) {
        atomic_store(&p->status, AEQ_UNSUPPORTED); p->channels = 0; return;
    }
    p->rate = rate; p->channels = channels; p->format = format; p->ramp = 1.0 / (rate * 0.02);
    AeqSettings s = {0}; read_settings(p->control, &s); install_settings(p, s);
    atomic_store_explicit(&p->status, AEQ_PREPARED, memory_order_release);
}
static double load_sample(void *data, size_t index, int format) {
    switch (format) {
        case AEQ_FLOAT32: return ((float *)data)[index];
        case AEQ_FLOAT64: return ((double *)data)[index];
        case AEQ_INT16: return ((int16_t *)data)[index] / 32768.0;
        default: return ((int32_t *)data)[index] / 2147483648.0;
    }
}
static void store_sample(void *data, size_t index, int format, double value) {
    switch (format) {
        case AEQ_FLOAT32: ((float *)data)[index] = (float)value; break;
        case AEQ_FLOAT64: ((double *)data)[index] = value; break;
        case AEQ_INT16: ((int16_t *)data)[index] = (int16_t)lrint(fmin(32767, fmax(-32768, value * 32768))); break;
        default: ((int32_t *)data)[index] = (int32_t)llrint(fmin(2147483647, fmax(-2147483648.0, value * 2147483648.0))); break;
    }
}
void aeq_processor_process(AeqProcessor *p, AeqBuffer *buffers, uint32_t count, uint32_t frames) {
    if (!p || !buffers || !p->channels || count == 0 || count > AEQ_CHANNELS) return;
    uint32_t channels = 0, width = p->format == AEQ_FLOAT64 ? 8 : p->format == AEQ_INT16 ? 2 : 4;
    for (uint32_t b = 0; b < count; b++) {
        if (!buffers[b].data || !buffers[b].channels || buffers[b].channels > AEQ_CHANNELS
            || (uint64_t)frames * buffers[b].channels * width > buffers[b].bytes) return;
        channels += buffers[b].channels;
    }
    if (channels != p->channels) return;
    AeqSettings s;
    if (read_settings(p->control, &s) && s.version != p->current.version) { p->pending = s; p->has_pending = 1; }
    if (p->has_pending && p->wet <= 0) install_settings(p, p->pending);
    if (!p->current.enabled && !p->has_pending && p->wet <= 0) return;
    for (uint32_t frame = 0; frame < frames; frame++) {
        if (p->has_pending && p->wet <= 0) install_settings(p, p->pending);
        p->wet = p->has_pending || !p->current.enabled ? fmax(0, p->wet - p->ramp) : fmin(1, p->wet + p->ramp);
        uint32_t channel = 0;
        for (uint32_t b = 0; b < count; b++) for (uint32_t c = 0; c < buffers[b].channels; c++, channel++) {
            size_t index = (size_t)frame * buffers[b].channels + c;
            double input = load_sample(buffers[b].data, index, p->format);
            if (!isfinite(input)) { store_sample(buffers[b].data, index, p->format, 0); continue; }
            if (p->wet <= 0 || p->flat) continue;
            double output = input * p->gain;
            for (int i = 0; i < AEQ_BANDS; i++) {
                AeqFilter f = p->filters[i]; double result = f.b0 * output + p->z1[channel][i];
                p->z1[channel][i] = f.b1 * output - f.a1 * result + p->z2[channel][i];
                p->z2[channel][i] = f.b2 * output - f.a2 * result;
                if (fabs(p->z1[channel][i]) < 1e-20) p->z1[channel][i] = 0;
                if (fabs(p->z2[channel][i]) < 1e-20) p->z2[channel][i] = 0;
                output = result;
            }
            output = input + p->wet * (output - input);
            if (!isfinite(output)) { aeq_processor_reset(p); output = 0; }
            /* 峰值保护只作用于非平直音效，不改关闭状态或原声预设的数据。 */
            if (fabs(output) > 0.98) output = copysign(0.98 + 0.02 * tanh((fabs(output) - 0.98) / 0.02), output);
            store_sample(buffers[b].data, index, p->format, output);
        }
    }
    if (p->current.enabled && frames > 0) atomic_store_explicit(&p->status, AEQ_PROCESSING, memory_order_release);
}
int aeq_processor_status(AeqProcessor *p) { return p ? atomic_load_explicit(&p->status, memory_order_acquire) : AEQ_UNSUPPORTED; }
uint32_t aeq_processor_version(AeqProcessor *p) { return p ? atomic_load_explicit(&p->applied_version, memory_order_acquire) : 0; }

#ifdef __APPLE__
#include <MediaToolbox/MediaToolbox.h>
static void tap_init(MTAudioProcessingTapRef tap, void *info, void **storage) {
    (void)tap; AeqProcessor *p = info; atomic_fetch_add_explicit(&p->refs, 1, memory_order_relaxed); *storage = p;
}
static void tap_finalize(MTAudioProcessingTapRef tap) { aeq_processor_release(MTAudioProcessingTapGetStorage(tap)); }
static void tap_prepare(MTAudioProcessingTapRef tap, CMItemCount maximum, const AudioStreamBasicDescription *format) {
    (void)maximum; AeqProcessor *p = MTAudioProcessingTapGetStorage(tap); int type = 0;
    if (format->mFormatID == kAudioFormatLinearPCM && !(format->mFormatFlags & kAudioFormatFlagIsBigEndian)) {
        if (format->mFormatFlags & kAudioFormatFlagIsFloat) type = format->mBitsPerChannel == 32 ? AEQ_FLOAT32 : format->mBitsPerChannel == 64 ? AEQ_FLOAT64 : 0;
        else if (format->mFormatFlags & kAudioFormatFlagIsSignedInteger) type = format->mBitsPerChannel == 16 ? AEQ_INT16 : format->mBitsPerChannel == 32 ? AEQ_INT32 : 0;
        uint32_t width = type == AEQ_FLOAT64 ? 8 : type == AEQ_INT16 ? 2 : 4;
        uint32_t packed_channels = format->mFormatFlags & kAudioFormatFlagIsNonInterleaved ? 1 : format->mChannelsPerFrame;
        if (format->mBytesPerFrame != width * packed_channels) type = 0;
    }
    aeq_processor_prepare(p, format->mSampleRate, format->mChannelsPerFrame, type);
}
static void tap_unprepare(MTAudioProcessingTapRef tap) { aeq_processor_reset(MTAudioProcessingTapGetStorage(tap)); }
static void tap_process(MTAudioProcessingTapRef tap, CMItemCount requested, MTAudioProcessingTapFlags flags,
                        AudioBufferList *audio, CMItemCount *provided, MTAudioProcessingTapFlags *output_flags) {
    (void)flags;
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, requested, audio, output_flags, NULL, provided);
    if (status != noErr) { *provided = 0; return; }
    AeqProcessor *p = MTAudioProcessingTapGetStorage(tap);
    if (*output_flags & kMTAudioProcessingTapFlag_StartOfStream) aeq_processor_reset(p);
    if (audio->mNumberBuffers > AEQ_CHANNELS || *provided <= 0 || (uint64_t)*provided > UINT32_MAX) return;
    AeqBuffer buffers[AEQ_CHANNELS];
    for (uint32_t i = 0; i < audio->mNumberBuffers; i++) buffers[i] = (AeqBuffer){audio->mBuffers[i].mData, audio->mBuffers[i].mNumberChannels, audio->mBuffers[i].mDataByteSize};
    aeq_processor_process(p, buffers, audio->mNumberBuffers, (uint32_t)*provided);
}
void *aeq_create_audio_tap(AeqProcessor *p, int32_t *status) {
    if (!p || !status) return NULL;
    MTAudioProcessingTapCallbacks callbacks = {kMTAudioProcessingTapCallbacksVersion_0, p, tap_init, tap_finalize, tap_prepare, tap_unprepare, tap_process};
    MTAudioProcessingTapRef tap = NULL;
    *status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
    return *status == noErr ? (void *)tap : NULL;
}
#else
void *aeq_create_audio_tap(AeqProcessor *p, int32_t *status) { (void)p; if (status) *status = -1; return NULL; }
#endif
