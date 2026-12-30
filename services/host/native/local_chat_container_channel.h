#ifndef AXIS_LOCAL_CHAT_CONTAINER_CHANNEL_H
#define AXIS_LOCAL_CHAT_CONTAINER_CHANNEL_H
// Dedicated local-only native chat wire, not the fixed42 QA wire. No network,
// generic path, logs, shell or renderer grant. Only a separately trusted
// signed receiver can verify authority; the current source ships no verifier.
#include "local_chat_contract.h"
#include <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <stdint.h>
#include <stdlib.h>

#define AXIS_CHAT_WIRE_PREFIX "AXIS_CONTAINER_LOCAL_CHAT_V1"
#define AXIS_CHAT_WIRE_DIR "axis-local-chat-receipts-v1"
#define AXIS_CHAT_WIRE_MAX (17000+1024)
#define AXIS_CHAT_CONTROL_MAX (2048+1024)
#define AXIS_CHAT_HEARTBEAT_TTL UINT64_C(4000)
#define AXIS_CHAT_RUN_TTL UINT64_C(135000)
#define AXIS_CHAT_REVIEW_TTL UINT64_C(300000)

struct axis_chat_scope {
    char nonce[65], binding[65], manifest[65], input[65];
};
struct axis_chat_lease { uint64_t issued, expires; };
typedef bool (*axis_chat_signature_verifier)(const unsigned char *,size_t,const unsigned char [64]);
static inline int axis_chat_hex_nibble(unsigned char c){
    if(c>='0'&&c<='9')return c-'0';
    if(c>='a'&&c<='f')return c-'a'+10;
    return -1;
}
static inline bool axis_chat_hex64_valid(const char *s){
    if(!s||strnlen(s,65)!=64)return false;
    for(size_t i=0;i<64;i++)if(axis_chat_hex_nibble((unsigned char)s[i])<0)return false;
    return true;
}
static inline bool axis_chat_scope_valid(const struct axis_chat_scope *s){
    return s&&axis_chat_hex64_valid(s->nonce)&&axis_chat_hex64_valid(s->binding)&&
      axis_chat_hex64_valid(s->manifest)&&axis_chat_hex64_valid(s->input);
}
static inline bool axis_chat_hex_decode(const char *s,size_t n,unsigned char *out,size_t capacity){
    if(!s||!out||!n||(n&1)||n/2>capacity)return false;
    for(size_t i=0;i<n/2;i++){int a=axis_chat_hex_nibble((unsigned char)s[2*i]),b=axis_chat_hex_nibble((unsigned char)s[2*i+1]);if(a<0||b<0){axis_chat_zero(out,capacity);return false;}out[i]=(unsigned char)((a<<4)|b);}
    return true;
}
static inline void axis_chat_hex_encode(const unsigned char *bytes,size_t n,char *out){
    const char alphabet[]="0123456789abcdef";
    for(size_t i=0;i<n;i++){out[2*i]=alphabet[bytes[i]>>4];out[2*i+1]=alphabet[bytes[i]&15];}
    out[2*n]=0;
}
static inline bool axis_chat_hash_bytes(const unsigned char *bytes,size_t n,char out[65]){
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if(!bytes||!n||n>AXIS_CHAT_OUTPUT_BYTES||!CC_SHA256(bytes,(CC_LONG)n,digest))return false;
    axis_chat_hex_encode(digest,sizeof(digest),out);axis_chat_zero(digest,sizeof(digest));return true;
}
static inline uint64_t axis_chat_clock_ms(clockid_t clock){
    struct timespec t;if(clock_gettime(clock,&t)!=0||t.tv_sec<0||t.tv_nsec<0)return 0;
    return (uint64_t)t.tv_sec*1000+(uint64_t)t.tv_nsec/1000000;
}
static inline bool axis_chat_private_directory(int fd){
    struct stat s;return fd>=0&&fstat(fd,&s)==0&&S_ISDIR(s.st_mode)&&s.st_uid==getuid()&&(s.st_mode&0777)==0700;
}
// Caller independently checks exact own App Sandbox Data home/bundle. No
// re-open/re-use of nonce directory, no pre-existing arbitrary file grant.
static inline int axis_chat_new_session(const char *ownHome,const struct axis_chat_scope *scope){
    if(!ownHome||!axis_chat_scope_valid(scope))return -1;
    int home=open(ownHome,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    struct stat s;
    if(home<0||fstat(home,&s)!=0||!S_ISDIR(s.st_mode)||s.st_uid!=getuid()||(s.st_mode&0022)){if(home>=0)close(home);return -1;}
    if(mkdirat(home,AXIS_CHAT_WIRE_DIR,0700)!=0&&errno!=EEXIST){close(home);return -1;}
    int base=openat(home,AXIS_CHAT_WIRE_DIR,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);close(home);
    if(!axis_chat_private_directory(base)){if(base>=0)close(base);return -1;}
    if(mkdirat(base,scope->nonce,0700)!=0){close(base);return -1;}
    int session=openat(base,scope->nonce,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);close(base);
    if(!axis_chat_private_directory(session)){if(session>=0)close(session);return -1;}
    return session;
}
static inline bool axis_chat_read_name(const char *n){
    return n&&(!strcmp(n,"grant.txt")||!strcmp(n,"input.txt")||!strcmp(n,"heartbeat.txt")||!strcmp(n,"ready.txt")||!strcmp(n,"run-grant.txt"));
}
static inline bool axis_chat_write_name(const char *n){
    return n&&(!strcmp(n,"01-probe.txt")||!strcmp(n,"02-selected.txt")||!strcmp(n,"03-run.txt")||!strcmp(n,"04-result.txt")||!strcmp(n,"99-fail.txt"));
}
static inline bool axis_chat_regular_private(const struct stat *s){
    return S_ISREG(s->st_mode)&&s->st_uid==getuid()&&(s->st_mode&0777)==0600&&s->st_nlink==1;
}
static inline bool axis_chat_same_file(const struct stat *a,const struct stat *b){
    return axis_chat_regular_private(a)&&axis_chat_regular_private(b)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_size==b->st_size&&
      a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec&&a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec&&
      a->st_ctimespec.tv_sec==b->st_ctimespec.tv_sec&&a->st_ctimespec.tv_nsec==b->st_ctimespec.tv_nsec;
}
static inline bool axis_chat_ascii_line(const char *s,size_t n){
    if(!s||n<2||s[n-1]!='\n')return false;
    for(size_t i=0;i+1<n;i++)if((unsigned char)s[i]<32||(unsigned char)s[i]>126)return false;
    return true;
}
// Stable file snapshot relative to own nonce FD. 0 absent, 1 complete, -1
// malformed/replaced etc. The caller must separately revalidate receiver and
// scope lease, and never print the contents.
static inline int axis_chat_read_control(int dir,const char *name,char *out,size_t cap,size_t *len){
    if(len)*len=0;
    if(out&&cap&&cap<=AXIS_CHAT_CONTROL_MAX+1)axis_chat_zero(out,cap);
    if(!out||!len||cap<2||cap>AXIS_CHAT_CONTROL_MAX+1||!axis_chat_private_directory(dir)||!axis_chat_read_name(name))return -1;
    int fd=openat(dir,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if(fd<0)return errno==ENOENT?0:-1;
    struct stat a,b,c;int result=-1;
    if(fstat(fd,&a)!=0||!axis_chat_regular_private(&a)||a.st_size<2||(uint64_t)a.st_size>=cap)goto done;
    size_t used=0;
    while(used<(size_t)a.st_size){ssize_t n=read(fd,out+used,(size_t)a.st_size-used);if(n<0&&errno==EINTR)continue;if(n<=0)goto done;used+=(size_t)n;}
    char extra;
    if(read(fd,&extra,1)!=0||fstat(fd,&b)!=0||fstatat(dir,name,&c,AT_SYMLINK_NOFOLLOW)!=0||!axis_chat_same_file(&a,&b)||!axis_chat_same_file(&a,&c)||!axis_chat_ascii_line(out,used))goto done;
    out[used]=0;*len=used;result=1;
done:
    close(fd);if(result!=1)axis_chat_zero(out,cap);return result;
}
// Single atomic complete receipt, never overwrite even on racing duplicate.
// The authoritative receiver/journal (not this transport) owns durable
// terminal commit and must reject receipt if lease/scope changed.
static inline bool axis_chat_write_receipt_once(int dir,const char *name,const char *msg,size_t n){
    if(!axis_chat_private_directory(dir)||!axis_chat_write_name(name)||n>AXIS_CHAT_WIRE_MAX||!axis_chat_ascii_line(msg,n))return false;
    char stage[64];int k=snprintf(stage,sizeof(stage),".%s.part",name);if(k<1||(size_t)k>=sizeof(stage))return false;
    int fd=openat(dir,stage,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(fd<0)return false;
    struct stat initial,after,atName;size_t done=0;bool ok=fstat(fd,&initial)==0&&axis_chat_regular_private(&initial);
    while(ok&&done<n){ssize_t w=write(fd,msg+done,n-done);if(w<0&&errno==EINTR)continue;if(w<=0){ok=false;break;}done+=(size_t)w;}
    if(ok&&(fsync(fd)!=0||fstat(fd,&after)!=0||!axis_chat_regular_private(&after)||initial.st_dev!=after.st_dev||initial.st_ino!=after.st_ino||after.st_size!=(off_t)n))ok=false;
    if(close(fd)!=0)ok=false;
    if(ok&&(fstatat(dir,stage,&atName,AT_SYMLINK_NOFOLLOW)!=0||!axis_chat_same_file(&after,&atName)))ok=false;
    if(ok&&renameatx_np(dir,stage,dir,name,RENAME_EXCL)==0)return true;
    unlinkat(dir,stage,0);return false;
}
static inline bool axis_chat_ms(const char *s,uint64_t *value){
    if(!s||strlen(s)!=13||s[0]=='0'||!value)return false;
    uint64_t n=0;for(size_t i=0;i<13;i++){if(s[i]<'0'||s[i]>'9')return false;n=n*10+(unsigned)(s[i]-'0');}
    *value=n;return true;
}
static inline uint64_t axis_chat_verb_ttl(const char *verb){
    if(!verb)return 0;
    if(!strcmp(verb,"HEARTBEAT"))return AXIS_CHAT_HEARTBEAT_TTL;
    if(!strcmp(verb,"RUN_GRANT"))return AXIS_CHAT_RUN_TTL;
    if(!strcmp(verb,"GRANT")||!strcmp(verb,"READY")||!strcmp(verb,"INPUT"))return AXIS_CHAT_REVIEW_TTL;
    return 0;
}
// Canonical signed bytes are exactly ASCII before final space+128-lowerhex
// detached Ed25519 signature; LF belongs to envelope, not signed bytes.
// All controls include nonce, entire immutable binding SHA256, manifest SHA256,
// fixed model SHA256 and approved input SHA256, issue/expires wall milliseconds.
// INPUT adds nonempty lowercase hex prompt bytes. No generic callback in the
// shipped app; the pure parser's callback exists for separately trusted code/tests.
static inline bool axis_chat_parse_control(const char *line,size_t n,const char *verb,const struct axis_chat_scope *scope,uint64_t now,
  axis_chat_signature_verifier verify,struct axis_chat_lease *lease,unsigned char *prompt,size_t *promptBytes){
    if(lease)axis_chat_zero(lease,sizeof(*lease));
    if(prompt)axis_chat_zero(prompt,AXIS_CHAT_PROMPT_BYTES);
    if(promptBytes)*promptBytes=0;
    const uint64_t ttl=axis_chat_verb_ttl(verb);
    if(!ttl||!verify||!lease||!axis_chat_scope_valid(scope)||n>AXIS_CHAT_CONTROL_MAX||!axis_chat_ascii_line(line,n))return false;
    bool input=!strcmp(verb,"INPUT"),ok=false;
    if(input?(!prompt||!promptBytes):(prompt||promptBytes))return false;
    char buf[AXIS_CHAT_CONTROL_MAX+1];memcpy(buf,line,n);buf[n-1]=0;
    char *parts[14],*p=buf;size_t count=0;unsigned char sig[64]={0};
    while(*p&&count<14){parts[count++]=p;char *sp=strchr(p,' ');if(!sp)break;*sp=0;p=sp+1;if(!*p||*p==' ')goto done;}
    if(count!=(input?11u:10u)||strcmp(parts[0],AXIS_CHAT_WIRE_PREFIX)||strcmp(parts[1],verb)||
      strcmp(parts[2],scope->nonce)||strcmp(parts[3],scope->binding)||strcmp(parts[4],scope->manifest)||strcmp(parts[5],AXIS_CHAT_MODEL_SHA256)||strcmp(parts[6],scope->input))goto done;
    uint64_t issued=0,expires=0;
    if(!axis_chat_ms(parts[7],&issued)||!axis_chat_ms(parts[8],&expires)||!now||issued>now||now>=expires||expires<=issued||expires-issued>ttl)goto done;
    const char *sigHex=parts[count-1];if(strlen(sigHex)!=128||!axis_chat_hex_decode(sigHex,128,sig,sizeof(sig)))goto done;
    const size_t signedLength=(size_t)(sigHex-buf)-1;
    if(signedLength>=n||!verify((const unsigned char *)line,signedLength,sig))goto done;
    if(input){
        const size_t hexLength=strlen(parts[9]);if(!axis_chat_hex_decode(parts[9],hexLength,prompt,AXIS_CHAT_PROMPT_BYTES))goto done;
        *promptBytes=hexLength/2;
        struct axis_chat_request request={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=prompt,.prompt_bytes=*promptBytes};
        memcpy(request.model_digest,AXIS_CHAT_MODEL_SHA256,65);memcpy(request.input_digest,scope->input,65);
        char digest[65];
        if(!axis_chat_validate_request(&request)||!axis_chat_hash_bytes(prompt,*promptBytes,digest)||strcmp(digest,scope->input))goto done;
    }
    *lease=(struct axis_chat_lease){issued,expires};ok=true;
done:
    axis_chat_zero(sig,sizeof(sig));axis_chat_zero(buf,sizeof(buf));
    if(!ok){if(prompt)axis_chat_zero(prompt,AXIS_CHAT_PROMPT_BYTES);if(promptBytes)*promptBytes=0;}
    return ok;
}
static inline int axis_chat_read_signed_control(int dir,const char *name,const char *verb,const struct axis_chat_scope *scope,uint64_t now,
   axis_chat_signature_verifier verify,struct axis_chat_lease *lease,unsigned char *prompt,size_t *promptBytes){
    char buf[AXIS_CHAT_CONTROL_MAX+1];size_t n=0;int r=-1;
    if(name&&verb&&((!strcmp(name,"grant.txt")&&!strcmp(verb,"GRANT"))||(!strcmp(name,"input.txt")&&!strcmp(verb,"INPUT"))||
      (!strcmp(name,"heartbeat.txt")&&!strcmp(verb,"HEARTBEAT"))||(!strcmp(name,"ready.txt")&&!strcmp(verb,"READY"))||
      (!strcmp(name,"run-grant.txt")&&!strcmp(verb,"RUN_GRANT"))))r=axis_chat_read_control(dir,name,buf,sizeof(buf),&n);
    if(r==1&&!axis_chat_parse_control(buf,n,verb,scope,now,verify,lease,prompt,promptBytes))r=-1;
    if(r!=1){if(lease)axis_chat_zero(lease,sizeof(*lease));if(prompt)axis_chat_zero(prompt,AXIS_CHAT_PROMPT_BYTES);if(promptBytes)*promptBytes=0;}
    axis_chat_zero(buf,sizeof(buf));return r;
}
// Format a complete, validated terminal envelope. A result is never inferred
// from output or token count alone: caller also requires actual native API
// success and the current signed receiver lease before publishing. UNKNOWN
// must not carry a body. SHA recalc/verbatim UTF8/UTF16 validate again.
static inline size_t axis_chat_format_result(const struct axis_chat_scope *scope,const struct axis_chat_result *result,char *out,size_t cap){
    if(out&&cap&&cap<=AXIS_CHAT_WIRE_MAX+1)axis_chat_zero(out,cap);
    if(!scope||!result||!out||cap<2||cap>AXIS_CHAT_WIRE_MAX+1||!axis_chat_scope_valid(scope)||
      (result->terminal!=AXIS_CHAT_EOG&&result->terminal!=AXIS_CHAT_LENGTH)||!axis_chat_hex64_valid(result->output_digest))return 0;
    struct axis_chat_result copy=*result;copy.terminal=AXIS_CHAT_UNKNOWN;
    char digest[65]={0},hex[AXIS_CHAT_OUTPUT_BYTES*2+1];size_t n=0;
    if(!axis_chat_result_finish(&copy,result->terminal==AXIS_CHAT_EOG)||copy.output_utf16!=result->output_utf16||
      !axis_chat_hash_bytes(result->output,result->output_bytes,digest)||strcmp(digest,result->output_digest))goto done;
    axis_chat_hex_encode(result->output,result->output_bytes,hex);
    int k=snprintf(out,cap,AXIS_CHAT_WIRE_PREFIX " RESULT %s %s %s %s %s %s %u %zu %zu %s %s\n",
      scope->nonce,scope->binding,scope->manifest,AXIS_CHAT_MODEL_SHA256,scope->input,
      result->terminal==AXIS_CHAT_EOG?"eog":"length",result->generated,result->output_bytes,result->output_utf16,digest,hex);
    if(k>0&&(size_t)k<cap)n=(size_t)k;
done:
    axis_chat_zero(&copy,sizeof(copy));axis_chat_zero(digest,sizeof(digest));axis_chat_zero(hex,sizeof(hex));
    if(!n)axis_chat_zero(out,cap);
    return n;
}
#endif
