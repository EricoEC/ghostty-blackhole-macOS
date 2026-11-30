// macOS 兼容层：原版 bloom / desktop transport 通过它按名字取 GL 函数。
// macOS 的 OpenGL.framework 直接导出这些符号，实现见 renderer/mac_gl.mm。
#pragma once
#include <GL/gl.h>

void* Win32GL_GetProcAddress(const char* name);
