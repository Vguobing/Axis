#ifndef AXIS_LOCAL_CHAT_XPC_TRANSPORT_H
#define AXIS_LOCAL_CHAT_XPC_TRANSPORT_H
// Source-only private XPC boundary. No production identity/activation,
// service registration, authority, model, file receipt, or user DB access.
#include <xpc/xpc.h>
#include <Security/Security.h>
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <string.h>
#include "local_chat_contract.h"

struct axis_xpc_pin { char team[11], identifier[161], cdhash[41]; };
struct axis_xpc_manifest { struct axis_xpc_pin helper, receiver; char digest[65]; };

static inline bool axis_xpc_hex(const char *p,size_t n){
    if(!p||n>64||strnlen(p,n+1)!=n)return false;
    for(size_t i=0;i<n;i++)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='a'&&p[i]<='f')))return false;
    return true;
}
static inline bool axis_xpc_pin_valid(const struct axis_xpc_pin *p){
    if(!p||!memchr(p->team,0,sizeof(p->team))||!memchr(p->identifier,0,sizeof(p->identifier))||
       !memchr(p->cdhash,0,sizeof(p->cdhash))||strlen(p->team)!=10||!axis_xpc_hex(p->cdhash,40))return false;
    for(size_t i=0;i<10;i++)if(!((p->team[i]>='A'&&p->team[i]<='Z')||(p->team[i]>='0'&&p->team[i]<='9')))return false;
    size_t n=strlen(p->identifier);if(n<3||p->identifier[0]=='.'||p->identifier[n-1]=='.')return false;
    bool dot=false;
    for(size_t i=0;i<n;i++){
        char c=p->identifier[i];if(c=='.'){if(i&&p->identifier[i-1]=='.')return false;dot=true;}
        else if(!((c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9')||c=='-'))return false;
    }
    return dot;
}
static inline bool axis_xpc_requirement(const struct axis_xpc_pin *p,char out[512]){
    if(!out)return false;out[0]=0;if(!axis_xpc_pin_valid(p))return false;
    int n=snprintf(out,512,"anchor apple generic and identifier \"%s\" and certificate leaf[subject.OU] = \"%s\" and cdhash H\"%s\" and entitlement[\"com.apple.security.get-task-allow\"] absent",
      p->identifier,p->team,p->cdhash);
    return n>0&&n<512;
}
static inline bool axis_xpc_manifest_valid(const struct axis_xpc_manifest *m){
    return m&&memchr(m->digest,0,sizeof(m->digest))&&axis_xpc_hex(m->digest,64)&&
      axis_xpc_pin_valid(&m->helper)&&axis_xpc_pin_valid(&m->receiver)&&
      !strcmp(m->helper.team,m->receiver.team)&&strcmp(m->helper.identifier,m->receiver.identifier)&&
      strcmp(m->helper.cdhash,m->receiver.cdhash);
}
// The trusted loader is deliberately unavailable. A detached authenticated
// manifest is needed to avoid mutually embedded circular CDHash dependencies.
// Never substitute argv/env, generic Team, unsigned config, file or PID proof.
static inline bool axis_xpc_load_sealed_manifest(struct axis_xpc_manifest *m){
    if(m)axis_chat_zero(m,sizeof(*m)); return false;
}
static inline bool axis_xpc_check_self(const char *requirement){
    if(!requirement)return false;
    CFStringRef str=CFStringCreateWithCString(NULL,requirement,kCFStringEncodingASCII);
    if(!str)return false;
    SecRequirementRef req=NULL;SecCodeRef self=NULL;
    OSStatus r=SecRequirementCreateWithString(str,kSecCSDefaultFlags,&req);CFRelease(str);
    if(r!=errSecSuccess||!req){if(req)CFRelease(req);return false;}
    r=SecCodeCopySelf(kSecCSDefaultFlags,&self);
    bool valid=r==errSecSuccess&&self&&SecCodeCheckValidity(self,kSecCSDefaultFlags,req)==errSecSuccess;
    if(self)CFRelease(self);CFRelease(req);return valid;
}
// Call solely on a newly created inactive client connection, listener, or
// newly accepted inactive peer connection; never re-arm. If false caller
// must cancel, not activate. All received messages are OS checked; failures
// (including XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT) invalidate that lease.
// No public API accepts runtime identity parameters. Both sides reverse pins.
static inline bool axis_xpc_arm_inactive(xpc_connection_t connection,bool receiver,const char *manifestDigest){
    struct axis_xpc_manifest m;
    if(!connection||!axis_xpc_hex(manifestDigest,64)||!axis_xpc_load_sealed_manifest(&m)||!axis_xpc_manifest_valid(&m)||
      strcmp(manifestDigest,m.digest))return false;
    char own[512],peer[512];
    if(!axis_xpc_requirement(receiver?&m.receiver:&m.helper,own)||
       !axis_xpc_requirement(receiver?&m.helper:&m.receiver,peer)||!axis_xpc_check_self(own))return false;
    return xpc_connection_set_peer_code_signing_requirement(connection,peer)==0;
}

enum axis_xpc_kind { AXIS_XPC_CHALLENGE=1,AXIS_XPC_ACK,AXIS_XPC_READY,AXIS_XPC_DISPATCH,AXIS_XPC_RESULT };
struct axis_xpc_scope { char nonce[65],binding[65],manifest[65],input[65]; };
struct axis_xpc_flow {
    struct axis_xpc_scope scope;
    unsigned step; bool closed,receiver;
    // The trusted owner must use a serial queue, persist burn before DISPATCH,
    // consume one connection only, and apply its own monotonic deadline.
};
static inline bool axis_xpc_scope_valid(const struct axis_xpc_scope *s){
    return s&&memchr(s->nonce,0,65)&&memchr(s->binding,0,65)&&memchr(s->manifest,0,65)&&memchr(s->input,0,65)&&
      axis_xpc_hex(s->nonce,64)&&axis_xpc_hex(s->binding,64)&&axis_xpc_hex(s->manifest,64)&&axis_xpc_hex(s->input,64);
}
static inline bool axis_xpc_hash_equal(const void *p,size_t n,const char *hex){
    if(!p||!n||n>AXIS_CHAT_OUTPUT_BYTES||!axis_xpc_hex(hex,64))return false;
    unsigned char d[32];if(!CC_SHA256(p,(CC_LONG)n,d))return false;
    const char a[]="0123456789abcdef";unsigned diff=0;
    for(size_t i=0;i<32;i++){diff|=(unsigned)(hex[2*i]^a[d[i]>>4]);diff|=(unsigned)(hex[2*i+1]^a[d[i]&15]);}
    return diff==0;
}
static inline const char *axis_xpc_string(xpc_object_t d,const char *k){
    xpc_object_t v=xpc_dictionary_get_value(d,k);return v&&xpc_get_type(v)==XPC_TYPE_STRING&&xpc_string_get_length(v)==64?xpc_string_get_string_ptr(v):NULL;
}
static inline bool axis_xpc_str_eq(xpc_object_t d,const char *k,const char *value){
    const char *actual=axis_xpc_string(d,k);return actual&&axis_xpc_hex(value,64)&&memcmp(actual,value,64)==0;
}
static inline bool axis_xpc_uint(xpc_object_t d,const char *k,uint64_t *n){
    xpc_object_t v=xpc_dictionary_get_value(d,k);if(!v||xpc_get_type(v)!=XPC_TYPE_UINT64)return false;*n=xpc_uint64_get_value(v);return true;
}
// Exact dictionaries only; base seven keys, dispatch adds data, result adds
// data, output digest, UTF16 count, generated count and terminal. No generic
// object, options, fd, path, commands, token, or receipt-file fields.
static inline bool axis_xpc_wire_valid(xpc_object_t msg,const struct axis_xpc_scope *s,unsigned kind){
    if(!msg||xpc_get_type(msg)!=XPC_TYPE_DICTIONARY||!axis_xpc_scope_valid(s)||kind<1||kind>5)return false;
    size_t expected=kind==AXIS_XPC_DISPATCH?8:kind==AXIS_XPC_RESULT?12:7;
    uint64_t version,k;
    if(xpc_dictionary_get_count(msg)!=expected||!axis_xpc_uint(msg,"version",&version)||version!=1||
      !axis_xpc_uint(msg,"kind",&k)||k!=kind||!axis_xpc_str_eq(msg,"nonce",s->nonce)||
      !axis_xpc_str_eq(msg,"binding",s->binding)||!axis_xpc_str_eq(msg,"manifest",s->manifest)||
      !axis_xpc_str_eq(msg,"input",s->input)||!axis_xpc_str_eq(msg,"model",AXIS_CHAT_MODEL_SHA256))return false;
    if(kind!=AXIS_XPC_DISPATCH&&kind!=AXIS_XPC_RESULT)return true;
    xpc_object_t data=xpc_dictionary_get_value(msg,"data");if(!data||xpc_get_type(data)!=XPC_TYPE_DATA)return false;
    size_t n=xpc_data_get_length(data);const unsigned char *bytes=xpc_data_get_bytes_ptr(data);
    if(kind==AXIS_XPC_DISPATCH){
        struct axis_chat_request r={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=bytes,.prompt_bytes=n};
        memcpy(r.model_digest,AXIS_CHAT_MODEL_SHA256,65);memcpy(r.input_digest,s->input,65);
        return axis_chat_validate_request(&r)&&axis_xpc_hash_equal(bytes,n,s->input);
    }
    uint64_t generated,units,end;
    if(!n||n>AXIS_CHAT_OUTPUT_BYTES||!axis_xpc_uint(msg,"generated",&generated)||!generated||generated>AXIS_CHAT_GENERATION||
       !axis_xpc_uint(msg,"units",&units)||!units||units>AXIS_CHAT_OUTPUT_UTF16||
       !axis_xpc_uint(msg,"end",&end)||(end!=AXIS_CHAT_EOG&&end!=AXIS_CHAT_LENGTH)||
       !axis_xpc_hash_equal(bytes,n,axis_xpc_string(msg,"digest")))return false;
    struct axis_chat_result r={.generated=(unsigned)generated,.output_bytes=n};
    memcpy(r.output,bytes,n);bool ok=axis_chat_result_finish(&r,end==AXIS_CHAT_EOG)&&r.output_utf16==units;
    axis_chat_result_reset(&r);return ok;
}
// Source-only state validator, not an authorization capability. In actual
// signed harness the receive path must be solely the OS-checked event handler;
// a caller-provided dictionary or a successful validator is not provenance.
static inline bool axis_xpc_flow_step(struct axis_xpc_flow *f,xpc_object_t msg,bool inbound){
    if(!f||f->closed)return false;
    unsigned next=f->step+1;
    bool fromReceiver=next==AXIS_XPC_CHALLENGE||next==AXIS_XPC_DISPATCH;
    if(next>AXIS_XPC_RESULT||((fromReceiver!=f->receiver)!=inbound)||!axis_xpc_wire_valid(msg,&f->scope,next)){
        f->closed=true;return false;
    }
    f->step=next;if(next==AXIS_XPC_RESULT)f->closed=true;return true;
}
static inline void axis_xpc_flow_invalidate(struct axis_xpc_flow *f){if(f)f->closed=true;}
#endif
