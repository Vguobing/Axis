// Actual bounded llama.cpp single-turn candidate. Not linked into any app or
// executable by this change. Reuse legacy exact FD hash and memory observation
// without changing legacy fixed42 QA, template, results, or runtime behavior.
#include "local_chat_inference.h"
#include "local_model_inference.h"
#include "no_network_proxy_env.h"
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <mach/mach.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <sys/file.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <limits.h>
#include "llama.h"
#include "ggml-backend.h"
#if !defined(AXIS_LOCAL_MODEL_PROFILE_LIGHT) || AXIS_LOCAL_MODEL_PROFILE_LIGHT != 1
#error Local chat preview is fixed to separately authorized light profile only
#endif
_Static_assert(AXIS_CHAT_MODEL_BYTES==AXIS_MODEL_BYTES,"fixed profile size mismatch");
_Static_assert(AXIS_CHAT_CONTEXT==AXIS_CONTEXT_TOKENS,"context mismatch");
static atomic_flag spent=ATOMIC_FLAG_INIT;
struct run_guard{int fd;struct stat expected;bool(*authority)(void *);void *context;};
static bool current_fd(const struct run_guard *g){
    struct stat s;const int flags=fcntl(g->fd,F_GETFL);
    return flags>=0&&(flags&O_ACCMODE)==O_RDONLY&&fstat(g->fd,&s)==0&&s.st_uid==getuid()&&axis_model_shape(&s)&&axis_model_stat_same(&s,&g->expected);
}
static bool entitlement(SecTaskRef task,CFStringRef key,bool required){
    CFErrorRef error=NULL;CFTypeRef value=SecTaskCopyValueForEntitlement(task,key,&error);
    const bool ok=!error&&(required?(value&&CFGetTypeID(value)==CFBooleanGetTypeID()&&CFBooleanGetValue((CFBooleanRef)value)):
      (!value||(CFGetTypeID(value)==CFBooleanGetTypeID()&&!CFBooleanGetValue((CFBooleanRef)value))));
    if(value)CFRelease(value);if(error)CFRelease(error);return ok;
}
static bool effective_policy(void){
    SecTaskRef task=SecTaskCreateFromSelf(kCFAllocatorDefault);if(!task)return false;
    bool ok=entitlement(task,CFSTR("com.apple.security.app-sandbox"),true)&&entitlement(task,CFSTR("com.apple.security.files.user-selected.read-only"),true);
    const CFStringRef deny[]={CFSTR("com.apple.security.inherit"),CFSTR("com.apple.security.network.client"),CFSTR("com.apple.security.network.server"),CFSTR("com.apple.security.files.user-selected.read-write"),CFSTR("com.apple.security.files.downloads.read-write"),CFSTR("com.apple.security.files.downloads.read-only"),CFSTR("com.apple.security.temporary-exception.mach-lookup.global-name"),CFSTR("com.apple.security.temporary-exception.apple-events"),CFSTR("com.apple.security.temporary-exception.files.absolute-path.read-write"),CFSTR("com.apple.security.temporary-exception.files.absolute-path.read-only"),CFSTR("com.apple.security.automation.apple-events")};
    for(size_t i=0;i<sizeof(deny)/sizeof(deny[0]);i++)ok=ok&&entitlement(task,deny[i],false);
    CFRelease(task);
    (void)axis_proxy_scrub; // entrypoint must scrub its own environment, not this API
    return ok&&axis_proxy_environment_empty();
}
// Caller installs real process-local CPU and hard alarm before dispatch. This
// verifies the invariant but never installs a process-wide timer in another
// app. No active alarm or weak limits means refuse before allocation.
static bool hard_budget(void){
    struct rlimit cpu;struct itimerval timer;struct sigaction sig;
    return getrlimit(RLIMIT_CPU,&cpu)==0&&cpu.rlim_cur>0&&cpu.rlim_cur<=90&&cpu.rlim_max<=100&&
      getitimer(ITIMER_REAL,&timer)==0&&timer.it_interval.tv_sec==0&&timer.it_interval.tv_usec==0&&
      (timer.it_value.tv_sec>0||timer.it_value.tv_usec>0)&&
      (timer.it_value.tv_sec<120||(timer.it_value.tv_sec==120&&timer.it_value.tv_usec==0))&&
      sigaction(SIGALRM,NULL,&sig)==0&&sig.sa_handler==SIG_DFL;
}
static bool memory_safe(void){
    uint64_t ram=0,available=0;if(!axis_available_memory(&ram,&available)||available<AXIS_OS_RESERVE)return false;
    task_vm_info_data_t vm={0};mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&vm,&count)==KERN_SUCCESS&&vm.phys_footprint<=AXIS_MODEL_BYTES+AXIS_MODEL_WORKSPACE;
}
static bool current(struct run_guard *g){return g&&g->authority&&g->authority(g->context)&&hard_budget()&&current_fd(g)&&axis_proxy_environment_empty();}
static bool progress(float p,void *ctx){(void)p;return current(ctx)&&memory_safe();}
static bool abort_decode(void *ctx){return !current(ctx)||!memory_safe();}
static void silent(enum ggml_log_level level,const char *text,void *ctx){(void)level;(void)text;(void)ctx;}
static bool digest(const unsigned char *bytes,size_t n,char out[65]){
    unsigned char d[CC_SHA256_DIGEST_LENGTH];if(n>UINT32_MAX||!CC_SHA256(bytes,(CC_LONG)n,d))return false;
    const char alphabet[]="0123456789abcdef";for(size_t i=0;i<sizeof(d);i++){out[i*2]=alphabet[d[i]>>4];out[i*2+1]=alphabet[d[i]&15];}out[64]=0;return true;
}
// Fixed resource lookup from own bundle. The signed trusted launcher must
// independently verify the exact resource manifest + code signature; this
// check refuses aliases/symlinks and does not accept a caller plugin path.
static bool cpu_resource(char path[PATH_MAX]){
    CFBundleRef b=CFBundleGetMainBundle();if(!b)return false;
    CFURLRef url=CFBundleCopyResourceURL(b,CFSTR("libggml-cpu-apple_m1"),CFSTR("so"),CFSTR("CPU"));
    if(!url)return false;
    const bool got=CFURLGetFileSystemRepresentation(url,true,(UInt8 *)path,PATH_MAX);CFRelease(url);if(!got)return false;
    static const char suffix[]="/Contents/Resources/CPU/libggml-cpu-apple_m1.so";
    size_t n=strlen(path);char canonical[PATH_MAX];struct stat s;
    return n>=sizeof(suffix)-1&&!strcmp(path+n-(sizeof(suffix)-1),suffix)&&realpath(path,canonical)&&!strcmp(path,canonical)&&
      lstat(path,&s)==0&&S_ISREG(s.st_mode)&&s.st_nlink==1&&s.st_uid==getuid();
}
static int32_t tokenize(void *v,const unsigned char *p,size_t n,bool special,int32_t *out,size_t cap){
    return llama_tokenize(v,(const char *)p,(int32_t)n,out,(int32_t)cap,false,special);
}
static bool reserved(void *v,int32_t token){
    if(token<0||token>=llama_vocab_n_tokens(v))return true;
    const enum llama_token_attr attr=llama_vocab_get_attr(v,token);
    return llama_vocab_is_eog(v,token)||llama_vocab_is_control(v,token)||(attr&(LLAMA_TOKEN_ATTR_CONTROL|LLAMA_TOKEN_ATTR_USER_DEFINED|LLAMA_TOKEN_ATTR_UNKNOWN|LLAMA_TOKEN_ATTR_UNUSED))!=0;
}
bool axis_run_local_chat_fd_verified(int fd,const struct stat *expected,const struct axis_chat_request *request,bool (*authority)(void *),void *context,axis_chat_runtime_verifier verify_runtime,void *runtime_context,struct axis_chat_result *result){
    if(!result)return false;axis_chat_result_reset(result);
    if(!expected||!request||!authority||!verify_runtime||!runtime_context)return false;
    // Freeze prompt bytes and metadata before authorization/checks; no caller
    // mutation of a request during asynchronous dispatch may change intent.
    unsigned char prompt[AXIS_CHAT_PROMPT_BYTES]={0};struct axis_chat_request r=*request;
    if(!axis_chat_validate_request(&r)||r.prompt_bytes>sizeof(prompt))return false;
    memcpy(prompt,r.prompt,r.prompt_bytes);r.prompt=prompt;
    char input_digest[65],plugin[PATH_MAX];struct run_guard g={fd,*expected,authority,context};
    bool ok=false;
    struct axis_chat_tokens tokens={0};struct llama_model *model=NULL;struct llama_context *ctx=NULL;struct llama_sampler *sampler=NULL;FILE *file=NULL;ggml_backend_reg_t backend=NULL;bool backend_initialized=false;
    if(!axis_chat_validate_request(&r)||!digest(prompt,r.prompt_bytes,input_digest)||memcmp(input_digest,r.input_digest,65)||!effective_policy()||!current(&g)||!cpu_resource(plugin))goto cleanup;
    if(atomic_flag_test_and_set(&spent))goto cleanup; // one attempted model load/process
    uint64_t ram=0,available=0;
    if(!axis_available_memory(&ram,&available)||!axis_memory_gate(ram,available)||flock(fd,LOCK_SH|LOCK_NB)!=0||!current(&g)||!axis_hash_model_fd(fd,&g.expected))goto cleanup;
    if(!current(&g)||!axis_available_memory(&ram,&available)||!axis_memory_gate(ram,available))goto cleanup;
    llama_log_set(silent,NULL);ggml_log_set(silent,NULL);
    if(!verify_runtime(runtime_context,plugin,AXIS_CHAT_BEFORE_PLUGIN)||!current(&g))goto cleanup;
    backend=ggml_backend_load(plugin);if(!backend)goto cleanup;
    if(!verify_runtime(runtime_context,plugin,AXIS_CHAT_AFTER_PLUGIN)||!current(&g))goto cleanup;
    if(!verify_runtime(runtime_context,plugin,AXIS_CHAT_BEFORE_BACKEND)||!current(&g))goto cleanup;
    llama_backend_init();backend_initialized=true;
    if(!verify_runtime(runtime_context,plugin,AXIS_CHAT_AFTER_BACKEND)||!current(&g))goto cleanup;
    ggml_backend_dev_t cpu=ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU);
    if(!cpu||ggml_backend_dev_count()!=1||ggml_backend_dev_type(cpu)!=GGML_BACKEND_DEVICE_TYPE_CPU)goto cleanup;
    ggml_backend_dev_t devices[]={cpu,NULL};struct llama_model_params mp=llama_model_default_params();
    mp.devices=devices;mp.n_gpu_layers=0;mp.load_mode=LLAMA_LOAD_MODE_NONE;mp.lazy_mode=LLAMA_LAZY_MODE_OFF;mp.use_extra_bufts=false;mp.progress_callback=progress;mp.progress_callback_user_data=&g;
    const int duplicate=dup(fd);if(duplicate<0)goto cleanup;file=fdopen(duplicate,"rb");if(!file){close(duplicate);goto cleanup;}if(fseeko(file,0,SEEK_SET)!=0)goto cleanup;
    model=llama_model_load_from_file_ptr(file,mp);if(!model||!current(&g)||!memory_safe()||!axis_hash_model_fd(fd,&g.expected))goto cleanup;
    struct llama_context_params cp=llama_context_default_params();cp.n_ctx=AXIS_CHAT_CONTEXT;cp.n_batch=128;cp.n_ubatch=128;cp.n_seq_max=1;cp.n_threads=AXIS_THREADS;cp.n_threads_batch=AXIS_THREADS;cp.offload_kqv=false;cp.op_offload=false;cp.abort_callback=abort_decode;cp.abort_callback_data=&g;
    ctx=llama_init_from_model(model,cp);if(!ctx||llama_n_ctx(ctx)!=AXIS_CHAT_CONTEXT||!memory_safe())goto cleanup;
    const struct llama_vocab *vocab=llama_model_get_vocab(model);if(!vocab)goto cleanup;
    // Verify the exact public no-tools template on the existing fixed
    // synthetic string, but never feed the user prompt to template expansion.
    const char *tmpl=llama_model_chat_template(model,NULL);char formatted[1024];
    struct llama_chat_message legacy[]={{"system",AXIS_QWEN_SYSTEM},{"user",AXIS_SYNTHETIC_PROMPT}};
    int n=tmpl?llama_chat_apply_template(tmpl,legacy,2,true,formatted,sizeof(formatted)):-1;
    if(n!=(int)(sizeof(AXIS_QWEN_FORMATTED)-1)||memcmp(formatted,AXIS_QWEN_FORMATTED,sizeof(AXIS_QWEN_FORMATTED)-1))goto cleanup;
    if(!axis_chat_prepare_tokens(&r,tokenize,reserved,(void *)vocab,&tokens))goto cleanup;
    for(size_t i=0;i<tokens.count;i++)if(tokens.tokens[i]<0||tokens.tokens[i]>=llama_vocab_n_tokens(vocab))goto cleanup;
    sampler=llama_sampler_init_greedy();if(!sampler)goto cleanup;
    // Respect batch size even when user token count exceeds one batch.
    for(size_t at=0;at<tokens.count;){if(!current(&g)||!memory_safe())goto cleanup;size_t count=tokens.count-at;if(count>128)count=128;if(llama_decode(ctx,llama_batch_get_one(tokens.tokens+at,(int32_t)count))!=0)goto cleanup;at+=count;}
    bool eog=false;
    for(unsigned i=0;i<AXIS_CHAT_GENERATION;i++){
      if(!current(&g)||!memory_safe())goto cleanup;llama_token token=llama_sampler_sample(sampler,ctx,-1);
      if(token<0||token>=llama_vocab_n_tokens(vocab))goto cleanup;
      if(llama_vocab_is_eog(vocab,token)){eog=true;break;}
      if(reserved((void *)vocab,token))goto cleanup;
      unsigned char piece[512];int32_t len=llama_token_to_piece(vocab,token,(char *)piece,sizeof(piece),0,false);
      if(len<0||len>(int32_t)sizeof(piece)||!axis_chat_result_append(result,piece,(size_t)len)){axis_chat_zero(piece,sizeof(piece));goto cleanup;}
      axis_chat_zero(piece,sizeof(piece));
      if(llama_decode(ctx,llama_batch_get_one(&token,1))!=0)goto cleanup;
    }
    if(!current(&g)||!verify_runtime(runtime_context,plugin,AXIS_CHAT_BEFORE_RESULT)||!current(&g)||!memory_safe()||!axis_chat_result_finish(result,eog)||!digest(result->output,result->output_bytes,result->output_digest))goto cleanup;
    ok=true;
cleanup:
    if(sampler)llama_sampler_free(sampler);if(ctx)llama_free(ctx);if(model)llama_model_free(model);if(file)fclose(file);if(backend_initialized)llama_backend_free();if(backend)ggml_backend_unload(backend);
    axis_chat_zero(prompt,sizeof(prompt));axis_chat_zero(&tokens,sizeof(tokens));axis_chat_zero(input_digest,sizeof(input_digest));
    if(!ok)axis_chat_result_reset(result);return ok;
}

// The old file-receipt preview lacks the authenticated runtime graph callback.
// Never run a model through that compatibility entry point.
bool axis_run_local_chat_fd(int fd,const struct stat *expected,const struct axis_chat_request *request,bool (*authority)(void *),void *context,struct axis_chat_result *result){
    (void)fd;(void)expected;(void)request;(void)authority;(void)context;if(result)axis_chat_result_reset(result);return false;
}
