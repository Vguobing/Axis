#include <assert.h>
#include "../services/host/native/local_chat_xpc_transport.h"
static void fill(char *p,char c,size_t n){memset(p,c,n);p[n]=0;}
static const char input[]="hello";
static struct axis_xpc_scope scope(void){
    struct axis_xpc_scope s;fill(s.nonce,'a',64);fill(s.binding,'b',64);fill(s.manifest,'c',64);
    strcpy(s.input,"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");return s;
}
static xpc_object_t wire(struct axis_xpc_scope s,unsigned k){
    xpc_object_t m=xpc_dictionary_create(NULL,NULL,0);xpc_dictionary_set_uint64(m,"version",1);xpc_dictionary_set_uint64(m,"kind",k);
    xpc_dictionary_set_string(m,"nonce",s.nonce);xpc_dictionary_set_string(m,"binding",s.binding);xpc_dictionary_set_string(m,"manifest",s.manifest);
    xpc_dictionary_set_string(m,"input",s.input);xpc_dictionary_set_string(m,"model",AXIS_CHAT_MODEL_SHA256);
    if(k>=AXIS_XPC_DISPATCH)xpc_dictionary_set_data(m,"data",input,5);
    if(k==AXIS_XPC_RESULT){
        xpc_dictionary_set_string(m,"digest",s.input);xpc_dictionary_set_uint64(m,"generated",1);
        xpc_dictionary_set_uint64(m,"units",5);xpc_dictionary_set_uint64(m,"end",AXIS_CHAT_EOG);
    }
    return m;
}
int main(void){
    struct axis_xpc_manifest m={0};assert(!axis_xpc_load_sealed_manifest(&m));assert(!axis_xpc_manifest_valid(&m));assert(!axis_xpc_arm_inactive(NULL,false,"fake"));
    strcpy(m.helper.team,"ABCD123456");strcpy(m.receiver.team,m.helper.team);
    strcpy(m.helper.identifier,"com.axis.local.chat.helper");strcpy(m.receiver.identifier,"com.axis.local.chat.receiver");
    fill(m.helper.cdhash,'a',40);fill(m.receiver.cdhash,'b',40);fill(m.digest,'c',64);
    assert(axis_xpc_manifest_valid(&m));char req[512];assert(axis_xpc_requirement(&m.helper,req));
    CFStringRef str=CFStringCreateWithCString(NULL,req,kCFStringEncodingASCII);SecRequirementRef parsed=NULL;
    assert(SecRequirementCreateWithString(str,kSecCSDefaultFlags,&parsed)==errSecSuccess);CFRelease(parsed);CFRelease(str);
    strcpy(m.receiver.identifier,m.helper.identifier);assert(!axis_xpc_manifest_valid(&m));
    strcpy(m.helper.identifier,"com.axis.\" or true");assert(!axis_xpc_requirement(&m.helper,req));
    puts("identity shape, exact requirement syntax, default deny PASS");
    struct axis_xpc_scope s=scope();struct axis_xpc_flow a={.scope=s,.receiver=true},b={.scope=s,.receiver=false};
    for(unsigned k=1;k<=5;k++){
        xpc_object_t w=wire(s,k);bool inbound=k!=1&&k!=4;
        assert(axis_xpc_flow_step(&a,w,inbound));assert(axis_xpc_flow_step(&b,w,!inbound));xpc_release(w);
    }
    xpc_object_t replay=wire(s,5);assert(!axis_xpc_flow_step(&a,replay,true));xpc_release(replay);
    puts("bidirectional five stages, final replay rejection PASS");
    xpc_object_t bad=wire(s,1);xpc_dictionary_set_string(bad,"path","not allowed");assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    bad=wire(s,1);xpc_dictionary_set_int64(bad,"version",1);assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    bad=wire(s,1);xpc_dictionary_set_string(bad,"manifest",s.binding);assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    bad=wire(s,4);xpc_dictionary_set_data(bad,"data","other",5);assert(!axis_xpc_wire_valid(bad,&s,4));xpc_release(bad);
    bad=wire(s,5);xpc_dictionary_set_uint64(bad,"units",4);assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,5);xpc_dictionary_set_uint64(bad,"end",AXIS_CHAT_LENGTH);assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,5);xpc_dictionary_set_string(bad,"digest",s.nonce);assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,5);const unsigned char malformed[]={0xff};unsigned char sha[32];char hex[65];
    assert(CC_SHA256(malformed,1,sha));for(unsigned i=0;i<32;i++)snprintf(hex+2*i,3,"%02x",sha[i]);
    xpc_dictionary_set_data(bad,"data",malformed,1);xpc_dictionary_set_string(bad,"digest",hex);
    xpc_dictionary_set_uint64(bad,"units",1);assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,5);unsigned char oversized[AXIS_CHAT_OUTPUT_BYTES+1]={0};xpc_dictionary_set_data(bad,"data",oversized,sizeof(oversized));
    assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,1);char huge[8193];fill(huge,'a',sizeof(huge)-1);xpc_dictionary_set_string(bad,"nonce",huge);
    assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    bad=wire(s,5);xpc_dictionary_set_string(bad,"digest",huge);assert(!axis_xpc_wire_valid(bad,&s,5));xpc_release(bad);
    bad=wire(s,1);xpc_dictionary_set_data(bad,"nonce",s.nonce,64);assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    bad=wire(s,1);xpc_dictionary_set_string(bad,"nonce",s.binding);assert(!axis_xpc_wire_valid(bad,&s,1));xpc_release(bad);
    assert(!axis_xpc_wire_valid((xpc_object_t)XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT,&s,1));
    puts("strict type, field, payload, binding and terminal rejection PASS");
    a=(struct axis_xpc_flow){.scope=s,.receiver=true};bad=wire(s,2);assert(!axis_xpc_flow_step(&a,bad,true));xpc_release(bad);
    bad=wire(s,1);assert(!axis_xpc_flow_step(&a,bad,false));xpc_release(bad);
    a=(struct axis_xpc_flow){.scope=s,.receiver=true};bad=wire(s,1);assert(!axis_xpc_flow_step(&a,bad,true));xpc_release(bad);
    a=(struct axis_xpc_flow){.scope=s,.receiver=true};axis_xpc_flow_invalidate(&a);bad=wire(s,1);assert(!axis_xpc_flow_step(&a,bad,false));xpc_release(bad);
    b=(struct axis_xpc_flow){.scope=s,.receiver=false};bad=wire(s,1);assert(!axis_xpc_flow_step(&b,bad,false));xpc_release(bad);
    b=(struct axis_xpc_flow){.scope=s,.receiver=false};bad=wire(s,1);assert(axis_xpc_flow_step(&b,bad,true));assert(!axis_xpc_flow_step(&b,bad,true));xpc_release(bad);
    puts("out-of-order, wrong-direction, disconnect no replay PASS");
}
