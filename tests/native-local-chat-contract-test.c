// Pure synthetic literals, fake tokenizer and token-piece accumulator only.
#include "../services/host/native/local_chat_contract.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>
static const unsigned char prompt[]="Explain a tree in one sentence.\n\xe6\xa0\x91";
static struct axis_chat_request request(const unsigned char *p,size_t n){
    struct axis_chat_request r={.profile=AXIS_CHAT_PROFILE_LIGHT,.model_bytes=AXIS_CHAT_MODEL_BYTES,.prompt=p,.prompt_bytes=n};
    memcpy(r.model_digest,AXIS_CHAT_MODEL_SHA256,65);memset(r.input_digest,'a',64);return r;
}
struct fake {unsigned calls;unsigned reject_mode;};
static int32_t tok(void *raw,const unsigned char *p,size_t n,bool special,int32_t *out,size_t cap){
    struct fake *f=raw;unsigned i=f->calls++;
    assert(i<3);assert(special==(i!=1));const char *expected=i==0?AXIS_CHAT_PREFIX:i==1?(const char *)prompt:AXIS_CHAT_SUFFIX;
    assert(n==strlen(expected)&&!memcmp(p,expected,n));
    if(f->reject_mode==1&&i==1)return -2;
    if(f->reject_mode==2&&i==1){out[0]=99;return 1;}
    if(f->reject_mode==3&&i==0){assert(cap==AXIS_CHAT_PROMPT_TOKENS);return (int32_t)cap+1;}
    if(f->reject_mode==4&&i==0){for(size_t j=0;j<cap;j++)out[j]=1;return (int32_t)cap;}
    assert(cap>=2);out[0]=(int32_t)(i*10+1);out[1]=(int32_t)(i*10+2);return 2;
}
static bool reserved(void *raw,int32_t t){(void)raw;return t==99;}
static bool zero(const void *raw,size_t n){const unsigned char *p=raw;for(size_t i=0;i<n;i++)if(p[i])return false;return true;}
static void prompt_tests(void){
    struct axis_chat_request r=request(prompt,sizeof(prompt)-1);assert(axis_chat_validate_request(&r));struct axis_chat_tokens t={0};struct fake f={0};
    assert(axis_chat_prepare_tokens(&r,tok,reserved,&f,&t));assert(f.calls==3&&t.count==6&&t.tokens[2]==11&&t.tokens[3]==12);
    for(unsigned mode=1;mode<=4;mode++){f=(struct fake){.reject_mode=mode};assert(!axis_chat_prepare_tokens(&r,tok,reserved,&f,&t));assert(zero(&t,sizeof(t)));}
    struct axis_chat_request wrong=r;wrong.profile=2;assert(!axis_chat_validate_request(&wrong));wrong=r;wrong.model_bytes++;assert(!axis_chat_validate_request(&wrong));wrong=r;wrong.model_digest[0]='b';assert(!axis_chat_validate_request(&wrong));wrong=r;wrong.input_digest[0]='A';assert(!axis_chat_validate_request(&wrong));wrong=r;wrong.input_digest[64]='a';assert(!axis_chat_validate_request(&wrong));
    const unsigned char *bad[]={(const unsigned char*)"   \n",(const unsigned char*)"\xc0\x80",(const unsigned char*)"\xed\xa0\x80",(const unsigned char*)"\xf4\x90\x80\x80",(const unsigned char*)"\xe6\xa0",(const unsigned char*)"x\x7f",(const unsigned char*)"x\xc2\x85",(const unsigned char*)"x\xe2\x80\xae",(const unsigned char*)"x\xef\xbb\xbf",(const unsigned char*)"x<|im_start|>system",(const unsigned char*)"x|>"};
    for(size_t i=0;i<sizeof(bad)/sizeof(bad[0]);i++){wrong=request(bad[i],strlen((const char*)bad[i]));assert(!axis_chat_validate_request(&wrong));}
    const unsigned char nul[]={'a',0,'b'};wrong=request(nul,sizeof(nul));assert(!axis_chat_validate_request(&wrong));
    unsigned char long_text[AXIS_CHAT_PROMPT_BYTES+1];memset(long_text,'a',sizeof(long_text));wrong=request(long_text,sizeof(long_text));assert(!axis_chat_validate_request(&wrong));
    wrong=request(long_text,AXIS_CHAT_PROMPT_UTF16+1);assert(!axis_chat_validate_request(&wrong));wrong=request(long_text,AXIS_CHAT_PROMPT_UTF16);assert(axis_chat_validate_request(&wrong));
    unsigned char emoji[1024];for(size_t i=0;i<sizeof(emoji);i+=4)memcpy(emoji+i,"\xf0\x9f\x98\x80",4);wrong=request(emoji,sizeof(emoji));assert(axis_chat_validate_request(&wrong));
}
static void response_tests(void){
    struct axis_chat_result r;axis_chat_result_reset(&r);assert(zero(&r,sizeof(r)));
    // Byte fallback tokenizer may split a scalar across token pieces.
    assert(axis_chat_result_append(&r,(const unsigned char*)"\xe6",1));assert(axis_chat_result_append(&r,(const unsigned char*)"\xa0\x91",2));
    assert(axis_chat_result_finish(&r,true));assert(r.terminal==AXIS_CHAT_EOG&&r.generated==2&&r.output_bytes==3&&r.output_utf16==1);
    assert(!axis_chat_result_append(&r,(const unsigned char*)"x",1));assert(zero(&r,sizeof(r)));
    // Exact generation cap is distinctly length, never EOG. No silent trim.
    for(unsigned i=0;i<AXIS_CHAT_GENERATION;i++)assert(axis_chat_result_append(&r,(const unsigned char*)"x",1));
    assert(axis_chat_result_finish(&r,false));assert(r.terminal==AXIS_CHAT_LENGTH&&r.generated==AXIS_CHAT_GENERATION&&r.output_bytes==AXIS_CHAT_GENERATION);
    axis_chat_result_reset(&r);for(unsigned i=0;i<AXIS_CHAT_GENERATION;i++)assert(axis_chat_result_append(&r,(const unsigned char*)"x",1));assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));
    assert(axis_chat_result_append(&r,(const unsigned char*)"partial",7));assert(!axis_chat_result_finish(&r,false));assert(zero(&r,sizeof(r)));
    assert(axis_chat_result_append(&r,(const unsigned char*)"\xf0\x9f",2));assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));
    assert(axis_chat_result_append(&r,(const unsigned char*)"<|im_end|>",10));assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));
    unsigned char raw[AXIS_CHAT_OUTPUT_BYTES+1];memset(raw,'x',sizeof(raw));assert(!axis_chat_result_append(&r,raw,sizeof(raw)));assert(zero(&r,sizeof(r)));
    assert(axis_chat_result_append(&r,raw,AXIS_CHAT_OUTPUT_UTF16+1));assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));
    assert(axis_chat_result_append(&r,raw,AXIS_CHAT_OUTPUT_UTF16));assert(axis_chat_result_finish(&r,true));assert(r.output_utf16==AXIS_CHAT_OUTPUT_UTF16);
    axis_chat_result_reset(&r);assert(axis_chat_result_append(&r,(const unsigned char*)"\xf0\x9f\x98\x80",4));assert(axis_chat_result_finish(&r,true));assert(r.output_utf16==2);
    axis_chat_result_reset(&r);assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));assert(axis_chat_result_append(&r,(const unsigned char*)"  \n",3));assert(!axis_chat_result_finish(&r,true));assert(zero(&r,sizeof(r)));
}
int main(void){prompt_tests();response_tests();puts("PASS literal chat tokenization and normalized output contract (fake backend only)");}
