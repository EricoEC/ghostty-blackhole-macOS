#define GL_SILENCE_DEPRECATION
#define GLFW_INCLUDE_NONE

#include <GLFW/glfw3.h>
#define GLFW_EXPOSE_NATIVE_COCOA
#include <GLFW/glfw3native.h>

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

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

// -------------------------------------------------------------
// 预设数据
// -------------------------------------------------------------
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

// -------------------------------------------------------------
// ScreenCaptureKit Delegate 捕获流
// -------------------------------------------------------------
@interface ScreenCaptureHelper : NSObject <SCStreamOutput, SCStreamDelegate>
@property (nonatomic, strong) SCStream *stream;
@property (nonatomic, assign) BOOL isStreaming;
- (void)startWithWindow:(NSWindow *)excludeWindow width:(int)w height:(int)h;
- (void)stop;
- (bool)getLatestFrameWidth:(int*)outW height:(int*)outH data:(std::vector<uint8_t>&)outData;
@end

@implementation ScreenCaptureHelper {
    std::mutex _frameLock;
    std::vector<uint8_t> _latestBuffer;
    int _frameWidth;
    int _frameHeight;
    bool _hasNewFrame;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _isStreaming = false;
        _frameWidth = 0;
        _frameHeight = 0;
        _hasNewFrame = false;
    }
    return self;
}

- (void)startWithWindow:(NSWindow *)excludeWindow width:(int)w height:(int)h {
    if (@available(macOS 12.3, *)) {
        [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *error) {
            if (error || !content || content.displays.count == 0) {
                NSLog(@"[ScreenCaptureKit] getShareableContent failed: %@", error);
                return;
            }
            SCDisplay *mainDisplay = content.displays.firstObject;
            for (SCDisplay *d in content.displays) {
                if (d.displayID == CGMainDisplayID()) {
                    mainDisplay = d;
                    break;
                }
            }

            SCContentFilter *filter;
            if (excludeWindow) {
                filter = [[SCContentFilter alloc] initWithDisplay:mainDisplay excludingApplications:@[] exceptingWindows:@[]];
            } else {
                filter = [[SCContentFilter alloc] initWithDisplay:mainDisplay excludingWindows:@[]];
            }

            SCStreamConfiguration *cfg = [[SCStreamConfiguration alloc] init];
            cfg.showsCursor = NO;
            cfg.capturesAudio = NO;
            cfg.width = w > 0 ? w : mainDisplay.width;
            cfg.height = h > 0 ? h : mainDisplay.height;
            cfg.pixelFormat = kCVPixelFormatType_32BGRA;
            cfg.minimumFrameInterval = CMTimeMake(1, 30); // 30 fps
            cfg.queueDepth = 3;

            NSError *streamError = nil;
            self.stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
            [self.stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0) error:&streamError];
            if (streamError) {
                NSLog(@"[ScreenCaptureKit] addStreamOutput error: %@", streamError);
                return;
            }

            [self.stream startCaptureWithCompletionHandler:^(NSError *startError) {
                if (startError) {
                    NSLog(@"[ScreenCaptureKit] startCapture error: %@", startError);
                } else {
                    self.isStreaming = true;
                    NSLog(@"[ScreenCaptureKit] Stream successfully started (%dx%d)", (int)cfg.width, (int)cfg.height);
                }
            }];
        }];
    }
}

- (void)stop {
    if (@available(macOS 12.3, *)) {
        if (self.stream) {
            [self.stream stopCaptureWithCompletionHandler:^(NSError * _Nullable error) {}];
            self.stream = nil;
        }
    }
    self.isStreaming = false;
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen) return;
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) return;

    CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    size_t width = CVPixelBufferGetWidth(pixelBuffer);
    size_t height = CVPixelBufferGetHeight(pixelBuffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
    uint8_t *src = (uint8_t*)CVPixelBufferGetBaseAddress(pixelBuffer);

    if (src) {
        std::lock_guard<std::mutex> lock(_frameLock);
        if (_latestBuffer.size() != width * height * 4) {
            _latestBuffer.resize(width * height * 4);
        }
        _frameWidth = (int)width;
        _frameHeight = (int)height;
        // 转换 BGRA -> RGBA 并紧凑排布
        for (size_t y = 0; y < height; ++y) {
            uint8_t *rowSrc = src + y * bytesPerRow;
            uint8_t *rowDst = _latestBuffer.data() + y * width * 4;
            for (size_t x = 0; x < width; ++x) {
                rowDst[x * 4 + 0] = rowSrc[x * 4 + 2]; // R
                rowDst[x * 4 + 1] = rowSrc[x * 4 + 1]; // G
                rowDst[x * 4 + 2] = rowSrc[x * 4 + 0]; // B
                rowDst[x * 4 + 3] = rowSrc[x * 4 + 3]; // A
            }
        }
        _hasNewFrame = true;
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
}

- (bool)getLatestFrameWidth:(int*)outW height:(int*)outH data:(std::vector<uint8_t>&)outData {
    std::lock_guard<std::mutex> lock(_frameLock);
    if (!_hasNewFrame || _latestBuffer.empty()) return false;
    *outW = _frameWidth;
    *outH = _frameHeight;
    outData = _latestBuffer;
    _hasNewFrame = false;
    return true;
}
@end

// -------------------------------------------------------------
// Engine 全局状态与线程管理
// -------------------------------------------------------------
namespace {
std::atomic<bool> g_running{false};
std::atomic<bool> g_shouldStop{false};
std::thread g_renderThread;
std::mutex g_configMutex;
BlackHoleConfig g_currentConfig;
ScreenCaptureHelper* g_captureHelper = nil;

double getSystemIdleSeconds() {
    CFTimeInterval idle = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
    return (double)idle;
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

void renderLoop() {
    @autoreleasepool {
        if (!glfwInit()) {
            fprintf(stderr, "glfwInit failed\n");
            g_running = false;
            return;
        }

        NSScreen* screen = [NSScreen mainScreen];
        NSRect screenRect = [screen frame];
        CGFloat backingScale = [screen backingScaleFactor];
        int winW = (int)screenRect.size.width;
        int winH = (int)screenRect.size.height;
        int fbW = (int)std::lround(screenRect.size.width * backingScale);
        int fbH = (int)std::lround(screenRect.size.height * backingScale);

        glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
        glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 3);
        glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT, GL_TRUE);
        glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);
        glfwWindowHint(GLFW_TRANSPARENT_FRAMEBUFFER, GLFW_TRUE);
        glfwWindowHint(GLFW_DECORATED, GLFW_FALSE);
        glfwWindowHint(GLFW_FLOATING, GLFW_TRUE);
        glfwWindowHint(GLFW_RESIZABLE, GLFW_FALSE);

        GLFWwindow* window = glfwCreateWindow(winW, winH, "BlackHole", nullptr, nullptr);
        if (!window) {
            fprintf(stderr, "glfwCreateWindow failed\n");
            glfwTerminate();
            g_running = false;
            return;
        }

        NSWindow* nsWindow = glfwGetCocoaWindow(window);
        if (nsWindow) {
            [nsWindow setSharingType:NSWindowSharingNone]; // 防止被自己录进去
            [nsWindow setLevel:NSScreenSaverWindowLevel];
            [nsWindow setCollectionBehavior:
                NSWindowCollectionBehaviorCanJoinAllSpaces |
                NSWindowCollectionBehaviorFullScreenAuxiliary |
                NSWindowCollectionBehaviorStationary |
                NSWindowCollectionBehaviorIgnoresCycle];
            [nsWindow setIgnoresMouseEvents:YES];
            [nsWindow setOpaque:NO];
            [nsWindow setBackgroundColor:[NSColor clearColor]];
            [nsWindow setFrame:screenRect display:YES];
            [nsWindow orderFrontRegardless];
        }

        glfwMakeContextCurrent(window);
        glfwSwapInterval(1);

        // 启动 ScreenCaptureKit
        dispatch_async(dispatch_get_main_queue(), ^{
            g_captureHelper = [[ScreenCaptureHelper alloc] init];
            [g_captureHelper startWithWindow:nsWindow width:fbW height:fbH];
        });

        // 编译 Shader
        std::string fragSource;
        bool consumptionAvail = false;
        FILE* logFile = stderr;
        if (!BuildFragmentShader(fragSource, logFile, consumptionAvail, true)) {
            fprintf(stderr, "Failed to build fragment shader, using fallback\n");
        }

        const char* vertSource = R"GLSL(#version 330 core
layout(location = 0) in vec2 aPos;
out vec2 vUV;
void main() {
    vUV = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)GLSL";

        GLuint vs = compileShader(GL_VERTEX_SHADER, vertSource);
        GLuint fs = compileShader(GL_FRAGMENT_SHADER, fragSource);
        GLuint mainProgram = linkProgram(vs, fs);
        if (!mainProgram) {
            fprintf(stderr, "Fatal: failed to link main black hole shader program\n");
            glfwDestroyWindow(window);
            glfwTerminate();
            g_running = false;
            return;
        }

        // Fullscreen Quad
        float quad[] = { -1.0f, -1.0f,  1.0f, -1.0f, -1.0f,  1.0f,  1.0f,  1.0f };
        GLuint vao = 0, vbo = 0;
        glGenVertexArrays(1, &vao);
        glGenBuffers(1, &vbo);
        glBindVertexArray(vao);
        glBindBuffer(GL_ARRAY_BUFFER, vbo);
        glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), nullptr);
        glEnableVertexAttribArray(0);

        // 桌面纹理
        GLuint desktopTex = 0;
        glGenTextures(1, &desktopTex);
        glBindTexture(GL_TEXTURE_2D, desktopTex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

        // 初始渐变星空 fallback
        std::vector<uint8_t> fallbackData(fbW * fbH * 4);
        for (int y = 0; y < fbH; ++y) {
            for (int x = 0; x < fbW; ++x) {
                int idx = (y * fbW + x) * 4;
                fallbackData[idx + 0] = (uint8_t)(10 + (x * 20 / fbW));
                fallbackData[idx + 1] = (uint8_t)(15 + (y * 30 / fbH));
                fallbackData[idx + 2] = (uint8_t)(35 + (x * 40 / fbW));
                fallbackData[idx + 3] = 255;
            }
        }
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, fbW, fbH, 0, GL_RGBA, GL_UNSIGNED_BYTE, fallbackData.data());

        // 持续吞噬引擎 (Transport)
        DesktopTransport* transport = DesktopTransport_Create(fbW, fbH, stderr);

        // Uniform Locations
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
        GLint locPlayMode = glGetUniformLocation(mainProgram, "uPlayMode");
        GLint locSlotSec = glGetUniformLocation(mainProgram, "uSlotSec");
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

        auto startTime = std::chrono::steady_clock::now();
        std::vector<uint8_t> frameBuffer;
        int frameW = 0, frameH = 0;

        while (!g_shouldStop && !glfwWindowShouldClose(window)) {
            glfwPollEvents();

            BlackHoleConfig cfg;
            {
                std::lock_guard<std::mutex> lock(g_configMutex);
                cfg = g_currentConfig;
            }

            // 空闲模式判定
            if (cfg.mode == 1) { // 空闲屏保模式
                double idle = getSystemIdleSeconds();
                if (idle < cfg.idleSec) {
                    // 未达到空闲时间，隐藏并休眠
                    [nsWindow setAlphaValue:0.0];
                    std::this_thread::sleep_for(std::chrono::milliseconds(200));
                    continue;
                } else {
                    [nsWindow setAlphaValue:1.0];
                }
            } else {
                [nsWindow setAlphaValue:1.0];
            }

            // 获取最新屏幕帧并上传
            if (g_captureHelper && [g_captureHelper getLatestFrameWidth:&frameW height:&frameH data:frameBuffer]) {
                glBindTexture(GL_TEXTURE_2D, desktopTex);
                glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, frameW, frameH, 0, GL_RGBA, GL_UNSIGNED_BYTE, frameBuffer.data());
            }

            auto now = std::chrono::steady_clock::now();
            float t = std::chrono::duration<float>(now - startTime).count();

            // 若开启持续吞噬，运行 transport 对流计算
            if (cfg.effect == 1 && transport) {
                DesktopTransport_Render(transport, mainProgram, desktopTex, fbW, fbH, 0.016);
            }

            glBindFramebuffer(GL_FRAMEBUFFER, 0);
            glViewport(0, 0, fbW, fbH);
            glClearColor(0, 0, 0, 0);
            glClear(GL_COLOR_BUFFER_BIT);

            glUseProgram(mainProgram);

            if (locRes >= 0) glUniform2f(locRes, (float)fbW, (float)fbH);
            if (locTime >= 0) glUniform1f(locTime, t);
            if (locCh0 >= 0) {
                glActiveTexture(GL_TEXTURE0);
                glBindTexture(GL_TEXTURE_2D, desktopTex);
                glUniform1i(locCh0, 0);
            }
            if (locLightingEffect >= 0) {
                glUniform1i(locLightingEffect, cfg.effect == 1 ? 1 : 0);
            }

            // 预设与参数更新
            int pIdx = (cfg.presetIndex >= 0 && cfg.presetIndex < 16) ? cfg.presetIndex : 0;
            const DiskPreset& p = DEFAULT_PRESETS[pIdx];

            if (locHoleRadius >= 0) glUniform1f(locHoleRadius, cfg.holeRadius > 0 ? cfg.holeRadius : -1.0f);
            if (locDiskGain >= 0) glUniform1f(locDiskGain, cfg.diskGain > 0 ? cfg.diskGain : p.gain);
            if (locDiskTemp >= 0) glUniform1f(locDiskTemp, cfg.diskTemp > 0 ? cfg.diskTemp : p.temp);
            if (locExposure >= 0) glUniform1f(locExposure, cfg.exposure > 0 ? cfg.exposure : p.expo);
            if (locSpeed >= 0) glUniform1f(locSpeed, cfg.speed > 0 ? cfg.speed : p.speed);
            if (locStarGain >= 0) glUniform1f(locStarGain, cfg.starGain >= 0 ? cfg.starGain : p.star);
            if (locDiskIncl >= 0) glUniform1f(locDiskIncl, cfg.diskIncl > 0 ? cfg.diskIncl : p.incl);

            // 预设单项直接赋值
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

            glBindVertexArray(vao);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

            glfwSwapBuffers(window);

            // 限制帧率
            int targetFps = cfg.fpsLimit > 0 ? cfg.fpsLimit : 60;
            int sleepMs = 1000 / targetFps;
            std::this_thread::sleep_for(std::chrono::milliseconds(std::max(1, sleepMs - 5)));
        }

        if (transport) DesktopTransport_Destroy(transport);
        glDeleteTextures(1, &desktopTex);
        glDeleteBuffers(1, &vbo);
        glDeleteVertexArrays(1, &vao);
        glDeleteProgram(mainProgram);

        dispatch_sync(dispatch_get_main_queue(), ^{
            if (g_captureHelper) {
                [g_captureHelper stop];
                g_captureHelper = nil;
            }
        });

        glfwDestroyWindow(window);
        glfwTerminate();
        g_running = false;
    }
}
} // namespace

// -------------------------------------------------------------
// C API 导出实现
// -------------------------------------------------------------
extern "C" {

void BlackHole_GetDefaultConfig(BlackHoleConfig* cfg) {
    if (!cfg) return;
    cfg->mode = 0;              // 常驻桌面
    cfg->effect = 1;            // 默认开启持续吞噬
    cfg->presetIndex = 1;       // 默认 Gargantua (星际穿越经典黑洞)
    cfg->holeRadius = -1.0f;
    cfg->diskGain = -1.0f;
    cfg->diskTemp = -1.0f;
    cfg->exposure = -1.0f;
    cfg->speed = -1.0f;
    cfg->starGain = -1.0f;
    cfg->diskIncl = -1.0f;
    cfg->fpsLimit = 30;         // 30 fps 极度省电且流畅
    cfg->followMouse = false;
    cfg->enableRipple = false;
    cfg->idleSec = 180;         // 3分钟
    cfg->exitOnActivity = true;
}

bool BlackHole_Start(const BlackHoleConfig* cfg) {
    if (g_running) return true;
    if (cfg) {
        std::lock_guard<std::mutex> lock(g_configMutex);
        g_currentConfig = *cfg;
    } else {
        BlackHole_GetDefaultConfig(&g_currentConfig);
    }
    g_shouldStop = false;
    g_running = true;

    if (g_renderThread.joinable()) {
        g_renderThread.join();
    }
    g_renderThread = std::thread(renderLoop);
    return true;
}

void BlackHole_UpdateConfig(const BlackHoleConfig* cfg) {
    if (!cfg) return;
    std::lock_guard<std::mutex> lock(g_configMutex);
    g_currentConfig = *cfg;
}

void BlackHole_Stop(void) {
    if (!g_running) return;
    g_shouldStop = true;
    if (g_renderThread.joinable()) {
        g_renderThread.join();
    }
    g_running = false;
}

bool BlackHole_IsRunning(void) {
    return g_running.load();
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
