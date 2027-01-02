// Read-only LIGHT preflight outside the signed runtime. A READY result is
// only a transient resource observation, never permission to run or sign.
#include "local_model_policy.h"
#include "local_model_memory.h"
#include <inttypes.h>
#include <stdio.h>
_Static_assert(AXIS_REQUIRED_AVAILABLE==UINT64_C(4249496448),"fixed LIGHT policy required");
int main(int argc,char **argv){
    (void)argv;
    if(argc!=1)return 64;
    uint64_t total=0,available=0;
    bool observed=axis_observe_available_memory(&total,&available);
    const char *state="UNKNOWN";int result=3;
    if(observed){bool ready=axis_memory_gate(total,available);state=ready?"READY":"INSUFFICIENT";result=ready?0:2;}
    printf("AXIS_LIGHT_MEMORY %s total_bytes=%" PRIu64 " available_bytes=%" PRIu64 " required_bytes=%" PRIu64 "\n",state,total,available,AXIS_REQUIRED_AVAILABLE);
    return result;
}
