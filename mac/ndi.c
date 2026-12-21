#include "ndi.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Same layout as the NDI SDK's NDIlib_send_create_t and NDIlib_video_frame_v2_t.
typedef struct { const char *p_ndi_name; const char *p_groups; bool clock_video; bool clock_audio; } send_create_t;
typedef struct {
  int xres, yres;
  uint32_t fourcc;
  int frame_rate_N, frame_rate_D;
  float picture_aspect_ratio;
  int frame_format_type;
  int64_t timecode;
  const uint8_t *p_data;
  int line_stride_in_bytes;
  const char *p_metadata;
  int64_t timestamp;
} video_frame_v2_t;

static bool (*f_init)(void);
static void *(*f_create)(const send_create_t *);
static void (*f_send)(void *, const video_frame_v2_t *);
static int (*f_conns)(void *, uint32_t);
static void *sender;
static char lib_path[1024];

static void *try_open(const char *dir, const char *file) {
  if (!dir || !*dir) return NULL;
  snprintf(lib_path, sizeof lib_path, "%s/%s", dir, file);
  return dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
}

const char *ndi_start(const char *name) {
  void *lib = NULL;
  const char *dirs[] = {
    getenv("NDI_RUNTIME_DIR_V6"), getenv("NDI_RUNTIME_DIR_V5"),
    "/usr/local/lib",
    "/Library/NDI SDK for Apple/lib/macOS",
    "/Applications/NDI Tools/lib",
    "/Applications/Resolume Arena", "/Applications/Resolume Avenue",
    "/Applications/Resolume Wire", "/Applications/Resolume Alley",
  };
  for (size_t i = 0; i < sizeof dirs / sizeof *dirs && !lib; i++) lib = try_open(dirs[i], "libndi.dylib");
  if (!lib) { lib_path[0] = 0; return "Couldn't find the NDI runtime. Install NDI Tools for Mac (ndi.video/tools), then open this app again."; }
  f_init = dlsym(lib, "NDIlib_initialize");
  f_create = dlsym(lib, "NDIlib_send_create");
  f_send = dlsym(lib, "NDIlib_send_send_video_v2");
  f_conns = dlsym(lib, "NDIlib_send_get_no_connections");
  if (!f_init || !f_create || !f_send) return "The NDI runtime found is too old or damaged. Reinstall NDI Tools for Mac.";
  if (!f_init()) return "NDI couldn't start on this Mac (unsupported CPU?).";
  send_create_t c = { name, NULL, true, false };   // NDI paces the frames: exactly 60 a second
  sender = f_create(&c);
  if (!sender) return "NDI couldn't create the sender.";
  return NULL;
}

void ndi_send_bgra(const uint8_t *pixels, int width, int height, int stride, int fps, bool alpha) {
  if (!sender) return;
  video_frame_v2_t f;
  memset(&f, 0, sizeof f);
  f.xres = width; f.yres = height;
  // BGRX tells NDI there's no alpha to encode, which is less work and bandwidth.
  f.fourcc = 'B' | ('G' << 8) | ('R' << 16) | ((uint32_t)(alpha ? 'A' : 'X') << 24);
  f.frame_rate_N = fps; f.frame_rate_D = 1;
  f.picture_aspect_ratio = (float)width / (float)height;
  f.frame_format_type = 1;          // progressive
  f.timecode = INT64_MAX;           // let NDI make the timecode
  f.p_data = pixels;
  f.line_stride_in_bytes = stride;
  f_send(sender, &f);
}

int ndi_connections(void) { return sender && f_conns ? f_conns(sender, 0) : 0; }
const char *ndi_library_path(void) { return lib_path; }
