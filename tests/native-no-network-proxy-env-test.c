// Pure process-local env regression; no network, shell command, native QA
// app, credentials, user proxy values or actual model.
#include "../services/host/native/no_network_proxy_env.h"
#include <stdio.h>
#include <string.h>
static int verify(int condition,const char *message){
    if(!condition){fprintf(stderr,"proxy-scrub fixture failure: %s\n",message);return 0;}
    return 1;
}
int main(void){
    // Every known name present, with alternating empty and synthetic markers.
    for(size_t i=0;i<AXIS_PROXY_NAME_COUNT;i++)
        if(setenv(axis_proxy_names[i],i%2?"SYNTHETIC_NOT_A_PROXY":"",1)!=0)return 1;
    if(setenv("AXIS_SYNTHETIC_UNRELATED","unchanged",1)!=0||
       setenv("AXIS_SYNTHETIC_PROXY_OTHER","unchanged",1)!=0)return 1;
    if(!verify(!axis_proxy_environment_empty(),"presence gate")||
       !verify(axis_proxy_scrub(),"scrub")||
       !verify(axis_proxy_environment_empty(),"all known names absent")||
       !verify(strcmp(getenv("AXIS_SYNTHETIC_UNRELATED")?:"","unchanged")==0,"unrelated retained")||
       !verify(strcmp(getenv("AXIS_SYNTHETIC_PROXY_OTHER")?:"","unchanged")==0,"unknown name untouched"))return 1;
    // Runtime re-check detects a variable added after process entry. This is
    // the click-time fail-closed gate; not automatic late cleanup/retry.
    if(setenv("HTTPS_PROXY","",1)!=0||
       !verify(!axis_proxy_environment_empty(),"late empty variable denied")||
       !verify(axis_proxy_scrub(),"deterministic idempotent cleanup")||
       !verify(axis_proxy_scrub(),"second clean call"))return 1;
    puts("PASS (process-local known proxy env scrub, late presence denied, unrelated retained)");
    return 0;
}
