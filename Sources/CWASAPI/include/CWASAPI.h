#ifndef SAVAGE_CWASAPI_H
#define SAVAGE_CWASAPI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SavageWASAPI SavageWASAPI;

typedef uint32_t (*SavageWASAPIRender)(void *context, float *samples, uint32_t frames);
typedef void (*SavageWASAPIRelease)(void *context);

typedef enum SavageWASAPIFinish {
    SavageWASAPINotFinished = 0,
    SavageWASAPISourceFinished = 1,
    SavageWASAPIStopped = 2,
    SavageWASAPIFailed = 3
} SavageWASAPIFinish;

// Bei erfolgreicher Erstellung übernimmt der Worker den Kontext bis zum
// letzten Renderaufruf. Bei NULL verbleibt der Kontext beim Aufrufer.
SavageWASAPI *savage_wasapi_create(uint32_t rate, uint16_t channels,
                                 SavageWASAPIRender render, void *context,
                                 SavageWASAPIRelease release, int32_t *error);
int32_t savage_wasapi_wait_start(SavageWASAPI *sink);
int32_t savage_wasapi_is_running(const SavageWASAPI *sink);
void savage_wasapi_set_paused(SavageWASAPI *sink, int32_t paused);
void savage_wasapi_stop(SavageWASAPI *sink);
SavageWASAPIFinish savage_wasapi_wait(SavageWASAPI *sink, int32_t *error);
void savage_wasapi_destroy(SavageWASAPI *sink);

uint32_t savage_wasapi_mix_rate(void);
int32_t savage_wasapi_is_unsupported_format(int32_t error);

#ifdef __cplusplus
}
#endif

#endif
