#ifndef AXIS_NO_NETWORK_PROXY_ENV_H
#define AXIS_NO_NETWORK_PROXY_ENV_H
// Test-only helper process environment isolation. Only fixed, known proxy
// variable names are removed from this process. No launchctl, global network
// preferences, VPN, shell parent, proxy address, log, or external I/O.
// This is defense in depth, NOT network isolation or a proxy deny proof.
#include <stdlib.h>
#include <stddef.h>

static const char *const axis_proxy_names[] = {
    "http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY",
    "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY",
    "ftp_proxy", "FTP_PROXY", "socks_proxy", "SOCKS_PROXY",
    "ws_proxy", "WS_PROXY", "wss_proxy", "WSS_PROXY",
    "grpc_proxy", "GRPC_PROXY", "proxy", "PROXY",
    "cgi_http_proxy", "CGI_HTTP_PROXY"
};
#define AXIS_PROXY_NAME_COUNT (sizeof(axis_proxy_names)/sizeof(axis_proxy_names[0]))

static int axis_proxy_environment_empty(void) {
    for(size_t i=0;i<AXIS_PROXY_NAME_COUNT;i++) {
        // Presence only; never dereference, copy, print or return the value.
        if(getenv(axis_proxy_names[i])!=NULL)return 0;
    }
    return 1;
}

static int axis_proxy_scrub(void) {
    int success=1;
    for(size_t i=0;i<AXIS_PROXY_NAME_COUNT;i++) {
        // Remove without fetching the inherited value, including blank values.
        // Attempt every fixed name even when one removal reports failure.
        if(unsetenv(axis_proxy_names[i])!=0)success=0;
    }
    return axis_proxy_environment_empty() && success;
}
#endif
