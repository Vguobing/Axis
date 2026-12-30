#ifndef AXIS_LOCAL_CHAT_CONTRACT_H
#define AXIS_LOCAL_CHAT_CONTRACT_H
// Pure fixed-profile local-only single-turn contract. Not a dispatch permit.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#define AXIS_CHAT_PROFILE_LIGHT UINT32_C(1)
#define AXIS_CHAT_MODEL_BYTES UINT64_C(491400064)
#define AXIS_CHAT_MODEL_SHA256 "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32"
#define AXIS_CHAT_PROMPT_BYTES 1024
#define AXIS_CHAT_PROMPT_UTF16 512
#define AXIS_CHAT_PROMPT_TOKENS 256
#define AXIS_CHAT_CONTEXT 512
#define AXIS_CHAT_GENERATION 128
#define AXIS_CHAT_OUTPUT_BYTES 8192
#define AXIS_CHAT_OUTPUT_UTF16 2000
#define AXIS_CHAT_PREFIX "<|im_start|>system\nYou are Qwen, created by Alibaba Cloud. You are a helpful assistant.<|im_end|>\n<|im_start|>user\n"
#define AXIS_CHAT_SUFFIX "<|im_end|>\n<|im_start|>assistant\n"
struct axis_chat_request {
    uint32_t profile;
    uint64_t model_bytes;
    char model_digest[65], input_digest[65];
    const unsigned char *prompt;
    size_t prompt_bytes;
};
enum axis_chat_terminal { AXIS_CHAT_UNKNOWN=0, AXIS_CHAT_EOG=1, AXIS_CHAT_LENGTH=2 };
struct axis_chat_result {
    enum axis_chat_terminal terminal;
    unsigned generated;
    size_t output_bytes,output_utf16;
    unsigned char output[AXIS_CHAT_OUTPUT_BYTES+1];
    char output_digest[65]; // populated only by actual verified native runner
};
struct axis_chat_tokens { int32_t tokens[AXIS_CHAT_PROMPT_TOKENS];size_t count; };
typedef int32_t (*axis_chat_tokenizer)(void *,const unsigned char *,size_t,bool parse_special,int32_t *,size_t);
typedef bool (*axis_chat_token_is_reserved)(void *,int32_t);
void axis_chat_zero(void *,size_t);
bool axis_chat_validate_request(const struct axis_chat_request *);
bool axis_chat_prepare_tokens(const struct axis_chat_request *,axis_chat_tokenizer,axis_chat_token_is_reserved,void *,struct axis_chat_tokens *);
void axis_chat_result_reset(struct axis_chat_result *);
bool axis_chat_result_append(struct axis_chat_result *,const unsigned char *,size_t);
bool axis_chat_result_finish(struct axis_chat_result *,bool reached_eog);
#endif
