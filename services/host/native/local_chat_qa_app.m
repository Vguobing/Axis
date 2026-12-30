// Separate native local-only preview helper source. Never built, signed,
// launched or enabled by this change. No production Runner, remote bridge,
// model service, account or filesystem access beyond explicit single file.
// A future reviewed trusted receiver module must be linked to enable anything.
#define main axis_unused_chat_probe_entry
#include "no_network_helper_probe.c"
#undef main
#include "no_network_proxy_env.h"
#include "local_model_inference.h"
#include "local_chat_inference.h"
#include "local_chat_container_channel.h"
#include <sys/file.h>
#include <sys/resource.h>
#include <signal.h>
#include <stdatomic.h>
#include <limits.h>
#import <AppKit/AppKit.h>
#if !defined(AXIS_LOCAL_MODEL_PROFILE_LIGHT) || AXIS_LOCAL_MODEL_PROFILE_LIGHT != 1
#error Standalone local chat helper is fixed to the separately authorized LIGHT profile only
#endif

// The linked implementation must independently verify this helper's own
// complete signed artifact/manifest and exact entitlements, provision a
// pinned, non-caller-selectable Ed25519 receiver verification key, and bind
// the live trusted native receiver instance and the exact signed scope.
// No receiver implementation, key, build integration or runtime enablement
// is provided here. Defining the macro alone cannot produce a linked helper.
#if defined(AXIS_LOCAL_CHAT_TRUSTED_RECEIVER_V1) && AXIS_LOCAL_CHAT_TRUSTED_RECEIVER_V1 == 1
extern bool axis_chat_receiver_bootstrap_verified(const struct axis_chat_scope *,const char *bundleId);
extern bool axis_chat_receiver_current_verified(const struct axis_chat_scope *);
extern bool axis_chat_receiver_ed25519_verified(const unsigned char *,size_t,const unsigned char [64]);
#else
static bool axis_chat_receiver_bootstrap_verified(const struct axis_chat_scope *scope,const char *bundleId){(void)scope;(void)bundleId;return false;}
static bool axis_chat_receiver_current_verified(const struct axis_chat_scope *scope){(void)scope;return false;}
static bool axis_chat_receiver_ed25519_verified(const unsigned char *data,size_t n,const unsigned char sig[64]){(void)data;(void)n;(void)sig;return false;}
#endif

struct axis_chat_gate {
    struct axis_chat_scope scope;
    int dir;
    struct stat dirIdentity;
    char path[PATH_MAX];
    uint64_t lastWall,lastMono,revokeAtMono,heartbeatIssued;
    bool bootstrapped,runGranted;
    struct axis_chat_lease runGrant;
    atomic_bool revoked;
};
static int proxy_scrubbed;
static bool gate_clock(struct axis_chat_gate *g){
    const uint64_t wall=axis_chat_clock_ms(CLOCK_REALTIME),mono=axis_chat_clock_ms(CLOCK_MONOTONIC);
    if(!wall||!mono||wall<g->lastWall||mono<g->lastMono||mono>=g->revokeAtMono)return false;
    g->lastWall=wall;g->lastMono=mono;return true;
}
static bool gate_session(struct axis_chat_gate *g){
    if(!g||atomic_load(&g->revoked)||!g->bootstrapped||!axis_proxy_environment_empty()||!gate_clock(g)||
      !axis_chat_receiver_current_verified(&g->scope)||!axis_chat_private_directory(g->dir))return false;
    struct stat a,b;if(fstat(g->dir,&a)!=0||lstat(g->path,&b)!=0||!S_ISDIR(b.st_mode)||b.st_uid!=getuid()||(b.st_mode&0777)!=0700)return false;
    return a.st_dev==g->dirIdentity.st_dev&&a.st_ino==g->dirIdentity.st_ino&&
      b.st_dev==a.st_dev&&b.st_ino==a.st_ino&&a.st_birthtimespec.tv_sec==g->dirIdentity.st_birthtimespec.tv_sec&&
      a.st_birthtimespec.tv_nsec==g->dirIdentity.st_birthtimespec.tv_nsec;
}
static bool gate_live(struct axis_chat_gate *g){
    if(!gate_session(g))return false;
    struct axis_chat_lease lease;
    if(axis_chat_read_signed_control(g->dir,"heartbeat.txt","HEARTBEAT",&g->scope,g->lastWall,axis_chat_receiver_ed25519_verified,&lease,NULL,NULL)!=1||
      lease.issued<g->heartbeatIssued)return false;
    g->heartbeatIssued=lease.issued;
    if(g->runGranted){
        struct axis_chat_lease check;
        if(axis_chat_read_signed_control(g->dir,"run-grant.txt","RUN_GRANT",&g->scope,g->lastWall,axis_chat_receiver_ed25519_verified,&check,NULL,NULL)!=1||
          check.issued!=g->runGrant.issued||check.expires!=g->runGrant.expires)return false;
    }
    return gate_clock(g)&&g->lastWall>=lease.issued&&g->lastWall<lease.expires&&
      (!g->runGranted||g->lastWall<g->runGrant.expires)&&!atomic_load(&g->revoked);
}
static bool current_chat_run(void *opaque){
    struct axis_chat_gate *g=opaque;
    return g&&g->runGranted&&gate_live(g);
}
static bool wait_control(struct axis_chat_gate *g,const char *name,const char *verb,bool requireHeartbeat,struct axis_chat_lease *lease,unsigned char *body,size_t *bodyBytes){
    const uint64_t start=axis_chat_clock_ms(CLOCK_MONOTONIC);
    if(!start)return false;
    while(1){
        uint64_t now=axis_chat_clock_ms(CLOCK_MONOTONIC);
        if(!now||now<start||now-start>=120000||!gate_session(g)||(requireHeartbeat&&!gate_live(g)))return false;
        int r=axis_chat_read_signed_control(g->dir,name,verb,&g->scope,g->lastWall,axis_chat_receiver_ed25519_verified,lease,body,bodyBytes);
        if(r<0)return false;
        if(r==1)return gate_live(g);
        struct timespec delay={.tv_sec=0,.tv_nsec=100000000};nanosleep(&delay,NULL);
    }
}
static bool private_selection_entitlements(void){
    SecTaskRef task=SecTaskCreateFromSelf(kCFAllocatorDefault);if(!task)return false;
    const bool ok=effective_entitlements()&&entitlement_true(task,CFSTR("com.apple.security.files.user-selected.read-only"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.files.user-selected.read-write"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.files.downloads.read-write"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.files.downloads.read-only"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.temporary-exception.files.absolute-path.read-only"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.automation.apple-events"));
    CFRelease(task);return ok;
}
static bool bounded_memory(uint64_t *available){
    uint64_t total=0;return axis_available_memory(&total,available)&&axis_memory_gate(total,*available);
}
static bool arm_cpu_and_wall(void){
    struct rlimit cap;
    if(getrlimit(RLIMIT_CPU,&cap)!=0)return false;
    if(cap.rlim_cur>90)cap.rlim_cur=90;if(cap.rlim_max>100)cap.rlim_max=100;
    if(cap.rlim_cur>cap.rlim_max)cap.rlim_cur=cap.rlim_max;
    if(!cap.rlim_cur||setrlimit(RLIMIT_CPU,&cap)!=0)return false;
    if(signal(SIGALRM,SIG_DFL)==SIG_ERR)return false;
    alarm(120);
    return true;
}
static bool receipt(struct axis_chat_gate *g,const char *name,const char *verb,const char *tail){
    if(!axis_chat_scope_valid(&g->scope)||!axis_chat_private_directory(g->dir))return false;
    char line[1024];int n=snprintf(line,sizeof(line),AXIS_CHAT_WIRE_PREFIX " %s %s %s %s %s %s%s%s\n",
      verb,g->scope.nonce,g->scope.binding,g->scope.manifest,AXIS_CHAT_MODEL_SHA256,g->scope.input,tail?" ":"",tail?tail:"");
    return n>0&&(size_t)n<sizeof(line)&&axis_chat_write_receipt_once(g->dir,name,line,(size_t)n);
}
// Additional prompt visual integrity constraint for this first human approval
// surface: refuse invisible direction overrides and CR rather than altering
// literal text. Valid normal Unicode and emoji joiners remain unchanged.
static NSString *review_text(const unsigned char *bytes,size_t n){
    NSString *s=[[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
    if(!s||s.length>AXIS_CHAT_PROMPT_UTF16)return nil;
    for(NSUInteger i=0;i<s.length;i++){
        unichar u=[s characterAtIndex:i];
        if(u==13||u==0x061c||u==0x200b||u==0x200e||u==0x200f||(u>=0x202a&&u<=0x202e)||(u>=0x2060&&u<=0x206f)||u==0xfeff)return nil;
    }
    return s;
}
@interface AxisLocalChatQA : NSObject <NSApplicationDelegate> {
    struct axis_chat_gate _gate;
    unsigned char _prompt[AXIS_CHAT_PROMPT_BYTES];
    size_t _promptBytes;
    bool _probeAttempted,_choiceAttempted,_runAttempted,_receiverReady,_terminal,_hashing;
    int _modelFD;
    struct stat _modelStat;
}
@property(strong) NSWindow *window;
@property(strong) NSTextField *label;
@property(strong) NSTextView *promptView;
@property(strong) NSButton *probeButton,*chooseButton,*confirmButton,*runButton;
@property(strong) NSURL *selection;
@property(assign) BOOL securityScope;
@end
@implementation AxisLocalChatQA
- (void)disableActions {
    self.probeButton.enabled=NO;self.chooseButton.enabled=NO;self.confirmButton.enabled=NO;self.runButton.enabled=NO;
}
- (void)clearPrompt {
    axis_chat_zero(_prompt,sizeof(_prompt));_promptBytes=0;
    self.promptView.string=@"";self.confirmButton.state=NSControlStateValueOff;
}
- (void)closeSelection {
    if(_modelFD>=0){close(_modelFD);_modelFD=-1;}
    if(self.securityScope&&self.selection)[self.selection stopAccessingSecurityScopedResource];
    self.securityScope=NO;self.selection=nil;self.runButton.enabled=NO;self.confirmButton.enabled=NO;
}
- (void)failFixed:(const char *)reason label:(NSString *)text {
    [self disableActions];[self clearPrompt];[self closeSelection];
    self.label.stringValue=text;
    if(!_terminal){
        _terminal=true;
        if(_gate.bootstrapped&&_gate.dir>=0)(void)receipt(&_gate,"99-fail.txt","FAIL",reason);
    }
    atomic_store(&_gate.revoked,true);
}
- (void)applicationDidFinishLaunching:(NSNotification *)notice {
    (void)notice;_modelFD=-1;_gate.dir=-1;atomic_init(&_gate.revoked,false);
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,730,570) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"Axis · 本机单轮聊天（独立预览）";self.window.releasedWhenClosed=NO;
    self.label=[NSTextField wrappingLabelWithString:@"仅限本人确认的一次非私密短文本，固定本机模型，不联网、不使用工具、不读取聊天历史。"];
    self.label.frame=NSMakeRect(24,410,682,133);self.label.font=[NSFont systemFontOfSize:14];
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(24,149,682,255)];
    scroll.hasVerticalScroller=YES;scroll.borderType=NSBezelBorder;
    self.promptView=[[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    self.promptView.editable=NO;self.promptView.selectable=NO;self.promptView.richText=NO;
    self.promptView.font=[NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightRegular];
    self.promptView.automaticQuoteSubstitutionEnabled=NO;self.promptView.automaticDashSubstitutionEnabled=NO;
    self.promptView.verticallyResizable=YES;self.promptView.horizontallyResizable=NO;
    self.promptView.textContainer.widthTracksTextView=YES;
    self.promptView.defaultParagraphStyle=[NSParagraphStyle defaultParagraphStyle];
    scroll.documentView=self.promptView;
    self.confirmButton=[NSButton checkboxWithTitle:@"我已阅读上方完整原文并确认不含私密内容" target:self action:@selector(reviewChanged:)];
    self.confirmButton.frame=NSMakeRect(24,108,682,31);
    self.probeButton=[NSButton buttonWithTitle:@"1. 验证本机隔离" target:self action:@selector(probeOnce:)];
    self.chooseButton=[NSButton buttonWithTitle:@"2. 只读选择固定模型" target:self action:@selector(chooseOnce:)];
    self.runButton=[NSButton buttonWithTitle:@"3. 明确运行一次" target:self action:@selector(runOnce:)];
    self.probeButton.frame=NSMakeRect(24,46,205,39);self.chooseButton.frame=NSMakeRect(244,46,225,39);self.runButton.frame=NSMakeRect(484,46,222,39);
    for(NSView *view in @[self.label,scroll,self.confirmButton,self.probeButton,self.chooseButton,self.runButton])[self.window.contentView addSubview:view];
    [self disableActions];
    NSArray<NSString *> *args=NSProcessInfo.processInfo.arguments;
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
    NSString *prefix=@"com.axis.qa.localchat.light-fixed.";
    // Args carry ONLY synthetic socket endpoints + nonce and digest identity,
    // never user text, model path, generated output or receiver signing key.
    bool valid=args.count==10&&bundle&&[bundle hasPrefix:prefix]&&bundle.length==prefix.length+36;
    if(valid){
        NSString *suffix=[bundle substringFromIndex:prefix.length];NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:suffix];
        valid=uuid&&[uuid.UUIDString.lowercaseString isEqualToString:suffix];
    }
    if(valid){
        for(NSUInteger i=1;i<=4;i++){const char *p=args[i].UTF8String;valid=valid&&p&&p[0]!='0'&&port(p)!=0;}
        valid=valid&&fixture_socket_path(args[5].fileSystemRepresentation);
        for(NSUInteger i=6;i<=9;i++)valid=valid&&axis_chat_hex64_valid(args[i].UTF8String);
    }
    if(valid){
        memcpy(_gate.scope.nonce,args[6].UTF8String,65);memcpy(_gate.scope.binding,args[7].UTF8String,65);
        memcpy(_gate.scope.manifest,args[8].UTF8String,65);memcpy(_gate.scope.input,args[9].UTF8String,65);
        valid=proxy_scrubbed&&private_selection_entitlements()&&axis_proxy_environment_empty()&&
          axis_chat_receiver_bootstrap_verified(&_gate.scope,bundle.UTF8String);
    }
    if(valid){
        _gate.bootstrapped=true;_gate.lastWall=axis_chat_clock_ms(CLOCK_REALTIME);_gate.lastMono=axis_chat_clock_ms(CLOCK_MONOTONIC);
        _gate.revokeAtMono=_gate.lastMono+AXIS_CHAT_REVIEW_TTL;
        valid=_gate.lastWall&&_gate.lastMono&&axis_chat_receiver_current_verified(&_gate.scope);
    }
    if(valid){
        self.probeButton.enabled=YES;
        self.label.stringValue=@"已核对独立签名受信范围；第一步仅验证五项本机传输隔离。尚未接收文本或读取权重。";
    }else{
        atomic_store(&_gate.revoked,true);
        self.label.stringValue=@"可信原生 receiver、受信签名范围或本次独立许可尚未核实。所有操作关闭；没有读取权重、运行模型或接受未验证文本。";
    }
    [self.window center];[self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
}
- (void)probeOnce:(id)sender {
    (void)sender;if(_terminal||_probeAttempted||!_gate.bootstrapped||atomic_load(&_gate.revoked))return;
    _probeAttempted=true;self.probeButton.enabled=NO;
    if(!gate_clock(&_gate)||!axis_chat_receiver_current_verified(&_gate.scope)||!private_selection_entitlements()||!axis_proxy_environment_empty()){
        [self failFixed:"environment" label:@"当前独立许可或本进程隔离未确认。"];return;
    }
    NSArray<NSString *> *args=NSProcessInfo.processInfo.arguments;
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier,*home=NSHomeDirectory();
    if(![home hasSuffix:[NSString stringWithFormat:@"/Library/Containers/%@/Data",bundle]]){
        [self failFixed:"container_identity" label:@"未确认本 App 自己的独立沙盒目录。"];return;
    }
    int k=snprintf(_gate.path,sizeof(_gate.path),"%s/%s/%s",home.fileSystemRepresentation,AXIS_CHAT_WIRE_DIR,_gate.scope.nonce);
    if(k<=0||(size_t)k>=sizeof(_gate.path)){
        [self failFixed:"container_identity" label:@"本 App 私有会话目录无效。"];return;
    }
    _gate.dir=axis_chat_new_session(home.fileSystemRepresentation,&_gate.scope);
    if(_gate.dir<0||fstat(_gate.dir,&_gate.dirIdentity)!=0||!gate_session(&_gate)){
        [self failFixed:"container_identity" label:@"无法建立当前唯一的私有会话。"];return;
    }
    int ports[]={port(args[1].UTF8String),port(args[2].UTF8String),port(args[3].UTF8String),port(args[4].UTF8String)};
    const char *path=args[5].fileSystemRepresentation;
    if(!ports[0]||!ports[1]||!ports[2]||!ports[3]||!fixture_socket_path(path)){
        [self failFixed:"probe_params" label:@"独立隔离验证参数非法。"];return;
    }
    const char *denials[5]={0};
    for(int i=0;i<5;i++){
        if(!gate_session(&_gate)){[self failFixed:"probe_scope" label:@"许可变化，终止验证。"];return;}
        int blocked=i==0?v4(SOCK_STREAM,ports[0]):i==1?v6(SOCK_STREAM,ports[1]):i==2?v4(SOCK_DGRAM,ports[2]):i==3?v6(SOCK_DGRAM,ports[3]):local_proxy(path);
        if(!blocked){[self failFixed:"local_probe" label:@"本进程未证明全部五项传输被系统拒绝。"];return;}
        denials[i]=probe_last_errno==EPERM?"EPERM":"EACCES";
    }
    char tail[64];int n=snprintf(tail,sizeof(tail),"%s %s %s %s %s",denials[0],denials[1],denials[2],denials[3],denials[4]);
    if(n<=0||(size_t)n>=sizeof(tail)||!gate_session(&_gate)||!receipt(&_gate,"01-probe.txt","PROBE",tail)){
        [self failFixed:"receipt_write" label:@"隔离验证回执未确认。"];return;
    }
    self.label.stringValue=@"本机五项隔离被系统拒绝，等待独立 receiver 实际零额外流量及签名授权。";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        struct axis_chat_lease lease;
        bool ok=wait_control(&self->_gate,"grant.txt","GRANT",false,&lease,NULL,NULL)&&
          wait_control(&self->_gate,"input.txt","INPUT",true,&lease,self->_prompt,&self->_promptBytes);
        dispatch_async(dispatch_get_main_queue(),^{
            NSString *text=ok&&gate_live(&self->_gate)?review_text(self->_prompt,self->_promptBytes):nil;
            if(!text){[self failFixed:"receiver_or_input" label:@"受信原文、摘要或当前许可未确认，未读取权重。"];return;}
            self.promptView.string=text;
            [self.promptView scrollRangeToVisible:NSMakeRange(0,0)];
            self.chooseButton.enabled=YES;
            self.label.stringValue=@"上方仅显示经过本次受信签名和摘要验证的完整原文，不自动执行。请检查原文，再明确选择唯一固定模型文件；最后勾选确认并运行一次。";
        });
    });
}
- (void)chooseOnce:(id)sender {
    (void)sender;if(_terminal||_choiceAttempted||!_promptBytes)return;
    if(!gate_live(&_gate)){[self failFixed:"selection_stale" label:@"当前签名许可已失效，未读取权重。"];return;}
    _choiceAttempted=true;self.chooseButton.enabled=NO;
    NSOpenPanel *panel=NSOpenPanel.openPanel;panel.canChooseFiles=YES;panel.canChooseDirectories=NO;panel.allowsMultipleSelection=NO;panel.resolvesAliases=NO;
    panel.prompt=@"只读选择";panel.message=@"仅选择经过独立确认的轻量固定模型文件，不复制、不修改，不会自动运行。";
    [panel beginWithCompletionHandler:^(NSModalResponse response){
        if(response!=NSModalResponseOK||panel.URLs.count!=1||!gate_live(&self->_gate)){
            [self failFixed:"selection_cancelled_or_stale" label:@"未选择文件或许可已失效。"];return;
        }
        NSURL *u=panel.URL;
        if(!u.isFileURL||![u.lastPathComponent isEqualToString:@AXIS_MODEL_FILENAME]){
            [self failFixed:"selection_wrong" label:@"不符合本次固定模型文件名，未读取。"];return;
        }
        self.selection=u;self.securityScope=[u startAccessingSecurityScopedResource];
        int fd=open(u.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
        struct stat s;
        if(fd<0||fstat(fd,&s)!=0||!axis_model_shape(&s)||s.st_uid!=getuid()||flock(fd,LOCK_SH|LOCK_NB)!=0){
            if(fd>=0)close(fd);[self failFixed:"selection_metadata" label:@"文件身份或只读锁未确认。"];return;
        }
        self->_modelFD=fd;self->_modelStat=s;
        uint64_t available=0;
        if(!bounded_memory(&available)||!gate_live(&self->_gate)){
            [self failFixed:"resource_preflight" label:@"内存资源或许可不足，未加载。"];return;
        }
        self->_hashing=true;signal(SIGALRM,SIG_DFL);alarm(60);
        self.label.stringValue=@"只读校验固定模型哈希（没有加载、没有推理）…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            bool ok=gate_live(&self->_gate)&&axis_hash_model_fd(fd,&s)&&gate_live(&self->_gate);
            dispatch_async(dispatch_get_main_queue(),^{
                alarm(0);self->_hashing=false;uint64_t mem=0;
                if(!ok||!gate_live(&self->_gate)||!bounded_memory(&mem)){
                    [self failFixed:"artifact_or_resource" label:@"固定模型哈希、资源或许可未确认。"];return;
                }
                char tail[128];int count=snprintf(tail,sizeof(tail),"%llu %llu %llu",(unsigned long long)AXIS_MODEL_BYTES,(unsigned long long)mem,(unsigned long long)AXIS_REQUIRED_AVAILABLE);
                if(count<=0||(size_t)count>=sizeof(tail)||!receipt(&self->_gate,"02-selected.txt","SELECTED",tail)){
                    [self failFixed:"selection_receipt" label:@"选择回执未确认，不运行。"];return;
                }
                self.label.stringValue=@"固定轻量模型全量 SHA256 与只读 FD 已核对，等待当前受信 receiver 确认。";
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                    struct axis_chat_lease lease;bool ready=wait_control(&self->_gate,"ready.txt","READY",true,&lease,NULL,NULL);
                    dispatch_async(dispatch_get_main_queue(),^{
                        if(!ready||!gate_live(&self->_gate)){[self failFixed:"ready_unknown" label:@"未收到本次选择的可靠签名确认。"];return;}
                        self->_receiverReady=true;self.confirmButton.enabled=YES;
                        self.label.stringValue=@"独立 receiver 已确认固定文件。再次检查上方完整原文；勾选非私密内容确认后，可明确运行一次。";
                    });
                });
            });
        });
    }];
}
- (void)reviewChanged:(id)sender {
    (void)sender;
    if(_terminal||_runAttempted||!_receiverReady||!gate_live(&_gate)){
        [self failFixed:"review_stale" label:@"当前许可已失效，不运行。"];return;
    }
    self.runButton.enabled=self.confirmButton.state==NSControlStateValueOn;
}
- (void)runOnce:(id)sender {
    (void)sender;
    if(_terminal||_runAttempted||!_receiverReady||_hashing||_modelFD<0||self.confirmButton.state!=NSControlStateValueOn)return;
    _runAttempted=true;[self disableActions];
    NSString *verifiedText=review_text(_prompt,_promptBytes);uint64_t available=0;
    char digest[65]={0};
    if(!verifiedText||![verifiedText isEqualToString:self.promptView.string]||!axis_chat_hash_bytes(_prompt,_promptBytes,digest)||strcmp(digest,_gate.scope.input)||
      !gate_live(&_gate)||!bounded_memory(&available)||!receipt(&_gate,"03-run.txt","RUN",NULL)){
        [self failFixed:"run_intent_unknown" label:@"明确授权的原文、资源或当前 receiver 许可未确认，未执行。"];return;
    }
    self.label.stringValue=@"等待本次明确运行请求的受信签名授权，模型尚未加载。";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        struct axis_chat_lease grant;bool ok=wait_control(&self->_gate,"run-grant.txt","RUN_GRANT",true,&grant,NULL,NULL);
        dispatch_async(dispatch_get_main_queue(),^{
            if(!ok||!gate_live(&self->_gate)){
                [self failFixed:"run_grant_unknown" label:@"本次独立运行授权未核实，未加载模型。"];return;
            }
            self->_gate.runGrant=grant;self->_gate.runGranted=true;
            const uint64_t mono=axis_chat_clock_ms(CLOCK_MONOTONIC);
            if(!mono||mono>=self->_gate.revokeAtMono){[self failFixed:"run_deadline" label:@"本次授权已过期。"];return;}
            // Independently bounded run window and signed wall expiry. No replay
            // or launch after an expired/stale explicit owner decision.
            self->_gate.revokeAtMono=mono+AXIS_CHAT_RUN_TTL;
            if(!gate_live(&self->_gate)||!arm_cpu_and_wall()){
                [self failFixed:"run_budget_or_lease" label:@"实际 CPU/时限或签名 lease 未核实，未运行。"];return;
            }
            self.label.stringValue=@"运行一次固定本机模型（最多 128 输出 token，120 秒），没有网络、工具或自动重试。";
            const int fd=self->_modelFD;const struct stat model=self->_modelStat;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                struct axis_chat_request request={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=self->_prompt,.prompt_bytes=self->_promptBytes};
                memcpy(request.model_digest,AXIS_CHAT_MODEL_SHA256,65);memcpy(request.input_digest,self->_gate.scope.input,65);
                struct axis_chat_result result={0};
                bool completed=axis_run_local_chat_fd(fd,&model,&request,current_chat_run,&self->_gate,&result);
                char envelope[AXIS_CHAT_WIRE_MAX+1]={0};
                size_t n=completed&&current_chat_run(&self->_gate)?axis_chat_format_result(&self->_gate.scope,&result,envelope,sizeof(envelope)):0;
                bool published=n&&current_chat_run(&self->_gate)&&axis_chat_write_receipt_once(self->_gate.dir,"04-result.txt",envelope,n);
                axis_chat_zero(envelope,sizeof(envelope));axis_chat_result_reset(&result);axis_chat_zero(&request,sizeof(request));
                dispatch_async(dispatch_get_main_queue(),^{
                    alarm(0);[self closeSelection];[self clearPrompt];
                    if(!published){
                        [self failFixed:"run_unconfirmed" label:@"本次运行结果未确认；没有发布部分正文，不自动重试。"];return;
                    }
                    self->_terminal=true;
                    self.label.stringValue=@"本机原生完整回执已交给独立 receiver，权威日志尚需另行确认。不能以此界面判断聊天已成功写入。";
                });
            });
        });
    });
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;atomic_store(&_gate.revoked,true);return YES;
}
- (void)applicationWillTerminate:(NSNotification *)notice {
    (void)notice;atomic_store(&_gate.revoked,true);
    // Process exit owns its FD cleanup. Do not race an in-flight worker by
    // closing/reassigning the selected FD or erasing its buffer here.
}
@end
int main(int argc,const char **argv){
    (void)argc;(void)argv;proxy_scrubbed=axis_proxy_scrub();
    @autoreleasepool{
        NSApplication *app=NSApplication.sharedApplication;app.activationPolicy=NSApplicationActivationPolicyRegular;
        __attribute__((objc_precise_lifetime)) AxisLocalChatQA *delegate=[AxisLocalChatQA new];app.delegate=delegate;[app run];
    }
    return 0;
}
