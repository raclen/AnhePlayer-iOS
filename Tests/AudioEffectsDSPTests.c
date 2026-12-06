#include "AnheEQDSP.h"
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { frames = 48000 };
static void wave(float *data, int channels) {
    for (int i = 0; i < frames; i++) for (int c = 0; c < channels; c++)
        data[i * channels + c] = c == 0 ? (float)(0.1 * sin(6.283185307179586 * 1000 * i / 48000.0)) : 0;
}
static void render(AeqProcessor *processor, float *data, int channels) {
    for (int i = 0; i < frames; i += 128) {
        uint32_t count = (uint32_t)(frames - i < 128 ? frames - i : 128);
        AeqBuffer buffer = {data + i * channels, (uint32_t)channels, count * (uint32_t)channels * sizeof(float)};
        aeq_processor_process(processor, &buffer, 1, count);
    }
}
static double energy(float *data, int channels, int channel) {
    double value = 0;
    for (int i = frames / 2; i < frames; i++) value += data[i * channels + channel] * data[i * channels + channel];
    return sqrt(value / (frames / 2));
}
static void *change_settings(void *value) {
    AeqControl *control = value;
    float gains[10];
    for (int i = 0; i < 20000; i++) {
        for (int band = 0; band < 10; band++) gains[band] = (i & 1) ? 3 : -3;
        assert(aeq_control_set(control, 1, -6, gains, 10));
    }
    return NULL;
}
int main(void) {
    AeqControl *control = aeq_control_create(); assert(control);
    AeqProcessor *processor = aeq_processor_create(control); assert(processor);
    float gains[10] = {0}, *original = calloc(frames * 2, sizeof(float)), *data = calloc(frames * 2, sizeof(float));
    assert(original && data);
    wave(original, 2); memcpy(data, original, frames * 2 * sizeof(float));
    aeq_processor_prepare(processor, 48000, 2, AEQ_FLOAT32);
    render(processor, data, 2);
    assert(memcmp(original, data, frames * 2 * sizeof(float)) == 0);
    assert(aeq_processor_status(processor) == AEQ_PREPARED);
    assert(aeq_control_set(control, 1, 0, gains, 10));
    render(processor, data, 2);
    assert(memcmp(original, data, frames * 2 * sizeof(float)) == 0);
    assert(aeq_processor_status(processor) == AEQ_PROCESSING);

    gains[5] = 6;
    uint32_t version = aeq_control_set(control, 1, 0, gains, 10); assert(version);
    wave(data, 2); render(processor, data, 2);
    double ratio = energy(data, 2, 0) / energy(original, 2, 0);
    assert(ratio > 1.98 && ratio < 2.01 && energy(data, 2, 1) == 0);
    assert(aeq_processor_version(processor) == version);

    gains[5] = -6; assert(aeq_control_set(control, 1, 0, gains, 10));
    wave(data, 2); render(processor, data, 2);
    ratio = energy(data, 2, 0) / energy(original, 2, 0);
    assert(ratio > 0.49 && ratio < 0.52);
    gains[5] = 0; assert(aeq_control_set(control, 1, -6, gains, 10));
    wave(data, 2); render(processor, data, 2);
    ratio = energy(data, 2, 0) / energy(original, 2, 0);
    assert(ratio > 0.49 && ratio < 0.52);

    assert(aeq_control_set(control, 0, -6, gains, 10));
    wave(data, 2); render(processor, data, 2);
    wave(data, 2); render(processor, data, 2);
    assert(memcmp(original, data, frames * 2 * sizeof(float)) == 0);

    gains[5] = 12; assert(aeq_control_set(control, 1, 0, gains, 10));
    wave(data, 2);
    for (int i = 0; i < frames * 2; i++) data[i] *= 9;
    render(processor, data, 2);
    for (int i = 0; i < frames * 2; i++) assert(isfinite(data[i]) && fabsf(data[i]) <= 1);
    gains[5] = NAN; assert(aeq_control_set(control, 1, 0, gains, 10) == 0);
    gains[5] = 0; assert(aeq_control_set(control, 1, INFINITY, gains, 10) == 0);
    assert(aeq_control_set(control, 1, 0, gains, 9) == 0);
    assert(aeq_control_set(control, 1, 0, gains, 10));
    aeq_processor_prepare(processor, 48000, 9, AEQ_FLOAT32);
    assert(aeq_processor_status(processor) == AEQ_UNSUPPORTED);
    wave(data, 2); render(processor, data, 2);
    assert(memcmp(original, data, frames * 2 * sizeof(float)) == 0);

    aeq_processor_prepare(processor, 48000, 2, AEQ_FLOAT32);
    float left[1024], right[1024];
    for (int i = 0; i < 1024; i++) { left[i] = 0.25f; right[i] = 0; }
    AeqBuffer planar[2] = {{left, 1, sizeof(left)}, {right, 1, sizeof(right)}};
    aeq_processor_process(processor, planar, 2, 1024);
    for (int i = 0; i < 1024; i++) assert(left[i] == 0.25f && right[i] == 0);
    AeqBuffer short_buffer = {left, 1, sizeof(float)};
    aeq_processor_process(processor, &short_buffer, 1, 1024);
    assert(left[0] == 0.25f && left[1023] == 0.25f);

    int16_t integers[1024]; for (int i = 0; i < 1024; i++) integers[i] = (int16_t)(i - 512);
    int16_t copy[1024]; memcpy(copy, integers, sizeof(copy));
    aeq_processor_prepare(processor, 44100, 1, AEQ_INT16);
    AeqBuffer integer_buffer = {integers, 1, sizeof(integers)};
    aeq_processor_process(processor, &integer_buffer, 1, 1024);
    assert(memcmp(copy, integers, sizeof(copy)) == 0);
    double doubles[1024]; for (int i = 0; i < 1024; i++) doubles[i] = 0.125;
    aeq_processor_prepare(processor, 8000, 1, AEQ_FLOAT64);
    AeqBuffer double_buffer = {doubles, 1, sizeof(doubles)};
    aeq_processor_process(processor, &double_buffer, 1, 1024);
    assert(doubles[0] == 0.125 && doubles[1023] == 0.125);
    int32_t wide[1024]; for (int i = 0; i < 1024; i++) wide[i] = (int32_t)(i - 512) * 1000000;
    int32_t wide_copy[1024]; memcpy(wide_copy, wide, sizeof(wide));
    aeq_processor_prepare(processor, 96000, 1, AEQ_INT32);
    AeqBuffer wide_buffer = {wide, 1, sizeof(wide)};
    aeq_processor_process(processor, &wide_buffer, 1, 1024);
    assert(memcmp(wide_copy, wide, sizeof(wide)) == 0);
    aeq_processor_prepare(processor, 48000, 2, AEQ_FLOAT32);
    pthread_t writer;
    assert(pthread_create(&writer, NULL, change_settings, control) == 0);
    wave(data, 2); render(processor, data, 2);
    assert(pthread_join(writer, NULL) == 0);
    wave(data, 2); render(processor, data, 2);
    for (int i = 0; i < frames * 2; i++) assert(isfinite(data[i]) && fabsf(data[i]) <= 1);
    aeq_processor_reset(processor);

    free(original); free(data);
    aeq_control_release(control); /* 处理器持有独立引用，控制器先释放也应安全。 */
    aeq_processor_release(processor);
    puts("音效 DSP：增益频响、预增益、旁路、声道隔离、平面/交错 PCM、峰值和边界检查通过");
    return 0;
}
