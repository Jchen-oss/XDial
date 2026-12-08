// liblog shim for HarmonyOS: Go's android runtime/cgo links -llog for fatal messages.
// Messages go to stderr; the host can redirect them to hilog later.
#include <stdio.h>
#include "android/log.h"
int __android_log_vprint(int prio, const char *tag, const char *fmt, va_list ap) {
  fprintf(stderr, "[%d] %s: ", prio, tag ? tag : "");
  int n = vfprintf(stderr, fmt, ap);
  fputc('\n', stderr);
  return n;
}
int __android_log_print(int prio, const char *tag, const char *fmt, ...) {
  va_list ap; va_start(ap, fmt); int n = __android_log_vprint(prio, tag, fmt, ap); va_end(ap); return n;
}
int __android_log_write(int prio, const char *tag, const char *text) { return __android_log_print(prio, tag, "%s", text); }
