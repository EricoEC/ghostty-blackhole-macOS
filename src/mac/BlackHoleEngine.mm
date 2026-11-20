#define GL_SILENCE_DEPRECATION

#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

#include "BlackHoleBridge.h"
#include "../desktop_transport.h"
#include "../fragment_shader_builder.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <exception>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

struct DiskPreset {
    float temp, incl, roll, inner, outer, opac, dopp, beam, gain, contr, wind, speed, expo, star;
};

static const DiskPreset DEFAULT_PRESETS[16] = {
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.90f, 0.60f, 2.5f, 2.2f, 1.6f, 7.0f, 5.0f, 1.40f, 0.0f},
    {4500, 1.52f, 0.10f, 2.2f, 7.0f, 0.85f, 0.35f, 2.0f, 1.4f, 0.5f, 7.0f, 5.0f, 1.20f, 0.0f},
    {3800, 0.55f,-0.30f, 2.2f, 6.0f, 0.45f, 0.90f, 3.5f, 1.6f, 0.4f, 3.0f, 2.5f, 1.10f, 0.0f},
    {6500, 0.30f, 0.00f, 3.0f,10.0f, 0.50f, 0.80f, 2.5f, 1.0f, 1.1f, 7.0f, 5.0f, 1.00f, 0.0f},
    {15000,1.30f, 0.35f, 3.0f,14.0f, 0.35f, 1.00f, 4.0f, 1.2f, 1.3f, 8.0f, 5.0f, 0.80f, 0.0f},
    {18000,1.05f, 0.55f, 3.0f,16.0f, 0.30f, 1.00f, 5.0f, 1.0f, 1.5f, 9.0f, 6.0f, 0.75f, 0.0f},
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.00f, 1.00f, 2.5f, 0.0f, 1.6f, 7.0f, 5.0f, 1.00f, 0.6f},
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.90f, 0.60f, 2.5f, 2.2f, 1.6f, 1.40f, 5.0f, 1.40f, 0.0f},
    {3200, 1.45f, 0.60f, 2.0f, 9.0f, 0.95f, 0.20f, 1.5f, 3.0f, 2.0f, 5.0f, 4.0f, 1.60f, 0.0f},
    {8000, 1.20f,-0.50f, 2.5f, 7.0f, 0.70f, 0.75f, 2.8f, 1.8f, 1.4f, 8.0f, 5.5f, 1.30f, 0.0f},
    {2500, 1.55f, 0.20f, 1.6f, 6.0f, 0.60f, 0.10f, 1.2f, 2.6f, 1.8f, 4.0f, 3.0f, 1.50f, 0.0f},
    {12000,0.80f, 0.45f, 2.8f,12.0f, 0.40f, 0.95f, 3.5f, 1.5f, 1.2f, 8.5f, 5.0f, 0.90f, 0.0f},
    {5000, 0.10f, 0.00f, 2.0f, 9.0f, 0.85f, 0.50f, 2.0f, 1.3f, 1.5f, 6.0f, 4.5f, 1.10f, 0.0f},
    {22000,1.40f, 0.70f, 3.5f,18.0f, 0.25f, 1.00f, 4.5f, 0.9f, 1.7f,10.0f, 6.5f, 0.70f, 0.0f},
    {4200, 1.48f, 0.15f, 1.9f, 7.5f, 0.80f, 0.45f, 2.2f, 2.0f, 0.8f, 6.5f, 4.8f, 1.25f, 0.0f},
    {9000, 0.45f,-0.15f, 2.6f,11.0f, 0.55f, 0.85f, 3.0f, 1.1f, 1.3f, 7.5f, 5.2f, 1.05f, 0.0f},
};

static const char* DEFAULT_PRESET_NAMES[16] = {
    "Inferno", "Gargantua", "M87* Donut", "Face-on Ember",
    "Quasar", "Blazar", "Pure Lens", "Inferno 2",
    "Crimson Vortex", "Azure Spiral", "Ruby Ring", "Ghost Halo",
    "Top-down Galaxy", "White Dwarf Beam", "Solar Forge", "Obsidian Eye"
};

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

@interface BlackHoleOverlay : NSWindow
@end

@implementation BlackHoleOverlay
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface ScreenCaptureHelper : NSObject <SCStreamOutput, SCStreamDelegate>
@property (nonatomic, strong) SCStream *stream; // Main queue only
@property (nonatomic, copy) void (^onFailure)(const char *);
@property (nonatomic, readonly) BOOL started;
- (void)startOnDisplay:(CGDirectDisplayID)displayID width:(int)width height:(int)height;
- (void)stop;
- (CVPixelBufferRef)copyNextFrame CF_RETURNS_RETAINED;
- (Clock::time_point)lastFrameTime;
@end

@implementation ScreenCaptureHelper {
    dispatch_queue_t _sampleQueue;
    BOOL _cancelled;
    BOOL _started;
    std::mutex _frameLock;
    CVPixelBufferRef _frame;
    Clock::time_point _lastFrame;
    bool _acceptFrames;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _sampleQueue = dispatch_queue_create("com.erico.blackhole.capture", DISPATCH_QUEUE_SERIAL);
        _acceptFrames = true;
    }
    return self;
}

- (BOOL)started { return _started; }

- (void)startOnDisplay:(CGDirectDisplayID)displayID width:(int)width height:(int)height {
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_cancelled) return;

            SCDisplay *display = nil;
            for (SCDisplay *candidate in content.displays) {
                if (candidate.displayID == displayID) {
                    display = candidate;
                    break;
                }
            }
            if (error || !display) {
                NSLog(@"[Capture] Cannot enumerate selected display: %@", error);
                if (self.onFailure) self.onFailure("无法捕获当前显示器。");
                return;
            }

            NSMutableArray<SCRunningApplication *> *excluded = [NSMutableArray array];
            for (SCRunningApplication *app in content.applications) {
                if (app.processID == NSProcessInfo.processInfo.processIdentifier) [excluded addObject:app];
            }
            if (excluded.count == 0) {
                if (self.onFailure) self.onFailure("无法排除黑洞窗口，已停止屏幕录制。");
                return;
            }
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                                                       excludingApplications:excluded exceptingWindows:@[]];
            SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
            config.showsCursor = NO;
            config.width = width;
            config.height = height;
            config.pixelFormat = kCVPixelFormatType_32BGRA;
            config.minimumFrameInterval = CMTimeMake(1, 30);
            config.queueDepth = 3;

            SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
            NSError *outputError = nil;
            if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen
                      sampleHandlerQueue:self->_sampleQueue error:&outputError]) {
                NSLog(@"[Capture] Cannot add output: %@", outputError);
                if (self.onFailure) self.onFailure("无法接收屏幕画面。");
                return;
            }
            self.stream = stream;
            [stream startCaptureWithCompletionHandler:^(NSError *startError) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_cancelled) {
                        // Stop again if an in-flight start completed after cancellation.
                        if (!startError) [stream stopCaptureWithCompletionHandler:nil];
                        return;
                    }
                    if (startError) {
                        NSLog(@"[Capture] Cannot start stream: %@", startError);
                        if (self.onFailure) self.onFailure("屏幕录制启动失败。请检查授权并重试。");
                        return;
                    }
                    self->_started = YES;
                });
            }];
        });
    }];
}

- (void)stop {
    _cancelled = YES;
    _started = NO;
    self.onFailure = nil;
    {
        std::lock_guard<std::mutex> lock(_frameLock);
        _acceptFrames = false;
        if (_frame) CVPixelBufferRelease(_frame);
        _frame = nullptr;
        _lastFrame = {};
    }
    SCStream *stream = self.stream;
    self.stream = nil;
    [stream stopCaptureWithCompletionHandler:nil];
    [stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:nil];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_cancelled || self.stream != stream) return;
        NSLog(@"[Capture] Stream interrupted: %@", error);
        if (self.onFailure) self.onFailure("屏幕录制已中断。");
    });
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSNumber *value = attachments.firstObject[SCStreamFrameInfoStatus];
    if (!value) return;
    auto status = static_cast<SCFrameStatus>(value.integerValue);

    std::lock_guard<std::mutex> lock(_frameLock);
    if (!_acceptFrames) return;
    if (status == SCFrameStatusIdle) {
        if (_lastFrame != Clock::time_point{}) _lastFrame = Clock::now();
        return;
    }
    if (status == SCFrameStatusBlank || status == SCFrameStatusSuspended || status == SCFrameStatusStopped) {
        if (_frame) CVPixelBufferRelease(_frame);
        _frame = nullptr;
        _lastFrame = {};
        return;
    }
    if (status != SCFrameStatusComplete) return;
    CVPixelBufferRef frame = CMSampleBufferGetImageBuffer(sample);
    if (!frame || CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_32BGRA) return;
    if (_frame) CVPixelBufferRelease(_frame);
    _frame = CVPixelBufferRetain(frame);
    _lastFrame = Clock::now();
}

- (CVPixelBufferRef)copyNextFrame {
    std::lock_guard<std::mutex> lock(_frameLock);
    CVPixelBufferRef frame = _frame;
    _frame = nullptr;
    return frame;
}

- (Clock::time_point)lastFrameTime {
    std::lock_guard<std::mutex> lock(_frameLock);
    return _lastFrame;
}
@end

namespace {
struct RenderSession {
    BlackHoleOverlay *window = nil;
    NSOpenGLContext *context = nil;
    ScreenCaptureHelper *capture = nil;
    dispatch_source_t watchdog = nil;
    int width = 0;
    int height = 0;
    Clock::time_point launched = Clock::now();
    Clock::time_point unavailableSince = {};
    Clock::time_point lastPermissionCheck = {};
    std::atomic<Clock::time_point> lastPresented{};
    std::atomic<bool> stop{false};
    std::mutex configLock;
    BlackHoleConfig config{};
    bool visible = false; // Main queue only
};

// Session ownership and window visibility belong to the AppKit main thread.
std::shared_ptr<RenderSession> g_session;
const char *g_error = nullptr;

void stopSession(const std::shared_ptr<RenderSession>& session, const char *error) {
    if (session->stop.exchange(true)) return;
    g_error = error;
    session->window.alphaValue = 0;
    [session->window orderOut:nil];
    dispatch_source_cancel(session->watchdog);
    session->watchdog = nil;
    [session->capture stop];
}

bool canPresent(const RenderSession& session, Clock::time_point now) {
    const auto captured = [session.capture lastFrameTime];
    const auto presented = session.lastPresented.load();
    return session.capture.started && captured != Clock::time_point{} && now - captured < 3s &&
           presented != Clock::time_point{} && now - presented < 2s;
}

void updateVisibility(const std::shared_ptr<RenderSession>& session, bool show) {
    if (session->visible == show) return;
    session->visible = show;
    session->window.alphaValue = show ? 1 : 0;
}

void checkSession(const std::shared_ptr<RenderSession>& session) {
    if (session->stop) return;
    const auto now = Clock::now();
    if (now - session->lastPermissionCheck >= 1s) {
        session->lastPermissionCheck = now;
        if (!CGPreflightScreenCaptureAccess()) {
            stopSession(session, "屏幕录制权限已关闭。");
            return;
        }
    }
    if (canPresent(*session, now)) {
        session->unavailableSince = {};
        updateVisibility(session, true);
        return;
    }
    updateVisibility(session, false);
    if (session->unavailableSince == Clock::time_point{}) session->unavailableSince = now;
    const bool hadFrame = session->lastPresented.load() != Clock::time_point{};
    const bool timedOut = hadFrame ? now - session->unavailableSince > 3s : now - session->launched > 12s;
    if (timedOut) stopSession(session, "屏幕画面或渲染超时，黑洞已停止。");
}

GLuint compileShader(GLenum type, const std::string& src) {
    GLuint s = glCreateShader(type);
    const char* c = src.c_str();
    glShaderSource(s, 1, &c, nullptr);
    glCompileShader(s);
    GLint ok = GL_FALSE;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char buf[2048] = {};
        glGetShaderInfoLog(s, sizeof(buf), nullptr, buf);
        fprintf(stderr, "[GL] Shader compile error: %s\n", buf);
        glDeleteShader(s);
        return 0;
    }
    return s;
}

GLuint linkProgram(GLuint vs, GLuint fs) {
    GLuint p = glCreateProgram();
    glAttachShader(p, vs);
    glAttachShader(p, fs);
    glLinkProgram(p);
    GLint ok = GL_FALSE;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    glDeleteShader(vs);
    glDeleteShader(fs);
    if (!ok) {
        char buf[2048] = {};
        glGetProgramInfoLog(p, sizeof(buf), nullptr, buf);
        fprintf(stderr, "[GL] Program link error: %s\n", buf);
        glDeleteProgram(p);
        return 0;
    }
    return p;
}

const char *prepareWindow(RenderSession& session, NSRect frame) {
    const NSOpenGLPixelFormatAttribute attributes[] = {
        NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion4_1Core,
        NSOpenGLPFAAccelerated, NSOpenGLPFADoubleBuffer,
        NSOpenGLPFAColorSize, 24, NSOpenGLPFAAlphaSize, 8, 0
    };
    NSOpenGLPixelFormat *format = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    session.context = format ? [[NSOpenGLContext alloc] initWithFormat:format shareContext:nil] : nil;
    CGLContextObj context = session.context.CGLContextObj;
    if (!context) {
        return "无法建立 OpenGL 图形上下文。";
    }

    session.window = [[BlackHoleOverlay alloc] initWithContentRect:frame
                                      styleMask:NSWindowStyleMaskBorderless
                                        backing:NSBackingStoreBuffered defer:NO];
    BlackHoleOverlay *window = session.window;
    window.releasedWhenClosed = NO;
    window.ignoresMouseEvents = YES;
    window.opaque = NO;
    window.hasShadow = NO;
    window.backgroundColor = NSColor.clearColor;
    window.alphaValue = 0;
    window.sharingType = NSWindowSharingNone;
    window.level = NSFloatingWindowLevel;
    window.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;

    // Attach and size the drawable on the main thread before giving the context
    // to the worker. The worker never calls AppKit or waits for the main queue.
    [window orderFront:nil];
    // NSOpenGLView can update its context during AppKit layout. A plain view
    // keeps those updates out of the worker's rendering lifetime.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [session.context setView:window.contentView];
#pragma clang diagnostic pop
    [session.context update];
    const GLint transparent = 0;
    const GLint backingSize[] = {session.width, session.height};
    if (CGLSetParameter(context, kCGLCPSurfaceOpacity, &transparent) != kCGLNoError ||
        CGLSetParameter(context, kCGLCPSurfaceBackingSize, backingSize) != kCGLNoError ||
        CGLEnable(context, kCGLCESurfaceBackingSize) != kCGLNoError) {
        [session.context clearDrawable];
        [window close];
        return "无法配置透明黑洞窗口。";
    }
    return nullptr;
}

bool uploadFrame(GLuint texture, CVPixelBufferRef frame, int expectedWidth, int expectedHeight, bool allocated) {
    if (CVPixelBufferGetWidth(frame) != static_cast<size_t>(expectedWidth) ||
        CVPixelBufferGetHeight(frame) != static_cast<size_t>(expectedHeight)) return false;
    constexpr CVPixelBufferLockFlags flags = kCVPixelBufferLock_ReadOnly;
    if (CVPixelBufferLockBaseAddress(frame, flags) != kCVReturnSuccess) return false;
    const void *data = CVPixelBufferGetBaseAddress(frame);
    size_t stride = CVPixelBufferGetBytesPerRow(frame);
    const bool valid = data && stride % 4 == 0 && stride >= static_cast<size_t>(expectedWidth) * 4;
    if (valid) {
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, texture);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, static_cast<GLint>(stride / 4));
        if (allocated) {
            glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, expectedWidth, expectedHeight,
                            GL_BGRA, GL_UNSIGNED_BYTE, data);
        } else {
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, expectedWidth, expectedHeight, 0,
                         GL_BGRA, GL_UNSIGNED_BYTE, data);
        }
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    }
    CVPixelBufferUnlockBaseAddress(frame, flags);
    return valid && glGetError() == GL_NO_ERROR;
}

bool addOverlayMask(std::string& source) {
    // Keep unmodified desktop pixels live outside the effect. The full-screen
    // idle mode and the float parameter pass for desktop transport use raw output.
    const std::string entry = "void mainImage(";
    const std::string radius = "float rh = HOLE_RADIUS * sz;";
    const std::string swallow = "        fragColor = vec4(consumptionRender(uv, center, rh, L), 1.0);";
    const std::string output = "mainImage(c, fc); fragColor=c; }";
    const auto entryAt = source.find(entry);
    if (entryAt == std::string::npos || source.find(radius) == std::string::npos ||
        source.find(swallow) == std::string::npos || source.find(output) == std::string::npos) return false;
    source.insert(entryAt, R"GLSL(
uniform int uMacDesktopPet = 0;
float macOverlayAlpha = 1.0;
float macEffectMask(vec2 uv, vec2 center, float aspect, float radius) {
    float extent = clamp(radius, 0.045, 0.25);
    float distance = length((uv - center) * vec2(aspect, 1.0));
    return 1.0 - smoothstep(extent, extent * 1.85, distance);
}
)GLSL");
    source.insert(source.find(radius) + radius.size(),
                  "\n    if (uMacDesktopPet != 0 && uLightingEffect == 0) {"
                  " macOverlayAlpha = macEffectMask(uv, center, aspect, rh);"
                  " if (macOverlayAlpha <= 0.0) { fragColor=vec4(0.0); return; } }\n");
    source.insert(source.find(swallow),
                  "        if (uMacDesktopPet != 0) {"
                  " macOverlayAlpha = macEffectMask(uv, center, aspect, rh);"
                  " if (macOverlayAlpha <= 0.0) { fragColor=vec4(0.0); return; } }\n");
    source.replace(source.find(output), output.size(),
                   "mainImage(c, fc);"
                   " if (uMacDesktopPet != 0 && uTransportPass == 0)"
                   " c = vec4(clamp(c.rgb, 0.0, 1.0) * macOverlayAlpha, macOverlayAlpha);"
                   " fragColor=c; }");
    return true;
}

const char *renderFrames(RenderSession& session, CGLContextObj context) {
    const int fbW = session.width;
    const int fbH = session.height;
    std::string fragSource;
    bool consumptionAvail = false;
    if (!BuildFragmentShader(fragSource, stderr, consumptionAvail, true) ||
        !consumptionAvail || !addOverlayMask(fragSource)) {
        return "无法加载黑洞着色器。";
    }

    const char* vertSource = R"GLSL(#version 330 core
layout(location = 0) in vec2 aPos;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)GLSL";

    GLuint vs = compileShader(GL_VERTEX_SHADER, vertSource);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, fragSource);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return "黑洞着色器编译失败。";
    }
    GLuint mainProgram = linkProgram(vs, fs);
    if (!mainProgram) return "黑洞着色器链接失败。";

    const float quad[] = {-1, -1, 3, -1, -1, 3};
    GLuint vao = 0, vbo = 0;
    glGenVertexArrays(1, &vao);
    glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), nullptr);
    glEnableVertexAttribArray(0);

    GLuint desktopTex = 0;
    glGenTextures(1, &desktopTex);
    glBindTexture(GL_TEXTURE_2D, desktopTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    DesktopTransport* transport = nullptr;
    bool desktopReady = false;
    const char *error = nullptr;

    GLint locRes = glGetUniformLocation(mainProgram, "iResolution");
    GLint locTime = glGetUniformLocation(mainProgram, "iTime");
    GLint locCh0 = glGetUniformLocation(mainProgram, "iChannel0");
    GLint locLightingEffect = glGetUniformLocation(mainProgram, "uLightingEffect");
    GLint locHoleRadius = glGetUniformLocation(mainProgram, "uHoleRadius");
    GLint locDiskGain = glGetUniformLocation(mainProgram, "uDiskGain");
    GLint locDiskTemp = glGetUniformLocation(mainProgram, "uDiskTemp");
    GLint locExposure = glGetUniformLocation(mainProgram, "uExposure");
    GLint locSpeed = glGetUniformLocation(mainProgram, "uSpeed");
    GLint locStarGain = glGetUniformLocation(mainProgram, "uStarGain");
    GLint locDiskIncl = glGetUniformLocation(mainProgram, "uDiskIncl");
    GLint locMovement = glGetUniformLocation(mainProgram, "uMovementTime");
    GLint locConsumeTime = glGetUniformLocation(mainProgram, "uConsumeTime");
    GLint locPet = glGetUniformLocation(mainProgram, "uMacDesktopPet");
    GLint locTransportReady = glGetUniformLocation(mainProgram, "uTransportReady");
    GLint locTransportPhaseReady = glGetUniformLocation(mainProgram, "uTransportPhaseReady");
    GLint locFormulaEnabled = glGetUniformLocation(mainProgram, "uConsumptionFormulaEnabled");
    GLint locPresetCount = glGetUniformLocation(mainProgram, "uPresetCount");
    GLint locPresetTemp = glGetUniformLocation(mainProgram, "uPresetTemp");
    GLint locPresetIncl = glGetUniformLocation(mainProgram, "uPresetIncl");
    GLint locPresetRoll = glGetUniformLocation(mainProgram, "uPresetRoll");
    GLint locPresetInner = glGetUniformLocation(mainProgram, "uPresetInner");
    GLint locPresetOuter = glGetUniformLocation(mainProgram, "uPresetOuter");
    GLint locPresetOpac = glGetUniformLocation(mainProgram, "uPresetOpac");
    GLint locPresetDopp = glGetUniformLocation(mainProgram, "uPresetDopp");
    GLint locPresetBeam = glGetUniformLocation(mainProgram, "uPresetBeam");
    GLint locPresetGain = glGetUniformLocation(mainProgram, "uPresetGain");
    GLint locPresetContr = glGetUniformLocation(mainProgram, "uPresetContr");
    GLint locPresetWind = glGetUniformLocation(mainProgram, "uPresetWind");
    GLint locPresetSpd = glGetUniformLocation(mainProgram, "uPresetSpd");
    GLint locPresetExpo = glGetUniformLocation(mainProgram, "uPresetExpo");
    GLint locPresetStar = glGetUniformLocation(mainProgram, "uPresetStar");

    auto startTime = Clock::now();
    auto previousFrame = startTime;
    while (!session.stop) {
        BlackHoleConfig cfg;
        {
            std::lock_guard<std::mutex> lock(session.configLock);
            cfg = session.config;
        }
        if (CVPixelBufferRef frame = [session.capture copyNextFrame]) {
            desktopReady = uploadFrame(desktopTex, frame, fbW, fbH, desktopReady);
            CVPixelBufferRelease(frame);
            if (!desktopReady) {
                error = "无法上传屏幕画面。";
                break;
            }
        }
        const auto now = Clock::now();
        const auto captured = [session.capture lastFrameTime];
        if (!desktopReady || captured == Clock::time_point{} || now - captured >= 3s) {
            std::this_thread::sleep_for(16ms);
            continue;
        }

        const bool swallow = cfg.effect == 1;
        if (swallow && !transport) {
            transport = DesktopTransport_Create(fbW, fbH, stderr);
            if (!transport) {
                error = "持续吞噬渲染器初始化失败。";
                break;
            }
        } else if (!swallow && transport) {
            DesktopTransport_Destroy(transport);
        }

        const float t = std::chrono::duration<float>(now - startTime).count();
        const double elapsed = std::chrono::duration<double>(now - previousFrame).count();
        previousFrame = now;

        glUseProgram(mainProgram);
        glUniform3f(locRes, static_cast<float>(fbW), static_cast<float>(fbH), 1.0f);
        glUniform1f(locTime, t);
        glUniform1f(locMovement, t);
        glUniform1f(locConsumeTime, t);
        glUniform1i(locPet, cfg.mode == 0);
        // This port has no formula lookup texture.
        glUniform1i(locFormulaEnabled, 0);
        glUniform1i(locTransportReady, 0);
        glUniform1i(locTransportPhaseReady, 0);
        if (locCh0 >= 0) {
            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_2D, desktopTex);
            glUniform1i(locCh0, 0);
        }
        if (locLightingEffect >= 0) {
            glUniform1i(locLightingEffect, cfg.effect == 1 ? 1 : 0);
        }

        int pIdx = (cfg.presetIndex >= 0 && cfg.presetIndex < 16) ? cfg.presetIndex : 0;
        const DiskPreset& p = DEFAULT_PRESETS[pIdx];

        if (locHoleRadius >= 0) glUniform1f(locHoleRadius, cfg.holeRadius > 0 ? cfg.holeRadius : -1.0f);
        if (locDiskGain >= 0) glUniform1f(locDiskGain, cfg.diskGain > 0 ? cfg.diskGain : p.gain);
        if (locDiskTemp >= 0) glUniform1f(locDiskTemp, cfg.diskTemp > 0 ? cfg.diskTemp : p.temp);
        if (locExposure >= 0) glUniform1f(locExposure, cfg.exposure > 0 ? cfg.exposure : p.expo);
        if (locSpeed >= 0) glUniform1f(locSpeed, cfg.speed > 0 ? cfg.speed : p.speed);
        if (locStarGain >= 0) glUniform1f(locStarGain, cfg.starGain >= 0 ? cfg.starGain : p.star);
        if (locDiskIncl >= 0) glUniform1f(locDiskIncl, cfg.diskIncl > 0 ? cfg.diskIncl : p.incl);

        if (locPresetCount >= 0) glUniform1i(locPresetCount, 1);
        if (locPresetTemp >= 0) glUniform1fv(locPresetTemp, 1, &p.temp);
        if (locPresetIncl >= 0) glUniform1fv(locPresetIncl, 1, &p.incl);
        if (locPresetRoll >= 0) glUniform1fv(locPresetRoll, 1, &p.roll);
        if (locPresetInner >= 0) glUniform1fv(locPresetInner, 1, &p.inner);
        if (locPresetOuter >= 0) glUniform1fv(locPresetOuter, 1, &p.outer);
        if (locPresetOpac >= 0) glUniform1fv(locPresetOpac, 1, &p.opac);
        if (locPresetDopp >= 0) glUniform1fv(locPresetDopp, 1, &p.dopp);
        if (locPresetBeam >= 0) glUniform1fv(locPresetBeam, 1, &p.beam);
        if (locPresetGain >= 0) glUniform1fv(locPresetGain, 1, &p.gain);
        if (locPresetContr >= 0) glUniform1fv(locPresetContr, 1, &p.contr);
        if (locPresetWind >= 0) glUniform1fv(locPresetWind, 1, &p.wind);
        if (locPresetSpd >= 0) glUniform1fv(locPresetSpd, 1, &p.speed);
        if (locPresetExpo >= 0) glUniform1fv(locPresetExpo, 1, &p.expo);
        if (locPresetStar >= 0) glUniform1fv(locPresetStar, 1, &p.star);

        if (transport && !DesktopTransport_Render(transport, mainProgram, desktopTex, fbW, fbH, elapsed)) {
            error = "持续吞噬渲染失败。";
            break;
        }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, fbW, fbH);
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        const GLenum drawError = glGetError();
        const CGLError swapError = drawError == GL_NO_ERROR ? CGLFlushDrawable(context) : kCGLNoError;
        if (drawError != GL_NO_ERROR || swapError != kCGLNoError) {
            fprintf(stderr, "[GL] Present failed (GL=0x%x, CGL=%d)\n", drawError, swapError);
            error = "黑洞窗口无法显示渲染画面。";
            break;
        }
        session.lastPresented.store(Clock::now());

        const int targetFps = std::clamp(cfg.fpsLimit, 15, 60);
        std::this_thread::sleep_until(now + std::chrono::microseconds(1000000 / targetFps));
    }

    if (transport) DesktopTransport_Destroy(transport);
    glDeleteTextures(1, &desktopTex);
    glDeleteBuffers(1, &vbo);
    glDeleteVertexArrays(1, &vao);
    glDeleteProgram(mainProgram);
    return error;
}

void renderLoop(const std::shared_ptr<RenderSession>& session, CGLContextObj context) {
    @autoreleasepool {
        const char *error = "无法启动 OpenGL 渲染器。";
        if (CGLSetCurrentContext(context) == kCGLNoError) {
            try {
                error = renderFrames(*session, context);
            } catch (const std::exception& exception) {
                fprintf(stderr, "[GL] %s\n", exception.what());
                error = "黑洞渲染器异常退出。";
            }
            CGLSetCurrentContext(nullptr);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            stopSession(session, error);
            [session->context clearDrawable];
            [session->window close];
            g_session.reset();
        });
    }
}
} // namespace

extern "C" {

void BlackHole_GetDefaultConfig(BlackHoleConfig* cfg) {
    if (!cfg) return;
    cfg->mode = 0;
    cfg->effect = 0;
    cfg->presetIndex = 1;
    cfg->holeRadius = -1.0f;
    cfg->diskGain = -1.0f;
    cfg->diskTemp = -1.0f;
    cfg->exposure = -1.0f;
    cfg->speed = -1.0f;
    cfg->starGain = -1.0f;
    cfg->diskIncl = -1.0f;
    cfg->fpsLimit = 30;
    cfg->followMouse = false;
    cfg->enableRipple = false;
    cfg->idleSec = 180;
    cfg->exitOnActivity = true;
}

bool BlackHole_Start(const BlackHoleConfig* cfg) {
    if (g_session) return !g_session->stop;
    g_error = nullptr;
    if (!BlackHole_HasScreenPermission()) {
        g_error = "请先允许屏幕录制，再开启黑洞。";
        return false;
    }

    const CGDirectDisplayID displayID = CGMainDisplayID();
    NSScreen *screen = nil;
    for (NSScreen *candidate in NSScreen.screens) {
        if ([candidate.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == displayID) {
            screen = candidate;
            break;
        }
    }
    if (!screen || NSIsEmptyRect(screen.frame)) {
        g_error = "未找到主显示器。";
        return false;
    }

    auto session = std::make_shared<RenderSession>();
    if (cfg) session->config = *cfg;
    else BlackHole_GetDefaultConfig(&session->config);
    // Bound shader and capture cost even on Retina and very large displays.
    const NSRect frame = screen.frame;
    const double scale = std::min({1.0, 1920.0 / frame.size.width, 1080.0 / frame.size.height});
    session->width = std::max(1, static_cast<int>(std::lround(frame.size.width * scale)));
    session->height = std::max(1, static_cast<int>(std::lround(frame.size.height * scale)));

    if (const char *error = prepareWindow(*session, frame)) {
        g_error = error;
        return false;
    }
    CGLContextObj context = session->context.CGLContextObj;

    g_session = session;
    session->capture = [[ScreenCaptureHelper alloc] init];
    std::weak_ptr<RenderSession> weakSession = session;
    session->capture.onFailure = ^(const char *error) {
        if (auto captureSession = weakSession.lock()) stopSession(captureSession, error);
    };
    session->watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(session->watchdog, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(session->watchdog, ^{
        if (auto activeSession = weakSession.lock()) checkSession(activeSession);
    });
    dispatch_resume(session->watchdog);

    // A regular window or the status item may have no on-screen window when
    // idle starts. Order the alpha-zero overlay before enumerating shareable apps.
    [session->capture startOnDisplay:displayID width:session->width height:session->height];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        renderLoop(session, context);
    });
    return true;
}

void BlackHole_UpdateConfig(const BlackHoleConfig* cfg) {
    if (!cfg || !g_session || g_session->stop) return;
    std::lock_guard<std::mutex> lock(g_session->configLock);
    g_session->config = *cfg;
}

void BlackHole_Stop(void) {
    if (g_session) stopSession(g_session, nullptr);
    g_error = nullptr;
}

BlackHoleState BlackHole_GetState(void) {
    if (!g_session) return BlackHoleStateStopped;
    if (g_session->stop) return BlackHoleStateStopping;
    return canPresent(*g_session, Clock::now()) ? BlackHoleStateRunning : BlackHoleStateStarting;
}

const char* BlackHole_GetError(void) { return g_error; }

double BlackHole_GetIdleSeconds(void) {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
}

bool BlackHole_HasScreenPermission(void) {
    if (@available(macOS 10.15, *)) {
        return CGPreflightScreenCaptureAccess();
    }
    return true;
}

bool BlackHole_RequestScreenPermission(void) {
    if (@available(macOS 10.15, *)) {
        return CGRequestScreenCaptureAccess();
    }
    return true;
}

const char* BlackHole_GetPresetName(int index) {
    if (index >= 0 && index < 16) {
        return DEFAULT_PRESET_NAMES[index];
    }
    return "Custom";
}

}
