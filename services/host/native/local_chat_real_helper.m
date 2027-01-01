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
@interface AxisRealChatPreview : NSObject<NSApplicationDelegate, NSTextViewDelegate> {
    struct axis_real_manifest _manifest;struct axis_xpc_flow _flow;struct real_run_gate _gate;
    int _modelFD;struct stat _modelStat;unsigned char _prompt[AXIS_CHAT_PROMPT_BYTES];size_t _promptBytes;
    struct axis_chat_result _result;char _inputDigest[65],_reviewedDigest[65];
    unsigned char _reviewedPrompt[AXIS_CHAT_PROMPT_BYTES];size_t _reviewedBytes;
    bool _trust,_probed,_selected,_choosing,_hashing,_attempted,_terminal; // main queue UI only
    bool _wireTerminal; // event queue only
    uint64_t _wireDeadline;
    dispatch_queue_t _wireQueue;xpc_connection_t _connection;
}
@property(strong) NSWindow *window;
@property(strong) NSTextField *status;
@property(strong) NSTextView *editor,*output;
@property(strong) NSButton *probeButton,*chooseButton,*confirmButton,*runButton;
@property(strong) NSURL *selection;
@property(assign) BOOL securityScope;
@end
@implementation AxisRealChatPreview
- (void)lockUI {self.probeButton.enabled=NO;self.chooseButton.enabled=NO;self.confirmButton.enabled=NO;self.runButton.enabled=NO;self.editor.editable=NO;}
- (void)clearReview {self.confirmButton.state=NSControlStateValueOff;axis_chat_zero(_reviewedPrompt,sizeof(_reviewedPrompt));axis_chat_zero(_reviewedDigest,sizeof(_reviewedDigest));_reviewedBytes=0;}
- (void)updateRun {NSData *actual=review_prompt(self.editor.string);self.runButton.enabled=_trust&&_probed&&_selected&&!_attempted&&!_terminal&&!_hashing&&self.confirmButton.state==NSControlStateValueOn&&![self.editor hasMarkedText]&&axis_real_review_match(_reviewedPrompt,_reviewedBytes,_reviewedDigest,actual.bytes,actual.length);}
- (void)failed:(NSString*)reason {if(_terminal)return;_terminal=true;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);[self lockUI];self.status.stringValue=reason;}
- (void)closeSelection {
    if(_modelFD>=0){close(_modelFD);_modelFD=-1;}
    if(self.securityScope){[self.selection stopAccessingSecurityScopedResource];self.securityScope=NO;}self.selection=nil;
}
- (void)applicationDidFinishLaunching:(NSNotification*)note {
    (void)note;_modelFD=-1;atomic_init(&_gate.current,false);atomic_init(&_gate.revoked,false);atomic_init(&_gate.deadline,0);
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,740,620) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];self.window.title=@"天枢 · 独立本机单轮预览";self.window.releasedWhenClosed=NO;
    self.status=[NSTextField wrappingLabelWithString:@"仅本人选择固定轻量模型和明确同意的非私密短文本。无网络、账号或工具。"];
    self.status.frame=NSMakeRect(24,540,692,66);self.status.font=[NSFont systemFontOfSize:13];
    NSTextField *promptTitle=[NSTextField labelWithString:@"本次同意发送的完整原文（不读取其他聊天）"];promptTitle.frame=NSMakeRect(24,510,692,24);
    NSScrollView *ps=[[NSScrollView alloc] initWithFrame:NSMakeRect(24,320,692,184)];ps.hasVerticalScroller=YES;ps.borderType=NSBezelBorder;
    self.editor=[[NSTextView alloc] initWithFrame:ps.contentView.bounds];self.editor.delegate=self;self.editor.richText=NO;self.editor.automaticQuoteSubstitutionEnabled=NO;self.editor.automaticDashSubstitutionEnabled=NO;self.editor.textContainer.widthTracksTextView=YES;self.editor.verticallyResizable=YES;ps.documentView=self.editor;
    NSTextField *resultTitle=[NSTextField labelWithString:@"已确认写入唯一权威日志的完整本机输出"];resultTitle.frame=NSMakeRect(24,290,692,26);
    NSScrollView *rs=[[NSScrollView alloc] initWithFrame:NSMakeRect(24,112,692,176)];rs.hasVerticalScroller=YES;rs.borderType=NSBezelBorder;
    self.output=[[NSTextView alloc] initWithFrame:rs.contentView.bounds];self.output.editable=NO;self.output.selectable=YES;self.output.richText=NO;self.output.textContainer.widthTracksTextView=YES;self.output.verticallyResizable=YES;rs.documentView=self.output;
    self.confirmButton=[NSButton checkboxWithTitle:@"我已检查完整原文，确认不含私密内容并同意本次固定模型运行" target:self action:@selector(reviewChanged:)];self.confirmButton.frame=NSMakeRect(24,78,692,28);
    self.probeButton=[NSButton buttonWithTitle:@"1. 验证隔离" target:self action:@selector(probeOnce:)];self.probeButton.frame=NSMakeRect(24,24,205,40);
    self.chooseButton=[NSButton buttonWithTitle:@"2. 只读选择固定模型" target:self action:@selector(chooseOnce:)];self.chooseButton.frame=NSMakeRect(244,24,225,40);
    self.runButton=[NSButton buttonWithTitle:@"3. 明确运行一次" target:self action:@selector(runOnce:)];self.runButton.frame=NSMakeRect(484,24,232,40);
    for(NSView *v in @[self.status,promptTitle,ps,resultTitle,rs,self.confirmButton,self.probeButton,self.chooseButton,self.runButton])[self.window.contentView addSubview:v];
    [self lockUI];NSArray<NSString*> *args=NSProcessInfo.processInfo.arguments;
    _trust=args.count==6&&[NSBundle.mainBundle.bundleIdentifier isEqualToString:@REAL_HELPER]&&load_fixture_manifest(&_manifest)&&verify_self(&_manifest,false)&&axis_proxy_environment_empty();
    if(_trust){for(NSUInteger i=1;i<=4;i++)_trust=_trust&&port(args[i].UTF8String)>0;_trust=_trust&&fixture_socket_path(args[5].fileSystemRepresentation);}
    if(_trust){self.probeButton.enabled=YES;self.editor.editable=YES;self.status.stringValue=@"已经核对本机签名。请先验证五项隔离；只允许另外获准的本机回环测试端点。";}
    else self.status.stringValue=@"签名、公开清单或独立隔离测试参数未核实。所有操作关闭，没有读模型或建立 XPC。";
    [self.window center];[self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
}
- (void)probeOnce:(id)sender {
    (void)sender;if(!_trust||_probed||_terminal||_attempted)return;self.probeButton.enabled=NO;
    NSArray<NSString*> *a=NSProcessInfo.processInfo.arguments;
    // Only approved private loopback/disposable Unix probe endpoints. A
    // positive control + zero received traffic must independently be checked
    // by the owner-authorized QA harness; absence/refusal is never success.
    if(a.count!=6||!verify_self(&_manifest,false)||!effective_entitlements()||!axis_proxy_environment_empty()||
       !v4(SOCK_STREAM,port(a[1].UTF8String))||!v6(SOCK_STREAM,port(a[2].UTF8String))||!v4(SOCK_DGRAM,port(a[3].UTF8String))||!v6(SOCK_DGRAM,port(a[4].UTF8String))||!local_proxy(a[5].fileSystemRepresentation)){
        [self failed:@"五项实际系统拒绝证据不足，停止，不读取模型。"] ;return;
    }
    if(!load_fixed_runtime(&_manifest)){[self failed:@"固定受信本机运行库无法核实，停止。没有读取模型。"];return;}
    _probed=true;self.chooseButton.enabled=YES;self.status.stringValue=@"五项本机 socket 权限检查被系统拒绝。请在独立验证确认零额外流量后，明确只读选择固定 LIGHT 模型。";
}
- (void)chooseOnce:(id)sender {
    (void)sender;if(!_trust||!_probed||_terminal||_choosing||_selected||_attempted)return;
    _choosing=true;self.chooseButton.enabled=NO;
    NSOpenPanel *panel=NSOpenPanel.openPanel;panel.canChooseFiles=YES;panel.canChooseDirectories=NO;panel.allowsMultipleSelection=NO;panel.resolvesAliases=NO;panel.prompt=@"只读选择";panel.message=@"仅选择本次获准的固定 LIGHT 权重；不复制、不修改、不自动推理。";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
        if(response!=NSModalResponseOK||panel.URLs.count!=1||self->_terminal){[self failed:@"未选定固定权重，停止。"];return;}
        NSURL *u=panel.URL;if(!u.isFileURL||![u.lastPathComponent isEqualToString:@AXIS_MODEL_FILENAME]){[self failed:@"不符合固定模型名，不读取。"];return;}
        self.selection=u;self.securityScope=[u startAccessingSecurityScopedResource];int fd=open(u.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);struct stat s;
        if(fd<0||fstat(fd,&s)||!axis_model_shape(&s)||s.st_uid!=getuid()||flock(fd,LOCK_SH|LOCK_NB)||!memory_ok()||!verify_self(&self->_manifest,false)){if(fd>=0)close(fd);[self closeSelection];[self failed:@"文件身份/资源/签名未确认，不读取模型。"];return;}
        self->_modelFD=fd;self->_modelStat=s;self->_hashing=true;self.status.stringValue=@"只读核验固定权重完整 SHA-256，尚未推理。";signal(SIGALRM,SIG_DFL);alarm(60);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{bool ok=runtime_hash&&runtime_hash(fd,&s)&&memory_ok();dispatch_async(dispatch_get_main_queue(),^{alarm(0);self->_hashing=false;
            if(!ok||self->_terminal){[self closeSelection];[self failed:@"权重摘要或资源未确认，没有推理。"];return;}
            self->_selected=true;self.confirmButton.enabled=YES;self.status.stringValue=@"固定模型文件身份与全量 SHA-256 已核对。请填入短文本，检查完整原文，勾选并明确运行一次。";[self updateRun];});});
    }];
}
- (void)reviewChanged:(id)sender {
    (void)sender;if(self.confirmButton.state!=NSControlStateValueOn||[self.editor hasMarkedText]||!_selected||_attempted||_terminal){[self clearReview];[self updateRun];return;}
    NSData *bytes=review_prompt(self.editor.string);if(!bytes||!sha(bytes.bytes,bytes.length,_reviewedDigest)){[self clearReview];[self updateRun];return;}
    axis_chat_zero(_reviewedPrompt,sizeof(_reviewedPrompt));_reviewedBytes=bytes.length;memcpy(_reviewedPrompt,bytes.bytes,_reviewedBytes);[self updateRun];
}
- (void)textDidChange:(NSNotification*)note {(void)note;if(!_attempted){[self clearReview];[self updateRun];}}
- (void)wireFinish:(BOOL)success {
    // Only the event queue owns _wireTerminal, result and flow. No model
    // answer is displayed before exact same-connection committed receipt.
    if(_wireTerminal)return;_wireTerminal=true;atomic_store(&_gate.revoked,true);atomic_store(&_gate.current,false);axis_xpc_flow_invalidate(&_flow);
    NSString *answer=success?[[NSString alloc] initWithBytes:_result.output length:_result.output_bytes encoding:NSUTF8StringEncoding]:nil;
    axis_chat_result_reset(&_result);if(_connection)xpc_connection_cancel(_connection);
    dispatch_async(dispatch_get_main_queue(),^{if(self->_terminal)return;[self lockUI];self->_terminal=true;
        if(answer){self.output.string=answer;self.status.stringValue=@"已确认同一条原生 XPC 连接和唯一权威日志完整终态。该独立预览不会再运行。";puts("Real LIGHT preview authoritative terminal confirmed");}
        else self.status.stringValue=@"本次终态未确认。没有展示部分生成正文、不会重试；权威日志以原生恢复结果为准。";
    });
}
- (void)runOnce:(id)sender {
    (void)sender;if(!_trust||!_probed||!_selected||_hashing||_terminal||_attempted||_modelFD<0||self.confirmButton.state!=NSControlStateValueOn)return;
    _attempted=true;[self lockUI];NSData *bytes=review_prompt(self.editor.string);
    if([self.editor hasMarkedText]||!axis_real_review_match(_reviewedPrompt,_reviewedBytes,_reviewedDigest,bytes.bytes,bytes.length)||!memory_ok()||!verify_runtime_graph(&_manifest,NULL,&runtime_identity)||!axis_proxy_environment_empty()){
        [self closeSelection];[self failed:@"完整原文、资源或签名未确认，未派发。"];return;}
    _promptBytes=_reviewedBytes;memcpy(_prompt,_reviewedPrompt,_promptBytes);memcpy(_inputDigest,_reviewedDigest,65);[self clearReview];_wireQueue=dispatch_queue_create("com.axis.local.chatRealPreview.helper.once",DISPATCH_QUEUE_SERIAL);
    _connection=xpc_connection_create(REAL_RECEIVER,_wireQueue);if(!_connection||!arm_fixture(_connection,&_manifest,false)){[self closeSelection];[self failed:@"真实 receiver 未认证，不派发。"];if(_connection)xpc_connection_cancel(_connection);return;}
    uint64_t now=axis_real_monotonic_ns();if(!now||now>UINT64_MAX-145*NSEC_PER_SEC){[self failed:@"单调时钟未确认。"];xpc_connection_cancel(_connection);[self closeSelection];return;}
    _wireDeadline=now+145*NSEC_PER_SEC;self.status.stringValue=@"已确认原文，等待受信 receiver 持久派发。只有完整确认后才显示结果。";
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
