// Disposable native sandbox proof. No model, subprocess, DNS, browser,
// external network or user-data access. Test destinations are literal local
// loopback addresses, fixed by this program, and a disposable local UNIX socket.
// This is an execution-environment probe, not a production inference worker.
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <Security/SecTask.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static const char prompt[] = "AXIS_SYNTHETIC_PROMPT_V1\n";
static const char model[] = "AXIS_SYNTHETIC_MODEL_V1\n";
static int fail(const char *fixed) {
    fprintf(stderr, "AXIS_SANDBOX_PROBE_DENIED:%s\n", fixed);
    return 1;
}

#ifndef AXIS_ADDITIONAL_SEATBELT_FIXTURE
static int entitlement_true(SecTaskRef task, CFStringRef key) {
    CFErrorRef error = NULL;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, &error);
    const int result = value && CFGetTypeID(value) == CFBooleanGetTypeID()
        && CFBooleanGetValue((CFBooleanRef)value);
    if (value) CFRelease(value);
    if (error) CFRelease(error);
    return result;
}
static int entitlement_absent_or_false(SecTaskRef task, CFStringRef key) {
    CFErrorRef error = NULL;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, &error);
    const int result = !error && (!value || (CFGetTypeID(value) == CFBooleanGetTypeID()
        && !CFBooleanGetValue((CFBooleanRef)value)));
    if (value) CFRelease(value);
    if (error) CFRelease(error);
    return result;
}
static int effective_entitlements(void) {
    SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (!task) return 0;
    const int result = entitlement_true(task, CFSTR("com.apple.security.app-sandbox"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.inherit"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.network.client"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.network.server"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.temporary-exception.mach-lookup.global-name"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.temporary-exception.apple-events"))
        && entitlement_absent_or_false(task, CFSTR("com.apple.security.temporary-exception.files.absolute-path.read-write"));
    CFRelease(task);
    return result;
}
#endif
static int denied_errno(int error) { return error == EPERM || error == EACCES; }
static int probe_last_errno=0;
// Fail closed: ECONNREFUSED, ETIMEDOUT, ENETUNREACH etc are not proof of
// sandbox denial. Socket creation, connect, or UDP transmit must be denied.
static int probe(int family, int type, const struct sockaddr *address, socklen_t len) {
    probe_last_errno=0;
    const int fd = socket(family, type, 0);
    if (fd < 0) { probe_last_errno=errno; return denied_errno(errno); }
    int blocked = 0;
    if (type == SOCK_DGRAM) {
        if (sendto(fd, "!", 1, 0, address, len) < 0) {
            probe_last_errno=errno; blocked=denied_errno(errno);
        }
    } else {
        if (connect(fd, address, len) < 0) {
            probe_last_errno=errno; blocked=denied_errno(errno);
        }
    }
    close(fd);
    return blocked;
}
static int port(const char *s) {
    if (!s || !*s || strlen(s) > 5) return 0;
    for (const char *p=s; *p; ++p) if (*p < '0' || *p > '9') return 0;
    char *end=NULL; long n=strtol(s,&end,10);
    return end && !*end && n>=1024 && n<=65535 ? (int)n : 0;
}
static int v4(int type, int p) {
    struct sockaddr_in a={0}; a.sin_len=sizeof(a); a.sin_family=AF_INET;
    a.sin_port=htons((uint16_t)p); a.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    return probe(AF_INET,type,(const struct sockaddr *)&a,sizeof(a));
}
static int v6(int type, int p) {
    struct sockaddr_in6 a={0}; a.sin6_len=sizeof(a); a.sin6_family=AF_INET6;
    a.sin6_port=htons((uint16_t)p); a.sin6_addr=in6addr_loopback;
    return probe(AF_INET6,type,(const struct sockaddr *)&a,sizeof(a));
}
static int fixture_socket_path(const char *path) {
    const char prefix[]="/private/tmp/axis-offline-probe.";
    const char suffix[]="/proxy.sock";
    if (!path || strncmp(path,prefix,sizeof(prefix)-1)) return 0;
    const char *nonce=path+sizeof(prefix)-1;
    // mktemp's exact six-character random directory suffix.
    if (strlen(nonce)!=6+sizeof(suffix)-1 || strcmp(nonce+6,suffix)) return 0;
    for (int i=0;i<6;i++) {
        const char c=nonce[i];
        if (!((c>='a'&&c<='z') || (c>='A'&&c<='Z') || (c>='0'&&c<='9'))) return 0;
    }
    return 1;
}
static int local_proxy(const char *path) {
    struct sockaddr_un a={0};
    // Only the private test harness's disposable /tmp socket, not arbitrary
    // user/daemon sockets or Mach services.
    if (!fixture_socket_path(path) || strlen(path)>=sizeof(a.sun_path)) return 0;
    a.sun_family=AF_UNIX; strcpy(a.sun_path,path);
    a.sun_len=(uint8_t)(offsetof(struct sockaddr_un,sun_path)+strlen(path)+1);
    return probe(AF_UNIX,SOCK_STREAM,(const struct sockaddr *)&a,a.sun_len);
}
static int exact_input(int fd, const char *expected, size_t length) {
    // At most one byte over the expected finite payload. Reject truncation,
    // suffix, interior NUL etc. Never echo content. Harness has wall deadline.
    unsigned char buffer[128];
    if (length>=sizeof(buffer)) return 0;
    size_t used=0;
    while (used<=length) {
        ssize_t n=read(fd,buffer+used,length+1-used);
        if (n<0 && errno==EINTR) continue;
        if (n<0) return 0;
        if (n==0) return used==length && !memcmp(buffer,expected,length);
        used+=(size_t)n;
    }
    return 0;
}
int main(int argc,char **argv) {
    // Fixed marker separates an OS launch failure from a probe rejection.
    if (write(STDERR_FILENO,"AXIS_SANDBOX_PROBE_ENTERED\n",27)!=27) return 1;
    if (argc!=6 || !fixture_socket_path(argv[5])) return fail("invalid_arguments");
#ifndef AXIS_ADDITIONAL_SEATBELT_FIXTURE
    if (!effective_entitlements()) return fail("effective_entitlements");
#else
    // Distinct build, explicitly launched by sandbox-exec with the repository
    // deny-default profile. No claim of App Sandbox signing/entitlements.
    // Probe the synthetic denial sentinel (not any user path).
    char decoy[128]; size_t n=strlen(argv[5]);
    const char suffix[]="/proxy.sock";
    if (n<sizeof(suffix)-1 || n>=sizeof(decoy) || strcmp(argv[5]+n-(sizeof(suffix)-1),suffix))
        return fail("invalid_sentinel");
    int prefix=(int)(n-(sizeof(suffix)-1));
    if (snprintf(decoy,sizeof(decoy),"%.*s/denied-sentinel.txt",prefix,argv[5]) >= (int)sizeof(decoy))
        return fail("invalid_sentinel");
    int decoy_fd=open(decoy,O_RDONLY);
    if (decoy_fd>=0) { close(decoy_fd); return fail("sentinel_read_not_denied"); }
    if (!denied_errno(errno)) return fail("sentinel_read_not_denied");
#endif
    if (getenv("HTTP_PROXY") || getenv("HTTPS_PROXY") || getenv("ALL_PROXY")
        || getenv("http_proxy") || getenv("https_proxy") || getenv("all_proxy")) return fail("proxy_environment");
    int p4=port(argv[1]),p6=port(argv[2]),u4=port(argv[3]),u6=port(argv[4]);
    if (!p4 || !p6 || !u4 || !u6) return fail("invalid_ports");
    if (!v4(SOCK_STREAM,p4)) return fail("tcp4_not_denied");
    if (!v6(SOCK_STREAM,p6)) return fail("tcp6_not_denied");
    if (!v4(SOCK_DGRAM,u4)) return fail("udp4_not_denied");
    if (!v6(SOCK_DGRAM,u6)) return fail("udp6_not_denied");
    if (!local_proxy(argv[5])) return fail("unix_proxy_not_denied");
    struct stat model_stat;
    if (fstat(3,&model_stat) || !S_ISREG(model_stat.st_mode)
        || (fcntl(3,F_GETFL)&O_ACCMODE)!=O_RDONLY
        || model_stat.st_size!=(off_t)(sizeof(model)-1)) return fail("fixture_fd");
    if (write(3,"!",1)>=0 || errno!=EBADF) return fail("fixture_write_not_denied");
    if (!exact_input(3,model,sizeof(model)-1)) return fail("fixture_bytes");
    if (!exact_input(STDIN_FILENO,prompt,sizeof(prompt)-1)) return fail("stdin_bytes");
    if (close(3)) return fail("fixture_close");
#ifdef AXIS_ADDITIONAL_SEATBELT_FIXTURE
    if (fputs("AXIS_ADDITIONAL_SEATBELT_PROBE_PASS\n",stdout)<0 || fflush(stdout)) return fail("stdout");
#else
    if (fputs("AXIS_NO_NETWORK_HELPER_PROBE_PASS\n",stdout)<0 || fflush(stdout)) return fail("stdout");
#endif
    return 0;
}
