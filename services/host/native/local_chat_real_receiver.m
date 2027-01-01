// The only actual receiver entry for real preview. No exported peer-admission
// constructor. C guard admits only the currently active private scope pointer
// during a specific authenticated event/phase on the one serial connection.
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#define AXIS_REAL_PREVIEW_RECEIVER 1
#include "local_chat_real_manifest.h"
#include "local_chat_real_wire.h"
extern void *axis_real_ledger_begin(const void *,const char *,const unsigned char *,intptr_t,char *,char *,char *);
extern intptr_t axis_real_ledger_burn(const void *,const char *,void *,unsigned char *,intptr_t);
extern int32_t axis_real_ledger_settle(const void *,const char *,void *,const unsigned char *,intptr_t,const char *,intptr_t,intptr_t,int32_t);
extern void axis_real_ledger_close(const void *,const char *,void *);
struct real_admission { char manifest[65]; unsigned phase; bool active; uint64_t deadline; };
static struct axis_real_manifest receiver_manifest;
static dispatch_queue_t receiver_queue;
static struct real_admission *live_admission;
static bool receiver_accepted;
static int receiver_queue_key;
// Called only by linked Swift ledger in this signed receiver. A raw wire
// dictionary, caller pointer, or manifest digest is not sufficient.
int32_t axis_real_receiver_guard(const void *candidate,const char *manifest,int32_t phase){
    return dispatch_get_specific(&receiver_queue_key)==&receiver_queue_key&&candidate&&live_admission&&candidate==live_admission&&live_admission->active&&phase>=1&&phase<=4&&
      (unsigned)phase==live_admission->phase&&(phase==4||axis_real_before_deadline(axis_real_monotonic_ns(),live_admission->deadline))&&axis_xpc_hex(manifest,64)&&!strcmp(manifest,live_admission->manifest);
}
static void accept_receiver(xpc_connection_t connection){
    const struct axis_real_manifest m=receiver_manifest;dispatch_queue_t q=receiver_queue;
    dispatch_sync(q,^{
        uint64_t now=axis_real_monotonic_ns();if(receiver_accepted||!now||now>UINT64_MAX-150*NSEC_PER_SEC||!arm_fixture(connection,&m,true)){xpc_connection_cancel(connection);return;}receiver_accepted=true;
        xpc_connection_set_target_queue(connection,q);
        __block struct real_admission admission={.deadline=now+150*NSEC_PER_SEC};__block void *lease=NULL;__block struct axis_xpc_flow flow={.receiver=true};__block bool terminal=false;
        void (^cancel)(void)=^{if(terminal)return;terminal=true;axis_xpc_flow_invalidate(&flow);if(lease){admission.phase=4;axis_real_ledger_close(&admission,m.peer.digest,lease);lease=NULL;}admission.active=false;admission.phase=0;if(live_admission==&admission)live_admission=NULL;xpc_connection_cancel(connection);};
        xpc_connection_set_event_handler(connection,^(xpc_object_t event){
            if(terminal)return;if(!axis_real_before_deadline(axis_real_monotonic_ns(),admission.deadline)||xpc_get_type(event)!=XPC_TYPE_DICTIONARY){cancel();return;}
            if(!lease){
                // This first delivered message is subject to the OS peer
                // requirement; create the one private capability only here.
                const unsigned char *prompt=NULL;size_t length=0;const char *input=NULL;
                if(live_admission||!axis_real_begin_valid(event,&m.peer,&prompt,&length,&input)){cancel();return;}
                memcpy(admission.manifest,m.peer.digest,65);admission.active=true;admission.phase=1;live_admission=&admission;
                memcpy(flow.scope.manifest,m.peer.digest,65);
                lease=axis_real_ledger_begin(&admission,m.peer.digest,prompt,(intptr_t)length,flow.scope.nonce,flow.scope.binding,flow.scope.input);
                admission.phase=0;
                if(!lease||!axis_real_before_deadline(axis_real_monotonic_ns(),admission.deadline)||strcmp(flow.scope.input,input)){cancel();return;}
                xpc_object_t challenge=axis_real_base(&flow.scope,AXIS_XPC_CHALLENGE);
                if(!axis_xpc_flow_step(&flow,challenge,false)){cancel();return;}xpc_connection_send_message(connection,challenge);return;
            }
            if(flow.step==1){if(!axis_xpc_flow_step(&flow,event,true)){cancel();return;}return;}
            if(flow.step==2){
                if(!axis_xpc_flow_step(&flow,event,true)){cancel();return;}
                unsigned char prompt[AXIS_CHAT_PROMPT_BYTES]={0};admission.phase=2;intptr_t count=axis_real_ledger_burn(&admission,m.peer.digest,lease,prompt,sizeof(prompt));admission.phase=0;
                if(count<=0||count>(intptr_t)sizeof(prompt)||!axis_real_before_deadline(axis_real_monotonic_ns(),admission.deadline)){axis_chat_zero(prompt,sizeof(prompt));cancel();return;}
                xpc_object_t dispatch=axis_real_base(&flow.scope,AXIS_XPC_DISPATCH);xpc_dictionary_set_data(dispatch,"data",prompt,(size_t)count);axis_chat_zero(prompt,sizeof(prompt));
                if(!axis_xpc_flow_step(&flow,dispatch,false)){cancel();return;}xpc_connection_send_message(connection,dispatch);return;
            }
            if(flow.step!=4||!axis_xpc_flow_step(&flow,event,true)){cancel();return;}
            uint64_t generated,units,end; xpc_object_t data=xpc_dictionary_get_value(event,"data");size_t count=xpc_data_get_length(data);const char *digest=axis_xpc_string(event,"digest");
            if(!axis_xpc_uint(event,"generated",&generated)||!axis_xpc_uint(event,"units",&units)||!axis_xpc_uint(event,"end",&end)){cancel();return;}
            admission.phase=3;int32_t stored=axis_real_ledger_settle(&admission,m.peer.digest,lease,xpc_data_get_bytes_ptr(data),(intptr_t)count,digest,(intptr_t)generated,(intptr_t)units,(int32_t)end);admission.phase=0;
            if(stored!=1||!axis_real_before_deadline(axis_real_monotonic_ns(),admission.deadline)){cancel();return;}
            xpc_object_t committed=axis_real_base(&flow.scope,6);xpc_dictionary_set_string(committed,"digest",digest);
            if(!axis_real_commit_valid(committed,&flow.scope,digest)){cancel();return;}
            admission.phase=4;axis_real_ledger_close(&admission,m.peer.digest,lease);lease=NULL;admission.active=false;admission.phase=0;live_admission=NULL;terminal=true;
            xpc_connection_send_message(connection,committed);xpc_connection_send_barrier(connection,^{xpc_connection_cancel(connection);});
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,150*NSEC_PER_SEC),q,^{cancel();});xpc_connection_activate(connection);
    });
}
#ifndef AXIS_REAL_RECEIVER_NO_MAIN
int main(int argc,char **argv){
    @autoreleasepool {
        if(argc!=1){if(argc==3&&!strcmp(argv[1],"--provision-public-manifest-hex"))return provision_real_manifest(argv[2]);return 77;}
        struct axis_real_manifest m;if(!load_fixture_manifest(&m)||!verify_self(&m,true)){puts("Real preview receiver authority unavailable; no ledger or dispatch");return 77;}
        receiver_manifest=m;receiver_queue=dispatch_queue_create("com.axis.local.chatRealPreview.guided.resource.receiver.once",DISPATCH_QUEUE_SERIAL);dispatch_queue_set_specific(receiver_queue,&receiver_queue_key,&receiver_queue_key,NULL);xpc_main(accept_receiver);return 78;
    }
}
#endif
