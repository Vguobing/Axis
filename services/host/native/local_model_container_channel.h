#ifndef AXIS_LOCAL_MODEL_CONTAINER_CHANNEL_H
#define AXIS_LOCAL_MODEL_CONTAINER_CHANNEL_H
// Real model QA uses the same proved smoke container mechanism, separate
// model-specific prefix/hash and exact ordered receipts. No network or
// general user-file access; same-user malicious writer is not our claim.
#include "offline_container_receipt.h"
#define AXIS_MODEL_CONTAINER_PREFIX "AXIS_CONTAINER_MODEL_QA1"
static inline bool axis_model_container_heartbeat(int dir,const char *nonce,const char *digest){
    if(!axis_qa_hex64(nonce)||!axis_qa_hex64(digest))return false;
    char buf[320],prefix[192];int n=snprintf(prefix,sizeof(prefix),AXIS_MODEL_CONTAINER_PREFIX " HEARTBEAT %s %s ",nonce,digest);
    if(n<=0||n>=(int)sizeof(prefix)||axis_container_read(dir,"heartbeat.txt",buf,sizeof(buf))!=1||strncmp(buf,prefix,(size_t)n))return false;
    char *stamp=buf+n;const size_t len=strlen(stamp);
    if(len!=14||stamp[13]!='\n')return false;
    uint64_t ms=0;for(size_t i=0;i<13;i++){if(stamp[i]<'0'||stamp[i]>'9')return false;ms=ms*10+(uint64_t)(stamp[i]-'0');}
    struct timespec t;if(clock_gettime(CLOCK_REALTIME,&t)!=0)return false;
    uint64_t now=(uint64_t)t.tv_sec*1000+(uint64_t)t.tv_nsec/1000000;
    return now>=ms&&now-ms<=4000;
}
static inline bool axis_model_container_wait(int dir,const char *nonce,const char *digest,const char *file,const char *verb){
    if(!axis_qa_hex64(nonce)||!axis_qa_hex64(digest)||
       !((!strcmp(file,"grant.txt")&&!strcmp(verb,"GRANT"))||
         (!strcmp(file,"ready.txt")&&!strcmp(verb,"READY"))||
         (!strcmp(file,"run-grant.txt")&&!strcmp(verb,"RUN_GRANT"))))return false;
    char buf[320],expected[192];int n=snprintf(expected,sizeof(expected),AXIS_MODEL_CONTAINER_PREFIX " %s %s %s\n",verb,nonce,digest);
    if(n<=0||n>=(int)sizeof(expected))return false;
    uint64_t start=axis_qa_now_ms();if(!start)return false;
    while(1){
      uint64_t now=axis_qa_now_ms();if(!now||now<start||now-start>=120000)return false;
      // After the initial grant, heartbeat must remain live while waiting.
      if(strcmp(verb,"GRANT")&&!axis_model_container_heartbeat(dir,nonce,digest))return false;
      int status=axis_container_read(dir,file,buf,sizeof(buf));if(status<0)return false;
      if(status==1)return strcmp(buf,expected)==0&&axis_model_container_heartbeat(dir,nonce,digest);
      struct timespec delay={.tv_sec=0,.tv_nsec=100000000};nanosleep(&delay,NULL);
    }
}
#endif
