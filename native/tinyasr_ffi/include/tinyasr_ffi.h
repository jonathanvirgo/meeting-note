#ifndef TINYASR_FFI_H
#define TINYASR_FFI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FfiModels FfiModels;
typedef struct FfiFileJob FfiFileJob;

uint32_t ta_version(void);

FfiModels *ta_models_load(
    const char *asr_path,
    const char *vad_path,
    const char *para_path,
    uint32_t threads,
    char *err,
    size_t err_len
);
void ta_models_free(FfiModels *m);
char *ta_models_langs(const FfiModels *m);
void ta_string_free(char *s);

FfiFileJob *ta_file_new(
    const FfiModels *m,
    const char *lang,
    uint32_t beam,
    char *err,
    size_t err_len
);
void ta_file_set_context(
    FfiFileJob *job,
    const char *title,
    const char *description,
    const char *caption,
    float score
);
void ta_file_set_enhance(FfiFileJob *job, int32_t enabled);
void ta_file_push_f32(FfiFileJob *job, const float *pcm, size_t n_samples);
void ta_file_push_pcm16(FfiFileJob *job, const int16_t *pcm, size_t n_samples);
int32_t ta_file_push_wav_file(
    FfiFileJob *job,
    const char *wav_path,
    char *err,
    size_t err_len
);
void ta_file_finish(FfiFileJob *job);
const char *ta_file_next(FfiFileJob *job);
float ta_file_progress(const FfiFileJob *job);
float ta_file_position(const FfiFileJob *job);
void ta_file_free(FfiFileJob *job);

typedef struct FfiLid FfiLid;

FfiLid *ta_lid_load(
    const char *lid_path,
    const char *vad_path,
    uint32_t threads,
    char *err,
    size_t err_len
);
int32_t ta_lid_detect_f32(
    const FfiLid *lid,
    const float *pcm,
    size_t n_samples,
    const char *candidates,
    char *lang_out,
    size_t lang_out_len,
    float *prob_out
);
void ta_lid_free(FfiLid *lid);

#ifdef __cplusplus
}
#endif

#endif /* TINYASR_FFI_H */
