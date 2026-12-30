// Actual local inherited descriptor simulation (no AppKit/model/network).
#include "../services/host/native/local_model_qa_channel.h"
#include <assert.h>
#include <stdlib.h>
static const char nonce[]="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
static const char model[]="1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32";
int main(void){
    char root[]="/private/tmp/axis-qa-fifo-test.XXXXXX";assert(mkdtemp(root));
    char fifo[128],receipt[128];assert(snprintf(fifo,sizeof(fifo),"%s/grant.fifo",root)>0);
    assert(snprintf(receipt,sizeof(receipt),"%s/receipt",root)>0);
    assert(mkfifo(fifo,0600)==0);
    int writer=open(fifo,O_RDWR|O_NONBLOCK);assert(writer>=0);
    int reader=open(fifo,O_RDONLY|O_NONBLOCK);assert(reader>=0);
    int out=open(receipt,O_WRONLY|O_CREAT|O_EXCL,0600);assert(out>=0);
    int previousIn=dup(0),previousOut=dup(1);assert(previousIn>=0&&previousOut>=0);
    assert(dup2(reader,0)==0&&dup2(out,1)==1);close(reader);close(out);
    assert(axis_qa_private_channels());assert(axis_qa_channel_live());assert(axis_qa_hex64(nonce));assert(!axis_qa_hex64("invalid"));
    assert(axis_qa_emit("AXIS_QA1 PROBE %s %s EPERM EACCES EPERM EPERM EPERM\n",nonce,model));
    char grant[160];int n=snprintf(grant,sizeof(grant),"AXIS_QA1 GRANT %s %s\n",nonce,model);assert(n>0&&write(writer,grant,(size_t)n)==n);
    assert(axis_qa_wait_grant(nonce,model));assert(axis_qa_channel_live());
    assert(write(writer,"!",1)==1);assert(!axis_qa_channel_live());
    char c;assert(read(0,&c,1)==1&&c=='!');
    assert(axis_qa_channel_live());
    // A wrong nonce never authorizes, even with open private channels.
    grant[15]='b';assert(write(writer,grant,(size_t)n)==n);assert(!axis_qa_wait_grant(nonce,model));
    close(writer);assert(!axis_qa_channel_live());
    assert(dup2(previousIn,0)==0&&dup2(previousOut,1)==1);close(previousIn);close(previousOut);
    int check=open(receipt,O_RDONLY);assert(check>=0);char line[256];ssize_t count=read(check,line,sizeof(line)-1);assert(count>0);line[count]=0;close(check);
    assert(strstr(line,"AXIS_QA1 PROBE ")==line);
    unlink(receipt);unlink(fifo);rmdir(root);
    puts("PASS (private inherited FIFO/file, fresh exact grant, extra data and writer closure denied)");
    return 0;
}
