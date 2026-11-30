// mac_gl.h  原版 win32_gl.h 的 macOS 翻译：全屏无边框桌面特效窗口 + OpenGL 上下文。
//
// 与原版窗口属性一一对应：
//   WS_EX_TOPMOST        -> NSScreenSaverWindowLevel（盖过菜单栏与 Dock）
//   WS_EX_TRANSPARENT    -> ignoresMouseEvents（鼠标穿透）
//   WS_EX_NOACTIVATE     -> 窗口永不成为 key/main
//   WS_EX_TOOLWINDOW     -> 不进 ⌘Tab、出现在所有空间、不参与 Mission Control
//   WDA_EXCLUDEFROMCAPTURE -> sharingType = None（自身捕获另由 ScreenCaptureKit 过滤排除）
//
// 坐标约定：所有“全局坐标”都换算成与 Windows 相同的左上角原点（单位：点），
// 这样原版里 GetCursorPos / 鼠标钩子的换算公式可以逐字保留。
#pragma once
#ifndef __OBJC__
#error "mac_gl.h is Objective-C++ only"
#endif

#import <Cocoa/Cocoa.h>
#include <GL/gl.h>

struct MacGL {
    NSWindow* window = nil;
    NSView* view = nil;
    NSOpenGLContext* context = nil;
    int    width  = 0;     // 帧缓冲宽（像素）
    int    height = 0;     // 帧缓冲高（像素）
    double targetX = 0;    // 窗口左上角，全局左上原点坐标（点）
    double targetY = 0;
    double pointWidth = 0; // 窗口尺寸（点）
    double pointHeight = 0;
    bool   active = false;
};

// 创建窗口（隐藏状态）与 OpenGL 4.1 Core 上下文。frame 为 AppKit 全局坐标（左下原点）。
bool MacGL_Init(MacGL& gl, NSScreen* screen, NSRect frame);

void MacGL_SwapBuffers(MacGL& gl);
void MacGL_GetFramebufferSize(MacGL& gl, int* w, int* h);
double MacGL_GetTime();
bool MacGL_SetSwapInterval(MacGL& gl, int interval);
void MacGL_Shutdown(MacGL& gl);

// 处理事件；收到 SIGTERM/SIGINT、锁屏、父进程退出或显示器变化时返回 false。
bool MacGL_PollEvents(MacGL& gl);
// 仅处理事件，不做关闭检测（退出动画期间使用）。
void MacGL_DrainMessages(MacGL& gl);
// 返回并清除 Ctrl+Option+R 热键事件（对应原版 Ctrl+Alt+R）。
bool MacGL_TakeRecordingHotkey(MacGL& gl);
bool MacGL_RegisterRecordingHotkey(MacGL& gl);
void MacGL_UnregisterRecordingHotkey();

void MacGL_Show(MacGL& gl);
void MacGL_Hide(MacGL& gl);
bool MacGL_IsVisible(const MacGL& gl);
void MacGL_SetCaptureExcluded(MacGL& gl, bool excluded);

// GetCursorPos 的等价物：全局左上原点坐标（点）。
bool MacGL_GetCursorPos(double* x, double* y);
// 把 AppKit 全局点（左下原点）换算为左上原点。
NSPoint MacGL_ToTopLeft(NSPoint appKitPoint);

// 一屏一黑洞子进程：父进程退出时随之退出（对应原版 Job Object 的 KILL_ON_JOB_CLOSE）。
void MacGL_WatchParent(pid_t parent);
