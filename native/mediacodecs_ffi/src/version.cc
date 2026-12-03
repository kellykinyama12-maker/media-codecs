// version.cc — build/version string reflecting which codec libs are compiled in.

#include "mediacodecs_ffi.h"

extern "C" const char* mc_version(void) {
  return "mediacodecs 0.1.0 ["
#ifdef HAVE_OPUS
         "opus "
#endif
         "g722 "
#ifdef HAVE_VPX
         "vpx "
#endif
#ifdef HAVE_OPENH264
         "h264 "
#endif
         "]";
}
