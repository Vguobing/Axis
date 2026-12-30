#ifndef AXIS_OFFLINE_CONTAINER_RECEIPT_H
#define AXIS_OFFLINE_CONTAINER_RECEIPT_H
// Standalone synthetic-only receipt channel within this app's own sandbox
// home. No general filesystem grant, socket, model, user content, or claims
// of protection against a malicious process with the same UID.
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <stdbool.h>
#include "local_model_qa_channel.h"
#define AXIS_CONTAINER_BASE "axis-qa-receipts-v1"
#define AXIS_CONTAINER_PREFIX "AXIS_CONTAINER_QA1"
static inline bool axis_container_private_dir(int fd){
    struct stat s;return fd>=0&&fstat(fd,&s)==0&&S_ISDIR(s.st_mode)&&s.st_uid==getuid()&&(s.st_mode&0777)==0700;
}
static inline bool axis_container_dir_owner(int fd){
    struct stat s;return fd>=0&&fstat(fd,&s)==0&&S_ISDIR(s.st_mode)&&s.st_uid==getuid()&&!(s.st_mode&0022);
}
// Caller must independently validate this is its *own* sandbox Data home.
// Creates exactly one fresh nonce-scoped directory, never revives old ones.
static inline int axis_container_session(const char *ownHome,const char *nonce){
    if(!axis_qa_hex64(nonce)||!ownHome)return -1;
    int home=open(ownHome,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if(!axis_container_dir_owner(home)){if(home>=0)close(home);return -1;}
    if(mkdirat(home,AXIS_CONTAINER_BASE,0700)!=0&&errno!=EEXIST){close(home);return -1;}
    int base=openat(home,AXIS_CONTAINER_BASE,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);close(home);
    if(!axis_container_private_dir(base)){if(base>=0)close(base);return -1;}
    if(mkdirat(base,nonce,0700)!=0){close(base);return -1;}
    int session=openat(base,nonce,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);close(base);
    if(!axis_container_private_dir(session)){if(session>=0)close(session);return -1;}
    return session;
}
static inline bool axis_container_write_once(int dir,const char *name,const char *msg){
    if(!axis_container_private_dir(dir)||!msg||strlen(msg)>2048||
      (!name|| (strcmp(name,"01-probe.txt")&&strcmp(name,"02-ack.txt")&&strcmp(name,"02-selected.txt")&&strcmp(name,"03-run.txt")&&strcmp(name,"04-result.txt")&&strcmp(name,"99-fail.txt"))))return false;
    char stage[64];if(snprintf(stage,sizeof(stage),".%s.part",name)>=(int)sizeof(stage))return false;
    struct stat prior;if(fstatat(dir,name,&prior,AT_SYMLINK_NOFOLLOW)==0||errno!=ENOENT)return false;
    int fd=openat(dir,stage,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(fd<0)return false;
    size_t len=strlen(msg),done=0;bool ok=true;
    while(done<len){ssize_t n=write(fd,msg+done,len-done);if(n<0&&errno==EINTR)continue;if(n<=0){ok=false;break;}done+=(size_t)n;}
    if(ok&&fsync(fd)!=0)ok=false;if(close(fd)!=0)ok=false;
    if(ok&&renameat(dir,stage,dir,name)==0)return true;
    unlinkat(dir,stage,0);return false;
}
// 0 not published yet, 1 exact stable private message, -1 failure.
static inline int axis_container_read(int dir,const char *name,char *buf,size_t capacity){
    if(!axis_container_private_dir(dir)||capacity<2||capacity>2049||
      (!name||(strcmp(name,"grant.txt")&&strcmp(name,"heartbeat.txt")&&strcmp(name,"ready.txt")&&strcmp(name,"run-grant.txt"))))return -1;
    int fd=openat(dir,name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if(fd<0)return errno==ENOENT?0:-1;
    struct stat before,after;int result=-1;
    if(fstat(fd,&before)!=0||!S_ISREG(before.st_mode)||before.st_uid!=getuid()||
      (before.st_mode&0777)!=0600||before.st_nlink!=1||before.st_size<1||(uint64_t)before.st_size>=capacity)goto finish;
    size_t used=0;while(used<(size_t)before.st_size){
      ssize_t n=read(fd,buf+used,(size_t)before.st_size-used);
      if(n<0&&errno==EINTR)continue;if(n<=0)goto finish;used+=(size_t)n;
    }
    char more;if(read(fd,&more,1)!=0||fstat(fd,&after)!=0||before.st_dev!=after.st_dev||
      before.st_ino!=after.st_ino||before.st_size!=after.st_size||after.st_nlink!=1||
      before.st_mtimespec.tv_sec!=after.st_mtimespec.tv_sec||before.st_mtimespec.tv_nsec!=after.st_mtimespec.tv_nsec||
      before.st_ctimespec.tv_sec!=after.st_ctimespec.tv_sec||before.st_ctimespec.tv_nsec!=after.st_ctimespec.tv_nsec)goto finish;
    for(size_t i=0;i<used;i++)if((unsigned char)buf[i]<32&&buf[i]!='\n')goto finish;
    buf[used]=0;result=1;
finish:
    close(fd);return result;
}
static inline bool axis_container_heartbeat(int dir,const char *nonce){
    if(!axis_qa_hex64(nonce))return false;
    char buf[256],prefix[128];int n=snprintf(prefix,sizeof(prefix),AXIS_CONTAINER_PREFIX " HEARTBEAT %s ",nonce);
    if(n<=0||n>=(int)sizeof(prefix)||axis_container_read(dir,"heartbeat.txt",buf,sizeof(buf))!=1||strncmp(buf,prefix,(size_t)n))return false;
    char *stamp=buf+n;const size_t len=strlen(stamp);
    if(len!=14||stamp[13]!='\n')return false;uint64_t ms=0;
    for(size_t i=0;i<13;i++){if(stamp[i]<'0'||stamp[i]>'9')return false;ms=ms*10+(uint64_t)(stamp[i]-'0');}
    struct timespec t;if(clock_gettime(CLOCK_REALTIME,&t)!=0)return false;
    uint64_t now=(uint64_t)t.tv_sec*1000+(uint64_t)t.tv_nsec/1000000;
    return now>=ms&&now-ms<=4000;
}
static inline bool axis_container_wait_grant(int dir,const char *nonce){
    if(!axis_qa_hex64(nonce))return false;
    char buf[256],expected[128];int n=snprintf(expected,sizeof(expected),AXIS_CONTAINER_PREFIX " GRANT %s\n",nonce);
    if(n<=0||n>=(int)sizeof(expected))return false;
    uint64_t start=axis_qa_now_ms();if(!start)return false;
    while(1){
      uint64_t now=axis_qa_now_ms();if(!now||now<start||now-start>=120000)return false;
      int status=axis_container_read(dir,"grant.txt",buf,sizeof(buf));
      if(status<0)return false;
      if(status==1)return strcmp(buf,expected)==0&&axis_container_heartbeat(dir,nonce);
      struct timespec delay={.tv_sec=0,.tv_nsec=100000000};nanosleep(&delay,NULL);
    }
}
#endif
