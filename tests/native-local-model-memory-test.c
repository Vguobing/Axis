#include "../services/host/native/local_model_policy.h"
#include "../services/host/native/local_model_memory.h"
#include <assert.h>
#include <stdio.h>
int main(void){
    uint64_t total=1,available=1;
    const uint64_t ram=16*AXIS_GIB;
    assert(axis_memory_from_pages(ram,16384,1000,2000,&total,&available));
    assert(total==ram&&available==49152000&&!axis_memory_gate(total,available));
    assert(axis_memory_from_pages(ram,1,AXIS_REQUIRED_AVAILABLE-1,0,&total,&available));
    assert(!axis_memory_gate(total,available));
    assert(axis_memory_from_pages(ram,1,AXIS_REQUIRED_AVAILABLE-1,1,&total,&available));
    assert(axis_memory_gate(total,available));
    assert(axis_memory_from_pages(ram,1,0,0,&total,&available)&&available==0);
    assert(!axis_memory_from_pages(ram,1,UINT64_MAX,1,&total,&available)&&total==0&&available==0);
    assert(!axis_memory_from_pages(UINT64_MAX,2,UINT64_MAX,0,&total,&available)&&total==0&&available==0);
    assert(!axis_memory_from_pages(ram,1,ram,1,&total,&available)&&total==0&&available==0);
    assert(!axis_memory_from_pages(ram,0,0,0,&total,&available)&&total==0&&available==0);
    assert(!axis_memory_from_pages(0,1,0,0,&total,&available)&&total==0&&available==0);
    assert(!axis_memory_from_pages(ram,1,0,0,NULL,&available));
    assert(!axis_memory_from_pages(ram,1,0,0,&total,&total));
    puts("PASS exact threshold, page arithmetic, overflow, invalid and aliased output probes");
    return 0;
}
