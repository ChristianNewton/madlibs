// Tiny wrapper around the NDI runtime (libndi.dylib), loaded at run time so
// the app needs no NDI SDK to build. NDI Tools for Mac installs the runtime.
#include <stdbool.h>
#include <stdint.h>

// Loads libndi and starts a sender with this source name. Returns NULL on
// success, or a message saying what went wrong.
const char *ndi_start(const char *name);
// Sends one BGRA frame, waiting until its turn (frames are clocked). With alpha false the alpha byte is ignored (BGRX).
void ndi_send_bgra(const uint8_t *pixels, int width, int height, int stride, int fps, bool alpha);
// How many receivers are watching right now.
int ndi_connections(void);
// Where the runtime was loaded from.
const char *ndi_library_path(void);
