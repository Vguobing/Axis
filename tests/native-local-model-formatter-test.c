// Public literal ChatML, no model, backend initialization, file access or network.
#include "../services/host/native/local_model_policy.h"
#include "llama.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
int main(void){
    const char *templates[]={"chatml","<|im_start|>synthetic public template marker"};
    const struct llama_chat_message old[]={{"user",AXIS_SYNTHETIC_PROMPT}};
    const struct llama_chat_message corrected[]={{"system",AXIS_QWEN_SYSTEM},{"user",AXIS_SYNTHETIC_PROMPT}};
    char result[1024]={0};
    for(size_t i=0;i<sizeof(templates)/sizeof(templates[0]);i++){
        int n=llama_chat_apply_template(templates[i],old,1,true,result,sizeof(result));
        assert(n>0);assert(strstr(result,"<|im_start|>system")==NULL);
        assert(strcmp(result,"<|im_start|>user\n" AXIS_SYNTHETIC_PROMPT "<|im_end|>\n<|im_start|>assistant\n")==0);
        memset(result,0,sizeof(result));
        n=llama_chat_apply_template(templates[i],corrected,2,true,result,sizeof(result));
        assert(n==(int)strlen(AXIS_QWEN_FORMATTED));
        assert(strcmp(result,"<|im_start|>system\nYou are Qwen, created by Alibaba Cloud. You are a helpful assistant.<|im_end|>\n<|im_start|>user\nReturn only the integer: 17 + 25 = ?<|im_end|>\n<|im_start|>assistant\n")==0);
        assert(strcmp(result,AXIS_QWEN_FORMATTED)==0);
    }
    puts("PASS (installed public ChatML formatter; old missing system, corrected exact official no-tools form; NO MODEL)");
    return 0;
}
