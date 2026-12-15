#include <stdio.h>
#include "android/log.h"

int __android_log_vprint(int priority, const char *tag, const char *format, va_list args) {
    fprintf(stderr, "[%d] %s: ", priority, tag ? tag : "");
    int count = vfprintf(stderr, format, args);
    fputc(10, stderr);
    return count;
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
