#ifndef AXIS_REAL_RUNTIME_VERIFY_H
#define AXIS_REAL_RUNTIME_VERIFY_H
#import <Foundation/Foundation.h>
#include "local_chat_real_manifest.h"
#include "local_chat_real_runtime_seal.h"
#include <CommonCrypto/CommonDigest.h>
// Every load-window check validates the running pinned outer signed bundle
// (including the signed-after-libraries resource seal), exact artifact Apple
// Team/identifier/CDHash/hardened flag, canonical file identity and full SHA.
// No user path, environment override, fallback or unrelated runtime.
static bool runtime_stat_same(const struct stat *a,const struct stat *b){
    return same_file(a,b)&&a->st_ctimespec.tv_sec==b->st_ctimespec.tv_sec&&a->st_ctimespec.tv_nsec==b->st_ctimespec.tv_nsec;
}
static bool runtime_path(const char *root,const char *relative,char path[PATH_MAX],struct stat *st){
    if(!root||!relative||!st)return false;int n=snprintf(path,PATH_MAX,"%s/Contents/%s",root,relative);char canonical[PATH_MAX];
    return n>0&&n<PATH_MAX&&realpath(path,canonical)&&!strcmp(path,canonical)&&!lstat(path,st)&&S_ISREG(st->st_mode)&&st->st_uid==getuid()&&st->st_nlink==1;
}
static bool runtime_artifact_signing(const char *path,const struct axis_real_manifest *m,size_t index,const struct axis_runtime_seal_entry *entry){
    struct axis_xpc_pin pin={0};memcpy(pin.team,m->peer.helper.team,sizeof(pin.team));strlcpy(pin.identifier,axis_runtime_identity[index],sizeof(pin.identifier));memcpy(pin.cdhash,entry->cdhash,sizeof(pin.cdhash));
    char requirement[512];if(!axis_xpc_requirement(&pin,requirement))return false;
    CFStringRef str=CFStringCreateWithCString(NULL,requirement,kCFStringEncodingASCII);if(!str)return false;
    SecRequirementRef req=NULL;SecStaticCodeRef code=NULL;CFDictionaryRef info=NULL;CFURLRef url=CFURLCreateFromFileSystemRepresentation(NULL,(const UInt8*)path,(CFIndex)strlen(path),false);bool ok=false;
    if(!url||SecRequirementCreateWithString(str,kSecCSDefaultFlags,&req)!=errSecSuccess||!req||SecStaticCodeCreateWithPath(url,kSecCSDefaultFlags,&code)!=errSecSuccess||!code||
      SecStaticCodeCheckValidity(code,(SecCSFlags)(kSecCSStrictValidate|kSecCSCheckAllArchitectures),req)!=errSecSuccess||SecCodeCopySigningInformation(code,kSecCSSigningInformation,&info)!=errSecSuccess||!info)goto done;
    CFTypeRef flags=CFDictionaryGetValue(info,kSecCodeInfoFlags);int64_t value=0;
    if(!flags||CFGetTypeID(flags)!=CFNumberGetTypeID()||!CFNumberGetValue((CFNumberRef)flags,kCFNumberSInt64Type,&value)||value<0||!(value&kSecCodeSignatureRuntime))goto done;
    CFTypeRef ent=CFDictionaryGetValue(info,kSecCodeInfoEntitlementsDict);
    if(ent&&(CFGetTypeID(ent)!=CFDictionaryGetTypeID()||CFDictionaryGetCount((CFDictionaryRef)ent)!=0))goto done;
    ok=true;
done:if(info)CFRelease(info);if(code)CFRelease(code);if(req)CFRelease(req);if(url)CFRelease(url);CFRelease(str);return ok;
}
static bool runtime_byte_digest(const char *path,const struct stat *expected,const char *hex){
    int fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);if(fd<0)return false;
    struct stat opened,after;bool ok=false;unsigned char buffer[65536],digest[32];CC_SHA256_CTX ctx;
    if(fstat(fd,&opened)||!runtime_stat_same(expected,&opened)||opened.st_size<=0||opened.st_size>256LL*1024*1024||!CC_SHA256_Init(&ctx))goto done;
    off_t remaining=opened.st_size;
    while(remaining>0){size_t want=remaining<(off_t)sizeof(buffer)?(size_t)remaining:sizeof(buffer);ssize_t n=read(fd,buffer,want);if(n<0&&errno==EINTR)continue;if(n<=0||!CC_SHA256_Update(&ctx,buffer,(CC_LONG)n))goto done;remaining-=n;}
    if(read(fd,buffer,1)!=0||!CC_SHA256_Final(digest,&ctx)||fstat(fd,&after)||!runtime_stat_same(expected,&after)||lstat(path,&after)||!runtime_stat_same(expected,&after))goto done;
    char actual[65];for(size_t i=0;i<32;i++)snprintf(actual+i*2,3,"%02x",digest[i]);ok=axis_xpc_hex(hex,64)&&!strcmp(actual,hex);
done:axis_chat_zero(buffer,sizeof(buffer));close(fd);return ok;
}
struct axis_runtime_graph_identity {bool initialized;struct stat seal,files[AXIS_RUNTIME_ARTIFACTS];};
static bool runtime_read_seal(const char *root,const char *expectedDigest,struct axis_runtime_seal_entry entries[AXIS_RUNTIME_ARTIFACTS],struct stat *identity){
    char path[PATH_MAX];struct stat before,after;if(!runtime_path(root,AXIS_RUNTIME_SEAL_REL,path,&before)||before.st_size<=0||before.st_size>AXIS_RUNTIME_SEAL_MAX)return false;
    int fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);if(fd<0)return false;unsigned char data[AXIS_RUNTIME_SEAL_MAX];bool ok=false;
    if(fstat(fd,&after)||!runtime_stat_same(&before,&after))goto done;
    size_t n=(size_t)before.st_size,at=0;while(at<n){ssize_t got=read(fd,data+at,n-at);if(got<0&&errno==EINTR)continue;if(got<=0)goto done;at+=(size_t)got;}
    if(fstat(fd,&after)||!runtime_stat_same(&before,&after)||lstat(path,&after)||!runtime_stat_same(&before,&after))goto done;
    ok=axis_xpc_hash_equal(data,n,expectedDigest)&&axis_runtime_manifest_parse(data,n,entries);if(ok&&identity)*identity=before;
done:close(fd);axis_chat_zero(data,sizeof(data));return ok;
}
static bool verify_runtime_graph(const struct axis_real_manifest *m,const char *expectedPlugin,struct axis_runtime_graph_identity *identity){
    // The outer CDHash is pinned by the publisher-authenticated detached
    // manifest. Its strict sealed resources and direct publisher-pinned SHA
    // both authenticate these exact runtime seal bytes.
    if(!m||!verify_self(m,false)||!no_dyld_environment()||!axis_proxy_environment_empty())return false;
    const char *root=NSBundle.mainBundle.bundlePath.fileSystemRepresentation;char canonical[PATH_MAX];const char suffix[]="/AxisLocalChatGuidedResourcePreview.app";
    if(!root||strlen(root)<=strlen(suffix)||strcmp(root+strlen(root)-strlen(suffix),suffix)||!realpath(root,canonical)||strcmp(root,canonical))return false;
    struct axis_runtime_graph_identity current={0};struct axis_runtime_seal_entry entries[AXIS_RUNTIME_ARTIFACTS];
    if(!identity||!runtime_read_seal(root,m->runtimeSealDigest,entries,&current.seal))return false;
    if(identity->initialized&&!runtime_stat_same(&identity->seal,&current.seal))return false;
    for(size_t i=0;i<AXIS_RUNTIME_ARTIFACTS;i++){
        char path[PATH_MAX];struct stat before,after;if(!runtime_path(root,axis_runtime_relative[i],path,&before))return false;
        if(identity->initialized&&!runtime_stat_same(&identity->files[i],&before))return false;current.files[i]=before;
        if(i==AXIS_RUNTIME_ARTIFACTS-1&&expectedPlugin&&strcmp(path,expectedPlugin))return false;
        if(!runtime_artifact_signing(path,m,i,&entries[i])||!runtime_byte_digest(path,&before,entries[i].sha256)||lstat(path,&after)||!runtime_stat_same(&before,&after))return false;
    }
    if(!verify_self(m,false)||!no_dyld_environment()||!axis_proxy_environment_empty())return false;
    // Snapshot is captured only once, before first nested dlopen; later
    // worker and all pre/post backend checks must match this same file graph.
    if(!identity->initialized){current.initialized=true;*identity=current;}
    return true;
}
#endif
