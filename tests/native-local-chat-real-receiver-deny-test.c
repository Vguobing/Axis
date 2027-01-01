// No actual app launch, model, user file, real ledger or authenticated peer.
// Link the real receiver implementation with its main excluded to prove that
// arbitrary pointer/manifest and valid-looking typed data cannot manufacture
// a real admission. No test implementation of the actual C guard is provided.
#include <assert.h>
#include "../services/host/native/local_chat_real_wire.h"
#include "../services/host/native/local_chat_real_runtime_seal.h"
#include "../services/host/native/local_chat_guided_state.h"
#include "../services/host/native/local_model_policy.h"
extern int32_t axis_real_receiver_guard(const void *,const char *,int32_t);
extern void *axis_real_ledger_begin(const void *,const char *,const unsigned char *,intptr_t,char *,char *,char *);
extern intptr_t axis_real_ledger_burn(const void *,const char *,void *,unsigned char *,intptr_t);
extern void axis_real_ledger_close(const void *,const char *,void *);
extern int32_t axis_real_ledger_settle(const void *,const char *,void *,const unsigned char *,intptr_t,const char *,intptr_t,intptr_t,int32_t);
int main(void){
    // Presentation-only wizard: no skipped screen, restart, or multiple
    // primary action controls; review is a separate state from execution.
    _Static_assert(AXIS_REQUIRED_AVAILABLE==UINT64_C(4249496448),"LIGHT resource policy changed; review explicit safety threshold");
    const uint64_t required=AXIS_REQUIRED_AVAILABLE,ram=UINT64_C(17179869184);
    assert(axis_guided_memory_classify(true,ram,UINT64_C(2715205632),required)==AXIS_GUIDE_MEMORY_INSUFFICIENT);
    assert(axis_guided_memory_classify(true,ram,required-1,required)==AXIS_GUIDE_MEMORY_INSUFFICIENT&&axis_guided_memory_classify(true,ram,required,required)==AXIS_GUIDE_MEMORY_READY);
    assert(axis_guided_memory_classify(false,ram,required,required)==AXIS_GUIDE_MEMORY_UNKNOWN&&axis_guided_memory_classify(true,ram,ram+1,required)==AXIS_GUIDE_MEMORY_UNKNOWN);
    enum axis_guided_stage sequence[]={AXIS_GUIDE_SECURITY,AXIS_GUIDE_SECURITY_CHECK,AXIS_GUIDE_CHOOSE,AXIS_GUIDE_PICKER,AXIS_GUIDE_FILE_CHECK,AXIS_GUIDE_REVIEW,AXIS_GUIDE_RUNNING,AXIS_GUIDE_TERMINAL};
    for(size_t i=0;i<sizeof(sequence)/sizeof(sequence[0]);i++){
        struct axis_guided_controls controls=axis_guided_controls_for(sequence[i]);assert((int)controls.probe+(int)controls.choose+(int)controls.run<=1);
        assert(controls.run==(sequence[i]==AXIS_GUIDE_REVIEW)&&controls.confirm==controls.run&&controls.question==controls.run);
        for(size_t j=0;j<sizeof(sequence)/sizeof(sequence[0]);j++){
            bool expected=i<7&&(j==i+1||j==7);assert(axis_guided_transition(sequence[i],sequence[j])==expected);
        }
    }
    assert(!axis_real_before_deadline(0,100)&&!axis_real_before_deadline(100,100)&&!axis_real_before_deadline(101,100)&&axis_real_before_deadline(99,100));
    assert(axis_real_monotonic_ns()>0);
    struct axis_xpc_manifest m={0};memset(m.digest,'a',64);
    const unsigned char prompt[]=AXIS_GUIDED_APPROVED_QUESTION;assert(axis_guided_prompt_in_scope(prompt,sizeof(prompt)-1)&&!axis_guided_prompt_in_scope("another question",16));char digest[65]={0};unsigned char d[32];assert(CC_SHA256(prompt,sizeof(prompt)-1,d));
    for(size_t i=0;i<32;i++)snprintf(digest+i*2,3,"%02x",d[i]);
    // Runtime seal parser is pure; valid-looking fake bytes are data only.
    char seal[AXIS_RUNTIME_SEAL_MAX]={0},artifactHash[65]={0},cdhash[41]={0};memset(artifactHash,'b',64);memset(cdhash,'a',40);
    size_t used=(size_t)snprintf(seal,sizeof(seal),"axis/native-local-chat-real-runtime-seal/v1\n");
    for(size_t i=0;i<AXIS_RUNTIME_ARTIFACTS;i++){int appended=snprintf(seal+used,sizeof(seal)-used,"%s %s %s %s\n",axis_runtime_relative[i],axis_runtime_identity[i],cdhash,artifactHash);assert(appended>0&&(size_t)appended<sizeof(seal)-used);used+=(size_t)appended;}
    struct axis_runtime_seal_entry entries[AXIS_RUNTIME_ARTIFACTS];assert(axis_runtime_manifest_parse((const unsigned char*)seal,used,entries));assert(!strcmp(entries[5].sha256,artifactHash));
    assert(!axis_runtime_manifest_parse((const unsigned char*)seal,used-1,entries));seal[used]='x';assert(!axis_runtime_manifest_parse((const unsigned char*)seal,used+1,entries));seal[used]=0;seal[0]='X';assert(!axis_runtime_manifest_parse((const unsigned char*)seal,used,entries));seal[0]='a';
    char *artifact=strstr(seal,axis_runtime_identity[4]);assert(artifact);artifact[0]='X';assert(!axis_runtime_manifest_parse((const unsigned char*)seal,used,entries));
    assert(axis_real_review_match(prompt,sizeof(prompt)-1,digest,prompt,sizeof(prompt)-1));unsigned char changed[sizeof(prompt)];memcpy(changed,prompt,sizeof(prompt));changed[0]^=1;
    assert(!axis_real_review_match(prompt,sizeof(prompt)-1,digest,changed,sizeof(changed)-1));assert(!axis_real_review_match(prompt,sizeof(prompt)-1,digest,prompt,sizeof(prompt)-2));assert(!axis_real_review_match(prompt,sizeof(prompt)-1,m.digest,prompt,sizeof(prompt)-1));
    xpc_object_t message=axis_real_begin(&m,prompt,sizeof(prompt)-1,digest);const unsigned char *p=NULL;size_t n=0;const char *input=NULL;
    assert(axis_real_begin_valid(message,&m,&p,&n,&input)&&n==sizeof(prompt)-1&&!memcmp(p,prompt,n)&&!strcmp(input,digest));
    char nonce[65],binding[65],out[65];unsigned char forged=0,buffer[1024];
    for(int i=1;i<=4;i++){assert(!axis_real_receiver_guard(NULL,m.digest,i));assert(!axis_real_receiver_guard(&forged,m.digest,i));}
    assert(!axis_real_ledger_begin(&forged,m.digest,prompt,sizeof(prompt)-1,nonce,binding,out));
    assert(!axis_real_ledger_burn(&forged,m.digest,&forged,buffer,sizeof(buffer)));
    assert(!axis_real_ledger_settle(&forged,m.digest,&forged,prompt,sizeof(prompt)-1,digest,1,1,1));
    axis_real_ledger_close(&forged,m.digest,&forged);
    const unsigned char outside[]="another question";char outsideDigest[65];assert(CC_SHA256(outside,sizeof(outside)-1,d));for(size_t i=0;i<32;i++)snprintf(outsideDigest+i*2,3,"%02x",d[i]);
    xpc_object_t outsideMessage=axis_real_begin(&m,outside,sizeof(outside)-1,outsideDigest);assert(!axis_real_begin_valid(outsideMessage,&m,&p,&n,&input));
    xpc_dictionary_set_string(message,"model",m.digest);assert(!axis_real_begin_valid(message,&m,&p,&n,&input));
    message=axis_real_begin(&m,prompt,sizeof(prompt)-1,digest);xpc_dictionary_set_string(message,"extra","fake");assert(!axis_real_begin_valid(message,&m,&p,&n,&input));
    puts("PASS real linked receiver rejects absent/forged admission before ledger; exact typed wire is not authority; strict monotonic deadline equality/late/zero rejected; fixed seal parsing, exact reviewed UTF8 and guided legal transition/one-primary and unchanged memory threshold/classification/refusal passed");
}
