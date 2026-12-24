#include <TargetConditionals.h>

#if TARGET_OS_IOS
#include <CoreFoundation/CoreFoundation.h>

CFArrayRef flclash_system_resolvers(void) CF_RETURNS_RETAINED;
#endif
