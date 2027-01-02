#ifndef AXIS_LOCAL_MODEL_MEMORY_H
#define AXIS_LOCAL_MODEL_MEMORY_H
// Shared with the signed inference runtime and the read-only presigning probe.
// Approximation only; neither a hard memory ceiling nor execution authority.
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <sys/sysctl.h>

static inline bool axis_memory_from_pages(uint64_t ram,uint64_t page,uint64_t free_pages,uint64_t inactive_pages,uint64_t *total,uint64_t *available){
    if(!total||!available||total==available)return false;
    *total=0;*available=0;
    if(!ram||!page||free_pages>UINT64_MAX-inactive_pages)return false;
    const uint64_t pages=free_pages+inactive_pages;
    if(pages>UINT64_MAX/page)return false;
    const uint64_t bytes=pages*page;
    if(bytes>ram)return false;
    *total=ram;*available=bytes;return true;
}
static inline bool axis_observe_available_memory(uint64_t *total,uint64_t *available){
    if(!total||!available||total==available)return false;
    *total=0;*available=0;
    uint64_t ram=0;size_t len=sizeof(ram);vm_size_t page=0;
    vm_statistics64_data_t vm={0};mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
    host_t host=mach_host_self();
    if(host==MACH_PORT_NULL)return false;
    const bool ok=sysctlbyname("hw.memsize",&ram,&len,NULL,0)==0&&len==sizeof(ram)&&ram>0&&
      host_page_size(host,&page)==KERN_SUCCESS&&page>0&&
      host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&count)==KERN_SUCCESS&&
      (size_t)count*sizeof(integer_t)>=offsetof(vm_statistics64_data_t,inactive_count)+sizeof(vm.inactive_count);
    mach_port_deallocate(mach_task_self(),host);
    if(!ok)return false;
    // Do not count speculative separately (may overlap free), compressed,
    // wired, or purgeable separately. Model policy still reserves 2 GiB OS.
    return axis_memory_from_pages(ram,page,vm.free_count,vm.inactive_count,total,available);
}
// TASK_VM_INFO may report success with an older/shorter structure. Only a
// reply that actually includes phys_footprint can serve as resource evidence.
// A zero (unreported/impossible for a live task) or oversized reply is unknown,
// not evidence that inference is safely under its unchanged memory budget.
static inline bool axis_task_footprint_within_limit(uint64_t limit){
    task_vm_info_data_t vm={0};mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    const size_t min_count=(offsetof(task_vm_info_data_t,phys_footprint)+sizeof(vm.phys_footprint)+sizeof(natural_t)-1)/sizeof(natural_t);
    return limit>0&&task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&vm,&count)==KERN_SUCCESS&&
      count>=min_count&&count<=TASK_VM_INFO_COUNT&&vm.phys_footprint>0&&vm.phys_footprint<=limit;
}
#endif
