#include <assert.h>
#include <dirent.h>
#include <limits.h>
#include <sys/wait.h>
#include "../services/host/native/local_chat_xpc_manifest_store.h"

static int open_case(int root,const char *name){assert(mkdirat(root,name,0700)==0);int fd=openat(root,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(fd>=0);return fd;}
static void no_temps(int dir){DIR *d=fdopendir(dup(dir));assert(d);struct dirent *e;while((e=readdir(d)))assert(!strstr(e->d_name,".axis-manifest-"));closedir(d);}
int main(int argc,char **argv){
    assert(argc==2);char resolved[PATH_MAX];assert(realpath(argv[1],resolved));assert(!strncmp(resolved,"/private/tmp/axis-native-manifest-store.",strlen("/private/tmp/axis-native-manifest-store.")));
    int root=open(resolved,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(root>=0);
    unsigned char a[AXIS_FIXTURE_MANIFEST_MAX]={0},b[AXIS_FIXTURE_MANIFEST_MAX]={0};memset(a,0xa1,sizeof(a));memset(b,0xb2,sizeof(b));
    char hex[AXIS_FIXTURE_MANIFEST_MAX*2+2];size_t count=123;memset(hex,'a',sizeof(hex));hex[sizeof(hex)-2]=0;
    assert(axis_manifest_hex_decode(hex,b,&count)&&count==AXIS_FIXTURE_MANIFEST_MAX&&b[0]==0xaa&&b[count-1]==0xaa);
    hex[0]='A';assert(!axis_manifest_hex_decode(hex,b,&count)&&!count);hex[0]='a';hex[129]=0;assert(!axis_manifest_hex_decode(hex,b,&count)&&!count);hex[128]=0;assert(!axis_manifest_hex_decode(hex,b,&count)&&!count);
    memset(hex,'a',sizeof(hex));hex[sizeof(hex)-1]=0;assert(!axis_manifest_hex_decode(hex,b,&count)&&!count);memset(b,0xb2,sizeof(b));
    int fd=open_case(root,"exact");assert(axis_manifest_store_exclusive(fd,a,65)==AXIS_MANIFEST_COMMITTED);assert(axis_manifest_readback(fd,a,65));
    assert(axis_manifest_store_exclusive(fd,a,65)==AXIS_MANIFEST_REFUSED);assert(axis_manifest_store_exclusive(fd,b,65)==AXIS_MANIFEST_REFUSED);assert(axis_manifest_readback(fd,a,65));no_temps(fd);close(fd);
    fd=open_case(root,"invalid");assert(axis_manifest_store_exclusive(fd,a,64)==AXIS_MANIFEST_REFUSED);assert(axis_manifest_store_exclusive(fd,a,AXIS_FIXTURE_MANIFEST_MAX+1)==AXIS_MANIFEST_REFUSED);assert(symlinkat("unrelated",fd,AXIS_FIXTURE_MANIFEST_NAME)==0);assert(axis_manifest_store_exclusive(fd,a,65)==AXIS_MANIFEST_REFUSED);struct stat st;assert(fstatat(fd,AXIS_FIXTURE_MANIFEST_NAME,&st,AT_SYMLINK_NOFOLLOW)==0&&S_ISLNK(st.st_mode));no_temps(fd);close(fd);
    fd=open_case(root,"race");int gate[2];assert(pipe(gate)==0);pid_t first=fork();assert(first>=0);if(!first){close(gate[1]);char c;assert(read(gate[0],&c,1)==1);_exit(axis_manifest_store_exclusive(fd,a,sizeof(a)));}
    pid_t second=fork();assert(second>=0);if(!second){close(gate[1]);char c;assert(read(gate[0],&c,1)==1);_exit(axis_manifest_store_exclusive(fd,b,sizeof(b)));}
    close(gate[0]);assert(write(gate[1],"xx",2)==2);close(gate[1]);int one,two;assert(waitpid(first,&one,0)==first&&waitpid(second,&two,0)==second&&WIFEXITED(one)&&WIFEXITED(two));
    int w1=WEXITSTATUS(one),w2=WEXITSTATUS(two);assert((w1==AXIS_MANIFEST_COMMITTED&&w2==AXIS_MANIFEST_REFUSED)||(w2==AXIS_MANIFEST_COMMITTED&&w1==AXIS_MANIFEST_REFUSED));
    assert(axis_manifest_readback(fd,w1==AXIS_MANIFEST_COMMITTED?a:b,sizeof(a)));no_temps(fd);close(fd);close(root);
    puts("PASS: bounded public manifest bytes, atomic exclusive write/readback, stale/overwrite/symlink rejection and two-process race; fake private temp only");
}
