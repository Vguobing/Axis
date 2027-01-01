#ifndef AXIS_LOCAL_CHAT_GUIDED_STATE_H
#define AXIS_LOCAL_CHAT_GUIDED_STATE_H
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <stdint.h>
// This independent owner acceptance is one exact nonprivate question, not
// a general chat permission. Editing is permitted to review/correct, but
// another question requires a separate explicit authorized preview.
#define AXIS_GUIDED_APPROVED_QUESTION "请用一句话解释什么是 Git 分支。"
static inline bool axis_guided_prompt_in_scope(const void *bytes,size_t n){return bytes&&n==sizeof(AXIS_GUIDED_APPROVED_QUESTION)-1&&!memcmp(bytes,AXIS_GUIDED_APPROVED_QUESTION,n);}
// Diagnostic classification uses the unchanged actual required bytes held by
// the LIGHT model policy, never substitutes a lower resource threshold.
enum axis_guided_memory_state {AXIS_GUIDE_MEMORY_UNKNOWN,AXIS_GUIDE_MEMORY_INSUFFICIENT,AXIS_GUIDE_MEMORY_READY};
static inline enum axis_guided_memory_state axis_guided_memory_classify(bool observed,uint64_t total,uint64_t available,uint64_t required){
    if(!observed||!total||!required||available>total)return AXIS_GUIDE_MEMORY_UNKNOWN;
    return total>=required&&available>=required?AXIS_GUIDE_MEMORY_READY:AXIS_GUIDE_MEMORY_INSUFFICIENT;
}
// Presentation only, never a model authorization or an identity proof.
// Native actual security checks and manual confirmation are separate gates.
enum axis_guided_stage {AXIS_GUIDE_SECURITY=0,AXIS_GUIDE_SECURITY_CHECK,AXIS_GUIDE_CHOOSE,AXIS_GUIDE_PICKER,AXIS_GUIDE_FILE_CHECK,AXIS_GUIDE_REVIEW,AXIS_GUIDE_RUNNING,AXIS_GUIDE_TERMINAL};
struct axis_guided_controls {bool probe,choose,filename,question,confirm,run,progress;};
static inline bool axis_guided_transition(enum axis_guided_stage from,enum axis_guided_stage to){
    if(from==AXIS_GUIDE_TERMINAL)return false;if(to==AXIS_GUIDE_TERMINAL)return true;
    return (from==AXIS_GUIDE_SECURITY&&to==AXIS_GUIDE_SECURITY_CHECK)||(from==AXIS_GUIDE_SECURITY_CHECK&&to==AXIS_GUIDE_CHOOSE)||
      (from==AXIS_GUIDE_CHOOSE&&to==AXIS_GUIDE_PICKER)||(from==AXIS_GUIDE_PICKER&&to==AXIS_GUIDE_FILE_CHECK)||(from==AXIS_GUIDE_FILE_CHECK&&to==AXIS_GUIDE_REVIEW)||(from==AXIS_GUIDE_REVIEW&&to==AXIS_GUIDE_RUNNING);
}
static inline struct axis_guided_controls axis_guided_controls_for(enum axis_guided_stage stage){
    return (struct axis_guided_controls){.probe=stage==AXIS_GUIDE_SECURITY,.choose=stage==AXIS_GUIDE_CHOOSE,.filename=stage==AXIS_GUIDE_CHOOSE||stage==AXIS_GUIDE_PICKER,
      .question=stage==AXIS_GUIDE_REVIEW,.confirm=stage==AXIS_GUIDE_REVIEW,.run=stage==AXIS_GUIDE_REVIEW,.progress=stage==AXIS_GUIDE_SECURITY_CHECK||stage==AXIS_GUIDE_FILE_CHECK||stage==AXIS_GUIDE_RUNNING};
}
#endif
