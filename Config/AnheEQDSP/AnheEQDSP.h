#ifndef ANHE_EQ_DSP_H
#define ANHE_EQ_DSP_H
#include <stdint.h>

typedef struct AeqControl AeqControl;
typedef struct AeqProcessor AeqProcessor;
typedef struct { void *data; uint32_t channels; uint32_t bytes; } AeqBuffer;
enum { AEQ_FLOAT32 = 1, AEQ_FLOAT64 = 2, AEQ_INT16 = 3, AEQ_INT32 = 4 };
enum { AEQ_WAITING = 0, AEQ_PREPARED = 1, AEQ_PROCESSING = 2, AEQ_UNSUPPORTED = -1 };

AeqControl *aeq_control_create(void);
void aeq_control_release(AeqControl *control);
uint32_t aeq_control_set(AeqControl *control, int enabled, float preamp, const float *gains, uint32_t count);
AeqProcessor *aeq_processor_create(AeqControl *control);
void aeq_processor_release(AeqProcessor *processor);
void aeq_processor_prepare(AeqProcessor *processor, double sample_rate, uint32_t channels, int format);
void aeq_processor_reset(AeqProcessor *processor);
void aeq_processor_process(AeqProcessor *processor, AeqBuffer *buffers, uint32_t count, uint32_t frames);
int aeq_processor_status(AeqProcessor *processor);
uint32_t aeq_processor_version(AeqProcessor *processor);
/* 返回一个 +1 的 MTAudioProcessingTap；Swift 接收后转交 ARC，音频回调持有独立处理器引用。 */
void *aeq_create_audio_tap(AeqProcessor *processor, int32_t *status);
#endif
