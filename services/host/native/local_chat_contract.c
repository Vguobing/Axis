#include "local_chat_contract.h"
#include <string.h>
void axis_chat_zero(void *ptr,size_t n){volatile unsigned char *p=ptr;while(n--)*p++=0;}
static bool hex64(const char h[65]){if(h[64])return false;for(size_t i=0;i<64;i++)if(!((h[i]>='0'&&h[i]<='9')||(h[i]>='a'&&h[i]<='f')))return false;return true;}
// Strict Unicode scalar decode; count UTF-16 code units to match Dart history
// wire limit (not Unicode code points or byte count). No NUL/C0 except ordinary
// whitespace, C1, bidi override/isolate, BOM, malformed/overlong/surrogate.
static bool text(const unsigned char *s,size_t n,size_t max_bytes,size_t max_utf16,size_t *units){
    if(!s||!n||n>max_bytes)return false;
    size_t at=0,total=0;bool nonspace=false;
    while(at<n){uint32_t cp=s[at++],min=0;unsigned rest=0;
        if(cp>=0xc2&&cp<=0xdf){cp&=0x1f;rest=1;min=0x80;}
        else if(cp>=0xe0&&cp<=0xef){cp&=0xf;rest=2;min=0x800;}
        else if(cp>=0xf0&&cp<=0xf4){cp&=7;rest=3;min=0x10000;}
        else if(cp>=0x80)return false;
        if(rest>n-at)return false;
        for(unsigned i=0;i<rest;i++){const unsigned char c=s[at++];if((c&0xc0)!=0x80)return false;cp=(cp<<6)|(c&0x3f);}
        if(cp<min||cp>0x10ffff||(cp>=0xd800&&cp<=0xdfff)||(cp<32&&cp!=9&&cp!=10&&cp!=13)||(cp>=0x7f&&cp<=0x9f)||(cp>=0x202a&&cp<=0x202e)||(cp>=0x2066&&cp<=0x2069)||cp==0xfeff)return false;
        total+=cp>0xffff?2:1;if(total>max_utf16)return false;
        const bool space=cp==9||cp==10||cp==13||cp==32||cp==0xa0||cp==0x1680||(cp>=0x2000&&cp<=0x200a)||cp==0x2028||cp==0x2029||cp==0x202f||cp==0x205f||cp==0x3000;
        if(!space)nonspace=true;
    }
    if(units)*units=total;
    return nonspace;
}
static bool reserved_spelling(const unsigned char *p,size_t n){
    // Qwen special token spellings use <|...|>. Reject even prefixes so
    // malformed/truncated marker text can't accidentally become role control.
    for(size_t i=0;i+1<n;i++)if((p[i]=='<'&&p[i+1]=='|')||(p[i]=='|'&&p[i+1]=='>'))return true;
    return false;
}
bool axis_chat_validate_request(const struct axis_chat_request *r){
    return r&&r->profile==AXIS_CHAT_PROFILE_LIGHT&&r->model_bytes==AXIS_CHAT_MODEL_BYTES&&
      memcmp(r->model_digest,AXIS_CHAT_MODEL_SHA256,65)==0&&hex64(r->input_digest)&&
      text(r->prompt,r->prompt_bytes,AXIS_CHAT_PROMPT_BYTES,AXIS_CHAT_PROMPT_UTF16,NULL)&&!reserved_spelling(r->prompt,r->prompt_bytes);
}
bool axis_chat_prepare_tokens(const struct axis_chat_request *r,axis_chat_tokenizer tokenize,axis_chat_token_is_reserved reserved,void *ctx,struct axis_chat_tokens *out){
    if(!out)return false;
    axis_chat_zero(out,sizeof(*out));if(!axis_chat_validate_request(r)||!tokenize||!reserved)return false;
    static const unsigned char prefix[]=AXIS_CHAT_PREFIX,suffix[]=AXIS_CHAT_SUFFIX;
    const unsigned char *pieces[]={prefix,r->prompt,suffix};const size_t lengths[]={sizeof(prefix)-1,r->prompt_bytes,sizeof(suffix)-1};
    size_t used=0;
    for(size_t i=0;i<3;i++){
        // Literal user segment has parse_special=false, never formatted into
        // a template string. Explicitly verify each token is not a control/
        // special/EOG token with the actual vocabulary before decode.
        const size_t capacity=AXIS_CHAT_PROMPT_TOKENS-used;
        if(!capacity)goto fail;
        const int32_t n=tokenize(ctx,pieces[i],lengths[i],i!=1,out->tokens+used,capacity);
        if(n<=0||(size_t)n>capacity)goto fail;
        if(i==1)for(int32_t t=0;t<n;t++)if(reserved(ctx,out->tokens[used+(size_t)t]))goto fail;
        used+=(size_t)n;
    }
    if(used>AXIS_CHAT_PROMPT_TOKENS||used+AXIS_CHAT_GENERATION>AXIS_CHAT_CONTEXT)goto fail;
    out->count=used;return true;
fail:axis_chat_zero(out,sizeof(*out));return false;
}
void axis_chat_result_reset(struct axis_chat_result *r){if(r)axis_chat_zero(r,sizeof(*r));}
bool axis_chat_result_append(struct axis_chat_result *r,const unsigned char *p,size_t n){
    if(!r)return false;
    if(r->terminal!=AXIS_CHAT_UNKNOWN||r->generated>=AXIS_CHAT_GENERATION||r->output_bytes>AXIS_CHAT_OUTPUT_BYTES||n>AXIS_CHAT_OUTPUT_BYTES-r->output_bytes||(n&&(!p||memchr(p,0,n)))){axis_chat_result_reset(r);return false;}
    if(n)memcpy(r->output+r->output_bytes,p,n);
    r->output_bytes+=n;r->generated++;r->output[r->output_bytes]=0;return true;
}
bool axis_chat_result_finish(struct axis_chat_result *r,bool eog){
    if(!r)return false;
    size_t units=0;
    if(r->terminal!=AXIS_CHAT_UNKNOWN||!r->generated||r->generated>AXIS_CHAT_GENERATION||
       (eog?r->generated>=AXIS_CHAT_GENERATION:r->generated!=AXIS_CHAT_GENERATION)||
       !text(r->output,r->output_bytes,AXIS_CHAT_OUTPUT_BYTES,AXIS_CHAT_OUTPUT_UTF16,&units)||reserved_spelling(r->output,r->output_bytes)){
       axis_chat_result_reset(r);return false;
    }
    r->output_utf16=units;r->terminal=eog?AXIS_CHAT_EOG:AXIS_CHAT_LENGTH;return true;
}
