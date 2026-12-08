cmake_minimum_required(VERSION 3.16)
project(xdial_harmony_log LANGUAGES C)

# Go's Android cgo runtime expects the library name liblog.so.
add_library(log SHARED log.c)
target_include_directories(log PUBLIC include)
