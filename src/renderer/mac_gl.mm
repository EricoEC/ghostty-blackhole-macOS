// mac_gl.mm  原版 win32_gl.cpp 的 macOS 翻译：全屏桌面特效窗口 + OpenGL 4.1 Core 上下文
#import "mac_gl.h"
#import <Carbon/Carbon.h>
#include <OpenGL/OpenGL.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <csignal>
#include <cstdio>
#include <unistd.h>

// ---- 窗口状态（对应原版 Win32GLState）----
namespace {
struct MacGLState {
    bool shouldClose = false;
    bool recordingHotkeyPressed = false;
    CGDirectDisplayID display = 0;
    NSRect screenFrame = NSZeroRect;
    CGFloat scale = 1;
    pid_t parent = 0;
};
MacGLState g_state;
volatile sig_atomic_t g_terminate = 0;
EventHotKeyRef g_hotKey = nullptr;
EventHandlerRef g_hotKeyHandler = nullptr;
NSMutableArray* g_observers = nil;

void onTerminateSignal(int) { g_terminate = 1; }

// 原版 WM_CLOSE / Esc 都只是置 shouldClose，由主循环播放湮灭动画后退出；
// SIGTERM 就是 macOS 上 QProcess::terminate() 的等价物。
void installSignalHandlers() {
    struct sigaction action = {};
    action.sa_handler = onTerminateSignal;
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, nullptr);
    sigaction(SIGINT, &action, nullptr);
    sigaction(SIGHUP, &action, nullptr);
    signal(SIGPIPE, SIG_IGN);
}

OSStatus onHotKey(EventHandlerCallRef, EventRef event, void*) {
    EventHotKeyID hotKeyID = {};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr,
                          sizeof(hotKeyID), nullptr, &hotKeyID) == noErr
        && hotKeyID.signature == 'BHRC') {
        g_state.recordingHotkeyPressed = true;
        return noErr;
    }
    return eventNotHandledErr;
}

NSScreen* screenForDisplay(CGDirectDisplayID display) {
    for (NSScreen* screen in NSScreen.screens) {
        NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
        if (number && number.unsignedIntValue == display) return screen;
    }
    return nil;
}
} // namespace

// 永不抢焦点（WS_EX_NOACTIVATE），也不被系统挤回可见区域（要盖住菜单栏）。
@interface BHOverlayWindow : NSWindow
@end
@implementation BHOverlayWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen*)screen { return frameRect; }
@end

// WM_NCHITTEST -> HTTRANSPARENT
@interface BHOverlayView : NSView
@end
@implementation BHOverlayView
- (BOOL)isOpaque { return NO; }
- (NSView*)hitTest:(NSPoint)point { return nil; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return NO; }
@end

void* Win32GL_GetProcAddress(const char* name) {
    return dlsym(RTLD_DEFAULT, name);
}

NSPoint MacGL_ToTopLeft(NSPoint p) {
    NSScreen* primary = NSScreen.screens.firstObject;
    const CGFloat top = primary ? NSMaxY(primary.frame) : 0;
    return NSMakePoint(p.x, top - p.y);
}

bool MacGL_GetCursorPos(double* x, double* y) {
    const NSPoint p = MacGL_ToTopLeft(NSEvent.mouseLocation);
    *x = p.x;
    *y = p.y;
    return true;
}

double MacGL_GetTime() {
    static mach_timebase_info_data_t timebase = [] {
        mach_timebase_info_data_t info = {};
        mach_timebase_info(&info);
        return info;
    }();
    return static_cast<double>(mach_absolute_time()) * timebase.numer / timebase.denom / 1e9;
}

bool MacGL_Init(MacGL& gl, NSScreen* screen, NSRect frame) {
    gl.active = false;
    installSignalHandlers();

    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [NSApp finishLaunching];

    NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
    g_state.display = number ? number.unsignedIntValue : CGMainDisplayID();
    g_state.screenFrame = screen.frame;
    g_state.scale = screen.backingScaleFactor;

    BHOverlayWindow* window = [[BHOverlayWindow alloc] initWithContentRect:frame
                                                                 styleMask:NSWindowStyleMaskBorderless
                                                                   backing:NSBackingStoreBuffered
                                                                     defer:NO];
    if (!window) {
        fprintf(stderr, "[MacGL] window creation failed\n");
        return false;
    }
    window.releasedWhenClosed = NO;
    window.level = NSScreenSaverWindowLevel;
    // 不声明不透明：着色器逐像素输出 alpha=1，画面本身完全不透明；
    // 但若窗口被标记为不透明，系统会把下面的应用判定为“被遮挡”而降频绘制，
    // 捕获到的桌面就会卡住。
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    window.hasShadow = NO;
    window.ignoresMouseEvents = YES;
    window.animationBehavior = NSWindowAnimationBehaviorNone;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                              | NSWindowCollectionBehaviorStationary
                              | NSWindowCollectionBehaviorFullScreenAuxiliary
                              | NSWindowCollectionBehaviorIgnoresCycle;
    // 采样到的桌面像素与输出使用同一色彩空间，桌面区域才能原样回写。
    if (screen.colorSpace) window.colorSpace = screen.colorSpace;
    [window setFrame:frame display:NO];

    BHOverlayView* view = [[BHOverlayView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    view.wantsBestResolutionOpenGLSurface = YES;
    window.contentView = view;

    NSOpenGLPixelFormatAttribute attributes[] = {
        NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion4_1Core,
        NSOpenGLPFADoubleBuffer,
        NSOpenGLPFAColorSize, 24,
        NSOpenGLPFAAlphaSize, 8,
        NSOpenGLPFADepthSize, 24,
        NSOpenGLPFAStencilSize, 8,
        NSOpenGLPFAAccelerated,
        NSOpenGLPFAAllowOfflineRenderers,
        0
    };
    NSOpenGLPixelFormat* format = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    if (!format) {
        fprintf(stderr, "[MacGL] OpenGL 4.1 Core pixel format unavailable\n");
        return false;
    }
    NSOpenGLContext* context = [[NSOpenGLContext alloc] initWithFormat:format shareContext:nil];
    if (!context) {
        fprintf(stderr, "[MacGL] OpenGL context creation failed\n");
        return false;
    }
    GLint surfaceOpacity = 0;
    [context setValues:&surfaceOpacity forParameter:NSOpenGLContextParameterSurfaceOpacity];

    // 原版先把窗口放在屏幕外完成初始化；这里用 alpha=0 的已上屏窗口，
    // 保证 GL 可绘制表面已经存在，同时用户看不到任何初始化闪烁。
    window.alphaValue = 0.0;
    [window orderFrontRegardless];
    context.view = view;
    [context makeCurrentContext];
    [context update];

    const NSRect backing = [view convertRectToBacking:view.bounds];
    gl.window = window;
    gl.view = view;
    gl.context = context;
    gl.width = static_cast<int>(backing.size.width);
    gl.height = static_cast<int>(backing.size.height);
    const NSPoint topLeft = MacGL_ToTopLeft(NSMakePoint(NSMinX(frame), NSMaxY(frame)));
    gl.targetX = topLeft.x;
    gl.targetY = topLeft.y;
    gl.pointWidth = frame.size.width;
    gl.pointHeight = frame.size.height;
    MacGL_SetCaptureExcluded(gl, true);

    // 锁屏时主动退出（原版 WM_WTSSESSION_CHANGE / WTS_SESSION_LOCK）。
    g_observers = [NSMutableArray array];
    [g_observers addObject:[[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:@"com.apple.screenIsLocked" object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification*) { g_state.shouldClose = true; }]];
    [g_observers addObject:[NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceSessionDidResignActiveNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification*) { g_state.shouldClose = true; }]];
    // 分辨率、缩放或显示器拔插后窗口与捕获尺寸失配：退出，由菜单栏 App 重新拉起。
    [g_observers addObject:[NSNotificationCenter.defaultCenter
        addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification*) {
        NSScreen* current = screenForDisplay(g_state.display);
        if (!current || !NSEqualRects(current.frame, g_state.screenFrame)
            || current.backingScaleFactor != g_state.scale) {
            fprintf(stderr, "[MacGL] display geometry changed, closing renderer\n");
            g_state.shouldClose = true;
        }
    }]];

    gl.active = true;
    fprintf(stderr, "[MacGL] Window ready: %dx%d px (%.0fx%.0f pt @%.1fx)\n",
            gl.width, gl.height, frame.size.width, frame.size.height, screen.backingScaleFactor);
    return true;
}

void MacGL_SwapBuffers(MacGL& gl) {
    if (gl.active && gl.context) [gl.context flushBuffer];
}

void MacGL_GetFramebufferSize(MacGL& gl, int* w, int* h) {
    *w = gl.width;
    *h = gl.height;
}

bool MacGL_SetSwapInterval(MacGL& gl, int interval) {
    if (!gl.context) return false;
    GLint value = interval;
    [gl.context setValues:&value forParameter:NSOpenGLContextParameterSwapInterval];
    return true;
}

static void pumpEvents() {
    @autoreleasepool {
        for (;;) {
            NSEvent* event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                untilDate:[NSDate distantPast]
                                                   inMode:NSDefaultRunLoopMode
                                                  dequeue:YES];
            if (!event) break;
            [NSApp sendEvent:event];
        }
        // 主队列上的通知回调与全局鼠标监听也在这里得到处理。
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
    }
}

bool MacGL_PollEvents(MacGL& gl) {
    if (!gl.active) return false;
    pumpEvents();
    if (g_terminate) g_state.shouldClose = true;
    if (g_state.parent > 0 && getppid() != g_state.parent) g_state.shouldClose = true;
    if (g_state.shouldClose) {
        gl.active = false;
        return false;
    }
    return gl.active;
}

void MacGL_DrainMessages(MacGL&) {
    pumpEvents();
}

bool MacGL_RegisterRecordingHotkey(MacGL&) {
    if (g_hotKey) return true;
    EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
    if (InstallEventHandler(GetApplicationEventTarget(), NewEventHandlerUPP(onHotKey), 1, &spec,
                            nullptr, &g_hotKeyHandler) != noErr) {
        return false;
    }
    const EventHotKeyID hotKeyID = {'BHRC', 1};
    if (RegisterEventHotKey(kVK_ANSI_R, controlKey | optionKey, hotKeyID,
                            GetApplicationEventTarget(), 0, &g_hotKey) != noErr) {
        RemoveEventHandler(g_hotKeyHandler);
        g_hotKeyHandler = nullptr;
        g_hotKey = nullptr;
        return false;
    }
    return true;
}

void MacGL_UnregisterRecordingHotkey() {
    if (g_hotKey) UnregisterEventHotKey(g_hotKey);
    if (g_hotKeyHandler) RemoveEventHandler(g_hotKeyHandler);
    g_hotKey = nullptr;
    g_hotKeyHandler = nullptr;
}

bool MacGL_TakeRecordingHotkey(MacGL&) {
    if (!g_state.recordingHotkeyPressed) return false;
    g_state.recordingHotkeyPressed = false;
    return true;
}

void MacGL_Show(MacGL& gl) {
    if (!gl.active || !gl.window) return;
    [gl.window orderFrontRegardless];
    gl.window.alphaValue = 1.0;
    [gl.context update];
    fprintf(stderr, "[MacGL] Window shown at (%.0f,%.0f)\n", gl.targetX, gl.targetY);
}

// 只把窗口设为完全透明而不移出屏幕：GL 可绘制表面保持有效，再次显示无需重建；
// 透明窗口不参与合成，也不接收鼠标。
void MacGL_Hide(MacGL& gl) {
    if (!gl.window) return;
    gl.window.alphaValue = 0.0;
}

bool MacGL_IsVisible(const MacGL& gl) {
    return gl.window && gl.window.isVisible && gl.window.alphaValue > 0.0;
}

void MacGL_SetCaptureExcluded(MacGL& gl, bool excluded) {
    if (!gl.window) return;
    gl.window.sharingType = excluded ? NSWindowSharingNone : NSWindowSharingReadOnly;
}

void MacGL_WatchParent(pid_t parent) {
    g_state.parent = parent;
}

void MacGL_Shutdown(MacGL& gl) {
    MacGL_UnregisterRecordingHotkey();
    for (id observer in g_observers) {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:observer];
        [[NSDistributedNotificationCenter defaultCenter] removeObserver:observer];
    }
    g_observers = nil;
    if (gl.context) {
        [NSOpenGLContext clearCurrentContext];
        [gl.context clearDrawable];
    }
    if (gl.window) [gl.window close];
    gl.context = nil;
    gl.view = nil;
    gl.window = nil;
    gl.active = false;
}
