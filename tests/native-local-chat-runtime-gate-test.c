// Real C entry-point no-weight denial: deliberately absent runtime verifier
// and legacy no-verifier symbol must reset any result and stop before model
// FD/access, authority callback, backend loading or inference.
#include <assert.h>
#include <string.h>
#include <stdio.h>
#include "../services/host/native/local_chat_inference.h"
static int authority_calls;
static bool authority(void *ctx){(void)ctx;authority_calls++;return true;}
int main(void){
    struct stat invalid={0};struct axis_chat_request request={0};struct axis_chat_result result;
    memset(&result,0xa5,sizeof(result));
    assert(!axis_run_local_chat_fd_verified(-1,&invalid,&request,authority,NULL,NULL,NULL,&result));
    assert(result.terminal==AXIS_CHAT_UNKNOWN&&result.generated==0&&result.output_bytes==0&&result.output[0]==0&&result.output_digest[0]==0&&authority_calls==0);
    memset(&result,0xa5,sizeof(result));
    assert(!axis_run_local_chat_fd(-1,&invalid,&request,authority,NULL,&result));
    assert(result.terminal==AXIS_CHAT_UNKNOWN&&result.generated==0&&result.output_bytes==0&&result.output[0]==0&&result.output_digest[0]==0&&authority_calls==0);
    puts("PASS actual C missing runtime verifier and legacy entry deny before any authority/FD/backend/model access");
}
