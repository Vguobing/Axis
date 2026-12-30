#ifndef AXIS_LOCAL_MODEL_INFERENCE_H
#define AXIS_LOCAL_MODEL_INFERENCE_H
#include "local_model_policy.h"
#include <sys/stat.h>
#include <stddef.h>
// No model file path accepted by inference. Only the previously and
// explicitly selected read-only descriptor, fixed digest, and bundled CPU
// backend are allowed. Result contains at most one bounded synthetic answer.
struct axis_model_result {
    char output[AXIS_OUTPUT_BYTES+1];
    int generated;
    size_t output_bytes;
    bool reached_eog;
    const char *reason;
};
bool axis_available_memory(uint64_t *total,uint64_t *available);
bool axis_hash_model_fd(int fd,const struct stat *expected);
bool axis_run_local_model_fd(int fd,const struct stat *expected,const char *cpu_backend,bool (*guard)(void),struct axis_model_result *result);
#endif
