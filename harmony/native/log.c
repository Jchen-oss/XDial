#include "android/log.h"

int __android_log_vprint(int priority, const char *tag, const char *format, va_list args) {
    // Native tags and formatted messages can contain private network data.
    // Keep the ABI, but leave public logging to the ArkTS event allowlist.
    (void)priority;
    (void)tag;
    (void)format;
    (void)args;
    return 0;
}

int __android_log_print(int priority, const char *tag, const char *format, ...) {
    va_list args;
    va_start(args, format);
    int count = __android_log_vprint(priority, tag, format, args);
    va_end(args);
    return count;
}

int __android_log_write(int priority, const char *tag, const char *text) {
    return __android_log_print(priority, tag, "%s", text);
}
