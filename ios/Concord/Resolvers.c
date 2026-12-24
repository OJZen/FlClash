#include "Resolvers.h"
#include <netdb.h>
#include <resolv.h>
#include <stdio.h>

CFArrayRef flclash_system_resolvers(void) {
    CFMutableArrayRef result = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    struct __res_state state = {0};
    if (res_ninit(&state) != 0) {
        return result;
    }

    union res_sockaddr_union servers[MAXNS];
    const int count = res_getservers(&state, servers, MAXNS);
    for (int index = 0; index < count && index < MAXNS; ++index) {
        const struct sockaddr *address = (const struct sockaddr *)&servers[index];
        if (address->sa_family != AF_INET && address->sa_family != AF_INET6) {
            continue;
        }
        char host[NI_MAXHOST];
        char port[NI_MAXSERV];
        if (getnameinfo(address, address->sa_len, host, sizeof(host), port, sizeof(port),
                        NI_NUMERICHOST | NI_NUMERICSERV | NI_NUMERICSCOPE) != 0) {
            continue;
        }
        char endpoint[NI_MAXHOST + NI_MAXSERV + 4];
        snprintf(endpoint, sizeof(endpoint), address->sa_family == AF_INET6 ? "[%s]:%s" : "%s:%s",
                 host, port);
        CFStringRef text = CFStringCreateWithCString(NULL, endpoint, kCFStringEncodingUTF8);
        CFArrayAppendValue(result, text);
        CFRelease(text);
    }
    res_ndestroy(&state);
    return result;
}
