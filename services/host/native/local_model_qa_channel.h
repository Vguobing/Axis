#ifndef AXIS_LOCAL_MODEL_QA_CHANNEL_H
#define AXIS_LOCAL_MODEL_QA_CHANNEL_H
// Synthetic-only launch receipt channel: inherited private stdin FIFO and
// stdout file, opened by the approved manual LaunchServices command. No
// socket, path lookup, GUI automation or arbitrary file permission. This
// is a cooperative local QA protocol, NOT same-user tamper resistance.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <fcntl.h>
#include <errno.h>
#include <poll.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#define AXIS_QA_MAX_LINE 17000
#define AXIS_QA_GRANT_WAIT_MS 300000
static inline bool axis_qa_hex64(const char *s){
    if(!s||strlen(s)!=64)return false;
    for(size_t i=0;i<64;i++)if(!((s[i]>='0'&&s[i]<='9')||(s[i]>='a'&&s[i]<='f')))return false;
    return true;
}
static inline bool axis_qa_private_channels(void){
    struct stat in,out;
    const int fi=fcntl(STDIN_FILENO,F_GETFL),fo=fcntl(STDOUT_FILENO,F_GETFL);
    return fi>=0&&fo>=0&&(fi&O_ACCMODE)==O_RDONLY&&(fo&O_ACCMODE)==O_WRONLY&&
      fstat(STDIN_FILENO,&in)==0&&fstat(STDOUT_FILENO,&out)==0&&S_ISFIFO(in.st_mode)&&S_ISREG(out.st_mode)&&
      in.st_uid==getuid()&&out.st_uid==getuid()&&(in.st_mode&0777)==0600&&(out.st_mode&0777)==0600&&
      in.st_nlink==1&&out.st_nlink==1;
}
static inline uint64_t axis_qa_now_ms(void){
    struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t)!=0)return 0;
    return (uint64_t)t.tv_sec*1000+(uint64_t)t.tv_nsec/1000000;
}
static inline bool axis_qa_channel_live(void){
    struct pollfd p={.fd=STDIN_FILENO,.events=POLLIN|POLLHUP|POLLERR};
    // No additional control messages allowed after grant. Any data,
    // hangup, error, interruption or invalid private descriptors fail closed.
    return axis_qa_private_channels()&&poll(&p,1,0)==0;
}
static inline bool axis_qa_emit(const char *format,...){
    if(!axis_qa_private_channels())return false;
    char line[AXIS_QA_MAX_LINE+1];va_list args;va_start(args,format);
    int count=vsnprintf(line,sizeof(line),format,args);va_end(args);
    if(count<=0||count>AXIS_QA_MAX_LINE||line[count-1]!='\n')return false;
    size_t done=0;
    while(done<(size_t)count){
      ssize_t n=write(STDOUT_FILENO,line+done,(size_t)count-done);
      if(n<0&&errno==EINTR)continue;
      if(n<=0)return false;done+=(size_t)n;
    }
    return true;
}
static inline bool axis_qa_wait_grant(const char *nonce,const char *digest){
    if(!axis_qa_hex64(nonce)||!axis_qa_hex64(digest)||!axis_qa_private_channels())return false;
    char expected[160];int count=snprintf(expected,sizeof(expected),"AXIS_QA1 GRANT %s %s\n",nonce,digest);
    if(count<=0||count>=(int)sizeof(expected))return false;
    uint64_t start=axis_qa_now_ms();if(!start)return false;
    size_t used=0;
    while(used<(size_t)count){
      uint64_t now=axis_qa_now_ms();
      if(!now||now<start||now-start>=AXIS_QA_GRANT_WAIT_MS)return false;
      struct pollfd p={.fd=STDIN_FILENO,.events=POLLIN|POLLHUP|POLLERR};
      int ready=poll(&p,1,(int)(AXIS_QA_GRANT_WAIT_MS-(now-start)));
      if(ready<0&&errno==EINTR)continue;
      if(ready<=0||(p.revents&(POLLHUP|POLLERR|POLLNVAL))||!(p.revents&POLLIN))return false;
      char c=0;ssize_t n=read(STDIN_FILENO,&c,1);
      if(n<0&&errno==EINTR)continue;
      if(n!=1||c!=expected[used++])return false;
    }
    return axis_qa_channel_live();
}
#endif
