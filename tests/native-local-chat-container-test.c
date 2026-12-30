// Pure file/protocol fixtures only. Does not link AppKit helper, native
// inference, llama libraries, real receiver or model. The fake signature
// deliberately has no authenticity/security claim.
#include "../services/host/native/local_chat_container_channel.h"
#include <assert.h>
#include <limits.h>
#include <dirent.h>
#define TEST_NOW UINT64_C(1798642800000)
static void fake_sig(const unsigned char *data,size_t n,unsigned char sig[64]){
    unsigned char d[32];assert(CC_SHA256(data,(CC_LONG)n,d));memcpy(sig,d,32);memcpy(sig+32,d,32);
}
static bool fixture_verify(const unsigned char *data,size_t n,const unsigned char signature[64]){
    unsigned char expected[64];fake_sig(data,n,expected);return !memcmp(signature,expected,64);
}
static bool deny_verify(const unsigned char *data,size_t n,const unsigned char signature[64]){(void)data;(void)n;(void)signature;return false;}
static size_t control(char *out,size_t cap,const char *verb,const struct axis_chat_scope *scope,uint64_t issue,uint64_t expire,const char *bodyHex){
    int k=snprintf(out,cap,AXIS_CHAT_WIRE_PREFIX " %s %s %s %s %s %s %llu %llu%s%s",verb,scope->nonce,scope->binding,scope->manifest,AXIS_CHAT_MODEL_SHA256,scope->input,
       (unsigned long long)issue,(unsigned long long)expire,bodyHex?" ":"",bodyHex?bodyHex:"");
    assert(k>0&&(size_t)k+130<cap);
    unsigned char signature[64];char hex[129];fake_sig((const unsigned char *)out,(size_t)k,signature);axis_chat_hex_encode(signature,64,hex);
    assert(snprintf(out+k,cap-(size_t)k," %s\n",hex)==130);
    return (size_t)k+130;
}
static void write_file(int dir,const char *name,const char *line,size_t n){
    int fd=openat(dir,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    assert(fd>=0&&write(fd,line,n)==(ssize_t)n&&close(fd)==0);
}
static void test_controls(struct axis_chat_scope *scope,const unsigned char *prompt,size_t promptBytes){
    char line[AXIS_CHAT_CONTROL_MAX+1],hex[AXIS_CHAT_PROMPT_BYTES*2+1];axis_chat_hex_encode(prompt,promptBytes,hex);
    unsigned char got[AXIS_CHAT_PROMPT_BYTES];size_t n=0;struct axis_chat_lease lease;
    size_t k=control(line,sizeof(line),"INPUT",scope,TEST_NOW-1000,TEST_NOW+2000,hex);
    assert(axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,fixture_verify,&lease,got,&n));
    assert(n==promptBytes&&!memcmp(got,prompt,n)&&lease.issued==TEST_NOW-1000&&lease.expires==TEST_NOW+2000);
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,NULL,&lease,got,&n)&&n==0&&got[0]==0);
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,deny_verify,&lease,got,&n)&&n==0);
    assert(!axis_chat_parse_control(line,k,"GRANT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL));
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW+2000,fixture_verify,&lease,got,&n)&&!n);
    struct axis_chat_scope other=*scope;other.binding[0]='f';
    assert(!axis_chat_parse_control(line,k,"INPUT",&other,TEST_NOW,fixture_verify,&lease,got,&n));
    other=*scope;other.nonce[0]='e';assert(!axis_chat_parse_control(line,k,"INPUT",&other,TEST_NOW,fixture_verify,&lease,got,&n));
    other=*scope;other.manifest[0]='e';assert(!axis_chat_parse_control(line,k,"INPUT",&other,TEST_NOW,fixture_verify,&lease,got,&n));
    // Tamper signature or original bytes, uppercase/noncanonical hex, extra
    // field, future or expired lease all fail closed.
    line[k-2]=line[k-2]=='a'?'b':'a';
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,fixture_verify,&lease,got,&n)&&n==0);
    k=control(line,sizeof(line),"INPUT",scope,TEST_NOW+1,TEST_NOW+2000,hex);
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,fixture_verify,&lease,got,&n));
    k=control(line,sizeof(line),"INPUT",scope,TEST_NOW-1,TEST_NOW+2000,"4141"); // signature valid, input SHA wrong
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,fixture_verify,&lease,got,&n)&&n==0);
    k=control(line,sizeof(line),"INPUT",scope,TEST_NOW-1,TEST_NOW+2000,"A0");
    assert(!axis_chat_parse_control(line,k,"INPUT",scope,TEST_NOW,fixture_verify,&lease,got,&n));
    struct axis_chat_scope malformed=*scope;static const unsigned char invalid[]={0xc0,0xaf};
    assert(axis_chat_hash_bytes(invalid,sizeof(invalid),malformed.input));
    k=control(line,sizeof(line),"INPUT",&malformed,TEST_NOW-1,TEST_NOW+2000,"c0af");
    assert(!axis_chat_parse_control(line,k,"INPUT",&malformed,TEST_NOW,fixture_verify,&lease,got,&n)&&n==0);
    k=control(line,sizeof(line),"HEARTBEAT",scope,TEST_NOW-1000,TEST_NOW+3000,NULL);
    assert(axis_chat_parse_control(line,k,"HEARTBEAT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL));
    assert(!axis_chat_parse_control(line,k,"HEARTBEAT",scope,TEST_NOW,fixture_verify,&lease,got,NULL));
    k=control(line,sizeof(line),"HEARTBEAT",scope,TEST_NOW-1000,TEST_NOW+3001,NULL);
    assert(!axis_chat_parse_control(line,k,"HEARTBEAT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL));
    k=control(line,sizeof(line),"RUN_GRANT",scope,TEST_NOW,TEST_NOW+135001,NULL);
    assert(!axis_chat_parse_control(line,k,"RUN_GRANT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL));
    k=control(line,sizeof(line),"RUN_GRANT",scope,TEST_NOW,TEST_NOW+135000,NULL);
    assert(axis_chat_parse_control(line,k,"RUN_GRANT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL));
    fprintf(stdout,"PASS bounded signed control canonical/scope/prompt digest, denied fake/stale/malformed\n");
}
static void test_results(const struct axis_chat_scope *scope,char *line,size_t capacity,size_t *resultLength){
    struct axis_chat_result result={0};
    static const unsigned char output[]="你好 🌱";
    assert(axis_chat_result_append(&result,output,sizeof(output)-1)&&axis_chat_result_finish(&result,true)&&
      axis_chat_hash_bytes(result.output,result.output_bytes,result.output_digest));
    *resultLength=axis_chat_format_result(scope,&result,line,capacity);
    assert(*resultLength>0&&strstr(line," eog 1 11 5 ")&&strstr(line,"e4bda0e5a5bd20f09f8cb1\n"));
    struct axis_chat_result broken=result;broken.output_digest[0]='z';
    char scratch[AXIS_CHAT_WIRE_MAX+1];memset(scratch,'x',sizeof(scratch));
    assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch))&&scratch[0]==0);
    broken=result;broken.terminal=AXIS_CHAT_UNKNOWN;assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch))&&scratch[0]==0);
    broken=result;broken.output_utf16++;assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch)));
    broken=result;broken.generated=128;assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch)));
    broken=result;broken.terminal=AXIS_CHAT_LENGTH;assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch)));
    broken.generated=128;assert(axis_chat_format_result(scope,&broken,scratch,sizeof(scratch))>0&&strstr(scratch," length 128 "));
    broken.output_bytes=AXIS_CHAT_OUTPUT_BYTES+1;assert(!axis_chat_format_result(scope,&broken,scratch,sizeof(scratch)));
    axis_chat_result_reset(&result);axis_chat_zero(&broken,sizeof(broken));axis_chat_zero(scratch,sizeof(scratch));
    fprintf(stdout,"PASS exact EOG/length terminal digest/UTF8/UTF16, unknown and contradictions no body\n");
}
static void test_files(const struct axis_chat_scope *scope,const char *result,size_t resultLength){
    char root[]="/private/tmp/axis-chat-wire-test.XXXXXX";assert(mkdtemp(root)&&chmod(root,0700)==0);
    int dir=axis_chat_new_session(root,scope);assert(dir>=0);
    assert(axis_chat_new_session(root,scope)==-1);
    char line[AXIS_CHAT_CONTROL_MAX+1],readback[AXIS_CHAT_CONTROL_MAX+1];struct axis_chat_lease lease;size_t n=0;
    assert(axis_chat_read_control(dir,"heartbeat.txt",readback,sizeof(readback),&n)==0&&!n);
    assert(axis_chat_read_control(dir,"../heartbeat.txt",readback,sizeof(readback),&n)==-1);
    size_t k=control(line,sizeof(line),"HEARTBEAT",scope,TEST_NOW-1000,TEST_NOW+1000,NULL);
    write_file(dir,"heartbeat.txt",line,k);
    assert(axis_chat_read_signed_control(dir,"heartbeat.txt","HEARTBEAT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL)==1);
    assert(axis_chat_read_signed_control(dir,"heartbeat.txt","GRANT",scope,TEST_NOW,fixture_verify,&lease,NULL,NULL)==-1);
    assert(linkat(dir,"heartbeat.txt",dir,"grant.txt",0)==0);
    assert(axis_chat_read_control(dir,"heartbeat.txt",readback,sizeof(readback),&n)==-1);
    assert(unlinkat(dir,"grant.txt",0)==0);
    assert(symlinkat("heartbeat.txt",dir,"grant.txt")==0);
    assert(axis_chat_read_control(dir,"grant.txt",readback,sizeof(readback),&n)==-1);
    assert(unlinkat(dir,"grant.txt",0)==0);
    write_file(dir,"grant.txt","partial",7);
    assert(axis_chat_read_control(dir,"grant.txt",readback,sizeof(readback),&n)==-1&&!n);
    assert(unlinkat(dir,"grant.txt",0)==0);
    assert(fchmodat(dir,"heartbeat.txt",0644,0)==0);
    assert(axis_chat_read_control(dir,"heartbeat.txt",readback,sizeof(readback),&n)==-1);
    assert(unlinkat(dir,"heartbeat.txt",0)==0);
    assert(!axis_chat_write_receipt_once(dir,"04-result.txt","incomplete",10));
    assert(axis_chat_write_receipt_once(dir,"04-result.txt",result,resultLength));
    assert(!axis_chat_write_receipt_once(dir,"04-result.txt","different\n",10));
    assert(!axis_chat_write_receipt_once(dir,"../04-result.txt",result,resultLength));
    int fd=openat(dir,"04-result.txt",O_RDONLY|O_NOFOLLOW|O_CLOEXEC);assert(fd>=0);
    struct stat s;assert(fstat(fd,&s)==0&&axis_chat_regular_private(&s)&&s.st_size==(off_t)resultLength);
    char out[AXIS_CHAT_WIRE_MAX+1]={0};assert(read(fd,out,sizeof(out))==(ssize_t)resultLength&&!memcmp(out,result,resultLength));close(fd);
    assert(unlinkat(dir,"04-result.txt",0)==0);
    close(dir);
    char session[PATH_MAX],base[PATH_MAX];
    assert(snprintf(base,sizeof(base),"%s/%s",root,AXIS_CHAT_WIRE_DIR)>0);
    assert(snprintf(session,sizeof(session),"%s/%s",base,scope->nonce)>0);
    assert(rmdir(session)==0&&rmdir(base)==0&&rmdir(root)==0);
    fprintf(stdout,"PASS isolated private file protocol, fresh nonce, malformed/symlink/hardlink and atomic no-overwrite\n");
}
int main(void){
    umask(0077);
    struct axis_chat_scope scope={0};memset(scope.nonce,'a',64);memset(scope.binding,'b',64);memset(scope.manifest,'c',64);
    static const unsigned char prompt[]="只问一次：2+2？";
    assert(axis_chat_hash_bytes(prompt,sizeof(prompt)-1,scope.input));
    test_controls(&scope,prompt,sizeof(prompt)-1);
    char result[AXIS_CHAT_WIRE_MAX+1];size_t n=0;test_results(&scope,result,sizeof(result),&n);
    test_files(&scope,result,n);axis_chat_zero(result,sizeof(result));
    return 0;
}
