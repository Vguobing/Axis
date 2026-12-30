// Exercise the unchanged native helper's actual argument guard functions.
// Renamed probe entrypoint is never called (no sockets, sandbox, or model).
#define main axis_original_probe_never_called
#include "../services/host/native/no_network_helper_probe.c"
#undef main
#include <assert.h>
int main(int argc,char **argv){
    if(argc!=7)return 1;
    for(int i=1;i<=4;i++)if(!port(argv[i]))return 1;
    if(!fixture_socket_path(argv[5]))return 1;
    if(strlen(argv[6])!=64)return 1;
    for(int i=0;i<64;i++)if(!((argv[6][i]>='0'&&argv[6][i]<='9')||
       (argv[6][i]>='a'&&argv[6][i]<='f')))return 1;
    return 0;
}
