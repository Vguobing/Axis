#ifndef AXIS_REAL_CHAT_MANIFEST_H
#define AXIS_REAL_CHAT_MANIFEST_H
// Separate real-preview identity domain. The previously signed synthetic
// fixture and its OS-managed containers remain unchanged.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>
#include <crt_externs.h>
#include "local_chat_xpc_transport.h"
#include "local_chat_xpc_manifest_store.h"
#define REAL_HELPER "com.axis.local.chatRealPreview.guided.resource"
#define REAL_RECEIVER "com.axis.local.chatRealPreview.guided.resource.receiver"
struct axis_real_manifest {struct axis_xpc_manifest peer;char runtimeSealDigest[65];};
#ifndef AXIS_REAL_PREVIEW_PUBLIC_KEY_HEX
#define AXIS_REAL_PREVIEW_PUBLIC_KEY_HEX "0000000000000000000000000000000000000000000000000000000000000000"
#endif
extern int32_t axis_fixture_manifest_verify(const unsigned char *,intptr_t,const unsigned char *,const unsigned char *,char *);
static bool sha(const void *buf,size_t n,char out[65]){
    if(!buf||!n||n>AXIS_CHAT_OUTPUT_BYTES)return false;
    unsigned char digest[32];if(!CC_SHA256(buf,(CC_LONG)n,digest))return false;
    const char *hex="0123456789abcdef";for(size_t i=0;i<32;i++){out[i*2]=hex[digest[i]>>4];out[i*2+1]=hex[digest[i]&15];}out[64]=0;return true;
}
static bool public_key(unsigned char key[32]){
    const char *p=AXIS_REAL_PREVIEW_PUBLIC_KEY_HEX;if(!axis_xpc_hex(p,64))return false;bool nonzero=false;
    for(size_t i=0;i<32;i++) { unsigned a=(unsigned)(p[i*2]<='9'?p[i*2]-'0':p[i*2]-'a'+10);unsigned b=(unsigned)(p[i*2+1]<='9'?p[i*2+1]-'0':p[i*2+1]-'a'+10);key[i]=(unsigned char)(a*16+b);nonzero|=key[i]!=0; }
    return nonzero;
}
// Each separately sandboxed endpoint receives its own copy of the detached
// publisher-authenticated manifest in the exact OS-managed QA container. The
// flow then requires matching manifest digest. No arbitrary sibling path,
// directory access entitlement or environment configuration is needed. A
// dedicated provisioning entry may accept public signed bytes, never a path.
static bool fixture_container_path(char path[PATH_MAX]){
    const char *home=[NSHomeDirectory() fileSystemRepresentation];
    char canonical[PATH_MAX];if(!home||!realpath(home,canonical)||strcmp(home,canonical))return false;
#if AXIS_REAL_PREVIEW_RECEIVER
    const char *suffix="/Library/Containers/" REAL_RECEIVER "/Data";
#else
    const char *suffix="/Library/Containers/" REAL_HELPER "/Data";
#endif
    size_t len=strlen(canonical),tail=strlen(suffix);if(len<=tail||strcmp(canonical+len-tail,suffix))return false;
    int written=snprintf(path,PATH_MAX,"%s",canonical);
    return written>0&&written<PATH_MAX;
}
static bool same_file(const struct stat *a,const struct stat *b){return a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_size==b->st_size&&a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec&&a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink;}
static bool parse_signed_manifest(const unsigned char *bytes,size_t len,struct axis_real_manifest *m){
    memset(m,0,sizeof(*m));unsigned char key[32];if(!bytes||len<=64||len>AXIS_FIXTURE_MANIFEST_MAX||!public_key(key))return false;
    bool ok=false;size_t payload=len-64;char text[1025];memcpy(text,bytes,payload);text[payload]=0;
    if(memchr(text,0,payload))goto done;
    char helper[161]={0},receiver[161]={0},team[11]={0},h[41]={0},r[41]={0},seal[65]={0};
    // Rebuilding the exact serialization also rejects duplicate/raw control
    // fields, CRLF, trailing junk and ambiguous alternate spellings.
    if(sscanf(text,"axis/native-local-chat-real-guided-resource-preview/v2\n%10[A-Z0-9]\n%160[a-zA-Z0-9.-]\n%40[0-9a-f]\n%160[a-zA-Z0-9.-]\n%40[0-9a-f]\n%64[0-9a-f]",team,helper,h,receiver,r,seal)!=6)goto done;
    char canonical[1025];int count=snprintf(canonical,sizeof(canonical),"axis/native-local-chat-real-guided-resource-preview/v2\n%s\n%s\n%s\n%s\n%s\n%s\n",team,helper,h,receiver,r,seal);
    if(count<0||(size_t)count!=payload||memcmp(canonical,text,payload)||strcmp(helper,REAL_HELPER)||strcmp(receiver,REAL_RECEIVER)||!axis_xpc_hex(seal,64))goto done;
    memcpy(m->peer.helper.team,team,11);memcpy(m->peer.receiver.team,team,11);memcpy(m->peer.helper.identifier,helper,sizeof(helper));memcpy(m->peer.receiver.identifier,receiver,sizeof(receiver));memcpy(m->peer.helper.cdhash,h,41);memcpy(m->peer.receiver.cdhash,r,41);
    memcpy(m->runtimeSealDigest,seal,65);
    if(axis_fixture_manifest_verify(bytes,(intptr_t)payload,bytes+payload,key,m->peer.digest)!=1||!axis_xpc_manifest_valid(&m->peer))goto done;
    ok=true;
done:if(!ok)memset(m,0,sizeof(*m));return ok;
}
static bool load_fixture_manifest(struct axis_real_manifest *m){
    memset(m,0,sizeof(*m));unsigned char key[32],bytes[AXIS_FIXTURE_MANIFEST_MAX]={0};bool ok=false;if(!public_key(key))return false;
    char root[PATH_MAX],path[PATH_MAX];if(!fixture_container_path(root))return false;
    int size=snprintf(path,sizeof(path),"%s/" AXIS_FIXTURE_MANIFEST_NAME,root);if(size<=0||size>=(int)sizeof(path))return false;
    int fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);if(fd<0)return false;
    struct stat before,after;
    if(fstat(fd,&before)||before.st_size<=64||before.st_size>AXIS_FIXTURE_MANIFEST_MAX||!axis_manifest_stat_valid(&before,(size_t)before.st_size))goto done;
    size_t len=(size_t)before.st_size,at=0;while(at<len){ssize_t got=read(fd,bytes+at,len-at);if(got<0&&errno==EINTR)continue;if(got<=0)goto done;at+=(size_t)got;}
    if(fstat(fd,&after)||!same_file(&before,&after)||lstat(path,&after)||!same_file(&before,&after))goto done;
    ok=parse_signed_manifest(bytes,len,m);
done:close(fd);axis_chat_zero(bytes,sizeof(bytes));return ok;
}
// Strict sandbox claims in addition to exact Apple anchor, full identifier,
// Team and CDHash. No general mach exception, network, user file, debugger,
// app group, inherited access or unknown entitlement can enter this fixture.
static bool no_dyld_environment(void){
    char **env=*_NSGetEnviron();if(!env)return false;
    for(char **p=env;*p;p++)if(!strncmp(*p,"DYLD_",5)||!strncmp(*p,"GGML_",5)||!strncmp(*p,"LLAMA_",6))return false;
    return true;
}
static bool self_entitlements(const struct axis_xpc_pin *own){
    SecStaticCodeRef code=NULL;CFDictionaryRef info=NULL;bool ok=false;
    NSDictionary *entitlements=nil;NSString *team=nil,*identifier=nil;
    // Validate the explicit running bundle and nested sealed resources, not
    // merely a detached executable. Dynamic self is checked separately.
    if(!no_dyld_environment()||SecStaticCodeCreateWithPath((__bridge CFURLRef)NSBundle.mainBundle.bundleURL,kSecCSDefaultFlags,&code)!=errSecSuccess||!code)goto done;
    if(SecCodeCopySigningInformation(code,kSecCSSigningInformation,&info)!=errSecSuccess||!info)goto done;
    CFTypeRef flags=CFDictionaryGetValue(info,kSecCodeInfoFlags);int64_t signingFlags=0;
    if(!flags||CFGetTypeID(flags)!=CFNumberGetTypeID()||!CFNumberGetValue((CFNumberRef)flags,kCFNumberSInt64Type,&signingFlags)||signingFlags<0||!(signingFlags&kSecCodeSignatureRuntime))goto done;
    CFTypeRef raw=CFDictionaryGetValue(info,kSecCodeInfoEntitlementsDict);
    if(!raw||CFGetTypeID(raw)!=CFDictionaryGetTypeID())goto done;
    entitlements=(__bridge NSDictionary *)raw;
    if(entitlements.count<1||entitlements.count>5||entitlements[@"com.apple.security.app-sandbox"]!=(__bridge id)kCFBooleanTrue)goto done;
    if(!AXIS_REAL_PREVIEW_RECEIVER && entitlements[@"com.apple.security.files.user-selected.read-only"]!=(__bridge id)kCFBooleanTrue)goto done;
    if(SecStaticCodeCheckValidity(code,(SecCSFlags)(kSecCSStrictValidate|kSecCSCheckNestedCode|kSecCSCheckAllArchitectures),NULL)!=errSecSuccess)goto done;
    team=[NSString stringWithUTF8String:own->team];identifier=[NSString stringWithFormat:@"%@.%s",team,own->identifier];
    for(NSString *key in entitlements){if([key isEqualToString:@"com.apple.security.app-sandbox"])continue;
        if(!AXIS_REAL_PREVIEW_RECEIVER&&[key isEqualToString:@"com.apple.security.files.user-selected.read-only"])continue;
        if([key isEqualToString:@"com.apple.developer.team-identifier"]&&[entitlements[key] isEqual:team])continue;
        if(([key isEqualToString:@"com.apple.application-identifier"]||[key isEqualToString:@"application-identifier"])&&[entitlements[key] isEqual:identifier])continue;
        goto done;
    }
    ok=true;
done:if(info)CFRelease(info);if(code)CFRelease(code);return ok;
}
static bool verify_self(const struct axis_real_manifest *m,bool receiver){
    if(!m)return false;const struct axis_xpc_pin *pin=receiver?&m->peer.receiver:&m->peer.helper;char own[512];
    return m&&axis_xpc_manifest_valid(&m->peer)&&axis_xpc_hex(m->runtimeSealDigest,64)&&axis_xpc_requirement(pin,own)&&axis_xpc_check_self(own)&&self_entitlements(pin);
}
// Distinct native self-provisioning mode. The public hex-encoded signed
// manifest is only data, never trust/policy/path. Do not access the container
// or open its directory until the pinned publisher AND actual own OS code
// identity have both been verified. No XPC, ledger or model is opened here.
static enum axis_manifest_store_result provision_own_manifest(const char *hex){
    unsigned char bytes[AXIS_FIXTURE_MANIFEST_MAX]={0};size_t length=0;struct axis_real_manifest m;
    enum axis_manifest_store_result result=AXIS_MANIFEST_REFUSED;
    if(!axis_manifest_hex_decode(hex,bytes,&length)||!parse_signed_manifest(bytes,length,&m)||!verify_self(&m,AXIS_REAL_PREVIEW_RECEIVER))goto done;
    char path[PATH_MAX];if(!fixture_container_path(path))goto done;
    int dir=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(dir<0)goto done;
    struct stat opened,actual;
    if(!fstat(dir,&opened)&&!lstat(path,&actual)&&S_ISDIR(actual.st_mode)&&opened.st_dev==actual.st_dev&&opened.st_ino==actual.st_ino&&opened.st_uid==getuid())
        result=axis_manifest_store_exclusive(dir,bytes,length);
    close(dir);
done:axis_chat_zero(bytes,sizeof(bytes));return result;
}
static bool arm_fixture(xpc_connection_t connection,const struct axis_real_manifest *m,bool receiver){
    char peer[512];return connection&&verify_self(m,receiver)&&axis_xpc_requirement(receiver?&m->peer.helper:&m->peer.receiver,peer)&&xpc_connection_set_peer_code_signing_requirement(connection,peer)==0;
}
static int provision_real_manifest(const char *hex){
    enum axis_manifest_store_result result=provision_own_manifest(hex);
    puts(result==AXIS_MANIFEST_COMMITTED?"Real preview own signed manifest committed; communication not started":result==AXIS_MANIFEST_UNCERTAIN?"Real preview own manifest uncertain; no retry":"Real preview own manifest refused; communication not started");
    return result==AXIS_MANIFEST_COMMITTED?0:result==AXIS_MANIFEST_UNCERTAIN?78:77;
}
#endif
