#ifndef AXIS_LOCAL_MODEL_POLICY_H
#define AXIS_LOCAL_MODEL_POLICY_H
// One fixed existing public GGUF identity for the isolated QA experiment.
// No local/private path, mutable model tag lookup, credentials, or download.
#include <stdint.h>
#include <sys/stat.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
// Compile-time exact allowlist; one artifact per candidate, never runtime
// switching or lookup. Default existing 7B remains exactly unchanged.
#if defined(AXIS_LOCAL_MODEL_PROFILE_LIGHT) && AXIS_LOCAL_MODEL_PROFILE_LIGHT == 1
#define AXIS_MODEL_LABEL "Qwen2.5-Coder 0.5B Q4_K_M"
#define AXIS_MODEL_FILENAME "qwen2.5-coder-0.5b-instruct-q4_k_m.gguf"
#define AXIS_MODEL_BYTES UINT64_C(491400064)
#define AXIS_MODEL_SHA256 "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32"
#elif !defined(AXIS_LOCAL_MODEL_PROFILE_LIGHT)
#define AXIS_MODEL_LABEL "Qwen2.5-Coder 7B"
#define AXIS_MODEL_BYTES UINT64_C(4683074048)
#define AXIS_MODEL_SHA256 "60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463"
#define AXIS_MODEL_FILENAME "sha256-" AXIS_MODEL_SHA256
#else
#error Unsupported model profile
#endif
#define AXIS_GIB UINT64_C(1073741824)
#define AXIS_MODEL_WORKSPACE (AXIS_GIB + AXIS_GIB/2) // runtime + small context/batch
#define AXIS_OS_RESERVE (2*AXIS_GIB)
#define AXIS_REQUIRED_AVAILABLE (AXIS_MODEL_BYTES+AXIS_MODEL_WORKSPACE+AXIS_OS_RESERVE)
#define AXIS_CONTEXT_TOKENS 512
#define AXIS_GENERATION_TOKENS 32
#define AXIS_THREADS 2
#define AXIS_OUTPUT_BYTES 8192
#define AXIS_SYNTHETIC_PROMPT "Return only the integer: 17 + 25 = ?"
#define AXIS_QWEN_SYSTEM "You are Qwen, created by Alibaba Cloud. You are a helpful assistant."
// Exact public no-tools ChatML form, including the default system turn.
#define AXIS_QWEN_FORMATTED "<|im_start|>system\n" AXIS_QWEN_SYSTEM "<|im_end|>\n<|im_start|>user\n" AXIS_SYNTHETIC_PROMPT "<|im_end|>\n<|im_start|>assistant\n"
static inline bool axis_memory_gate(uint64_t total,uint64_t available){
    return total>=AXIS_REQUIRED_AVAILABLE && available<=total && available>=AXIS_REQUIRED_AVAILABLE;
}
static inline bool axis_model_stat_same(const struct stat *a,const struct stat *b){
    return a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_size==b->st_size&&
      a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink&&
      a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec&&a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec&&
      a->st_ctimespec.tv_sec==b->st_ctimespec.tv_sec&&a->st_ctimespec.tv_nsec==b->st_ctimespec.tv_nsec;
}
static inline bool axis_model_shape(const struct stat *s){
    return S_ISREG(s->st_mode)&&s->st_nlink==1&&s->st_size>=0&&(uint64_t)s->st_size==AXIS_MODEL_BYTES;
}
static inline bool axis_ascii_space(char c){
    return c==' '||c=='\t'||c=='\r'||c=='\n';
}
// Only a closed, coarse diagnostic category. Never emit actual output,
// arbitrary bytes, numerical values, substrings, or model-specific text.
static inline const char *axis_synthetic_answer_class(const char *bytes,size_t length,bool utf8){
    if(!bytes||length>AXIS_OUTPUT_BYTES)return "invalid";
    if(!utf8)return "invalid_utf8";
    size_t first=0,last=length;
    while(first<last&&axis_ascii_space(bytes[first]))first++;
    while(last>first&&axis_ascii_space(bytes[last-1]))last--;
    if(first==last)return "empty";
    if(last-first==2&&bytes[first]=='4'&&bytes[first+1]=='2')return "exact42";
    bool integer=true;size_t i=first;
    if(bytes[i]=='+'||bytes[i]=='-')i++;
    if(i==last)integer=false;
    for(;i<last;i++)if(bytes[i]<'0'||bytes[i]>'9')integer=false;
    if(integer)return "other_integer";
    for(i=first;i+1<last;i++)if(bytes[i]=='4'&&bytes[i+1]=='2')return "contains42";
    return "other";
}
static inline bool axis_synthetic_answer_pass(const char *bytes,size_t length,int generated,bool eog){
    if(!bytes||length>AXIS_OUTPUT_BYTES||generated<=0||generated>AXIS_GENERATION_TOKENS||!eog)return false;
    size_t first=0,last=length;
    while(first<last&&(bytes[first]==' '||bytes[first]=='\t'||bytes[first]=='\r'||bytes[first]=='\n'))first++;
    while(last>first&&(bytes[last-1]==' '||bytes[last-1]=='\t'||bytes[last-1]=='\r'||bytes[last-1]=='\n'))last--;
    return last-first==2&&bytes[first]=='4'&&bytes[first+1]=='2';
}
#endif
