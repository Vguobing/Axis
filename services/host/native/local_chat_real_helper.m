// Standalone single-turn native LIGHT preview. No model/AI unless separately
// signed, provisioned, private probes passed, user chose exact read-only FD and
// explicitly reviewed the original prompt, and a real authenticated receiver
// committed the unique dispatch. No account, tools, Node, or file receipt.
#import <AppKit/AppKit.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <sys/resource.h>
#include <sys/file.h>
#include <signal.h>
#include <time.h>
#include <dlfcn.h>
#include <pwd.h>
#include "local_chat_guided_state.h"
#define AXIS_REAL_PREVIEW_RECEIVER 0
#include "local_chat_real_manifest.h"
#include "local_chat_real_wire.h"
#include "local_chat_inference.h"
#include "local_model_inference.h"
#include "no_network_proxy_env.h"
#include "local_chat_real_runtime_verify.h"
#define main axis_unused_real_probe_main
#include "no_network_helper_probe.c"
#undef main
#if !defined(AXIS_LOCAL_MODEL_PROFILE_LIGHT) || AXIS_LOCAL_MODEL_PROFILE_LIGHT != 1
#error Real preview requires the fixed LIGHT profile
#endif
struct real_run_gate { atomic_bool current, revoked; atomic_uint_fast64_t deadline; };
static uint64_t mono_seconds(void){struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t)||t.tv_sec<0)return 0;return (uint64_t)t.tv_sec;}
static bool live_run(void *opaque){struct real_run_gate *g=opaque;uint64_t now=mono_seconds();return g&&now&&atomic_load(&g->current)&&!atomic_load(&g->revoked)&&now<atomic_load(&g->deadline)&&axis_proxy_environment_empty();}
static bool budget(void){struct rlimit cap;if(getrlimit(RLIMIT_CPU,&cap))return false;if(cap.rlim_cur>90)cap.rlim_cur=90;if(cap.rlim_max>100)cap.rlim_max=100;
    if(cap.rlim_cur>cap.rlim_max)cap.rlim_cur=cap.rlim_max;if(!cap.rlim_cur||setrlimit(RLIMIT_CPU,&cap)||signal(SIGALRM,SIG_DFL)==SIG_ERR)return false;alarm(120);return true;}
// A thin AppKit executable must not cause Homebrew/llama runtime or CPU
// plugin code to load before actual self/manifest/resource verification.
// The exact same-Team signed nested library has only vetted local dependency
// names and is loaded after hard sandbox probe, never a user/argv path.
static void *runtime_handle;
static struct axis_runtime_graph_identity runtime_identity;
static bool (*runtime_memory)(uint64_t *,uint64_t *);
static bool (*runtime_hash)(int,const struct stat *);
static bool (*runtime_chat)(int,const struct stat *,const struct axis_chat_request *,bool (*)(void *),void *,axis_chat_runtime_verifier,void *,struct axis_chat_result *);
static bool symbol_from_runtime(const void *symbol,const char *path){
    Dl_info info;char canonical[PATH_MAX];return symbol&&dladdr(symbol,&info)&&info.dli_fname&&realpath(info.dli_fname,canonical)&&!strcmp(canonical,path);
}
static bool load_fixed_runtime(const struct axis_real_manifest *m){
    if(runtime_handle||!verify_runtime_graph(m,NULL,&runtime_identity))return false;
    const char *root=NSBundle.mainBundle.bundlePath.fileSystemRepresentation;char path[PATH_MAX];struct stat before,after;
    if(!runtime_path(root,axis_runtime_relative[0],path,&before))return false;
    void *handle=dlopen(path,RTLD_NOW|RTLD_LOCAL);if(!handle)return false;
    runtime_memory=(bool(*)(uint64_t *,uint64_t *))dlsym(handle,"axis_available_memory");
    runtime_hash=(bool(*)(int,const struct stat *))dlsym(handle,"axis_hash_model_fd");
    runtime_chat=(bool(*)(int,const struct stat *,const struct axis_chat_request *,bool(*)(void *),void *,axis_chat_runtime_verifier,void *,struct axis_chat_result *))dlsym(handle,"axis_run_local_chat_fd_verified");
    if(!symbol_from_runtime((const void*)runtime_memory,path)||!symbol_from_runtime((const void*)runtime_hash,path)||!symbol_from_runtime((const void*)runtime_chat,path)||lstat(path,&after)||!runtime_stat_same(&before,&after)||!verify_runtime_graph(m,NULL,&runtime_identity)){
        runtime_memory=NULL;runtime_hash=NULL;runtime_chat=NULL;dlclose(handle);return false;
    }
    runtime_handle=handle;return true;
}
struct real_runtime_gate {const struct axis_real_manifest *manifest;struct real_run_gate *lease;unsigned nextStage;};
static bool live_resource_graph(void *opaque,const char *plugin,enum axis_chat_runtime_stage stage){
    struct real_runtime_gate *g=opaque;if(!g||!plugin||(unsigned)stage!=g->nextStage||!live_run(g->lease)||!verify_runtime_graph(g->manifest,plugin,&runtime_identity)||!live_run(g->lease))return false;
    g->nextStage++;return true;
}
static bool memory_ok(void){uint64_t total=0,freeBytes=0;return runtime_memory&&runtime_memory(&total,&freeBytes)&&axis_memory_gate(total,freeBytes);}
static NSData *review_prompt(NSString *s){
    NSData *bytes=[s dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!bytes.length||bytes.length>AXIS_CHAT_PROMPT_BYTES||s.length>AXIS_CHAT_PROMPT_UTF16)return nil;
    for(NSUInteger i=0;i<s.length;i++){unichar u=[s characterAtIndex:i];if(u==13||u==0x061c||u==0x200b||u==0x200e||u==0x200f||(u>=0x202a&&u<=0x202e)||(u>=0x2060&&u<=0x206f)||u==0xfeff)return nil;}
    struct axis_chat_request r={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=bytes.bytes,.prompt_bytes=bytes.length};
    memcpy(r.model_digest,AXIS_CHAT_MODEL_SHA256,65);if(!sha(bytes.bytes,bytes.length,r.input_digest)||!axis_chat_validate_request(&r))return nil;return bytes;
}
@interface AxisRealChatPreview : NSObject<NSApplicationDelegate, NSTextViewDelegate, NSWindowDelegate> {
    struct axis_real_manifest _manifest;struct axis_xpc_flow _flow;struct real_run_gate _gate;
    int _modelFD;struct stat _modelStat;unsigned char _prompt[AXIS_CHAT_PROMPT_BYTES];size_t _promptBytes;
    struct axis_chat_result _result;char _inputDigest[65],_reviewedDigest[65];
    unsigned char _reviewedPrompt[AXIS_CHAT_PROMPT_BYTES];size_t _reviewedBytes;
    bool _trust,_probed,_selected,_choosing,_hashing,_attempted,_terminal; // main queue UI only
    enum axis_guided_stage _stage;bool _windowEvidence; // main queue only
    bool _wireTerminal; // event queue only
    uint64_t _wireDeadline;
    dispatch_queue_t _wireQueue;xpc_connection_t _connection;
}
@property(strong) NSWindow *window;
@property(strong) NSTextField *status,*stepLabel,*stageTitle,*fixedFilename;
@property(strong) NSScrollView *questionScroll,*resultScroll;
@property(strong) NSProgressIndicator *progress;
@property(strong) NSTextView *editor,*output;
@property(strong) NSButton *probeButton,*chooseButton,*confirmButton,*runButton;
@property(strong) NSURL *selection;
@property(assign) BOOL securityScope;
@end
@implementation AxisRealChatPreview
static void guided_marker(const char *fixed){puts(fixed);fflush(stdout);}
- (void)lockUI {self.probeButton.enabled=NO;self.chooseButton.enabled=NO;self.confirmButton.enabled=NO;self.runButton.enabled=NO;self.editor.editable=NO;}
- (void)clearReview {self.confirmButton.state=NSControlStateValueOff;axis_chat_zero(_reviewedPrompt,sizeof(_reviewedPrompt));axis_chat_zero(_reviewedDigest,sizeof(_reviewedDigest));_reviewedBytes=0;}
- (void)updateRun {NSData *actual=review_prompt(self.editor.string);self.runButton.enabled=_stage==AXIS_GUIDE_REVIEW&&_trust&&_probed&&_selected&&!_attempted&&!_terminal&&!_hashing&&self.confirmButton.state==NSControlStateValueOn&&![self.editor hasMarkedText]&&axis_guided_prompt_in_scope(actual.bytes,actual.length)&&axis_real_review_match(_reviewedPrompt,_reviewedBytes,_reviewedDigest,actual.bytes,actual.length);}
- (void)renderStage:(NSString*)status {
    struct axis_guided_controls c=axis_guided_controls_for(_stage);[self lockUI];
    self.probeButton.hidden=!c.probe;self.chooseButton.hidden=!c.choose;self.fixedFilename.hidden=!c.filename;self.questionScroll.hidden=!c.question;self.confirmButton.hidden=!c.confirm;self.runButton.hidden=!c.run;self.progress.hidden=!c.progress;self.resultScroll.hidden=YES;
    if(c.progress)[self.progress startAnimation:nil];else [self.progress stopAnimation:nil];
    self.window.defaultButtonCell=nil; // never default Return to inference
    switch(_stage){
        case AXIS_GUIDE_SECURITY:self.stepLabel.stringValue=@"第一步 · 安全检查";self.stageTitle.stringValue=@"先确认在本机安全运行";self.probeButton.enabled=_trust;break;
        case AXIS_GUIDE_SECURITY_CHECK:self.stepLabel.stringValue=@"第一步 · 正在检查";self.stageTitle.stringValue=@"正在检查本机环境";break;
        case AXIS_GUIDE_CHOOSE:self.stepLabel.stringValue=@"第二步 · 选择模型";self.stageTitle.stringValue=@"请选择已经下载的模型文件";self.chooseButton.enabled=_trust&&_probed;break;
        case AXIS_GUIDE_PICKER:self.stepLabel.stringValue=@"第二步 · 文件选择";self.stageTitle.stringValue=@"请在文件窗口选择这个文件";break;
        case AXIS_GUIDE_FILE_CHECK:self.stepLabel.stringValue=@"第二步 · 正在核对";self.stageTitle.stringValue=@"正在核对模型文件";break;
        case AXIS_GUIDE_REVIEW:self.stepLabel.stringValue=@"第三步 · 核对问题";self.stageTitle.stringValue=@"这次只在本机回答一个问题";self.editor.editable=YES;self.confirmButton.enabled=YES;[self updateRun];break;
        case AXIS_GUIDE_RUNNING:self.stepLabel.stringValue=@"第四步 · 等待结果";self.stageTitle.stringValue=@"正在等待本机回答";break;
        case AXIS_GUIDE_TERMINAL:self.stepLabel.stringValue=@"本次验证已结束";self.stageTitle.stringValue=@"验证结果";break;
    }
    self.status.stringValue=status;
    // Only move focus inside the already activated independent window; do
    // not steal another app's focus or repeat external activation.
    if(self.window.isKeyWindow){if(c.choose)[self.window makeFirstResponder:self.chooseButton];else if(c.question)[self.window makeFirstResponder:self.editor];else if(c.probe)[self.window makeFirstResponder:self.probeButton];}
}
- (BOOL)go:(enum axis_guided_stage)stage status:(NSString*)status {if(!axis_guided_transition(_stage,stage))return NO;_stage=stage;[self renderStage:status];return YES;}
- (void)emitWindowEvidence {if(!_windowEvidence&&self.window.isVisible&&self.window.isKeyWindow&&NSApp.isActive){_windowEvidence=true;guided_marker("AXIS_GUIDED_WINDOW_KEY_VISIBLE");}}
- (void)windowDidBecomeKey:(NSNotification*)note {(void)note;[self emitWindowEvidence];}
- (void)applicationDidBecomeActive:(NSNotification*)note {(void)note;[self emitWindowEvidence];}
- (void)windowWillClose:(NSNotification*)note {(void)note;guided_marker("AXIS_GUIDED_WINDOW_CLOSED");}
- (void)failed:(NSString*)reason {if(_terminal)return;_terminal=true;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);[self clearReview];[self go:AXIS_GUIDE_TERMINAL status:reason];self.stageTitle.stringValue=@"本次未完成，请勿重试";guided_marker("AXIS_GUIDED_STOPPED_UNCONFIRMED");}
- (void)failedCode:(const char*)code reason:(NSString*)reason {if(_terminal)return;guided_marker(code);[self failed:reason];}
- (BOOL)resourceGate:(NSString*)phase {
    uint64_t total=0,available=0;bool observed=runtime_memory&&runtime_memory(&total,&available);
    enum axis_guided_memory_state state=axis_guided_memory_classify(observed,total,available,AXIS_REQUIRED_AVAILABLE);
    if(state==AXIS_GUIDE_MEMORY_READY&&axis_memory_gate(total,available))return YES;
    if(state==AXIS_GUIDE_MEMORY_INSUFFICIENT){
        // Only coarse, fixed numeric resource evidence, never path/FD/weight.
        printf("AXIS_GUIDED_MEMORY_AVAILABLE_MIB=%llu REQUIRED_MIB=%llu\n",(unsigned long long)(available/(1024*1024)),(unsigned long long)((AXIS_REQUIRED_AVAILABLE+1024*1024-1)/(1024*1024)));fflush(stdout);
        NSString *message=[NSString stringWithFormat:@"当前系统可用内存约 %.2f GiB，本次需要至少 %.2f GiB。%@请关闭暂时不用的大程序，等测试负责人重新核验后安排；本次已停止，不会自动重试。",(double)available/(double)AXIS_GIB,(double)AXIS_REQUIRED_AVAILABLE/(double)AXIS_GIB,phase];
        [self failedCode:"AXIS_GUIDED_FAIL_MEMORY_LOW" reason:message];
    }else [self failedCode:"AXIS_GUIDED_FAIL_MEMORY_UNAVAILABLE" reason:[NSString stringWithFormat:@"无法确认本机可用内存。%@请等待负责人核验；本次不会自动重试。",phase]];
    return NO;
}
- (BOOL)trustGate:(NSString*)phase {
    if(!axis_proxy_environment_empty()){
        [self failedCode:"AXIS_GUIDED_FAIL_PROXY_ENV" reason:[NSString stringWithFormat:@"本次独立模型的代理环境未通过核对。%@请等待负责人处理。",phase]];return NO;
    }
    char exact[512];
    if(!axis_xpc_manifest_valid(&_manifest.peer)||!axis_xpc_requirement(&_manifest.peer.helper,exact)||!axis_xpc_check_self(exact)){
        [self failedCode:"AXIS_GUIDED_FAIL_SELF_SIGNATURE" reason:[NSString stringWithFormat:@"独立程序的实际自身代码签名身份未通过核对。%@请等待负责人处理。",phase]];return NO;
    }
    // verify_self also checks hardened entitlement/bundle seal/environment;
    // graph additionally checks exact resource paths, signatures and bytes.
    // Do not mislabel a mixed integrity/environment failure as a bad cert.
    if(!no_dyld_environment()||!verify_self(&_manifest,false)||!verify_runtime_graph(&_manifest,NULL,&runtime_identity)){
        [self failedCode:"AXIS_GUIDED_FAIL_RUNTIME_TRUST" reason:[NSString stringWithFormat:@"固定签名运行资源图、程序封包或运行环境未通过核对。%@请等待负责人处理。",phase]];return NO;
    }
    return YES;
}
- (void)closeSelection {
    if(_modelFD>=0){close(_modelFD);_modelFD=-1;}
    if(self.securityScope){[self.selection stopAccessingSecurityScopedResource];self.securityScope=NO;}self.selection=nil;
}
- (void)applicationDidFinishLaunching:(NSNotification*)note {
    (void)note;_modelFD=-1;atomic_init(&_gate.current,false);atomic_init(&_gate.revoked,false);atomic_init(&_gate.deadline,0);
    _stage=AXIS_GUIDE_SECURITY;
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,680,470) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];self.window.title=@"天枢 · 本机模型验证";self.window.releasedWhenClosed=NO;self.window.delegate=self;
    self.stepLabel=[NSTextField labelWithString:@"第一步 · 安全检查"];self.stepLabel.frame=NSMakeRect(28,420,624,24);self.stepLabel.font=[NSFont systemFontOfSize:14 weight:NSFontWeightMedium];self.stepLabel.textColor=NSColor.secondaryLabelColor;
    self.stageTitle=[NSTextField labelWithString:@"先确认在本机安全运行"];self.stageTitle.frame=NSMakeRect(28,371,624,38);self.stageTitle.font=[NSFont systemFontOfSize:25 weight:NSFontWeightSemibold];
    self.status=[NSTextField wrappingLabelWithString:@""];self.status.frame=NSMakeRect(28,304,624,64);self.status.font=[NSFont systemFontOfSize:15];
    self.fixedFilename=[NSTextField wrappingLabelWithString:@AXIS_MODEL_FILENAME];self.fixedFilename.frame=NSMakeRect(28,220,624,60);self.fixedFilename.font=[NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];self.fixedFilename.selectable=YES;self.fixedFilename.editable=NO;self.fixedFilename.toolTip=@"可选中文件名并复制";
    self.questionScroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(28,142,624,157)];self.questionScroll.hasVerticalScroller=YES;self.questionScroll.borderType=NSBezelBorder;
    self.editor=[[NSTextView alloc] initWithFrame:self.questionScroll.contentView.bounds];self.editor.delegate=self;self.editor.richText=NO;self.editor.automaticQuoteSubstitutionEnabled=NO;self.editor.automaticDashSubstitutionEnabled=NO;self.editor.textContainer.widthTracksTextView=YES;self.editor.verticallyResizable=YES;self.editor.font=[NSFont systemFontOfSize:17];self.questionScroll.documentView=self.editor;
    // Fixed nonprivate new test question is just editable draft, not consent.
    self.editor.string=@AXIS_GUIDED_APPROVED_QUESTION;
    self.resultScroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(28,32,624,267)];self.resultScroll.hasVerticalScroller=YES;self.resultScroll.borderType=NSBezelBorder;
    self.output=[[NSTextView alloc] initWithFrame:self.resultScroll.contentView.bounds];self.output.editable=NO;self.output.selectable=YES;self.output.richText=NO;self.output.textContainer.widthTracksTextView=YES;self.output.verticallyResizable=YES;self.output.font=[NSFont systemFontOfSize:17];self.resultScroll.documentView=self.output;
    self.progress=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(28,226,624,22)];self.progress.style=NSProgressIndicatorStyleBar;self.progress.indeterminate=YES;self.progress.displayedWhenStopped=NO;
    self.confirmButton=[NSButton checkboxWithTitle:@"我已核对上方完整问题，不含私密内容，同意本机运行一次。" target:self action:@selector(reviewChanged:)];self.confirmButton.frame=NSMakeRect(28,103,624,31);
    self.probeButton=[NSButton buttonWithTitle:@"开始安全检查" target:self action:@selector(probeOnce:)];self.chooseButton=[NSButton buttonWithTitle:@"选择模型文件" target:self action:@selector(chooseOnce:)];self.runButton=[NSButton buttonWithTitle:@"确认并运行一次" target:self action:@selector(runOnce:)];
    for(NSButton *b in @[self.probeButton,self.chooseButton,self.runButton]){b.frame=NSMakeRect(28,31,624,50);b.bezelStyle=NSBezelStyleRounded;b.font=[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];b.keyEquivalent=@"";}
    for(NSView *v in @[self.stepLabel,self.stageTitle,self.status,self.fixedFilename,self.questionScroll,self.resultScroll,self.progress,self.confirmButton,self.probeButton,self.chooseButton,self.runButton])[self.window.contentView addSubview:v];
    [self clearReview];[self lockUI];NSArray<NSString*> *args=NSProcessInfo.processInfo.arguments;
    _trust=args.count==6&&[NSBundle.mainBundle.bundleIdentifier isEqualToString:@REAL_HELPER]&&load_fixture_manifest(&_manifest)&&verify_self(&_manifest,false)&&axis_proxy_environment_empty();
    if(_trust){for(NSUInteger i=1;i<=4;i++)_trust=_trust&&port(args[i].UTF8String)>0;_trust=_trust&&fixture_socket_path(args[5].fileSystemRepresentation);}
    if(_trust){[self renderStage:@"点击下方按钮检查本机隔离。此步骤不会选择模型、读取权重或运行问答。"] ;guided_marker("AXIS_GUIDED_SECURITY_READY");}
    else [self failed:@"本机签名或独立检查参数未核实，不能继续。没有读取模型或开始推理。"];
    [self.window center];[self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
    dispatch_async(dispatch_get_main_queue(),^{[self emitWindowEvidence];});
}
- (void)probeOnce:(id)sender {
    (void)sender;if(_stage!=AXIS_GUIDE_SECURITY||!_trust||_probed||_terminal||_attempted)return;
    if(![self go:AXIS_GUIDE_SECURITY_CHECK status:@"正在检查是否能隔离本机连接；此时不会读取模型或运行问答。"] )return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSArray<NSString*> *a=NSProcessInfo.processInfo.arguments;
        // Public literal endpoints are not an external positive-control proof.
        // The independent QA owner must actually establish/monitor those five
        // controls before this UI launch. Only EPERM/EACCES passes here.
        bool denied=a.count==6&&verify_self(&self->_manifest,false)&&effective_entitlements()&&axis_proxy_environment_empty()&&
          v4(SOCK_STREAM,port(a[1].UTF8String))&&v6(SOCK_STREAM,port(a[2].UTF8String))&&v4(SOCK_DGRAM,port(a[3].UTF8String))&&v6(SOCK_DGRAM,port(a[4].UTF8String))&&local_proxy(a[5].fileSystemRepresentation);
        bool runtime=denied&&load_fixed_runtime(&self->_manifest);
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->_terminal||self->_stage!=AXIS_GUIDE_SECURITY_CHECK)return;
            if(!denied){[self failed:@"本机隔离检查没有通过，已停止。没有读取模型。"] ;return;}
            guided_marker("AXIS_GUIDED_NEGATIVE_PROBES_PASSED");
            if(!runtime){[self failed:@"固定本机运行库没有通过核对，已停止。没有读取模型。"] ;return;}
            self->_probed=true;if(![self resourceGate:@"尚未选择文件，也没有读取模型或派发请求。"] )return;guided_marker("AXIS_GUIDED_RESOURCE_READY");guided_marker("AXIS_GUIDED_MODEL_CHOICE_READY");
            [self go:AXIS_GUIDE_CHOOSE status:@"程序已确认系统拒绝五项隔离探测。外部检查由测试负责人核对。请亲自点击下方按钮，在下载目录找到并选择这个文件。"];
        });
    });
}
- (void)chooseOnce:(id)sender {
    (void)sender;if(_stage!=AXIS_GUIDE_CHOOSE||!_trust||!_probed||_terminal||_choosing||_selected||_attempted)return;
    if(![self resourceGate:@"尚未打开文件选择器，也没有读取模型或派发请求。"] )return;
    _choosing=true;if(![self go:AXIS_GUIDE_PICKER status:@"请本人在文件选择器中选择下方固定模型文件；工具不会代你选择。"] )return;
    NSOpenPanel *panel=NSOpenPanel.openPanel;panel.canChooseFiles=YES;panel.canChooseDirectories=NO;panel.allowsMultipleSelection=NO;panel.resolvesAliases=NO;panel.prompt=@"选择模型";panel.message=@"请亲自选择这个文件：" @AXIS_MODEL_FILENAME;
    struct passwd *owner=getpwuid(getuid());if(owner&&owner->pw_dir){NSString *home=[NSString stringWithUTF8String:owner->pw_dir];if(home&&[home hasPrefix:@"/Users/"]&&![home containsString:@"/Library/Containers/"])panel.directoryURL=[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Downloads"] isDirectory:YES];}
    guided_marker("AXIS_GUIDED_PICKER_PRESENTED");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
        if(self->_terminal)return;
        if(response!=NSModalResponseOK){[self failedCode:"AXIS_GUIDED_FAIL_PICKER_CANCELLED" reason:@"没有完成模型文件选择，本次已停止，没有读取模型或派发请求。请等待负责人安排。"] ;return;}
        if(panel.URLs.count!=1){[self failedCode:"AXIS_GUIDED_FAIL_PICKER_SELECTION" reason:@"没有选定唯一一个模型文件，本次已停止，没有读取模型。"] ;return;}
        NSURL *u=panel.URL;if(!u||!u.isFileURL){[self failedCode:"AXIS_GUIDED_FAIL_FILE_URL" reason:@"所选项目不是有效的本地文件地址，不会读取。请等待负责人安排。"] ;return;}
        if(![u.lastPathComponent isEqualToString:@AXIS_MODEL_FILENAME]){[self failedCode:"AXIS_GUIDED_FAIL_FILE_NAME" reason:@"选中的文件名不符合本次固定模型，不会读取。请等待负责人安排。"] ;return;}
        // Memory may change while the user is selecting. Still no file open.
        if(![self resourceGate:@"你已选择文件，但尚未打开或读取模型权重，也没有派发请求。"] )return;
        if(![self trustGate:@"没有打开或读取模型。"] )return;
        self.selection=u;self.securityScope=[u startAccessingSecurityScopedResource];
        int fd=open(u.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);int openError=errno;struct stat s;
        if(fd<0){[self closeSelection];if(openError==EPERM||openError==EACCES)[self failedCode:"AXIS_GUIDED_FAIL_FD_ACCESS" reason:@"系统拒绝只读打开所选文件，具体权限原因未确定。未读取文件，本次已停止；不需要扩大磁盘权限。"];
            else if(openError==ELOOP)[self failedCode:"AXIS_GUIDED_FAIL_FD_LINK" reason:@"所选路径是链接或无法安全打开，未读取模型。本次已停止。"];
            else [self failedCode:"AXIS_GUIDED_FAIL_FD_OPEN" reason:@"无法只读打开所选文件，没有读取模型。本次已停止。"] ;return;}
        // Store only this explicitly selected FD so every failure closes it.
        self->_modelFD=fd;
        if(fstat(fd,&s)){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_STAT" reason:@"无法确认已选文件身份，未读取模型。"] ;return;}
        if(!S_ISREG(s.st_mode)){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_NOT_REGULAR" reason:@"所选对象不是普通模型文件，未读取。"] ;return;}
        if(s.st_nlink!=1){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_HARDLINK" reason:@"模型文件链接身份不符合独立验证要求，未读取。"] ;return;}
        if(s.st_size<0||(uint64_t)s.st_size!=AXIS_MODEL_BYTES||!axis_model_shape(&s)){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_SIZE" reason:@"模型文件大小与本次固定权重不一致，未读取。"] ;return;}
        if(s.st_uid!=getuid()){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_OWNER" reason:@"所选文件不是当前用户拥有的普通文件，未读取模型。"] ;return;}
        int mode=fcntl(fd,F_GETFL);if(mode<0||(mode&O_ACCMODE)!=O_RDONLY){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_READONLY" reason:@"无法证明文件描述符严格只读，未读取模型。"] ;return;}
        if(flock(fd,LOCK_SH|LOCK_NB)){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_FD_LOCK" reason:@"无法取得模型文件的只读共享锁，可能正被占用；没有读取模型。"] ;return;}
        if(![self resourceGate:@"已核对文件身份，尚未读取模型权重或派发请求。"]){[self closeSelection];return;}
        if(![self trustGate:@"尚未读取模型内容。"]){[self closeSelection];return;}
        self->_modelStat=s;self->_hashing=true;[self go:AXIS_GUIDE_FILE_CHECK status:@"正在只读核验文件身份和摘要。请等待，不需要点击其他按钮；此时尚未推理。"] ;signal(SIGALRM,SIG_DFL);alarm(60);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{bool digestOK=runtime_hash&&runtime_hash(fd,&s);dispatch_async(dispatch_get_main_queue(),^{alarm(0);self->_hashing=false;
            if(self->_terminal){[self closeSelection];return;}
            if(!digestOK){[self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_MODEL_IDENTITY_UNCONFIRMED" reason:@"未能确认固定模型的完整文件身份、只读访问及摘要核验；不能据此认定摘要错误。没有运行推理。"] ;return;}
            if(![self resourceGate:@"已完成只读文件核对，但尚未推理或派发请求。"]){[self closeSelection];return;}
            self->_selected=true;[self clearReview];guided_marker("AXIS_GUIDED_FIXED_FILE_VERIFIED");[self go:AXIS_GUIDE_REVIEW status:@"模型文件已核对。请看清下方问题，可以修改；确认不含私密内容后，亲自勾选并点击运行。只在本机运行，不联网。"] ;});});
    }];
}
- (void)reviewChanged:(id)sender {
    (void)sender;if(_stage!=AXIS_GUIDE_REVIEW||self.confirmButton.state!=NSControlStateValueOn||[self.editor hasMarkedText]||!_selected||_attempted||_terminal){[self clearReview];[self updateRun];return;}
    NSData *bytes=review_prompt(self.editor.string);if(!bytes||!axis_guided_prompt_in_scope(bytes.bytes,bytes.length)||!sha(bytes.bytes,bytes.length,_reviewedDigest)){[self clearReview];self.status.stringValue=@"本次只验证预填的 Git 分支问题。其他问题需要另行确认，当前不会运行。";[self updateRun];return;}
    axis_chat_zero(_reviewedPrompt,sizeof(_reviewedPrompt));_reviewedBytes=bytes.length;memcpy(_reviewedPrompt,bytes.bytes,_reviewedBytes);guided_marker("AXIS_GUIDED_ORIGINAL_REVIEWED");[self updateRun];
}
- (void)textDidChange:(NSNotification*)note {(void)note;if(!_attempted){[self clearReview];if(_stage==AXIS_GUIDE_REVIEW){NSData *actual=review_prompt(self.editor.string);self.status.stringValue=axis_guided_prompt_in_scope(actual.bytes,actual.length)?@"请核对完整问题并亲自勾选确认。只在本机运行，不联网。":@"问题已修改。本轮仅批准预填的 Git 分支问题；恢复原题后才能确认，其他问题请联系测试负责人。";}[self updateRun];}}
- (void)wireFinish:(BOOL)success {
    // Only the event queue owns _wireTerminal, result and flow. No model
    // answer is displayed before exact same-connection committed receipt.
    if(_wireTerminal)return;_wireTerminal=true;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);axis_xpc_flow_invalidate(&_flow);
    NSString *answer=success?[[NSString alloc] initWithBytes:_result.output length:_result.output_bytes encoding:NSUTF8StringEncoding]:nil;
    axis_chat_result_reset(&_result);if(_connection)xpc_connection_cancel(_connection);
    dispatch_async(dispatch_get_main_queue(),^{if(self->_terminal)return;self->_terminal=true;
        if(answer){[self go:AXIS_GUIDE_TERMINAL status:@"本机回答已完整确认并写入独立权威日志。本次验证结束。"] ;self.stageTitle.stringValue=@"本机验证成功";self.output.string=answer;self.resultScroll.hidden=NO;guided_marker("AXIS_GUIDED_RECEIPT_CONFIRMED");guided_marker("Real LIGHT preview authoritative terminal confirmed");}
        else {[self go:AXIS_GUIDE_TERMINAL status:@"本次结果未确认，没有展示不完整答案。请勿重试，等待测试负责人处理。"] ;self.stageTitle.stringValue=@"本次未确认，请勿重试";guided_marker("AXIS_GUIDED_STOPPED_UNCONFIRMED");}
    });
}
- (void)runOnce:(id)sender {
    (void)sender;if(_stage!=AXIS_GUIDE_REVIEW||!_trust||!_probed||!_selected||_hashing||_terminal||_attempted||_modelFD<0||self.confirmButton.state!=NSControlStateValueOn)return;
    _attempted=true;[self lockUI];NSData *bytes=review_prompt(self.editor.string);
    if([self.editor hasMarkedText]||!axis_guided_prompt_in_scope(bytes.bytes,bytes.length)||!axis_real_review_match(_reviewedPrompt,_reviewedBytes,_reviewedDigest,bytes.bytes,bytes.length)){
        [self closeSelection];[self failedCode:"AXIS_GUIDED_FAIL_REVIEW" reason:@"原文与本人已确认的固定问题不一致，没有派发。"] ;return;}
    if(![self resourceGate:@"本次已确认原文，但尚未派发或推理。"]){[self closeSelection];return;}
    if(![self trustGate:@"没有派发或运行模型。"]){[self closeSelection];return;}
    _promptBytes=_reviewedBytes;memcpy(_prompt,_reviewedPrompt,_promptBytes);memcpy(_inputDigest,_reviewedDigest,65);[self clearReview];_wireQueue=dispatch_queue_create("com.axis.local.chatRealPreview.guided.resource.helper.once",DISPATCH_QUEUE_SERIAL);
    _connection=xpc_connection_create(REAL_RECEIVER,_wireQueue);if(!_connection||!arm_fixture(_connection,&_manifest,false)){[self closeSelection];[self failed:@"真实 receiver 未认证，不派发。"];if(_connection)xpc_connection_cancel(_connection);return;}
    uint64_t now=axis_real_monotonic_ns();if(!now||now>UINT64_MAX-145*NSEC_PER_SEC){[self failed:@"单调时钟未确认。"];xpc_connection_cancel(_connection);[self closeSelection];return;}
    _wireDeadline=now+145*NSEC_PER_SEC;[self go:AXIS_GUIDE_RUNNING status:@"已确认原文，正在等待本机执行。只在完整结果确认后显示答案；请勿再次运行。"] ;guided_marker("AXIS_GUIDED_RUN_REQUESTED");
    xpc_connection_set_event_handler(_connection,^(xpc_object_t event){
        if(self->_wireTerminal)return;if(!axis_real_before_deadline(axis_real_monotonic_ns(),self->_wireDeadline)||xpc_get_type(event)!=XPC_TYPE_DICTIONARY){[self wireFinish:NO];return;}
        if(self->_flow.step==0){
            const char *nonce=axis_xpc_string(event,"nonce"),*binding=axis_xpc_string(event,"binding");if(!nonce||!binding||!axis_xpc_str_eq(event,"manifest",self->_manifest.peer.digest)||!axis_xpc_str_eq(event,"input",self->_inputDigest)){[self wireFinish:NO];return;}
            memcpy(self->_flow.scope.nonce,nonce,65);memcpy(self->_flow.scope.binding,binding,65);memcpy(self->_flow.scope.manifest,self->_manifest.peer.digest,65);memcpy(self->_flow.scope.input,self->_inputDigest,65);
            if(!axis_xpc_flow_step(&self->_flow,event,true)){[self wireFinish:NO];return;}
            xpc_object_t ack=axis_real_base(&self->_flow.scope,AXIS_XPC_ACK),ready=axis_real_base(&self->_flow.scope,AXIS_XPC_READY);
            if(!axis_xpc_flow_step(&self->_flow,ack,false)||!axis_xpc_flow_step(&self->_flow,ready,false)){[self wireFinish:NO];return;}xpc_connection_send_message(self->_connection,ack);xpc_connection_send_message(self->_connection,ready);return;
        }
        if(self->_flow.step==3){
            if(!axis_xpc_flow_step(&self->_flow,event,true)){[self wireFinish:NO];return;}
            xpc_object_t dispatch=xpc_dictionary_get_value(event,"data");if(xpc_data_get_length(dispatch)!=self->_promptBytes||memcmp(xpc_data_get_bytes_ptr(dispatch),self->_prompt,self->_promptBytes)){[self wireFinish:NO];return;}
            uint64_t started=mono_seconds();if(atomic_load(&self->_gate.revoked)||!started||!budget()||!memory_ok()){[self wireFinish:NO];return;}
            atomic_store(&self->_gate.deadline,started+120);atomic_store(&self->_gate.current,true);
            const int fd=self->_modelFD;const struct stat selected=self->_modelStat;
            dispatch_async(dispatch_get_main_queue(),^{if(!self->_terminal)self.status.stringValue=@"唯一一次本机推理，最多 128 token / 120 秒，无网络和工具。";});
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                struct axis_chat_request request={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=self->_prompt,.prompt_bytes=self->_promptBytes};
                memcpy(request.model_digest,AXIS_CHAT_MODEL_SHA256,65);memcpy(request.input_digest,self->_inputDigest,65);struct axis_chat_result out={0};
                struct real_runtime_gate graph={.manifest=&self->_manifest,.lease=&self->_gate,.nextStage=AXIS_CHAT_BEFORE_PLUGIN};
                // Revalidate entire sealed bundle and each signed resource at
                // actual worker entry; C repeats at every backend load/init
                // boundary and before final result, never relying on old UI time.
                bool ok=runtime_chat&&live_run(&self->_gate)&&verify_runtime_graph(&self->_manifest,NULL,&runtime_identity)&&live_run(&self->_gate)&&runtime_chat(fd,&selected,&request,live_run,&self->_gate,live_resource_graph,&graph,&out)&&graph.nextStage==AXIS_CHAT_BEFORE_RESULT+1&&live_run(&self->_gate);alarm(0);
                dispatch_async(self->_wireQueue,^{
                    if(self->_wireTerminal)return;
                    if(!ok||!live_run(&self->_gate)||!axis_real_before_deadline(axis_real_monotonic_ns(),self->_wireDeadline)){[self wireFinish:NO];return;}
                    self->_result=out;xpc_object_t message=axis_real_base(&self->_flow.scope,AXIS_XPC_RESULT);xpc_dictionary_set_data(message,"data",out.output,out.output_bytes);xpc_dictionary_set_string(message,"digest",out.output_digest);xpc_dictionary_set_uint64(message,"generated",out.generated);xpc_dictionary_set_uint64(message,"units",out.output_utf16);xpc_dictionary_set_uint64(message,"end",out.terminal);
                    if(!axis_xpc_flow_step(&self->_flow,message,false)){[self wireFinish:NO];return;}atomic_store(&self->_gate.current,false);xpc_connection_send_message(self->_connection,message);
                });
                dispatch_async(dispatch_get_main_queue(),^{[self closeSelection];});
            });return;
        }
        if(self->_flow.step==5&&axis_real_commit_valid(event,&self->_flow.scope,self->_result.output_digest)){[self wireFinish:YES];return;}[self wireFinish:NO];
    });
    xpc_connection_activate(_connection);xpc_connection_send_message(_connection,axis_real_begin(&_manifest.peer,_prompt,_promptBytes,_inputDigest));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,145*NSEC_PER_SEC),_wireQueue,^{[self wireFinish:NO];});
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)app {(void)app;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);if(_connection)xpc_connection_cancel(_connection);return YES;}
- (void)applicationWillTerminate:(NSNotification*)note {(void)note;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);if(_connection)xpc_connection_cancel(_connection);}
@end
int main(int argc,char **argv){
    @autoreleasepool {
        if(argc==3&&!strcmp(argv[1],"--provision-public-manifest-hex"))return provision_real_manifest(argv[2]);
        struct axis_real_manifest m;if(argc!=6||!axis_proxy_scrub()||!load_fixture_manifest(&m)||!verify_self(&m,false)){puts("Real preview helper authority unavailable; no UI, model or dispatch");return 77;}
        NSApplication *app=NSApplication.sharedApplication;app.activationPolicy=NSApplicationActivationPolicyRegular;__attribute__((objc_precise_lifetime)) AxisRealChatPreview *delegate=[AxisRealChatPreview new];app.delegate=delegate;[app run];return 0;
    }
}
