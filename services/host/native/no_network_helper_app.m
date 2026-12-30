// Build-only standalone AppKit QA candidate, never linked into Axis.
// User must knowingly start this isolated app and explicitly click Run once
// after the external disposable dummy-listener harness is ready.
// Reuse exactly the C probe's runtime entitlement/negative network functions.
#define main axis_unused_cli_entry
#include "no_network_helper_probe.c"
#undef main
#import <AppKit/AppKit.h>
#include "no_network_proxy_env.h"

static int proxy_scrubbed_at_entry=0;

@interface AxisOfflineQADelegate : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextField *result;
@property(strong) NSButton *run;
@property(assign) BOOL attempted;
@end

@implementation AxisOfflineQADelegate
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,620,408)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"Axis · 独立无网络验证（仅合成数据）";
    self.window.releasedWhenClosed=NO;
    self.result=[NSTextField wrappingLabelWithString:
      @"仅验证独立进程的系统隔离，不运行真实模型、不读取用户数据。\n\n需要外部临时监听器已准备且用户确认。点击一次后不会自动重试。"];
    self.result.frame=NSMakeRect(28,80,564,294);
    self.result.font=[NSFont systemFontOfSize:15];
    self.run=[NSButton buttonWithTitle:@"运行一次合成隔离验证" target:self action:@selector(runOnce:)];
    self.run.frame=NSMakeRect(28,28,250,36);
    [self.window.contentView addSubview:self.result];
    [self.window.contentView addSubview:self.run];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)finish:(NSString *)text {
    self.result.stringValue=text;
    self.run.enabled=NO;
}
- (void)runOnce:(id)sender {
    (void)sender;
    if(self.attempted)return;
    self.attempted=YES;self.run.enabled=NO;
    NSArray<NSString *> *args=NSProcessInfo.processInfo.arguments;
    // Missing/invalid args are denied, not discovered or guessed.
    if(args.count!=6){[self finish:@"未测试：缺少临时监听器参数。"];return;}
    const char *path=args[5].fileSystemRepresentation;
    int p4=port(args[1].UTF8String),p6=port(args[2].UTF8String),
        u4=port(args[3].UTF8String),u6=port(args[4].UTF8String);
    if(!p4||!p6||!u4||!u6||!fixture_socket_path(path)){
      [self finish:@"未测试：临时参数不合法。"];return;
    }
    if(!effective_entitlements()){
      [self finish:@"未通过：运行态签名权限未确认。"];return;
    }
    if(!proxy_scrubbed_at_entry||!axis_proxy_environment_empty()){
      [self finish:@"未通过：验证进程自身的代理环境未能确认已清理。"];return;
    }
    // Only literals and our disposable socket. Individual OS denial code
    // must be EPERM/EACCES. A closed port does not count.
    NSMutableString *report=[NSMutableString stringWithString:@"有效 App Sandbox 权限：已确认\n本进程已清理已知代理环境（不改系统网络）\n"];
    BOOL all=YES;
    NSArray<NSString *> *labels=@[@"TCP IPv4",@"TCP IPv6",@"UDP IPv4",@"UDP IPv6",@"Unix 代理"];
    for(NSUInteger i=0;i<labels.count;i++){
      if(!all){[report appendFormat:@"%@：未执行（前项失败）\n",labels[i]];continue;}
      int blocked=0;
      switch(i){
        case 0: blocked=v4(SOCK_STREAM,p4); break;
        case 1: blocked=v6(SOCK_STREAM,p6); break;
        case 2: blocked=v4(SOCK_DGRAM,u4); break;
        case 3: blocked=v6(SOCK_DGRAM,u6); break;
        case 4: blocked=local_proxy(path); break;
      }
      if(blocked)[report appendFormat:@"%@：系统拒绝（%@）\n",labels[i],probe_last_errno==EPERM?@"EPERM":@"EACCES"];
      else{[report appendFormat:@"%@：未证明系统拒绝（errno=%d）\n",labels[i],probe_last_errno];all=NO;}
    }
    if(!all){[report insertString:@"未通过：\n" atIndex:0];[self finish:report];return;}
    // Files are fixed signed synthetic app resources, not real model data.
    NSURL *synthetic=[NSBundle.mainBundle URLForResource:@"synthetic-model" withExtension:@"txt"];
    NSURL *input=[NSBundle.mainBundle URLForResource:@"synthetic-prompt" withExtension:@"txt"];
    if(!synthetic||!input){[self finish:@"未通过：合成资源缺失。"];return;}
    int fd=open(synthetic.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW);
    if(fd<0){[self finish:@"未通过：无法读取合成模型资源。"];return;}
    struct stat st;int ok=fstat(fd,&st)==0&&S_ISREG(st.st_mode)&&st.st_size==(off_t)(sizeof(model)-1)&&
      (fcntl(fd,F_GETFL)&O_ACCMODE)==O_RDONLY;
    if(ok){ok=write(fd,"!",1)<0&&errno==EBADF&&exact_input(fd,model,sizeof(model)-1);}
    close(fd);
    if(!ok){[self finish:@"未通过：只读合成模型资源验证失败。"];return;}
    fd=open(input.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW);
    if(fd<0){[self finish:@"未通过：无法读取合成提示。"];return;}
    ok=exact_input(fd,prompt,sizeof(prompt)-1);close(fd);
    if(!ok){[self finish:@"未通过：合成提示验证失败。"];return;}
    [report insertString:@"AXIS_APP_SANDBOX_PROBE_LOCAL_PASS\n\n" atIndex:0];
    [report appendString:@"合成模型：只读资源，FD 写入被拒绝\n合成提示：精确字节验证通过\n还须独立核对外部监听器零额外连接/数据。"];
    [self finish:report];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {(void)sender;return YES;}
@end

int main(int argc,const char **argv) {
    (void)argc;(void)argv;
    // At process entry, before creating NSApplication or processing any test
    // input. Never touch system-wide proxy/VPN settings or fetch a value.
    proxy_scrubbed_at_entry=axis_proxy_scrub();
    @autoreleasepool {
        NSApplication *app=NSApplication.sharedApplication;
        app.activationPolicy=NSApplicationActivationPolicyRegular;
        __attribute__((objc_precise_lifetime)) AxisOfflineQADelegate *delegate=[AxisOfflineQADelegate new];
        app.delegate=delegate;
        [app run];
    }
    return 0;
}
