#include "local_model_inference.h"
#include <CommonCrypto/CommonDigest.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "llama.h"
#include "ggml-backend.h"

bool axis_available_memory(uint64_t *total,uint64_t *available){
    uint64_t ram=0;size_t len=sizeof(ram);vm_size_t page=0;
    vm_statistics64_data_t vm={0};mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
    host_t host=mach_host_self();
    const bool ok=sysctlbyname("hw.memsize",&ram,&len,NULL,0)==0&&len==sizeof(ram)&&ram>0&&
      host_page_size(host,&page)==KERN_SUCCESS&&page>0&&
      host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&count)==KERN_SUCCESS;
    mach_port_deallocate(mach_task_self(),host);
    if(!ok)return false;
    // Approximation only. Do not count speculative separately (may overlap
    // free), compressed, wired, or purgeable separately. Reserve 2 GiB OS.
    const uint64_t pages=(uint64_t)vm.free_count+vm.inactive_count;
    if(pages>UINT64_MAX/page)return false;
    const uint64_t bytes=pages*page;if(bytes>ram)return false;
    *total=ram;*available=bytes;return true;
}
static bool current_fd(int fd,const struct stat *expected){
    struct stat actual;
    const int flags=fcntl(fd,F_GETFL);
    return flags>=0&&(flags&O_ACCMODE)==O_RDONLY&&fstat(fd,&actual)==0&&
      axis_model_shape(&actual)&&axis_model_stat_same(&actual,expected);
}
bool axis_hash_model_fd(int fd,const struct stat *expected){
    if(!current_fd(fd,expected))return false;
    CC_SHA256_CTX ctx;unsigned char hash[CC_SHA256_DIGEST_LENGTH],magic[4];
    if(pread(fd,magic,sizeof(magic),0)!=(ssize_t)sizeof(magic)||memcmp(magic,"GGUF",4)!=0)return false;
    unsigned char *buf=malloc(1024*1024);if(!buf)return false;
    CC_SHA256_Init(&ctx);
    off_t off=0;bool ok=true;
    while(off<expected->st_size){
      const off_t remain=expected->st_size-off;
      size_t want=remain>1024*1024?1024*1024:(size_t)remain;
      ssize_t n=pread(fd,buf,want,off);
      if(n<0&&errno==EINTR)continue;
      if(n<=0||(size_t)n>want){ok=false;break;}
      CC_SHA256_Update(&ctx,buf,(CC_LONG)n);off+=n;
    }
    CC_SHA256_Final(hash,&ctx);
    free(buf);
    static const char alphabet[]="0123456789abcdef";char digest[65];
    for(size_t i=0;i<sizeof(hash);i++){digest[2*i]=alphabet[hash[i]>>4];digest[2*i+1]=alphabet[hash[i]&15];}
    digest[64]=0;
    return ok&&off==expected->st_size&&strcmp(digest,AXIS_MODEL_SHA256)==0&&current_fd(fd,expected);
}
// If pressure or footprint becomes unsafe, abort at CPU progress/decode
// callbacks. Hard wall clock alarm is separately installed by caller.
// This is not a hard macOS allocation ceiling; preflight remains mandatory.
static bool memory_safe_during_run(void){
    uint64_t ram=0,available=0;if(!axis_available_memory(&ram,&available)||available<AXIS_OS_RESERVE)return false;
    task_vm_info_data_t vm={0};mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&vm,&count)!=KERN_SUCCESS)return false;
    return vm.phys_footprint<=AXIS_MODEL_BYTES+AXIS_MODEL_WORKSPACE;
}
static bool progress(float p,void *ctx){(void)p;bool (*guard)(void)=ctx;return guard&&guard()&&memory_safe_during_run();}
static bool abort_decode(void *ctx){bool (*guard)(void)=ctx;return !guard||!guard()||!memory_safe_during_run();}
// Do not output libllama logs, model metadata, paths, or tensor values.
static void silent(enum ggml_log_level level,const char *text,void *ctx){(void)level;(void)text;(void)ctx;}

bool axis_run_local_model_fd(int fd,const struct stat *expected,const char *cpu_backend,bool (*guard)(void),struct axis_model_result *r){
    memset(r,0,sizeof(*r));r->reason="resource_preflight";
    uint64_t ram=0,available=0;
    if(!guard||!guard()||!axis_available_memory(&ram,&available)||!axis_memory_gate(ram,available))return false;
    if(!current_fd(fd,expected)||!axis_hash_model_fd(fd,expected)){r->reason="artifact_changed";return false;}
    // Recheck immediately before any backend init/model allocation.
    if(!guard||!guard()||!axis_available_memory(&ram,&available)||!axis_memory_gate(ram,available))return false;
    llama_log_set(silent,NULL);ggml_log_set(silent,NULL);
    // Only the exact packaged CPU plugin, never ggml_backend_load_all or
    // remote/server backends. No tool calls or network-capable CLI.
    ggml_backend_reg_t backend=ggml_backend_load(cpu_backend);
    if(!backend){r->reason="cpu_backend_unavailable";return false;}
    llama_backend_init();
    ggml_backend_dev_t cpu=ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU);
    struct llama_model *model=NULL;struct llama_context *ctx=NULL;struct llama_sampler *sampler=NULL;
    FILE *file=NULL;bool ok=false;
    if(!cpu||ggml_backend_dev_count()!=1||ggml_backend_dev_type(cpu)!=GGML_BACKEND_DEVICE_TYPE_CPU){
      r->reason="cpu_backend_unverified";goto cleanup;
    }
    ggml_backend_dev_t devices[]={cpu,NULL};
    struct llama_model_params mp=llama_model_default_params();
    mp.devices=devices;mp.n_gpu_layers=0;mp.load_mode=LLAMA_LOAD_MODE_NONE;
    mp.lazy_mode=LLAMA_LAZY_MODE_OFF;mp.use_extra_bufts=false;
    mp.progress_callback=progress;mp.progress_callback_user_data=(void *)guard;
    const int duplicate=dup(fd);
    if(duplicate<0){r->reason="artifact_descriptor";goto cleanup;}
    file=fdopen(duplicate,"rb");
    if(!file){close(duplicate);r->reason="artifact_descriptor";goto cleanup;}
    if(fseeko(file,0,SEEK_SET)!=0){r->reason="artifact_descriptor";goto cleanup;}
    model=llama_model_load_from_file_ptr(file,mp);
    // With non-mmap/non-lazy load, weights are copied into engine memory,
    // but never declare immutable against an actively malicious same-user
    // writer. Same open file, cooperative lock, stable metadata and hash
    // before/after detect ordinary replacement/mutation.
    if(!model){r->reason="model_load_refused";goto cleanup;}
    if(!memory_safe_during_run()){r->reason="resource_runtime";goto cleanup;}
    if(!axis_hash_model_fd(fd,expected)){r->reason="artifact_changed";goto cleanup;}
    struct llama_context_params cp=llama_context_default_params();
    cp.n_ctx=AXIS_CONTEXT_TOKENS;cp.n_batch=128;cp.n_ubatch=128;cp.n_seq_max=1;
    cp.n_threads=AXIS_THREADS;cp.n_threads_batch=AXIS_THREADS;
    cp.offload_kqv=false;cp.op_offload=false;cp.abort_callback=abort_decode;cp.abort_callback_data=(void *)guard;
    ctx=llama_init_from_model(model,cp);
    if(!ctx||llama_n_ctx(ctx)!=AXIS_CONTEXT_TOKENS||!memory_safe_during_run()){r->reason="context_refused";goto cleanup;}
    const struct llama_vocab *vocab=llama_model_get_vocab(model);
    if(!vocab){r->reason="vocab_refused";goto cleanup;}
    const char *tmpl=llama_model_chat_template(model,NULL);
    char formatted[1024];
    // The lightweight C API is heuristic rather than full Jinja evaluation;
    // Qwen2.5's official no-tools template inserts a default system message.
    // Supply it explicitly, then require the documented literal structure.
    struct llama_chat_message messages[]={{"system",AXIS_QWEN_SYSTEM},{"user",AXIS_SYNTHETIC_PROMPT}};
    int n=tmpl?llama_chat_apply_template(tmpl,messages,2,true,formatted,sizeof(formatted)):-1;
    if(n!=(int)(sizeof(AXIS_QWEN_FORMATTED)-1)||memcmp(formatted,AXIS_QWEN_FORMATTED,sizeof(AXIS_QWEN_FORMATTED)-1)!=0){r->reason="template_refused";goto cleanup;}
    llama_token tokens[128];
    int nt=llama_tokenize(vocab,formatted,n,tokens,128,false,true);
    if(nt<=0||nt>128||nt+AXIS_GENERATION_TOKENS>AXIS_CONTEXT_TOKENS){r->reason="token_bound";goto cleanup;}
    sampler=llama_sampler_init_greedy();if(!sampler){r->reason="sampler_refused";goto cleanup;}
    if(llama_decode(ctx,llama_batch_get_one(tokens,nt))!=0){r->reason="decode_refused";goto cleanup;}
    size_t used=0;
    for(int i=0;i<AXIS_GENERATION_TOKENS;i++){
      if(!guard()||!memory_safe_during_run()||!current_fd(fd,expected)){r->reason="runtime_guard";goto cleanup;}
      llama_token token=llama_sampler_sample(sampler,ctx,-1);
      if(llama_vocab_is_eog(vocab,token)){r->reached_eog=true;break;}
      char piece[512];int bytes=llama_token_to_piece(vocab,token,piece,sizeof(piece),0,false);
      if(bytes<0||bytes>(int)sizeof(piece)||used+(size_t)bytes>AXIS_OUTPUT_BYTES){r->reason="output_bound";goto cleanup;}
      if(bytes>0){if(memchr(piece,0,(size_t)bytes)){r->reason="output_encoding";goto cleanup;}memcpy(r->output+used,piece,(size_t)bytes);used+=(size_t)bytes;}
      r->generated++;
      if(llama_decode(ctx,llama_batch_get_one(&token,1))!=0){r->reason="decode_refused";goto cleanup;}
    }
    if(r->generated<=0||used==0||!guard()||!current_fd(fd,expected)){r->reason="no_valid_output";goto cleanup;}
    r->output[used]=0;r->output_bytes=used;r->reason=r->reached_eog?"generated_eog":"token_limit";ok=true;
cleanup:
    if(sampler)llama_sampler_free(sampler);
    if(ctx)llama_free(ctx);
    if(model)llama_model_free(model);
    if(file)fclose(file);
    llama_backend_free();
    ggml_backend_unload(backend);
    if(!ok){memset(r->output,0,sizeof(r->output));r->generated=0;r->output_bytes=0;r->reached_eog=false;}
    return ok;
}
