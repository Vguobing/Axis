// Independently built, opt-in *synthetic* native XPC journey. The receiver
// service is the only ledger owner. No product activation, user prompt,
// model, token, path parameter, network entitlement or filesystem receipt.
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <limits.h>
#include "local_chat_xpc_transport.h"
#include "local_chat_xpc_manifest_store.h"

#define FIX_HELPER "com.axis.local.chatXPCQA"
#define FIX_RECEIVER "com.axis.local.chatXPCQA.receiver"
#define FIX_PROMPT "Axis isolated XPC fixture"
#define FIX_OUTPUT "Synthetic XPC ledger receipt"
#ifndef AXIS_XPC_FIXTURE_PUBLIC_KEY_HEX
#define AXIS_XPC_FIXTURE_PUBLIC_KEY_HEX "0000000000000000000000000000000000000000000000000000000000000000"
#endif
extern int32_t axis_fixture_manifest_verify(const unsigned char *,intptr_t,const unsigned char *,const unsigned char *,char *);
#if AXIS_XPC_FIXTURE_RECEIVER
extern void *axis_fixture_ledger_begin(const char *,char *,char *,char *);
extern intptr_t axis_fixture_ledger_burn(void *,unsigned char *,intptr_t);
extern int32_t axis_fixture_ledger_settle(void *,const unsigned char *,intptr_t,const char *,intptr_t,intptr_t,int32_t);
extern void axis_fixture_ledger_close(void *);
#endif

static bool sha(const void *buf,size_t n,char out[65]){
    if(!buf||!n||n>AXIS_CHAT_OUTPUT_BYTES)return false;
    unsigned char digest[32];if(!CC_SHA256(buf,(CC_LONG)n,digest))return false;
    const char *hex="0123456789abcdef";for(size_t i=0;i<32;i++){out[i*2]=hex[digest[i]>>4];out[i*2+1]=hex[digest[i]&15];}out[64]=0;return true;
}
static bool public_key(unsigned char key[32]){
    const char *p=AXIS_XPC_FIXTURE_PUBLIC_KEY_HEX;if(!axis_xpc_hex(p,64))return false;bool nonzero=false;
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
#if AXIS_XPC_FIXTURE_RECEIVER
    const char *suffix="/Library/Containers/" FIX_RECEIVER "/Data";
#else
    const char *suffix="/Library/Containers/" FIX_HELPER "/Data";
#endif
    size_t len=strlen(canonical),tail=strlen(suffix);if(len<=tail||strcmp(canonical+len-tail,suffix))return false;
    int written=snprintf(path,PATH_MAX,"%s",canonical);
    return written>0&&written<PATH_MAX;
}
static bool same_file(const struct stat *a,const struct stat *b){return a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_size==b->st_size&&a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec&&a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink;}
static bool parse_signed_manifest(const unsigned char *bytes,size_t len,struct axis_xpc_manifest *m){
    memset(m,0,sizeof(*m));unsigned char key[32];if(!bytes||len<=64||len>AXIS_FIXTURE_MANIFEST_MAX||!public_key(key))return false;
    bool ok=false;size_t payload=len-64;char text[1025];memcpy(text,bytes,payload);text[payload]=0;
    if(memchr(text,0,payload))goto done;
    char helper[161]={0},receiver[161]={0},team[11]={0},h[41]={0},r[41]={0};
    // Rebuilding the exact serialization also rejects duplicate/raw control
    // fields, CRLF, trailing junk and ambiguous alternate spellings.
    if(sscanf(text,"axis/native-local-chat-xpc-fixture/v1\n%10[A-Z0-9]\n%160[a-zA-Z0-9.-]\n%40[0-9a-f]\n%160[a-zA-Z0-9.-]\n%40[0-9a-f]",team,helper,h,receiver,r)!=5)goto done;
    char canonical[1025];int count=snprintf(canonical,sizeof(canonical),"axis/native-local-chat-xpc-fixture/v1\n%s\n%s\n%s\n%s\n%s\n",team,helper,h,receiver,r);
    if(count<0||(size_t)count!=payload||memcmp(canonical,text,payload)||strcmp(helper,FIX_HELPER)||strcmp(receiver,FIX_RECEIVER))goto done;
    memcpy(m->helper.team,team,11);memcpy(m->receiver.team,team,11);memcpy(m->helper.identifier,helper,sizeof(helper));memcpy(m->receiver.identifier,receiver,sizeof(receiver));memcpy(m->helper.cdhash,h,41);memcpy(m->receiver.cdhash,r,41);
    if(axis_fixture_manifest_verify(bytes,(intptr_t)payload,bytes+payload,key,m->digest)!=1||!axis_xpc_manifest_valid(m))goto done;
    ok=true;
done:if(!ok)memset(m,0,sizeof(*m));return ok;
}
static bool load_fixture_manifest(struct axis_xpc_manifest *m){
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
static bool self_entitlements(const struct axis_xpc_pin *own){
    SecCodeRef current=NULL;SecStaticCodeRef code=NULL;CFDictionaryRef info=NULL;bool ok=false;
    NSDictionary *entitlements=nil;NSString *team=nil,*identifier=nil;
    if(SecCodeCopySelf(kSecCSDefaultFlags,&current)!=errSecSuccess||!current)goto done;
    if(SecCodeCopyStaticCode(current,kSecCSDefaultFlags,&code)!=errSecSuccess||!code)goto done;
    if(SecCodeCopySigningInformation(code,kSecCSSigningInformation,&info)!=errSecSuccess||!info)goto done;
    CFTypeRef raw=CFDictionaryGetValue(info,kSecCodeInfoEntitlementsDict);
    if(!raw||CFGetTypeID(raw)!=CFDictionaryGetTypeID())goto done;
    entitlements=(__bridge NSDictionary *)raw;
    if(entitlements.count<1||entitlements.count>4||entitlements[@"com.apple.security.app-sandbox"]!=(__bridge id)kCFBooleanTrue)goto done;
    team=[NSString stringWithUTF8String:own->team];identifier=[NSString stringWithFormat:@"%@.%s",team,own->identifier];
    for(NSString *key in entitlements){if([key isEqualToString:@"com.apple.security.app-sandbox"])continue;
        if([key isEqualToString:@"com.apple.developer.team-identifier"]&&[entitlements[key] isEqual:team])continue;
        if(([key isEqualToString:@"com.apple.application-identifier"]||[key isEqualToString:@"application-identifier"])&&[entitlements[key] isEqual:identifier])continue;
        goto done;
    }
    ok=true;
done:if(info)CFRelease(info);if(code)CFRelease(code);if(current)CFRelease(current);return ok;
}
static bool verify_self(const struct axis_xpc_manifest *m,bool receiver){
    const struct axis_xpc_pin *pin=receiver?&m->receiver:&m->helper;char own[512];
    return axis_xpc_manifest_valid(m)&&axis_xpc_requirement(pin,own)&&axis_xpc_check_self(own)&&self_entitlements(pin);
}
// Distinct native self-provisioning mode. The public hex-encoded signed
// manifest is only data, never trust/policy/path. Do not access the container
// or open its directory until the pinned publisher AND actual own OS code
// identity have both been verified. No XPC, ledger or model is opened here.
static enum axis_manifest_store_result provision_own_manifest(const char *hex){
    unsigned char bytes[AXIS_FIXTURE_MANIFEST_MAX]={0};size_t length=0;struct axis_xpc_manifest m;
    enum axis_manifest_store_result result=AXIS_MANIFEST_REFUSED;
    if(!axis_manifest_hex_decode(hex,bytes,&length)||!parse_signed_manifest(bytes,length,&m)||!verify_self(&m,AXIS_XPC_FIXTURE_RECEIVER))goto done;
    char path[PATH_MAX];if(!fixture_container_path(path))goto done;
    int dir=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(dir<0)goto done;
    struct stat opened,actual;
    if(!fstat(dir,&opened)&&!lstat(path,&actual)&&S_ISDIR(actual.st_mode)&&opened.st_dev==actual.st_dev&&opened.st_ino==actual.st_ino&&opened.st_uid==getuid())
        result=axis_manifest_store_exclusive(dir,bytes,length);
    close(dir);
done:axis_chat_zero(bytes,sizeof(bytes));return result;
}
static bool arm_fixture(xpc_connection_t connection,const struct axis_xpc_manifest *m,bool receiver){
    char peer[512];return connection&&verify_self(m,receiver)&&axis_xpc_requirement(receiver?&m->helper:&m->receiver,peer)&&xpc_connection_set_peer_code_signing_requirement(connection,peer)==0;
}
static xpc_object_t base_wire(const struct axis_xpc_scope *s,unsigned kind){
    xpc_object_t d=xpc_dictionary_create(NULL,NULL,0);xpc_dictionary_set_uint64(d,"version",1);xpc_dictionary_set_uint64(d,"kind",kind);
    xpc_dictionary_set_string(d,"nonce",s->nonce);xpc_dictionary_set_string(d,"binding",s->binding);xpc_dictionary_set_string(d,"manifest",s->manifest);xpc_dictionary_set_string(d,"input",s->input);xpc_dictionary_set_string(d,"model",AXIS_CHAT_MODEL_SHA256);return d;
}
static bool begin_valid(xpc_object_t d,const struct axis_xpc_manifest *m){
    uint64_t v,k;return d&&xpc_get_type(d)==XPC_TYPE_DICTIONARY&&xpc_dictionary_get_count(d)==3&&axis_xpc_uint(d,"version",&v)&&v==1&&axis_xpc_uint(d,"kind",&k)&&k==0&&axis_xpc_str_eq(d,"manifest",m->digest);
}
static xpc_object_t begin_wire(const struct axis_xpc_manifest *m){
    xpc_object_t d=xpc_dictionary_create(NULL,NULL,0);xpc_dictionary_set_uint64(d,"version",1);xpc_dictionary_set_uint64(d,"kind",0);xpc_dictionary_set_string(d,"manifest",m->digest);return d;
}
// This final same-connection receipt is fixture-only and may be sent solely
// after the native receiver's terminal transaction and readback pass. The
// helper cannot claim persistence merely because it emitted RESULT.
static bool commit_valid(xpc_object_t d,const struct axis_xpc_scope *s){
    uint64_t v,k;return d&&xpc_get_type(d)==XPC_TYPE_DICTIONARY&&xpc_dictionary_get_count(d)==8&&axis_xpc_uint(d,"version",&v)&&v==1&&axis_xpc_uint(d,"kind",&k)&&k==6&&
      axis_xpc_str_eq(d,"nonce",s->nonce)&&axis_xpc_str_eq(d,"binding",s->binding)&&axis_xpc_str_eq(d,"manifest",s->manifest)&&axis_xpc_str_eq(d,"input",s->input)&&axis_xpc_str_eq(d,"model",AXIS_CHAT_MODEL_SHA256)&&axis_xpc_hash_equal(FIX_OUTPUT,strlen(FIX_OUTPUT),axis_xpc_string(d,"digest"));
}
#if AXIS_XPC_FIXTURE_RECEIVER
static struct axis_xpc_manifest receiver_manifest;
static dispatch_queue_t receiver_queue;
static bool receiver_accepted;
static void accept_receiver(xpc_connection_t connection){
    const struct axis_xpc_manifest m=receiver_manifest;dispatch_queue_t q=receiver_queue;
    dispatch_sync(q,^{
            if(receiver_accepted||!arm_fixture(connection,&m,true)){xpc_connection_cancel(connection);return;}receiver_accepted=true;
            xpc_connection_set_target_queue(connection,q);
            __block void *lease=NULL;__block struct axis_xpc_flow flow={.receiver=true};__block bool terminal=false;
            void (^cancel)(void)=^{if(terminal)return;terminal=true;axis_xpc_flow_invalidate(&flow);if(lease){axis_fixture_ledger_close(lease);lease=NULL;}xpc_connection_cancel(connection);};
            xpc_connection_set_event_handler(connection,^(xpc_object_t event){
                if(terminal)return;
                if(xpc_get_type(event)!=XPC_TYPE_DICTIONARY){cancel();return;}
                if(!lease){
                    // The first actual delivered dictionary is subject to the
                    // OS code requirement; no ledger before that point.
                    if(!begin_valid(event,&m)){cancel();return;}
                    memcpy(flow.scope.manifest,m.digest,65);
                    lease=axis_fixture_ledger_begin(m.digest,flow.scope.nonce,flow.scope.binding,flow.scope.input);
                    if(!lease){cancel();return;}xpc_object_t challenge=base_wire(&flow.scope,AXIS_XPC_CHALLENGE);
                    if(!axis_xpc_flow_step(&flow,challenge,false)){cancel();return;}xpc_connection_send_message(connection,challenge);return;
                }
                if(flow.step==1){if(!axis_xpc_flow_step(&flow,event,true)){cancel();return;}return;}
                if(flow.step==2){
                    if(!axis_xpc_flow_step(&flow,event,true)){cancel();return;}
                    unsigned char prompt[AXIS_CHAT_PROMPT_BYTES]={0};intptr_t count=axis_fixture_ledger_burn(lease,prompt,sizeof(prompt));
                    if(count<=0||count>(intptr_t)sizeof(prompt)){axis_chat_zero(prompt,sizeof(prompt));cancel();return;}
                    xpc_object_t dispatch=base_wire(&flow.scope,AXIS_XPC_DISPATCH);xpc_dictionary_set_data(dispatch,"data",prompt,(size_t)count);axis_chat_zero(prompt,sizeof(prompt));
                    if(!axis_xpc_flow_step(&flow,dispatch,false)){cancel();return;}xpc_connection_send_message(connection,dispatch);return;
                }
                if(flow.step!=4||!axis_xpc_flow_step(&flow,event,true)){cancel();return;}
                uint64_t generated,units,end; xpc_object_t data=xpc_dictionary_get_value(event,"data");size_t count=xpc_data_get_length(data);
                const char *digest=axis_xpc_string(event,"digest");
                if(!axis_xpc_uint(event,"generated",&generated)||!axis_xpc_uint(event,"units",&units)||!axis_xpc_uint(event,"end",&end)||
                  axis_fixture_ledger_settle(lease,xpc_data_get_bytes_ptr(data),(intptr_t)count,digest,(intptr_t)generated,(intptr_t)units,(int32_t)end)!=1){cancel();return;}
                xpc_object_t committed=base_wire(&flow.scope,6);xpc_dictionary_set_string(committed,"digest",digest);
                if(!commit_valid(committed,&flow.scope)){cancel();return;}
                axis_fixture_ledger_close(lease);lease=NULL;terminal=true;
                xpc_connection_send_message(connection,committed);
                xpc_connection_send_barrier(connection,^{xpc_connection_cancel(connection);});
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_SEC),q,^{cancel();});xpc_connection_activate(connection);
    });
}
static void run_receiver(const struct axis_xpc_manifest m){
    // One accepted peer, no cross-connection transfer or reconnection. Bind
    // all transitions to one serial queue and a hard monotonic deadline.
    receiver_manifest=m;receiver_queue=dispatch_queue_create("com.axis.local.chatXPCQA.receiver.once",DISPATCH_QUEUE_SERIAL);
    xpc_main(accept_receiver);
}
#else
static int run_helper(const struct axis_xpc_manifest m){
    dispatch_queue_t q=dispatch_queue_create("com.axis.local.chatXPCQA.helper.once",DISPATCH_QUEUE_SERIAL);
    xpc_connection_t connection=xpc_connection_create(FIX_RECEIVER,q);
    if(!connection)return 77;
    if(!arm_fixture(connection,&m,false)){xpc_connection_cancel(connection);return 77;}
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    __block struct axis_xpc_flow flow={.receiver=false};__block bool terminal=false;__block int status=78;
    void (^finish)(int)=^(int code){if(terminal)return;terminal=true;status=code;xpc_connection_cancel(connection);dispatch_semaphore_signal(done);};
    xpc_connection_set_event_handler(connection,^(xpc_object_t event){
        if(terminal)return;
        if(xpc_get_type(event)!=XPC_TYPE_DICTIONARY){finish(78);return;}
        if(flow.step==0){
            const char *nonce=axis_xpc_string(event,"nonce"),*binding=axis_xpc_string(event,"binding"),*input=axis_xpc_string(event,"input");
            if(!nonce||!binding||!input||!axis_xpc_str_eq(event,"manifest",m.digest)||!axis_xpc_hash_equal(FIX_PROMPT,strlen(FIX_PROMPT),input)){finish(78);return;}
            memcpy(flow.scope.nonce,nonce,65);memcpy(flow.scope.binding,binding,65);memcpy(flow.scope.input,input,65);memcpy(flow.scope.manifest,m.digest,65);
            if(!axis_xpc_flow_step(&flow,event,true)){finish(78);return;}
            xpc_object_t ack=base_wire(&flow.scope,AXIS_XPC_ACK),ready=base_wire(&flow.scope,AXIS_XPC_READY);
            if(!axis_xpc_flow_step(&flow,ack,false)||!axis_xpc_flow_step(&flow,ready,false)){finish(78);return;}
            xpc_connection_send_message(connection,ack);xpc_connection_send_message(connection,ready);return;
        }
        if(flow.step==3){
            if(!axis_xpc_flow_step(&flow,event,true)){finish(78);return;}
            // Fixed synthetic result only, no model file, prompt selection,
            // external action or inference; proof of a ledger journey only.
            char digest[65];if(!sha(FIX_OUTPUT,strlen(FIX_OUTPUT),digest)){finish(78);return;}
            xpc_object_t result=base_wire(&flow.scope,AXIS_XPC_RESULT);xpc_dictionary_set_data(result,"data",FIX_OUTPUT,strlen(FIX_OUTPUT));
            xpc_dictionary_set_string(result,"digest",digest);xpc_dictionary_set_uint64(result,"generated",1);xpc_dictionary_set_uint64(result,"units",strlen(FIX_OUTPUT));xpc_dictionary_set_uint64(result,"end",AXIS_CHAT_EOG);
            if(!axis_xpc_flow_step(&flow,result,false)){finish(78);return;}
            xpc_connection_send_message(connection,result);return;
        }
        if(flow.step==5&&commit_valid(event,&flow.scope)){finish(0);return;}finish(78);
    });
    xpc_connection_activate(connection);xpc_connection_send_message(connection,begin_wire(&m));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_SEC),q,^{finish(78);});
    if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,25*NSEC_PER_SEC)))return 78;
    return status;
}
#endif
int main(int argc,char **argv){
    @autoreleasepool {
        if(argc!=1){
            if(argc!=3||strcmp(argv[1],"--provision-public-manifest-hex"))return 77;
            enum axis_manifest_store_result result=provision_own_manifest(argv[2]);
            puts(result==AXIS_MANIFEST_COMMITTED?"QA own signed manifest committed; communication not started":result==AXIS_MANIFEST_UNCERTAIN?"QA own manifest durability uncertain; no retry or communication":"QA own manifest provisioning refused; communication not started");
            return result==AXIS_MANIFEST_COMMITTED?0:result==AXIS_MANIFEST_UNCERTAIN?78:77;
        }
        struct axis_xpc_manifest manifest;
        if(!load_fixture_manifest(&manifest)||!verify_self(&manifest,AXIS_XPC_FIXTURE_RECEIVER)){
            puts("QA signed XPC authority unavailable; no ledger or peer dispatch");return 77;
        }
#if AXIS_XPC_FIXTURE_RECEIVER
        run_receiver(manifest);return 78;
#else
        int status=run_helper(manifest);puts(status==0?"QA synthetic XPC ledger commit confirmed":"QA fixture result unconfirmed; no automatic replay");return status;
#endif
    }
}
