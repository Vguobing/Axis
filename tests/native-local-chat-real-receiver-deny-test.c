// No actual app launch, model, user file, real ledger or authenticated peer.
// Link the real receiver implementation with its main excluded to prove that
// arbitrary pointer/manifest and valid-looking typed data cannot manufacture
// a real admission. No test implementation of the actual C guard is provided.
#include <assert.h>
#include "../services/host/native/local_chat_real_wire.h"
extern int32_t axis_real_receiver_guard(const void *,const char *,int32_t);
extern void *axis_real_ledger_begin(const void *,const char *,const unsigned char *,intptr_t,char *,char *,char *);
extern intptr_t axis_real_ledger_burn(const void *,const char *,void *,unsigned char *,intptr_t);
extern void axis_real_ledger_close(const void *,const char *,void *);
extern int32_t axis_real_ledger_settle(const void *,const char *,void *,const unsigned char *,intptr_t,const char *,intptr_t,intptr_t,int32_t);
int main(void){
    assert(!axis_real_before_deadline(0,100)&&!axis_real_before_deadline(100,100)&&!axis_real_before_deadline(101,100)&&axis_real_before_deadline(99,100));
    assert(axis_real_monotonic_ns()>0);
    struct axis_xpc_manifest m={0};memset(m.digest,'a',64);
    const unsigned char prompt[]="Isolated wire check";char digest[65]={0};unsigned char d[32];assert(CC_SHA256(prompt,sizeof(prompt)-1,d));
    for(size_t i=0;i<32;i++)snprintf(digest+i*2,3,"%02x",d[i]);
    xpc_object_t message=axis_real_begin(&m,prompt,sizeof(prompt)-1,digest);const unsigned char *p=NULL;size_t n=0;const char *input=NULL;
    assert(axis_real_begin_valid(message,&m,&p,&n,&input)&&n==sizeof(prompt)-1&&!memcmp(p,prompt,n)&&!strcmp(input,digest));
    char nonce[65],binding[65],out[65];unsigned char forged=0,buffer[1024];
    for(int i=1;i<=4;i++){assert(!axis_real_receiver_guard(NULL,m.digest,i));assert(!axis_real_receiver_guard(&forged,m.digest,i));}
    assert(!axis_real_ledger_begin(&forged,m.digest,prompt,sizeof(prompt)-1,nonce,binding,out));
    assert(!axis_real_ledger_burn(&forged,m.digest,&forged,buffer,sizeof(buffer)));
    assert(!axis_real_ledger_settle(&forged,m.digest,&forged,prompt,sizeof(prompt)-1,digest,1,1,1));
    axis_real_ledger_close(&forged,m.digest,&forged);
    xpc_dictionary_set_string(message,"model",m.digest);assert(!axis_real_begin_valid(message,&m,&p,&n,&input));
    message=axis_real_begin(&m,prompt,sizeof(prompt)-1,digest);xpc_dictionary_set_string(message,"extra","fake");assert(!axis_real_begin_valid(message,&m,&p,&n,&input));
    puts("PASS real linked receiver rejects absent/forged admission before ledger; exact typed wire is not authority; strict monotonic deadline equality/late/zero rejected");
}
