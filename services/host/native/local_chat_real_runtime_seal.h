#ifndef AXIS_REAL_RUNTIME_SEAL_H
#define AXIS_REAL_RUNTIME_SEAL_H
// Strict public resource-seal format. Trust is only the running bundle's
// strict Apple resource seal, pinned by the detached publisher manifest, plus
// exact per-artifact OS identity and byte digest. This parser alone is data.
#include "local_chat_xpc_transport.h"
#define AXIS_RUNTIME_ARTIFACTS 6
#define AXIS_RUNTIME_SEAL_MAX 2048
#define AXIS_RUNTIME_SEAL_REL "Resources/axis-real-runtime-seal-v1.txt"
static const char *const axis_runtime_relative[AXIS_RUNTIME_ARTIFACTS]={
 "Frameworks/libAxisLocalLightInference.dylib","Frameworks/libllama.1.dylib","Frameworks/libggml.1.dylib","Frameworks/libggml-base.1.dylib","Frameworks/libomp.dylib","Resources/CPU/libggml-cpu-apple_m1.so"};
static const char *const axis_runtime_identity[AXIS_RUNTIME_ARTIFACTS]={
 "com.axis.local.chatRealPreview.guided.resource.runtime.inference","com.axis.local.chatRealPreview.guided.resource.runtime.llama","com.axis.local.chatRealPreview.guided.resource.runtime.ggml","com.axis.local.chatRealPreview.guided.resource.runtime.ggml-base","com.axis.local.chatRealPreview.guided.resource.runtime.omp","com.axis.local.chatRealPreview.guided.resource.runtime.cpu"};
struct axis_runtime_seal_entry {char cdhash[41],sha256[65];};
static inline bool axis_runtime_manifest_parse(const unsigned char *data,size_t n,struct axis_runtime_seal_entry out[AXIS_RUNTIME_ARTIFACTS]){
    if(!data||!out||n>AXIS_RUNTIME_SEAL_MAX)return false;
    memset(out,0,sizeof(*out)*AXIS_RUNTIME_ARTIFACTS);const char prefix[]="axis/native-local-chat-real-runtime-seal/v1\n";size_t at=sizeof(prefix)-1;
    if(n<at||memcmp(data,prefix,at))return false;
    for(size_t i=0;i<AXIS_RUNTIME_ARTIFACTS;i++){
        size_t pathlen=strlen(axis_runtime_relative[i]),idlen=strlen(axis_runtime_identity[i]),row=pathlen+1+idlen+1+40+1+64+1;
        if(at>n||row>n-at||memcmp(data+at,axis_runtime_relative[i],pathlen)||data[at+pathlen]!=' ')return false;
        at+=pathlen+1;if(memcmp(data+at,axis_runtime_identity[i],idlen)||data[at+idlen]!=' ')return false;at+=idlen+1;
        memcpy(out[i].cdhash,data+at,40);at+=40;if(data[at++]!=' '||!axis_xpc_hex(out[i].cdhash,40))return false;
        memcpy(out[i].sha256,data+at,64);at+=64;if(data[at++]!='\n'||!axis_xpc_hex(out[i].sha256,64))return false;
    }
    return at==n;
}
// Shared pure review comparison for immutable, exact UTF8 confirmation.
static inline bool axis_real_review_match(const void *reviewed,size_t rn,const char *digest,const void *actual,size_t an){
    return reviewed&&actual&&rn>0&&rn<=AXIS_CHAT_PROMPT_BYTES&&rn==an&&!memcmp(reviewed,actual,rn)&&axis_xpc_hash_equal(actual,an,digest);
}
#endif
