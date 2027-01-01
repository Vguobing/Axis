#ifndef AXIS_LOCAL_CHAT_INFERENCE_H
#define AXIS_LOCAL_CHAT_INFERENCE_H
#include "local_chat_contract.h"
#include <sys/stat.h>
// Dedicated, separately signed and sandboxed helper ONLY. Caller must own
// explicit one-turn approval + verified runtime manifest, selected read-only
// FD, independently confirmed isolation probes/receiver grant, and arm
// process-local hard CPU/wall alarm before calling. Guard must bind exact
// scope/request/input digest and fresh receiver lease, never renderer bool.
// Fixed CPU resource derived from this helper's own authenticated bundle;
// input/model/backend paths are not caller-selectable. One call per process.
// On failure result contains zero bytes and UNKNOWN; no auto retry.
// Runtime verifier is the signed native helper's exact sealed resource graph
// gate. It must independently check the fixed plugin path and live lease;
// it is called around every CPU backend load/init window and final result.
enum axis_chat_runtime_stage { AXIS_CHAT_BEFORE_PLUGIN=1,AXIS_CHAT_AFTER_PLUGIN,AXIS_CHAT_BEFORE_BACKEND,AXIS_CHAT_AFTER_BACKEND,AXIS_CHAT_BEFORE_RESULT };
typedef bool (*axis_chat_runtime_verifier)(void *,const char *,enum axis_chat_runtime_stage);
bool axis_run_local_chat_fd_verified(int fd,const struct stat *expected,const struct axis_chat_request *request,
    bool (*current_authority)(void *),void *authority_context,axis_chat_runtime_verifier verify_runtime,void *runtime_context,struct axis_chat_result *result);
// Legacy candidate symbol is retained only for source/binary compatibility;
// it has no signed runtime graph verifier and is deliberately unavailable.
bool axis_run_local_chat_fd(int fd,const struct stat *expected,const struct axis_chat_request *request,
    bool (*current_authority)(void *),void *authority_context,struct axis_chat_result *result);
#endif
