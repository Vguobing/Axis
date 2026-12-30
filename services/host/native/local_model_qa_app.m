// Standalone experimental QA only. No Axis routes, engine integration,
// user conversation, Ollama service, download, cloud, or model copying.
#define main axis_unused_cli_entry
#include "no_network_helper_probe.c"
#undef main
#include "no_network_proxy_env.h"
#include "local_model_inference.h"
#include "local_model_container_channel.h"
#include <sys/file.h>
#include <sys/resource.h>
#include <signal.h>
#import <AppKit/AppKit.h>
static int proxy_scrubbed=0;
static int container_session_fd=-1;
static char container_nonce[65];
static bool model_container_live(void){
    return container_session_fd>=0&&axis_model_container_heartbeat(container_session_fd,container_nonce,AXIS_MODEL_SHA256);
}
static bool emitModelReceipt(const char *name,const char *format,...){
    if(container_session_fd<0)return false;
    char receipt[2049];va_list args;va_start(args,format);
    int count=vsnprintf(receipt,sizeof(receipt),format,args);va_end(args);
    return count>0&&count<(int)sizeof(receipt)&&axis_container_write_once(container_session_fd,name,receipt);
}
static BOOL selectionEntitlement(void){
    SecTaskRef task=SecTaskCreateFromSelf(kCFAllocatorDefault);if(!task)return NO;
    BOOL ok=entitlement_true(task,CFSTR("com.apple.security.files.user-selected.read-only"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.files.user-selected.read-write"))&&
      entitlement_absent_or_false(task,CFSTR("com.apple.security.files.downloads.read-write"));
    CFRelease(task);return ok;
}
static NSString *memoryReport(BOOL *allowed){
    uint64_t total=0,available=0;
    if(!axis_available_memory(&total,&available)){*allowed=NO;return @"可用内存估计未知；拒绝加载。";}
    *allowed=axis_memory_gate(total,available);
    return [NSString stringWithFormat:@"物理内存 %.1f GiB · 保守可回收估计 %.2f GiB\n最低 %.2f GiB（权重 + 1.5 GiB 运行缓冲 + 2 GiB 系统余量）\n%@",
      (double)total/AXIS_GIB,(double)available/AXIS_GIB,(double)AXIS_REQUIRED_AVAILABLE/AXIS_GIB,
      *allowed?@"当前资源预检通过；实际运行前再次检查。":@"当前资源不足；不加载权重、不初始化推理。"];
}
@interface AxisLocalModelQA : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextField *label;
@property(strong) NSButton *probeButton,*chooseButton,*runButton;
@property(assign) BOOL probeAttempted,localPass,receiverGranted,choiceAttempted,runAttempted,hashing,receiverReady;
@property(strong) NSString *sessionNonce;
@property(assign) int modelFD;
@property(assign) struct stat modelStat;
@property(strong) NSURL *selection;
@property(assign) BOOL securityScope;
@end
@implementation AxisLocalModelQA
- (void)applicationDidFinishLaunching:(NSNotification *)n{
    (void)n;self.modelFD=-1;
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,690,485) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=[NSString stringWithFormat:@"Axis · %s 单次合成实验（独立候选）",AXIS_MODEL_LABEL];self.window.releasedWhenClosed=NO;
    self.label=[NSTextField wrappingLabelWithString:[NSString stringWithFormat:@"仅测试固定的 %s 本机权重，不连接 Ollama 服务，不下载、不读取聊天记录。\n必须先完成本应用的本地隔离与外部零流量验证；再手动选择只读单文件。无自动运行。",AXIS_MODEL_LABEL]];
    self.label.frame=NSMakeRect(24,80,642,378);self.label.font=[NSFont systemFontOfSize:14];
    self.probeButton=[NSButton buttonWithTitle:@"1. 验证本进程隔离" target:self action:@selector(probeOnce:)];
    self.chooseButton=[NSButton buttonWithTitle:@"2. 选择固定权重文件（只读）" target:self action:@selector(chooseOnce:)];
    self.runButton=[NSButton buttonWithTitle:@"3. 明确运行一次合成问答" target:self action:@selector(runOnce:)];
    self.probeButton.frame=NSMakeRect(24,25,172,36);self.chooseButton.frame=NSMakeRect(199,25,253,36);self.runButton.frame=NSMakeRect(457,25,209,36);
    self.chooseButton.enabled=NO;self.runButton.enabled=NO;
    for(NSView *x in @[self.label,self.probeButton,self.chooseButton,self.runButton])[self.window.contentView addSubview:x];
    NSArray<NSString*> *args=NSProcessInfo.processInfo.arguments;
    if(args.count==7&&axis_qa_hex64(args[6].UTF8String)){
      self.sessionNonce=args[6];
    }else{
      self.probeButton.enabled=NO;
      self.label.stringValue=@"缺少本次独立 receiver 的随机合成会话；未测试、不可选择模型。请关闭。";
    }
    [self.window center];[self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
}
- (void)closeSelection{
    if(self.modelFD>=0){close(self.modelFD);self.modelFD=-1;}
    if(self.securityScope&&self.selection)[self.selection stopAccessingSecurityScopedResource];
    self.securityScope=NO;self.selection=nil;self.runButton.enabled=NO;
}
- (void)fail:(const char *)reason label:(NSString *)text{
    self.probeButton.enabled=NO;self.chooseButton.enabled=NO;self.runButton.enabled=NO;
    self.label.stringValue=text;
    if(self.sessionNonce)emitModelReceipt("99-fail.txt",AXIS_MODEL_CONTAINER_PREFIX " FAIL %s %s %s\n",
      self.sessionNonce.UTF8String,AXIS_MODEL_SHA256,reason);
}
- (void)probeOnce:(id)sender{
    (void)sender;if(self.probeAttempted)return;self.probeAttempted=YES;self.probeButton.enabled=NO;
    NSArray<NSString*> *a=NSProcessInfo.processInfo.arguments;
    if(a.count!=7||!self.sessionNonce||!effective_entitlements()||!selectionEntitlement()||!proxy_scrubbed||!axis_proxy_environment_empty()){
      [self fail:"environment" label:@"未通过：实际本进程权限、代理清理或临时探测参数未确认。"];return;
    }
    int ports[]={port(a[1].UTF8String),port(a[2].UTF8String),port(a[3].UTF8String),port(a[4].UTF8String)};
    const char *socketPath=a[5].fileSystemRepresentation;
    if(!ports[0]||!ports[1]||!ports[2]||!ports[3]||!fixture_socket_path(socketPath)){[self fail:"probe_params" label:@"未通过：临时参数非法。"];return;}
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier,*home=NSHomeDirectory();
    if(![bundle hasPrefix:@"com.axis.qa.localmodel."]||![home hasSuffix:[NSString stringWithFormat:@"/Library/Containers/%@/Data",bundle]]){
      self.label.stringValue=@"未通过：未确认此App自身的私有sandbox容器。";return;
    }
    container_session_fd=axis_container_session(home.fileSystemRepresentation,self.sessionNonce.UTF8String);
    if(container_session_fd<0){self.label.stringValue=@"未通过：无法建立自身私有nonce回执目录。";return;}
    memcpy(container_nonce,self.sessionNonce.UTF8String,65);
    NSMutableString *r=[NSMutableString stringWithString:@"本进程 Sandbox、只读单文件选择 entitlement、已知代理清理：已确认\n"];
    NSArray *labels=@[@"TCP4",@"TCP6",@"UDP4",@"UDP6",@"Unix"];
    BOOL ok=YES;const char *denials[5]={0};
    for(int i=0;i<5;i++){
      if(!ok){[r appendFormat:@"%@：未执行\n",labels[i]];continue;}
      int denied=i==0?v4(SOCK_STREAM,ports[0]):i==1?v6(SOCK_STREAM,ports[1]):
        i==2?v4(SOCK_DGRAM,ports[2]):i==3?v6(SOCK_DGRAM,ports[3]):local_proxy(socketPath);
      if(denied){denials[i]=probe_last_errno==EPERM?"EPERM":"EACCES";[r appendFormat:@"%@：系统拒绝 %s\n",labels[i],denials[i]];}
      else{[r appendFormat:@"%@：未证明拒绝 errno=%d\n",labels[i],probe_last_errno];ok=NO;}
    }
    if(!ok){[r appendString:@"隔离未通过；无法选择模型。"];[self fail:"local_probe" label:r];return;}
    self.localPass=YES;
    if(!emitModelReceipt("01-probe.txt",AXIS_MODEL_CONTAINER_PREFIX " PROBE %s %s %s %s %s %s %s\n",
      self.sessionNonce.UTF8String,AXIS_MODEL_SHA256,denials[0],denials[1],denials[2],denials[3],denials[4])){
      [self fail:"receipt_write" label:@"无法写入独立隔离回执；拒绝选文件。"];return;
    }
    [r appendString:@"本地五项通过；正在等待独立 receiver 对本次会话零流量的自动确认。步骤2仍禁用。\n"];
    BOOL allowed=NO;[r appendString:memoryReport(&allowed)];self.label.stringValue=r;
    NSString *nonce=self.sessionNonce;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
      BOOL grant=axis_model_container_wait(container_session_fd,nonce.UTF8String,AXIS_MODEL_SHA256,"grant.txt","GRANT");
      dispatch_async(dispatch_get_main_queue(),^{
        if(!grant||!model_container_live()){[self fail:"receiver_grant" label:@"未收到精确、当前的外部零流量确认；不会选择文件。"];return;}
        self.receiverGranted=YES;
        self.label.stringValue=[r stringByAppendingString:@"\n独立receiver已确认本次零额外流量。现在可明确选择只读单文件。"];
        self.chooseButton.enabled=YES;
      });
    });
}
- (void)chooseOnce:(id)sender{
    (void)sender;if(!self.localPass||!self.receiverGranted||self.choiceAttempted||self.hashing)return;
    self.choiceAttempted=YES;self.chooseButton.enabled=NO;
    if(!axis_proxy_environment_empty()||!model_container_live()){[self fail:"receiver_or_proxy" label:@"未通过：receiver关闭或代理环境重新出现。"];return;}
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    panel.canChooseFiles=YES;panel.canChooseDirectories=NO;panel.allowsMultipleSelection=NO;panel.resolvesAliases=NO;
    panel.prompt=@"只读选择";panel.message=[NSString stringWithFormat:@"选择已核对的 %s 单个权重文件；不会复制或修改。",AXIS_MODEL_LABEL];
    [panel beginWithCompletionHandler:^(NSModalResponse response){
      if(response!=NSModalResponseOK||panel.URLs.count!=1){[self fail:"selection_cancelled" label:@"未选择文件；没有推理。"];return;}
      if(!model_container_live()){[self fail:"receiver_closed" label:@"receiver已关闭；不会读取文件。"];return;}
      NSURL *url=panel.URL;
      NSString *expectedName=@AXIS_MODEL_FILENAME;
      if(!url.isFileURL||![url.lastPathComponent isEqualToString:expectedName]){
        [self fail:"selection_wrong" label:@"不是本次固定的模型文件；没有读取或加载。"];return;
      }
      self.selection=url;self.securityScope=[url startAccessingSecurityScopedResource];
      const int fd=open(url.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
      struct stat st;
      if(fd<0||fstat(fd,&st)!=0||!axis_model_shape(&st)||st.st_uid!=getuid()||flock(fd,LOCK_SH|LOCK_NB)!=0){
        if(fd>=0)close(fd);[self closeSelection];[self fail:"selection_metadata" label:@"文件身份或只读锁未确认；未加载。"];return;
      }
      self.modelFD=fd;self.modelStat=st;
      // Check resources even before the expensive second full-file hash.
      // Metadata alone never counts as digest verification.
      BOOL canHash=NO;NSString *preflight=memoryReport(&canHash);
      if(!canHash){
        [self closeSelection];
        [self fail:"resource_preflight" label:[@"已选择目标文件：名称、大小、普通文件与只读锁检查通过。\n本进程尚未重验完整SHA256。\n" stringByAppendingString:preflight]];
        return;
      }
      self.hashing=YES;
      self.label.stringValue=@"资源预检通过，开始只读校验固定模型 SHA256（不加载、不调用模型）…";
      signal(SIGALRM,SIG_DFL);alarm(60);
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        BOOL verified=axis_hash_model_fd(fd,&st);
        dispatch_async(dispatch_get_main_queue(),^{
          alarm(0);self.hashing=NO;
          if(!verified){[self closeSelection];[self fail:"artifact_changed" label:@"模型SHA256或同一文件描述符身份未确认；不加载。"];return;}
          BOOL allowed=NO;NSString *mem=memoryReport(&allowed);
          self.label.stringValue=[NSString stringWithFormat:@"固定 %s 权重 SHA256真实匹配，合成任务：%s\n\n%@\n同一只读FD；不自动执行。",AXIS_MODEL_LABEL,AXIS_SYNTHETIC_PROMPT,mem];
          if(!allowed||!model_container_live()){[self closeSelection];[self fail:"resource_or_receiver" label:mem];return;}
          uint64_t ram=0,available=0;
          if(!axis_available_memory(&ram,&available)||!axis_memory_gate(ram,available)||
             !emitModelReceipt("02-selected.txt",AXIS_MODEL_CONTAINER_PREFIX " SELECTED %s %s %llu %llu %llu\n",self.sessionNonce.UTF8String,AXIS_MODEL_SHA256,(unsigned long long)AXIS_MODEL_BYTES,(unsigned long long)available,(unsigned long long)AXIS_REQUIRED_AVAILABLE)){
            [self closeSelection];[self fail:"selection_receipt" label:@"无法确认选择回执或资源；不加载。"];return;
          }
          self.label.stringValue=[self.label.stringValue stringByAppendingString:@"\n正在等待 receiver 核对本次选择回执；步骤3仍禁用。"];
          NSString *nonce=self.sessionNonce;
          dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            BOOL ready=axis_model_container_wait(container_session_fd,nonce.UTF8String,AXIS_MODEL_SHA256,"ready.txt","READY");
            dispatch_async(dispatch_get_main_queue(),^{
              if(!ready||!model_container_live()){[self closeSelection];[self fail:"receiver_ready" label:@"未收到本次固定文件选择确认；不加载。"];return;}
              self.receiverReady=YES;self.runButton.enabled=YES;
              self.label.stringValue=[self.label.stringValue stringByAppendingString:@"\nreceiver 已确认；现在可明确运行一次。"];
            });
          });
        });
      });
    }];
}
- (void)runOnce:(id)sender{
    (void)sender;if(!self.localPass||!self.receiverGranted||!self.receiverReady||!self.choiceAttempted||self.hashing||self.modelFD<0||self.runAttempted)return;
    self.runAttempted=YES;self.runButton.enabled=NO;
    BOOL allowed=NO;NSString *mem=memoryReport(&allowed);
    if(!allowed||!axis_proxy_environment_empty()||!model_container_live()){[self closeSelection];[self fail:"resource_or_receiver" label:[@"资源或receiver条件改变；未加载。\n" stringByAppendingString:mem]];return;}
    NSURL *plugin=[NSBundle.mainBundle URLForResource:@"libggml-cpu-apple_m1" withExtension:@"so" subdirectory:@"CPU"];
    if(!plugin){[self closeSelection];[self fail:"cpu_missing" label:@"打包CPU后端缺失；拒绝自动替代。"];return;}
    // Own process CPU limit only; never change system/global limits.
    struct rlimit cpu;if(getrlimit(RLIMIT_CPU,&cpu)!=0){[self closeSelection];[self fail:"cpu_limit" label:@"无法确认本进程CPU限制；拒绝。"];return;}
    struct rlimit cap=cpu;cap.rlim_cur=cap.rlim_cur<90?cap.rlim_cur:90;
    cap.rlim_max=cap.rlim_max<100?cap.rlim_max:100;if(cap.rlim_cur>cap.rlim_max)cap.rlim_cur=cap.rlim_max;
    if(setrlimit(RLIMIT_CPU,&cap)!=0){[self closeSelection];[self fail:"cpu_limit" label:@"无法设置本进程CPU限制；拒绝。"];return;}
    if(!emitModelReceipt("03-run.txt",AXIS_MODEL_CONTAINER_PREFIX " RUN %s %s\n",self.sessionNonce.UTF8String,AXIS_MODEL_SHA256)){[self closeSelection];[self fail:"run_receipt" label:@"无法确认运行回执；未调用模型。"];return;}
    const int fd=self.modelFD;const struct stat st=self.modelStat;NSString *pluginPath=plugin.path;
    NSString *nonce=self.sessionNonce;
    self.label.stringValue=@"等待独立 receiver 确认本次明确运行请求；未启动模型。";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
      BOOL grant=axis_model_container_wait(container_session_fd,nonce.UTF8String,AXIS_MODEL_SHA256,"run-grant.txt","RUN_GRANT");
      dispatch_async(dispatch_get_main_queue(),^{
        if(!grant||!model_container_live()){[self closeSelection];[self fail:"run_grant" label:@"未收到本次运行确认；未调用模型。"];return;}
        BOOL nowAllowed=NO;NSString *latest=memoryReport(&nowAllowed);
        if(!nowAllowed||!axis_proxy_environment_empty()){[self closeSelection];[self fail:"resource_or_receiver" label:latest];return;}
        self.label.stringValue=@"执行一次固定合成短问答（CPU 2线程/512上下文/32输出token/120秒上限），超时或资源不足只终止该独立候选。";
        signal(SIGALRM,SIG_DFL);alarm(120);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
          struct axis_model_result result={0};
          BOOL ok=axis_run_local_model_fd(fd,&st,pluginPath.fileSystemRepresentation,model_container_live,&result);
          dispatch_async(dispatch_get_main_queue(),^{
            alarm(0);[self closeSelection];
            if(!ok||!model_container_live()){[self fail:"run_unconfirmed" label:[NSString stringWithFormat:@"本次真实推理未确认（%s）；未返回伪造答案。",result.reason?:"unknown"]];return;}
            NSString *answer=[[NSString alloc] initWithBytes:result.output length:result.output_bytes encoding:NSUTF8StringEncoding];
            BOOL correct=answer&&axis_synthetic_answer_pass(result.output,result.output_bytes,result.generated,result.reached_eog);
            if(!correct){
              // Terminal diagnostic has fixed enums only, never model bytes.
              const char *kind=axis_synthetic_answer_class(result.output,result.output_bytes,answer!=nil);
              if(!emitModelReceipt("04-result.txt",AXIS_MODEL_CONTAINER_PREFIX " DIAGNOSTIC %s %s %d %d %d %s\n",
                nonce.UTF8String,AXIS_MODEL_SHA256,result.generated,result.reached_eog?1:0,answer?1:0,kind)){
                [self fail:"result_receipt" label:@"实际结果回执未确认。"];return;
              }
              self.label.stringValue=[NSString stringWithFormat:@"本次真实生成未达完整42验收；token %d，EOG %d，UTF-8 %d，分类 %s。未传出任意文本。",result.generated,result.reached_eog?1:0,answer?1:0,kind];return;
            }
            // Only the validated fixed public synthetic answer, never arbitrary
            // generated output, model metadata, paths, or user content.
            if(!emitModelReceipt("04-result.txt",AXIS_MODEL_CONTAINER_PREFIX " RESULT %s %s %d 1 3432\n",nonce.UTF8String,AXIS_MODEL_SHA256,result.generated)){
              [self fail:"result_receipt" label:@"实际结果回执未确认。"];return;
            }
            self.label.stringValue=[NSString stringWithFormat:@"AXIS_LOCAL_SYNTHETIC_ANSWER_PASS\n实际生成token：%d；终止：EOG\n42",result.generated];
          });
        });
      });
    });
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender{(void)sender;return YES;}
@end
int main(int argc,const char **argv){
    (void)argc;(void)argv;proxy_scrubbed=axis_proxy_scrub();
    @autoreleasepool{NSApplication *app=NSApplication.sharedApplication;app.activationPolicy=NSApplicationActivationPolicyRegular;
      __attribute__((objc_precise_lifetime)) AxisLocalModelQA *delegate=[AxisLocalModelQA new];app.delegate=delegate;[app run];}
    return 0;
}
