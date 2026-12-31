// Actual C parser/formatter + CryptoKit verifier interop for synthetic files.
// Never links native helper, model, real receiver or touches user data.
#include "../services/host/native/local_chat_container_channel.h"
#include <assert.h>
static unsigned char fixture_public[32];
extern bool fixture_ed25519_verify(const unsigned char *,size_t,const unsigned char *,const unsigned char *);
static bool test_verify(const unsigned char *data,size_t bytes,const unsigned char sig[64]){
    return fixture_ed25519_verify(data,bytes,sig,fixture_public);
}
int main(int argc,char **argv){
    assert(argc==9||argc==10);
    struct axis_chat_scope scope={0};
    assert(axis_chat_hex64_valid(argv[2])&&axis_chat_hex64_valid(argv[3])&&axis_chat_hex64_valid(argv[4])&&axis_chat_hex64_valid(argv[5]));
    memcpy(scope.nonce,argv[2],65);memcpy(scope.binding,argv[3],65);memcpy(scope.manifest,argv[4],65);memcpy(scope.input,argv[5],65);
    assert(strlen(argv[6])==64&&axis_chat_hex_decode(argv[6],64,fixture_public,sizeof(fixture_public)));
    uint64_t now=0;assert(axis_chat_ms(argv[7],&now));
    unsigned char expected[AXIS_CHAT_PROMPT_BYTES],prompt[AXIS_CHAT_PROMPT_BYTES];size_t n=strlen(argv[8]),got=0;
    assert(axis_chat_hex_decode(argv[8],n,expected,sizeof(expected)));
    int dir=open(argv[1],O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(axis_chat_private_directory(dir));
    struct axis_chat_lease lease;
    if(argc==10){
        assert(!strcmp(argv[9],"reject-input"));
        assert(axis_chat_read_signed_control(dir,"input.txt","INPUT",&scope,now,test_verify,&lease,prompt,&got)==-1&&got==0);
        close(dir);puts("PASS C parser rejects forged signature");return 0;
    }
    assert(axis_chat_read_signed_control(dir,"grant.txt","GRANT",&scope,now,test_verify,&lease,NULL,NULL)==1);
    assert(axis_chat_read_signed_control(dir,"input.txt","INPUT",&scope,now,test_verify,&lease,prompt,&got)==1);
    assert(got==n/2&&!memcmp(prompt,expected,got));
    assert(axis_chat_read_signed_control(dir,"heartbeat.txt","HEARTBEAT",&scope,now,test_verify,&lease,NULL,NULL)==1);
    assert(axis_chat_read_signed_control(dir,"ready.txt","READY",&scope,now,test_verify,&lease,NULL,NULL)==1);
    assert(axis_chat_read_signed_control(dir,"run-grant.txt","RUN_GRANT",&scope,now,test_verify,&lease,NULL,NULL)==1);
    struct axis_chat_result r={0};const unsigned char output[]="合成 C 🌱";
    assert(axis_chat_result_append(&r,output,sizeof(output)-1)&&axis_chat_result_finish(&r,true));
    assert(axis_chat_hash_bytes(r.output,r.output_bytes,r.output_digest));
    char line[AXIS_CHAT_WIRE_MAX+1];size_t bytes=axis_chat_format_result(&scope,&r,line,sizeof(line));
    assert(bytes>0&&axis_chat_write_receipt_once(dir,"04-result.txt",line,bytes));
    close(dir);axis_chat_zero(prompt,sizeof(prompt));axis_chat_zero(expected,sizeof(expected));axis_chat_result_reset(&r);
    puts("PASS C parser/CryptoKit signature and result wire");return 0;
}
