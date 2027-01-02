// Exercise the exact runtime guards with synthetic Mach replies. The
// compilation-local substitutions are not exposed by product code. No model
// or backend is loaded; no actual system memory pressure is induced.
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <sys/sysctl.h>
#include "../services/host/native/local_model_policy.h"

static mach_msg_type_number_t reply_count;
static kern_return_t reply_status;
static uint64_t reply_footprint;
static uint64_t available_bytes=3*AXIS_GIB;
static int task_calls;

static kern_return_t fake_task_info(task_t task, task_flavor_t flavor, task_info_t out, mach_msg_type_number_t *count){
    (void)task;
    assert(flavor==TASK_VM_INFO&&count&&*count==TASK_VM_INFO_COUNT);
    task_calls++;
    *count=reply_count;
    if(reply_count>=TASK_VM_INFO_REV1_COUNT){
        ((task_vm_info_t)out)->phys_footprint=reply_footprint;
    }
    return reply_status;
}
#define task_info fake_task_info

#ifdef AXIS_TEST_CHAT_RUNTIME
bool fake_axis_available_memory(uint64_t *total,uint64_t *available){*total=16*AXIS_GIB;*available=available_bytes;return true;}
#define axis_available_memory fake_axis_available_memory
#include "../services/host/native/local_chat_inference.c"
#define current_guard memory_safe
#else
static int fake_sysctlbyname(const char *name,void *oldp,size_t *oldlenp,void *newp,size_t newlen){
    (void)newp;(void)newlen;
    assert(!strcmp(name,"hw.memsize")&&*oldlenp==sizeof(uint64_t));
    *(uint64_t*)oldp=16*AXIS_GIB;return 0;
}
static kern_return_t fake_host_page_size(host_t host,vm_size_t *size){(void)host;*size=16384;return KERN_SUCCESS;}
static kern_return_t fake_host_statistics64(host_t host,host_flavor_t flavor,host_info64_t out,mach_msg_type_number_t *count){
    (void)host;
    assert(flavor==HOST_VM_INFO64&&*count==HOST_VM_INFO64_COUNT);
    ((vm_statistics64_t)out)->free_count=(natural_t)(available_bytes/16384);
    return KERN_SUCCESS;
}
#define sysctlbyname fake_sysctlbyname
#define host_page_size fake_host_page_size
#define host_statistics64 fake_host_statistics64
#include "../services/host/native/local_model_inference.c"
#define current_guard memory_safe_during_run
#endif

static void expect(const char *name,mach_msg_type_number_t count,kern_return_t status,uint64_t footprint,bool expected){
    reply_count=count;reply_status=status;reply_footprint=footprint;
    task_calls=0;
    const bool actual=current_guard();
    if(actual!=expected||task_calls!=1){
        fprintf(stderr,"FAIL %s: expected=%d actual=%d task_calls=%d\n",name,expected,actual,task_calls);
        // Non-assert exit to avoid writing a core dump.
        exit(1);
    }
}
int main(void){
    const mach_msg_type_number_t min_count=(mach_msg_type_number_t)((offsetof(task_vm_info_data_t,phys_footprint)+sizeof(((task_vm_info_data_t*)0)->phys_footprint)+sizeof(natural_t)-1)/sizeof(natural_t));
    assert(min_count==TASK_VM_INFO_REV1_COUNT);
    const uint64_t limit=AXIS_MODEL_BYTES+AXIS_MODEL_WORKSPACE;
    expect("complete telemetry",TASK_VM_INFO_COUNT,KERN_SUCCESS,limit,true);
    expect("short telemetry",min_count-1,KERN_SUCCESS,limit,false);
    expect("zero telemetry count",0,KERN_SUCCESS,limit,false);
    expect("impossible count",TASK_VM_INFO_COUNT+1,KERN_SUCCESS,limit,false);
    expect("zero footprint",TASK_VM_INFO_COUNT,KERN_SUCCESS,0,false);
    expect("minimum complete telemetry",min_count,KERN_SUCCESS,1,true);
    expect("over resource cap",TASK_VM_INFO_COUNT,KERN_SUCCESS,limit+1,false);
    expect("kernel telemetry failure",TASK_VM_INFO_COUNT,KERN_FAILURE,1,false);
    available_bytes=AXIS_OS_RESERVE-16384;task_calls=0;
    assert(!current_guard()&&task_calls==0);
    available_bytes=AXIS_OS_RESERVE;
    expect("exact OS reserve",TASK_VM_INFO_COUNT,KERN_SUCCESS,limit,true);
    puts("PASS runtime footprint telemetry: exact cap/reserve, reject short/zero/impossible/error samples");
}
