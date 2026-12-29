// macOS 兼容层：原版头文件只用到少量 Win32 类型名，这里只提供这些名字，
// 让原版源码不改一行即可编译。不要在这里加入任何行为。
#pragma once
#include <cstdint>

typedef uint32_t DWORD;
typedef void* HANDLE;
#ifndef WAIT_OBJECT_0
#define WAIT_OBJECT_0 0u
#endif
#ifndef APIENTRY
#define APIENTRY
#endif
#ifndef WINAPI
#define WINAPI
#endif
