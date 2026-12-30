// Pure synthetic policy regression. Does not link or initialize libllama,
// open any real GGUF, spawn a model, or perform network I/O.
#include "../services/host/native/local_model_policy.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
int main(void){
    #ifdef AXIS_LOCAL_MODEL_PROFILE_LIGHT
    assert(AXIS_MODEL_BYTES==UINT64_C(491400064));
    assert(strcmp(AXIS_MODEL_FILENAME,"qwen2.5-coder-0.5b-instruct-q4_k_m.gguf")==0);
    assert(strcmp(AXIS_MODEL_SHA256,"1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32")==0);
    assert(!axis_memory_gate(16*AXIS_GIB,3*AXIS_GIB+AXIS_GIB/2));
    assert(axis_memory_gate(16*AXIS_GIB,4*AXIS_GIB));
#else
    assert(AXIS_MODEL_BYTES==UINT64_C(4683074048));
    assert(strcmp(AXIS_MODEL_FILENAME,"sha256-60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463")==0);
    assert(!axis_memory_gate(16*AXIS_GIB,4*AXIS_GIB));
#endif
    assert(AXIS_REQUIRED_AVAILABLE==AXIS_MODEL_BYTES+AXIS_MODEL_WORKSPACE+AXIS_OS_RESERVE);
    assert(!axis_memory_gate(16*AXIS_GIB,3*AXIS_GIB+AXIS_GIB/2));
    assert(!axis_memory_gate(16*AXIS_GIB,AXIS_REQUIRED_AVAILABLE-1));
    assert(axis_memory_gate(16*AXIS_GIB,AXIS_REQUIRED_AVAILABLE));
    assert(!axis_memory_gate(0,AXIS_REQUIRED_AVAILABLE));
    assert(!axis_memory_gate(16*AXIS_GIB,17*AXIS_GIB));
    struct stat fixture={0};
    fixture.st_mode=S_IFREG|S_IRUSR|S_IWUSR;
    fixture.st_nlink=1;fixture.st_size=(off_t)AXIS_MODEL_BYTES;
    fixture.st_dev=1;fixture.st_ino=42;fixture.st_uid=501;
    fixture.st_mtimespec.tv_sec=1;fixture.st_ctimespec.tv_sec=2;
    assert(axis_model_shape(&fixture));
    struct stat same=fixture;assert(axis_model_stat_same(&fixture,&same));
    same.st_ctimespec.tv_nsec=1;assert(!axis_model_stat_same(&fixture,&same));
    same=fixture;same.st_ino++;assert(!axis_model_stat_same(&fixture,&same));
    same=fixture;same.st_size--;assert(!axis_model_shape(&same));
    same=fixture;same.st_nlink=2;assert(!axis_model_shape(&same));
    same=fixture;same.st_mode=S_IFLNK;assert(!axis_model_shape(&same));
    assert(axis_synthetic_answer_pass("42",2,1,true));
    assert(axis_synthetic_answer_pass(" 42\n",4,2,true));
    assert(!axis_synthetic_answer_pass("42",2,0,true));
    assert(!axis_synthetic_answer_pass("42",2,33,true));
    assert(!axis_synthetic_answer_pass("42",2,1,false));
    assert(!axis_synthetic_answer_pass("42 is the answer",16,8,true));
    assert(!axis_synthetic_answer_pass("42\0junk",7,1,true));
    assert(!axis_synthetic_answer_pass("43",2,1,true));
    assert(!axis_synthetic_answer_pass("42",AXIS_OUTPUT_BYTES+1,1,true));
    assert(strcmp(axis_synthetic_answer_class(" 42\n",4,true),"exact42")==0);
    assert(strcmp(axis_synthetic_answer_class("-43",3,true),"other_integer")==0);
    assert(strcmp(axis_synthetic_answer_class("142",3,true),"other_integer")==0);
    assert(strcmp(axis_synthetic_answer_class("42 is the answer",16,true),"contains42")==0);
    assert(strcmp(axis_synthetic_answer_class("unknown",7,true),"other")==0);
    assert(strcmp(axis_synthetic_answer_class(" \n",2,true),"empty")==0);
    assert(strcmp(axis_synthetic_answer_class("\xff",1,false),"invalid_utf8")==0);
    assert(strcmp(axis_synthetic_answer_class("42",AXIS_OUTPUT_BYTES+1,true),"invalid")==0);
    puts("PASS (synthetic resource threshold, fixed file identity and exact bounded generated answer)");
    return 0;
}
