#ifndef AXIS_LOCAL_CHAT_REAL_WIRE_H
#define AXIS_LOCAL_CHAT_REAL_WIRE_H
#include "local_chat_xpc_transport.h"
#include "local_chat_guided_state.h"
#include <time.h>
// Strict monotonic deadline, never merely dispatch_after queue ordering.
static inline uint64_t axis_real_monotonic_ns(void){struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t)||t.tv_sec<0||t.tv_nsec<0||t.tv_nsec>=1000000000L||(uint64_t)t.tv_sec>UINT64_MAX/1000000000ULL)return 0;return (uint64_t)t.tv_sec*1000000000ULL+(uint64_t)t.tv_nsec;}
static inline bool axis_real_before_deadline(uint64_t now,uint64_t deadline){return now!=0&&deadline!=0&&now<deadline;}
// Real BEGIN carries the exact user-reviewed prompt only after the signed
// helper's own fixed-model picker, resource and isolation checks. Different
// identity/manifest domain; this pure validator is not an admission.
static inline bool axis_real_begin_valid(xpc_object_t d,const struct axis_xpc_manifest *m,const unsigned char **prompt,size_t *length,const char **input){
    uint64_t v,k;
    if(!m||!prompt||!length||!input||!d||xpc_get_type(d)!=XPC_TYPE_DICTIONARY||xpc_dictionary_get_count(d)!=6||
      !axis_xpc_uint(d,"version",&v)||v!=2||!axis_xpc_uint(d,"kind",&k)||k!=0||!axis_xpc_str_eq(d,"manifest",m->digest)||!axis_xpc_str_eq(d,"model",AXIS_CHAT_MODEL_SHA256))return false;
    xpc_object_t data=xpc_dictionary_get_value(d,"data");if(!data||xpc_get_type(data)!=XPC_TYPE_DATA)return false;
    const unsigned char *p=xpc_data_get_bytes_ptr(data);size_t n=xpc_data_get_length(data);const char *digest=axis_xpc_string(d,"input");
    if(!p||!digest||!axis_guided_prompt_in_scope(p,n)||!axis_xpc_hash_equal(p,n,digest))return false;
    struct axis_chat_request r={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=p,.prompt_bytes=n};
    memcpy(r.model_digest,AXIS_CHAT_MODEL_SHA256,65);memcpy(r.input_digest,digest,65);
    if(!axis_chat_validate_request(&r))return false;
    *prompt=p;*length=n;*input=digest;return true;
}
static inline xpc_object_t axis_real_base(const struct axis_xpc_scope *s,unsigned kind){
    xpc_object_t d=xpc_dictionary_create(NULL,NULL,0);xpc_dictionary_set_uint64(d,"version",1);xpc_dictionary_set_uint64(d,"kind",kind);
    xpc_dictionary_set_string(d,"nonce",s->nonce);xpc_dictionary_set_string(d,"binding",s->binding);xpc_dictionary_set_string(d,"manifest",s->manifest);xpc_dictionary_set_string(d,"input",s->input);xpc_dictionary_set_string(d,"model",AXIS_CHAT_MODEL_SHA256);return d;
}
static inline xpc_object_t axis_real_begin(const struct axis_xpc_manifest *m,const unsigned char *prompt,size_t n,const char *digest){
    xpc_object_t d=xpc_dictionary_create(NULL,NULL,0);xpc_dictionary_set_uint64(d,"version",2);xpc_dictionary_set_uint64(d,"kind",0);
    xpc_dictionary_set_string(d,"manifest",m->digest);xpc_dictionary_set_string(d,"model",AXIS_CHAT_MODEL_SHA256);xpc_dictionary_set_string(d,"input",digest);xpc_dictionary_set_data(d,"data",prompt,n);return d;
}
static inline bool axis_real_commit_valid(xpc_object_t d,const struct axis_xpc_scope *s,const char *resultDigest){
    uint64_t v,k;return d&&xpc_get_type(d)==XPC_TYPE_DICTIONARY&&xpc_dictionary_get_count(d)==8&&axis_xpc_uint(d,"version",&v)&&v==1&&axis_xpc_uint(d,"kind",&k)&&k==6&&
        axis_xpc_str_eq(d,"nonce",s->nonce)&&axis_xpc_str_eq(d,"binding",s->binding)&&axis_xpc_str_eq(d,"manifest",s->manifest)&&axis_xpc_str_eq(d,"input",s->input)&&axis_xpc_str_eq(d,"model",AXIS_CHAT_MODEL_SHA256)&&axis_xpc_str_eq(d,"digest",resultDigest);
}
#endif
