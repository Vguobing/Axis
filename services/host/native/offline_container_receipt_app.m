// Minimal synthetic-only sandbox QA. No libllama, model file picker,
// runtime weights, external network, hidden UI or production connection.
#define main axis_unused_cli_entry
#include "no_network_helper_probe.c"
#undef main
#include "no_network_proxy_env.h"
#include "offline_container_receipt.h"
#import <AppKit/AppKit.h>
static int entryScrubbed=0;
@interface AXISContainerReceiptQA : NSObject<NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextField *label;
@property(strong) NSButton *run;
@property(assign) BOOL attempted;
@end
@implementation AXISContainerReceiptQA
- (void)applicationDidFinishLaunching:(NSNotification *)n{
    (void)n;
    self.window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,620,340) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"Axis · 仅合成回执通道验证";self.window.releasedWhenClosed=NO;
    self.label=[NSTextField wrappingLabelWithString:@"仅验证此独立进程的 sandbox、5个临时本地receiver与本应用容器的自动回执。不运行或选择模型。点击一次，等待自动结果。"];
    self.label.frame=NSMakeRect(24,80,572,230);self.label.font=[NSFont systemFontOfSize:14];
    self.run=[NSButton buttonWithTitle:@"运行一次合成验证" target:self action:@selector(runOnce:)];
    self.run.frame=NSMakeRect(24,25,220,36);
    [self.window.contentView addSubview:self.label];[self.window.contentView addSubview:self.run];
    [self.window center];[self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
}
- (void)runOnce:(id)sender{
    (void)sender;if(self.attempted)return;self.attempted=YES;self.run.enabled=NO;
    NSArray<NSString*> *a=NSProcessInfo.processInfo.arguments;
    if(a.count!=7||!axis_qa_hex64(a[6].UTF8String)||!effective_entitlements()||
      !entryScrubbed||!axis_proxy_environment_empty()){self.label.stringValue=@"未通过：运行态权限或参数无效。";return;}
    int ports[]={port(a[1].UTF8String),port(a[2].UTF8String),port(a[3].UTF8String),port(a[4].UTF8String)};
    const char *socketPath=a[5].fileSystemRepresentation;
    if(!ports[0]||!ports[1]||!ports[2]||!ports[3]||!fixture_socket_path(socketPath)){self.label.stringValue=@"未通过：临时端口或路径无效。";return;}
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier,*home=NSHomeDirectory();
    if(![bundle hasPrefix:@"com.axis.qa.offlinereceipt."]||![home hasSuffix:[NSString stringWithFormat:@"/Library/Containers/%@/Data",bundle]]){
      self.label.stringValue=@"未通过：不可确认此App自身唯一沙箱容器。";return;
    }
    NSString *nonce=a[6];int dir=axis_container_session(home.fileSystemRepresentation,nonce.UTF8String);
    if(dir<0){self.label.stringValue=@"未通过：无法建立自身私有合成回执目录。";return;}
    const char *denials[5]={0};BOOL passed=YES;
    NSMutableString *r=[NSMutableString stringWithString:@"有效 sandbox 与本进程代理清理已确认。\n"];
    NSArray *labels=@[@"TCP4",@"TCP6",@"UDP4",@"UDP6",@"Unix"];
    for(int i=0;i<5;i++){
      if(!passed){[r appendFormat:@"%@：未执行\n",labels[i]];continue;}
      int blocked=i==0?v4(SOCK_STREAM,ports[0]):i==1?v6(SOCK_STREAM,ports[1]):
        i==2?v4(SOCK_DGRAM,ports[2]):i==3?v6(SOCK_DGRAM,ports[3]):local_proxy(socketPath);
      if(blocked){denials[i]=probe_last_errno==EPERM?"EPERM":"EACCES";[r appendFormat:@"%@：系统拒绝 %s\n",labels[i],denials[i]];}
      else{[r appendFormat:@"%@：未证明拒绝\n",labels[i]];passed=NO;}
    }
    char receipt[256];
    if(!passed){snprintf(receipt,sizeof(receipt),AXIS_CONTAINER_PREFIX " FAIL %s local_probe\n",nonce.UTF8String);
      axis_container_write_once(dir,"99-fail.txt",receipt);close(dir);self.label.stringValue=r;return;}
    snprintf(receipt,sizeof(receipt),AXIS_CONTAINER_PREFIX " PROBE %s %s %s %s %s %s\n",nonce.UTF8String,denials[0],denials[1],denials[2],denials[3],denials[4]);
    if(!axis_container_write_once(dir,"01-probe.txt",receipt)){close(dir);self.label.stringValue=@"未通过：合成回执写入失败。";return;}
    [r appendString:@"正在等待外部receiver自动确认；不会运行模型。"];self.label.stringValue=r;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
      BOOL grant=axis_container_wait_grant(dir,nonce.UTF8String);
      char ack[160];snprintf(ack,sizeof(ack),AXIS_CONTAINER_PREFIX " %s %s%s\n",grant?"ACK":"FAIL",nonce.UTF8String,grant?"":" grant");
      BOOL wrote=axis_container_write_once(dir,grant?"02-ack.txt":"99-fail.txt",ack);close(dir);
      dispatch_async(dispatch_get_main_queue(),^{
        self.label.stringValue=grant&&wrote?@"AXIS_CONTAINER_RECEIPT_SMOKE_LOCAL_PASS\n容器回执与本次外部确认通过，尚须外部receiver确认ACK。没有模型运行。":@"未通过：合成grant或ACK失败；无模型运行。";
      });
    });
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender{(void)sender;return YES;}
@end
int main(void){
    entryScrubbed=axis_proxy_scrub();
    @autoreleasepool{NSApplication *app=NSApplication.sharedApplication;app.activationPolicy=NSApplicationActivationPolicyRegular;
      __attribute__((objc_precise_lifetime)) AXISContainerReceiptQA *d=[AXISContainerReceiptQA new];app.delegate=d;[app run];}
    return 0;
}
