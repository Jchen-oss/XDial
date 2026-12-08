cmake_minimum_required(VERSION 3.5.0)
project(xdialbridge)
set(CMAKE_CXX_STANDARD 17)
add_library(xdialbridge SHARED napi_init.cpp)
# libxdialcore.so (Go core) and liblog.so ship prebuilt in entry/libs/arm64-v8a and are dlopen'd.
target_link_libraries(xdialbridge PUBLIC libace_napi.z.so libhilog_ndk.z.so libnet_connection.so)
