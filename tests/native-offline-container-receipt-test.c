// Pure synthetic own-directory protocol. No actual app container or UI.
#include "../services/host/native/local_model_container_channel.h"
#include <assert.h>
#include <stdlib.h>
static const char nonce[]="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
static const char nonce2[]="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
static void put(int dir,const char *name,const char *data){
    int fd=openat(dir,name,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW,0600);assert(fd>=0);
    assert(write(fd,data,strlen(data))==(ssize_t)strlen(data));assert(close(fd)==0);
}
static void clean(int dir,const char *root,const char *n){
    unlinkat(dir,"grant.txt",0);unlinkat(dir,"heartbeat.txt",0);unlinkat(dir,"01-probe.txt",0);unlinkat(dir,"ready.txt",0);unlinkat(dir,"run-grant.txt",0);close(dir);
    char p[256];snprintf(p,sizeof(p),"%s/"AXIS_CONTAINER_BASE"/%s",root,n);assert(rmdir(p)==0);
}
int main(void){
    char root[]="/private/tmp/axis-container-smoke-test.XXXXXX";assert(mkdtemp(root));
    int dir=axis_container_session(root,nonce);assert(dir>=0);
    assert(axis_container_session(root,nonce)<0); // fresh only
    char probe[256];snprintf(probe,sizeof(probe),AXIS_CONTAINER_PREFIX " PROBE %s EPERM EPERM EPERM EPERM EPERM\n",nonce);
    assert(axis_container_write_once(dir,"01-probe.txt",probe));assert(!axis_container_write_once(dir,"01-probe.txt",probe));
    assert(!axis_container_write_once(dir,"../escape",probe));
    struct timespec t;assert(clock_gettime(CLOCK_REALTIME,&t)==0);
    char heartbeat[160];snprintf(heartbeat,sizeof(heartbeat),AXIS_CONTAINER_PREFIX " HEARTBEAT %s %llu\n",nonce,(unsigned long long)t.tv_sec*1000+t.tv_nsec/1000000);
    put(dir,"heartbeat.txt",heartbeat);
    char grant[160];snprintf(grant,sizeof(grant),AXIS_CONTAINER_PREFIX " GRANT %s\n",nonce);
    put(dir,"grant.txt",grant);assert(axis_container_wait_grant(dir,nonce));
    assert(!axis_container_heartbeat(dir,nonce2));assert(!axis_container_wait_grant(dir,nonce2));
    unlinkat(dir,"heartbeat.txt",0);assert(!axis_container_heartbeat(dir,nonce));
    assert(symlinkat("/dev/null",dir,"heartbeat.txt")==0);assert(!axis_container_heartbeat(dir,nonce));
    clean(dir,root,nonce);
    int modelDir=axis_container_session(root,nonce2);assert(modelDir>=0);
    const char digest[]="1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32";
    char hb2[320],control[256];
    assert(clock_gettime(CLOCK_REALTIME,&t)==0);
    snprintf(hb2,sizeof(hb2),AXIS_MODEL_CONTAINER_PREFIX " HEARTBEAT %s %s %llu\n",nonce2,digest,(unsigned long long)t.tv_sec*1000+t.tv_nsec/1000000);
    put(modelDir,"heartbeat.txt",hb2);
    const char *names[]={"grant.txt","ready.txt","run-grant.txt"},*verbs[]={"GRANT","READY","RUN_GRANT"};
    for(int i=0;i<3;i++){snprintf(control,sizeof(control),AXIS_MODEL_CONTAINER_PREFIX " %s %s %s\n",verbs[i],nonce2,digest);
      put(modelDir,names[i],control);assert(axis_model_container_wait(modelDir,nonce2,digest,names[i],verbs[i]));}
    assert(!axis_model_container_wait(modelDir,nonce2,digest,"grant.txt","RUN_GRANT"));
    assert(!axis_model_container_wait(modelDir,nonce,digest,"grant.txt","GRANT"));
    assert(!axis_model_container_heartbeat(modelDir,nonce,digest));
    unlinkat(modelDir,"heartbeat.txt",0);
    assert(!axis_model_container_heartbeat(modelDir,nonce2,digest));
    assert(!axis_model_container_wait(modelDir,nonce2,digest,"ready.txt","READY"));
    clean(modelDir,root,nonce2);char base[128];snprintf(base,sizeof(base),"%s/"AXIS_CONTAINER_BASE,root);assert(rmdir(base)==0);assert(rmdir(root)==0);
    puts("PASS (fresh private session, atomic synthetic receipt, exact grant, missing/wrong heartbeat and symlink rejected)");
    return 0;
}
