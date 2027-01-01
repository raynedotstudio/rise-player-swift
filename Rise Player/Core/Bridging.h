#include "rise_core.h"
#import "rise_extension_mac.h"

// The generated header passes the listener as a type it does not describe, which Swift cannot import. It
// is the same function, with what the listener is: null, or told how a scan goes (0 started, 1 unchanged,
// 2 changed, 3 finished, 4 failed).
typedef void (*RiseLibraryEvents)(void *context, int32_t event, const char *problem);
extern int32_t rise_library_listen_to(const RiseLibrary *library, RiseLibraryEvents listener, void *context)
    __asm("_rise_library_listen");
