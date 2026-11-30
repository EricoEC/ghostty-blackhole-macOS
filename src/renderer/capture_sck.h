// capture_sck.h  原版 capture_wgc.h 的 macOS 翻译：ScreenCaptureKit 桌面捕获。
//
// 与原版 WGC 设置对应：
//   捕获单个显示器                      -> SCContentFilter(display:)
//   WDA_EXCLUDEFROMCAPTURE（避免自捕获） -> 排除本进程的全部窗口
//   IsCursorCaptureEnabled = false      -> showsCursor = NO（系统光标始终在最上层，不会出现双光标）
//   Staging -> Map -> glTexSubImage2D   -> IOSurface 直接绑定为 GL 纹理（零拷贝）
#pragma once
#include <CoreGraphics/CoreGraphics.h>
#include <CoreVideo/CoreVideo.h>
#include <cstdio>
#include <string>

struct SCKCapture;

// pixelWidth/pixelHeight 是输出帧尺寸（像素），与渲染窗口的帧缓冲一致。
SCKCapture* SCK_Create(CGDirectDisplayID display, int pixelWidth, int pixelHeight,
                       CGColorSpaceRef colorSpace, FILE* debugLog, std::string* error);

// 取走最新的一帧完整画面；没有新帧时返回 nullptr。调用方负责 CVPixelBufferRelease。
CVPixelBufferRef SCK_TakeFrame(SCKCapture* capture);

// 捕获流被系统中止（权限撤销、显示器断开等）。
bool SCK_Failed(const SCKCapture* capture);

void SCK_Destroy(SCKCapture*& capture);
