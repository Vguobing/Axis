#ifndef AXIS_XPC_MANIFEST_STORE_H
#define AXIS_XPC_MANIFEST_STORE_H
// Private QA-only atomic persistence. The lifetime/authority of directory FD
// must be established by the signed native endpoint before calling this code.
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#define AXIS_FIXTURE_MANIFEST_NAME "axis-sealed-manifest"
#define AXIS_FIXTURE_MANIFEST_MAX 1088

enum axis_manifest_store_result { AXIS_MANIFEST_REFUSED=0, AXIS_MANIFEST_COMMITTED=1, AXIS_MANIFEST_UNCERTAIN=2 };

static bool axis_manifest_hex_decode(const char *hex,unsigned char bytes[AXIS_FIXTURE_MANIFEST_MAX],size_t *count){
    if(!hex||!bytes||!count)return false;*count=0;
    size_t length=strnlen(hex,AXIS_FIXTURE_MANIFEST_MAX*2+1);
    if(length<=128||length>AXIS_FIXTURE_MANIFEST_MAX*2||(length&1))return false;
    for(size_t i=0;i<length;i+=2){unsigned a=(unsigned char)hex[i],b=(unsigned char)hex[i+1];
        if(!((a>='0'&&a<='9')||(a>='a'&&a<='f'))||!((b>='0'&&b<='9')||(b>='a'&&b<='f')))return false;
        a=a<='9'?a-'0':a-'a'+10;b=b<='9'?b-'0':b-'a'+10;bytes[i/2]=(unsigned char)(16*a+b);}
    *count=length/2;return true;
}
static bool axis_manifest_stat_valid(const struct stat *s,size_t length){
    return S_ISREG(s->st_mode)&&s->st_uid==getuid()&&s->st_nlink==1&&(s->st_mode&0777)==0600&&s->st_size==(off_t)length;
}
static bool axis_manifest_readback(int dir,const unsigned char *bytes,size_t len){
    int f=openat(dir,AXIS_FIXTURE_MANIFEST_NAME,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);if(f<0)return false;
    struct stat before,after,atpath;unsigned char buffer[AXIS_FIXTURE_MANIFEST_MAX];bool ok=false;
    if(fstat(f,&before)||!axis_manifest_stat_valid(&before,len))goto finish;
    size_t got=0;while(got<len){ssize_t n=read(f,buffer+got,len-got);if(n<0&&errno==EINTR)continue;if(n<=0)goto finish;got+=(size_t)n;}
    if(fstat(f,&after)||fstatat(dir,AXIS_FIXTURE_MANIFEST_NAME,&atpath,AT_SYMLINK_NOFOLLOW)||
      !axis_manifest_stat_valid(&after,len)||!axis_manifest_stat_valid(&atpath,len)||
      before.st_ino!=after.st_ino||before.st_dev!=after.st_dev||before.st_ino!=atpath.st_ino||before.st_dev!=atpath.st_dev||
      before.st_mtimespec.tv_sec!=after.st_mtimespec.tv_sec||before.st_mtimespec.tv_nsec!=after.st_mtimespec.tv_nsec||
      before.st_mtimespec.tv_sec!=atpath.st_mtimespec.tv_sec||before.st_mtimespec.tv_nsec!=atpath.st_mtimespec.tv_nsec||memcmp(buffer,bytes,len))goto finish;
    ok=true;
finish:close(f);return ok;
}
static enum axis_manifest_store_result axis_manifest_store_exclusive(int dir,const unsigned char *bytes,size_t len){
    struct stat root,st;if(!bytes||len<=64||len>AXIS_FIXTURE_MANIFEST_MAX||fstat(dir,&root)||!S_ISDIR(root.st_mode)||root.st_uid!=getuid())return AXIS_MANIFEST_REFUSED;
    // A previous/stale/identical manifest is not a provisioning success; do
    // not overwrite, remove, or adopt it. No auto-retry even after uncertainty.
    if(fstatat(dir,AXIS_FIXTURE_MANIFEST_NAME,&st,AT_SYMLINK_NOFOLLOW)==0||errno!=ENOENT)return AXIS_MANIFEST_REFUSED;
    unsigned char rnd[16];arc4random_buf(rnd,sizeof(rnd));char temp[64]=".axis-manifest-";const char *hex="0123456789abcdef";
    const size_t prefix=strlen(temp);for(size_t i=0;i<sizeof(rnd);i++){temp[prefix+i*2]=hex[rnd[i]>>4];temp[prefix+i*2+1]=hex[rnd[i]&15];}temp[prefix+sizeof(rnd)*2]=0;
    int fd=openat(dir,temp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(fd<0)return AXIS_MANIFEST_REFUSED;
    enum axis_manifest_store_result result=AXIS_MANIFEST_REFUSED;bool renamed=false;
    if(fchmod(fd,0600))goto finish;
    size_t written=0;while(written<len){ssize_t n=write(fd,bytes+written,len-written);if(n<0&&errno==EINTR)continue;if(n<=0)goto finish;written+=(size_t)n;}
    if(fstat(fd,&st)||!axis_manifest_stat_valid(&st,len)||fsync(fd))goto finish;
    if(renameatx_np(dir,temp,dir,AXIS_FIXTURE_MANIFEST_NAME,RENAME_EXCL))goto finish;
    renamed=true;result=AXIS_MANIFEST_UNCERTAIN;
    if(fsync(dir)||!axis_manifest_readback(dir,bytes,len))goto finish;
    result=AXIS_MANIFEST_COMMITTED;
finish:close(fd);if(!renamed)unlinkat(dir,temp,0);return result;
}
#endif
