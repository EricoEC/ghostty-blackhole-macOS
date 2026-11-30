// main_mac.mm  原版 src/main.cpp 渲染器路径（blackhole.exe --render）的 macOS 翻译。
//
// 结构、参数、启动顺序、预热、首帧、主循环、鼠标惯性、生长/湮灭、浮现、波纹、
// 持续吞噬全部按原版逐段对应。平台替换：
//   Win32GL (WGL 窗口)        -> MacGL (NSWindow + NSOpenGLContext, OpenGL 4.1 Core)
//   WGC / DXGI 桌面捕获        -> ScreenCaptureKit（排除自身窗口、不含光标）
//   GLTex_UploadRegion         -> IOSurface 零拷贝写入同一张桌面纹理
//   命名互斥 / Job Object       -> 文件锁 / 父进程监视
//   WM_CLOSE                   -> SIGTERM（同样先播放湮灭动画再退出）
// 配置面板与空闲监控（原版 Qt UI / --monitor）由菜单栏 App 负责。
#import <Cocoa/Cocoa.h>
#include <GL/gl.h>
#include <OpenGL/OpenGL.h>

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <regex>
#include <sstream>
#include <string>
#include <vector>

#include <fcntl.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>

#include "bloom_renderer.h"
#include "consumption_state.h"
#include "desktop_transport.h"
#include "formula_texture.h"
#include "fragment_shader_builder.h"
#include "frame_limiter.h"
#include "gui_config.h"
#include "movement_settings.h"
#include "render_effects.h"

#include "capture_sck.h"
#include "gl_texture_mac.h"
#include "mac_gl.h"
#include "monitors_mac.h"
#include "ripple_input_mac.h"

extern char** environ;

static std::string readFile(const char* path) {
    std::ifstream f(path, std::ios::in | std::ios::binary);
    if (!f) { fprintf(stderr, "Cannot open %s\n", path); return ""; }
    std::stringstream ss; ss << f.rdbuf();
    std::string content = ss.str();

    // 移除 UTF-8 BOM (0xEF 0xBB 0xBF) - 使用 unsigned char 比较
    if (content.size() >= 3) {
        unsigned char c0 = static_cast<unsigned char>(content[0]);
        unsigned char c1 = static_cast<unsigned char>(content[1]);
        unsigned char c2 = static_cast<unsigned char>(content[2]);
        if (c0 == 0xEF && c1 == 0xBB && c2 == 0xBF) {
            content = content.substr(3);
        }
    }

    // Runtime shader patches use LF templates. Normalize Windows CRLF files so
    // multi-line replacements remain effective in deployed Release folders.
    content.erase(std::remove(content.begin(), content.end(), '\r'), content.end());
    return content;
}

// Apple 的 GLSL 编译器要求 #version 位于源码最前面；原版头文件在它之前有一行注释。
// 去掉 #version 之前的注释不改变任何语义。
static std::string versionFirst(const std::string& source) {
    const size_t version = source.find("#version");
    return version == std::string::npos ? source : source.substr(version);
}

// 原版运行时补丁把 HOLE_RADIUS / TOKEN_HOME_X / TOKEN_HOME_Y 改成了以 uniform 初始化的
// 全局变量。GLSL 330 规范允许这样写；若某个驱动拒绝，就改写为等价的宏再编译一次
// （uniform 在一次绘制中恒定，宏与全局变量的取值完全相同）。
static std::string globalsAsMacros(const std::string& source) {
    static const std::regex global(R"(^float (HOLE_RADIUS|TOKEN_HOME_X|TOKEN_HOME_Y) = ([^;]+);.*$)");
    std::istringstream lines(source);
    std::string out, line;
    while (std::getline(lines, line)) {
        out += std::regex_replace(line, global, "#define $1 ($2)");
        out += '\n';
    }
    return out;
}

static GLuint compileShader(GLenum type, const std::string& source, FILE* debugLog) {
    GLuint shader = glCreateShader(type);
    const std::string prepared = versionFirst(source);
    const char* src = prepared.c_str();
    glShaderSource(shader, 1, &src, nullptr);
    glCompileShader(shader);
    GLint ok = 0; glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    char log[4096] = {}; glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    if (log[0] && debugLog) {
        fprintf(debugLog, "[SHADER_ERROR][%s] %s\n", type==GL_VERTEX_SHADER?"vert":"frag", log);
        fflush(debugLog);
    }
    if (!ok) {
        if (debugLog) {
            fprintf(debugLog, "[FAIL] Shader compilation failed (type=%s)\n", type==GL_VERTEX_SHADER?"vert":"frag");
            fprintf(debugLog, "[SOURCE] First 500 chars:\n%s\n", prepared.substr(0, 500).c_str());
            fflush(debugLog);
        }
        glDeleteShader(shader);
        return 0;
    }
    if (debugLog) { fprintf(debugLog, "[OK] Shader compiled (type=%s, ID=%u)\n", type==GL_VERTEX_SHADER?"vert":"frag", shader); fflush(debugLog); }
    return shader;
}

static GLuint createProgramOnce(const std::string& vert, const std::string& frag, FILE* debugLog) {
    if (debugLog) { fprintf(debugLog, "[Init] Compiling vertex shader...\n"); fflush(debugLog); }
    GLuint vs = compileShader(GL_VERTEX_SHADER, vert, debugLog);
    if (!vs) return 0;
    if (debugLog) { fprintf(debugLog, "[Init] Compiling fragment shader...\n"); fflush(debugLog); }
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, frag, debugLog);
    if (!fs) { glDeleteShader(vs); return 0; }
    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs); glAttachShader(prog, fs);
    glLinkProgram(prog);
    GLint ok = 0; glGetProgramiv(prog, GL_LINK_STATUS, &ok);
    char log[4096] = {}; glGetProgramInfoLog(prog, sizeof(log), nullptr, log);
    if (log[0] && debugLog) {
        fprintf(debugLog, "[LINK_ERROR] %s\n", log);
        fflush(debugLog);
    }
    if (!ok) {
        if (debugLog) { fprintf(debugLog, "[FAIL] Program link failed\n"); fflush(debugLog); }
        glDeleteProgram(prog); glDeleteShader(vs); glDeleteShader(fs); return 0;
    }
    if (debugLog) { fprintf(debugLog, "[OK] Program linked (ID=%u)\n", prog); fflush(debugLog); }
    glDeleteShader(vs); glDeleteShader(fs);
    return prog;
}

static GLuint createProgram(const std::string& vert, const std::string& frag, FILE* debugLog) {
    GLuint program = createProgramOnce(vert, frag, debugLog);
    if (!program) {
        const std::string macroFrag = globalsAsMacros(frag);
        if (macroFrag != frag) {
            if (debugLog) { fprintf(debugLog, "[Init] Retrying with uniform-initialized globals as macros\n"); fflush(debugLog); }
            program = createProgramOnce(vert, macroFrag, debugLog);
        }
    }
    return program;
}

static bool consumptionShaderAvailable = false;
static bool buildFragmentShader(std::string& out, FILE* debugLog, bool enableConsumption = true) {
    return BuildFragmentShader(out,debugLog,consumptionShaderAvailable,enableConsumption);
}

// ---- 资源定位 ----
// 原版：工作目录 = 程序目录，shaders/ 与配置文件放在一起。
// macOS：工作目录 = ~/Library/Application Support/BlackHole（配置可写），
// 着色器位于 App Bundle 的 Resources 中，用符号链接接到工作目录下，原版相对路径照常可用。
static void ensureResourceLinks(FILE* debugLog) {
    NSString* resources = NSBundle.mainBundle.resourcePath;
    NSFileManager* fm = NSFileManager.defaultManager;
    NSString* cwd = fm.currentDirectoryPath;
    if (!resources || [cwd isEqualToString:resources]) return;
    for (NSString* name in @[@"shaders", @"blackhole.glsl"]) {
        NSString* link = [cwd stringByAppendingPathComponent:name];
        NSString* target = [resources stringByAppendingPathComponent:name];
        NSDictionary* attributes = [fm attributesOfItemAtPath:link error:nil];
        const bool isLink = [attributes[NSFileType] isEqualToString:NSFileTypeSymbolicLink];
        if (attributes && !isLink) continue; // 开发者放置的真实文件优先
        if (isLink && [[fm destinationOfSymbolicLinkAtPath:link error:nil] isEqualToString:target]) continue;
        if (isLink) [fm removeItemAtPath:link error:nil];
        NSError* error = nil;
        if (![fm createSymbolicLinkAtPath:link withDestinationPath:target error:&error] && debugLog) {
            fprintf(debugLog, "[WARN] Cannot link %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        }
    }
}

static std::string selfExecutablePath() {
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::vector<char> buffer(size + 1, 0);
    if (_NSGetExecutablePath(buffer.data(), &size) != 0) return {};
    char resolved[PATH_MAX] = {};
    return realpath(buffer.data(), resolved) ? std::string(resolved) : std::string(buffer.data());
}

// ---- 单实例（原版命名互斥 RendererMutexName）----
static int AcquireRendererLock(int screenIdx) {
    const std::string name = screenIdx < 0
        ? std::string("blackhole_renderer_primary.lock")
        : "blackhole_renderer_screen" + std::to_string(screenIdx) + ".lock";
    const int fd = open(name.c_str(), O_RDWR | O_CREAT, 0644);
    if (fd < 0) return -2;
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) { close(fd); return -1; }
    return fd;
}

// ---- 一屏一黑洞 (displayMode==3): 子渲染器管理 ----
// 父渲染器为每个副屏 spawn 一个 "--render --screen N" 子进程；
// 子进程监视父进程，父进程退出（含被强杀）时自动结束（原版 Job Object 的等价物）。
static std::vector<pid_t> g_childRenderers;

static void SpawnChildRenderer(const std::string& selfPath, int screenIdx) {
    const std::string screen = std::to_string(screenIdx);
    char* const argv[] = {const_cast<char*>(selfPath.c_str()), const_cast<char*>("--render"),
                          const_cast<char*>("--screen"), const_cast<char*>(screen.c_str()), nullptr};
    pid_t pid = 0;
    if (posix_spawn(&pid, selfPath.c_str(), nullptr, nullptr, argv, environ) == 0)
        g_childRenderers.push_back(pid);
}

static void KillChildRenderers() {
    for (pid_t pid : g_childRenderers) kill(pid, SIGTERM);
    for (pid_t pid : g_childRenderers) {
        bool exited = false;
        for (int i = 0; i < 200 && !exited; ++i) {
            exited = waitpid(pid, nullptr, WNOHANG) == pid;
            if (!exited) usleep(10000);
        }
        if (!exited) { kill(pid, SIGKILL); waitpid(pid, nullptr, 0); }
    }
    g_childRenderers.clear();
}

static bool ProcessGone(pid_t pid) {
    return pid > 0 && kill(pid, 0) != 0 && errno == ESRCH;
}

static void UploadPresetArrays(GLuint program, const BlackholeConfig& cfg) {
    static const char* names[14] = {"uPresetTemp","uPresetIncl","uPresetRoll","uPresetInner","uPresetOuter",
        "uPresetOpac","uPresetDopp","uPresetBeam","uPresetGain","uPresetContr","uPresetWind","uPresetSpd",
        "uPresetExpo","uPresetStar"};
    static GLint locations[14];
    static GLuint cachedProgram = 0;
    if (cachedProgram != program) {
        for (int i = 0; i < 14; ++i) locations[i] = glGetUniformLocation(program, names[i]);
        cachedProgram = program;
    }
    float buf[64];
    auto upload = [&](int slot, float DiskPreset::*field) {
        for (int i = 0; i < cfg.presetCount; i++) buf[i] = cfg.presets[i].*field;
        glUniform1fv(locations[slot], cfg.presetCount, buf);
    };
    upload(0, &DiskPreset::temp);  upload(1, &DiskPreset::incl);  upload(2, &DiskPreset::roll);
    upload(3, &DiskPreset::inner); upload(4, &DiskPreset::outer); upload(5, &DiskPreset::opac);
    upload(6, &DiskPreset::dopp);  upload(7, &DiskPreset::beam);  upload(8, &DiskPreset::gain);
    upload(9, &DiskPreset::contr); upload(10, &DiskPreset::wind); upload(11, &DiskPreset::speed);
    upload(12, &DiskPreset::expo); upload(13, &DiskPreset::star);
}

// ---- Main ----
static int RendererMain(int argc, char* argv[]) {
    bool isRenderer = (argc >= 2 && strcmp(argv[1], "--render") == 0);
    if (!isRenderer) {
        fprintf(stderr, "usage: %s --render [--screen N] [--ripple-only --parent-pid PID] [--emergence-preview]\n"
                        "配置面板与空闲监控由 Black Hole 菜单栏 App 提供。\n", argv[0]);
        return 1;
    }
    bool rippleOnly = false;
    bool emergencePreview = false;
    bool emergenceMode = false;
    for (int i=2;i<argc;++i) if (strcmp(argv[i],"--emergence-preview")==0) emergencePreview = true;
    for (int i=2;i<argc;++i) if (strcmp(argv[i],"--ripple-only")==0) rippleOnly = true;
    pid_t rippleParent = 0;
    for (int i=2;rippleOnly && i+1<argc;++i) if (strcmp(argv[i],"--parent-pid")==0) {
        rippleParent = static_cast<pid_t>(std::strtol(argv[i+1],nullptr,10));
        if (rippleParent <= 0 || ProcessGone(rippleParent)) return 1;
    }

    // --screen <idx>: 一屏一黑洞模式的子进程参数，指定渲染到第几个显示器
    int screenIdx = -1;
    if (argc >= 4 && strcmp(argv[2], "--screen") == 0) {
        screenIdx = atoi(argv[3]);
        MacGL_WatchParent(getppid());
    }

    const int rendererLock = AcquireRendererLock(screenIdx);
    if (rendererLock == -2) return 1;
    if (rendererLock == -1) return 0;

    // 直接写入调试文件（子进程用独立文件名避免冲突）
    char debugName[64] = "blackhole_debug.txt";
    if (rippleOnly) std::snprintf(debugName,sizeof(debugName),"blackhole_ripple_debug.txt");
    if (screenIdx >= 0)
        snprintf(debugName, sizeof(debugName), "blackhole_debug_screen%d.txt", screenIdx);
    FILE* debugLog = fopen(debugName, "w");
    if (debugLog) {
        fprintf(debugLog, "========== BLACKHOLE START ==========\n");
        fprintf(debugLog, "[Init] isRenderer=%d, argc=%d\n", isRenderer, argc);
        fprintf(debugLog, "[Init] platform=macOS %s\n", NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String);
        if (argc >= 2) fprintf(debugLog, "[Init] argv[1]='%s'\n", argv[1]);
        fflush(debugLog);
    }
    ensureResourceLinks(debugLog);

    BlackholeConfig cfg;
    {
        // === RENDERER: load config from file ===
        char names[64][64];
        if (!LoadPresetsFromFile(cfg, names))
            InitDefaultPresets(cfg);
        LoadAdvancedConfig(cfg);
        cfg.mode = 0;
        emergenceMode = !rippleOnly && (emergencePreview || cfg.emergenceEnabled);
        if (emergenceMode) {
            cfg.lightingEffect = false;
            cfg.allowRecordingCapture = false;
            if (emergencePreview && cfg.displayMode >= 2) cfg.displayMode = 0;
        }
        if (rippleOnly) {
            cfg.lightingEffect = false;
            cfg.followMouse = false;
            cfg.allowRecordingCapture = false;
            if (cfg.displayMode == 3) cfg.displayMode = 2;
        }

        // === 一屏一黑洞 (displayMode==3) 多进程分发 ===
        if (screenIdx < 0 && cfg.displayMode == 3) {
            [NSApplication sharedApplication];
            auto monitors = EnumerateMonitors();
            if (monitors.size() <= 1) {
                if (debugLog) { fprintf(debugLog, "[Init] 一屏一黑洞: 只有 %zu 屏, fallback 到 displayMode=0\n", monitors.size()); fflush(debugLog); }
                cfg.displayMode = 0;
            } else {
                const std::string selfPath = selfExecutablePath();
                for (size_t i = 1; i < monitors.size(); i++) {
                    SpawnChildRenderer(selfPath, (int)i);
                }
                cfg.displayMode = 0;
                if (debugLog) { fprintf(debugLog, "[Init] 一屏一黑洞: 父进程负责屏0, spawn %zu 个子进程\n", monitors.size() - 1); fflush(debugLog); }
            }
        } else if (screenIdx >= 0) {
            cfg.displayMode = 0;
            if (debugLog) { fprintf(debugLog, "[Init] 子渲染器 screenIdx=%d, displayMode forced to 0\n", screenIdx); fflush(debugLog); }
        }
    }

    // ---- 显示器选择 ----
    [NSApplication sharedApplication];
    MonitorInfo monPrimary = GetPrimaryMonitor();
    MonitorInfo monSecondary = GetSecondaryMonitor();
    bool hasSecondary = (monSecondary.display != monPrimary.display);
    if (!monPrimary.screen) {
        if (debugLog) { fprintf(debugLog, "[FAIL] No display available\n"); fclose(debugLog); }
        return 1;
    }

    // 一屏一黑洞子进程: 覆盖 monPrimary 为指定显示器
    if (screenIdx >= 0) {
        auto monitors = EnumerateMonitors();
        if ((size_t)screenIdx < monitors.size()) {
            monPrimary = monitors[screenIdx];
            if (debugLog) { fprintf(debugLog, "[Init] screenIdx=%d → 绑定到显示器 %u (%.0f,%.0f %.0fx%.0f) primary=%d\n",
                screenIdx, monPrimary.display, monPrimary.frame.origin.x, monPrimary.frame.origin.y,
                monPrimary.frame.size.width, monPrimary.frame.size.height, (int)monPrimary.isPrimary); fflush(debugLog); }
        } else {
            if (debugLog) { fprintf(debugLog, "[WARN] screenIdx=%d 超出显示器数量, fallback 主屏\n", screenIdx); fflush(debugLog); }
        }
    }

    MonitorInfo target = monPrimary;
    if (cfg.displayMode == 1) {
        // 副屏（无副屏则 fallback 到主屏）
        target = monSecondary;
    } else if (cfg.displayMode == 2) {
        // 主+副穿梭需要一个横跨两块屏幕的窗口；macOS 默认每块屏幕是独立空间，
        // 窗口无法跨屏显示，按原版“无副屏”时的回退规则使用主屏。
        if (debugLog) { fprintf(debugLog, "[WARN] Cross-screen window unsupported on macOS%s, fallback to primary\n",
                                hasSecondary ? "" : " (no secondary)"); fflush(debugLog); }
    }
    const NSRect winFrame = target.frame;
    if (debugLog) { fprintf(debugLog, "[Init] displayMode=%d window=%.0fx%.0f pt @(%.0f,%.0f) display=%u\n",
                            cfg.displayMode, winFrame.size.width, winFrame.size.height,
                            winFrame.origin.x, winFrame.origin.y, target.display); fflush(debugLog); }

    // ---- Create fullscreen black hole window ----
    MacGL wgl;
    if (debugLog) { fprintf(debugLog, "[Init] Creating window...\n"); fflush(debugLog); }
    if (!MacGL_Init(wgl, target.screen, winFrame)) {
        if (debugLog) { fprintf(debugLog, "[FAIL] MacGL_Init failed!\n"); fclose(debugLog); }
        return 1;
    }
    // 原版关闭垂直同步再用 FrameLimiter 限速；macOS 的窗口合成本身按刷新率进行，
    // 不同步只会白白多渲染被丢弃的帧，所以这里与显示器同步，帧率上限仍由 FrameLimiter 控制。
    MacGL_SetSwapInterval(wgl, 1);
    FrameLimiter frameLimiter(cfg.frameRateLimit);
    if (debugLog) { fprintf(debugLog, "[OK] Window created: %dx%d @(%.0f,%.0f)\n", wgl.width, wgl.height, wgl.targetX, wgl.targetY); fflush(debugLog); }
    if (debugLog) {
        GLint uniformComponents = 0;
        glGetIntegerv(GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, &uniformComponents);
        fprintf(debugLog, "[Init] GL_RENDERER=%s GL_VERSION=%s maxFragmentUniforms=%d\n",
                reinterpret_cast<const char*>(glGetString(GL_RENDERER)),
                reinterpret_cast<const char*>(glGetString(GL_VERSION)), uniformComponents);
        fflush(debugLog);
    }
    setbuf(stderr, NULL);
    CGLContextObj cglContext = wgl.context.CGLContextObj;

    // ---- Capture ----
    if (debugLog) { fprintf(debugLog, "[Init] Initializing ScreenCaptureKit...\n"); fflush(debugLog); }
    std::string captureError;
    SCKCapture* capture = SCK_Create(target.display, wgl.width, wgl.height,
                                     target.screen.colorSpace.CGColorSpace, debugLog, &captureError);
    if (!capture) {
        if (debugLog) { fprintf(debugLog, "[FAIL] ScreenCaptureKit init failed: %s\n", captureError.c_str()); fclose(debugLog); }
        MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }

    GLTextureUpload glTex;
    if (debugLog) { fprintf(debugLog, "[Init] Creating GL texture...\n"); fflush(debugLog); }
    if (!GLTex_Init(glTex, wgl.width, wgl.height)) {
        if (debugLog) { fprintf(debugLog, "[FAIL] GLTex_Init failed!\n"); fclose(debugLog); }
        SCK_Destroy(capture); MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }
    if (debugLog) { fprintf(debugLog, "[OK] GL texture created: ID=%u\n", glTex.tex); fflush(debugLog); }

    // ---- Shader ----
    if (debugLog) { fprintf(debugLog, "[Init] Loading shaders...\n"); fflush(debugLog); }
    std::string vertSrc = readFile("shaders/vert.glsl");
    std::string fragSrc;
    if (vertSrc.empty()) {
        if (debugLog) { fprintf(debugLog, "[FAIL] vert.glsl not found or empty!\n"); fclose(debugLog); }
        GLTex_Shutdown(glTex); SCK_Destroy(capture); MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }
    if (debugLog) { fprintf(debugLog, "[OK] vert.glsl loaded (%zu bytes)\n", vertSrc.size()); fflush(debugLog); }

    if (!buildFragmentShader(fragSrc, debugLog)) {
        if (debugLog) { fprintf(debugLog, "[FAIL] buildFragmentShader failed!\n"); fclose(debugLog); }
        GLTex_Shutdown(glTex); SCK_Destroy(capture); MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }
    if (debugLog) { fprintf(debugLog, "[OK] Fragment shader built (%zu bytes)\n", fragSrc.size()); fflush(debugLog); }

    GLuint program = createProgram(vertSrc, fragSrc, debugLog);
    if (!program && consumptionShaderAvailable) {
        if (debugLog) fprintf(debugLog, "[Consumption][WARN] Shader failed; retrying base renderer\n");
        cfg.lightingEffect = false;
        if (buildFragmentShader(fragSrc, debugLog, false))
            program = createProgram(vertSrc, fragSrc, debugLog);
    }
    if (!program) {
        if (debugLog) { fprintf(debugLog, "[CRITICAL] Shader program creation FAILED!\n"); fclose(debugLog); }
        GLTex_Shutdown(glTex); SCK_Destroy(capture); MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }
    if (debugLog) { fprintf(debugLog, "[OK] Shader program created (ID=%u)\n", program); fflush(debugLog); }

    // Full-screen quad
    float verts[] = { -1,-1, 1,-1, -1,1, 1,1 };
    GLuint vao, vbo;
    glGenVertexArrays(1, &vao); glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(verts), verts, GL_STATIC_DRAW);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2*sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glBindVertexArray(0);

    BloomRenderer* bloom = Bloom_Create(wgl.width, wgl.height, debugLog);
    cfg.lightingEffect = cfg.lightingEffect && consumptionShaderAvailable && bloom;
    GLuint formulaTexture = cfg.lightingEffect ? CreateFormulaTexture() : 0;
    if (cfg.lightingEffect && !formulaTexture) {
        cfg.lightingEffect = false;
        if (debugLog) fprintf(debugLog, "[Consumption][WARN] Formula texture failed; using base renderer\n");
    }
    DesktopTransport* desktopTransport = cfg.lightingEffect ? DesktopTransport_Create(wgl.width,wgl.height,debugLog) : nullptr;
    if (cfg.lightingEffect && !desktopTransport) {
        cfg.lightingEffect = false;
        if (debugLog) fprintf(debugLog,"[Consumption][WARN] Transport unavailable; using base renderer\n");
    }

    GLint locRes   = glGetUniformLocation(program, "iResolution");
    GLint locTime  = glGetUniformLocation(program, "iTime");
    GLint locMovementTime = glGetUniformLocation(program, "uMovementTime");
    GLint locDate  = glGetUniformLocation(program, "iDate");
    GLint locCh0   = glGetUniformLocation(program, "iChannel0");
    GLint loc_uHR  = glGetUniformLocation(program, "uHoleRadius");
    GLint loc_uDG  = glGetUniformLocation(program, "uDiskGain");
    GLint loc_uDT  = glGetUniformLocation(program, "uDiskTemp");
    GLint loc_uEX  = glGetUniformLocation(program, "uExposure");
    GLint loc_uSP  = glGetUniformLocation(program, "uSpeed");
    GLint loc_uSG  = glGetUniformLocation(program, "uStarGain");
    GLint loc_uDI  = glGetUniformLocation(program, "uDiskIncl");
    GLint loc_uPM  = glGetUniformLocation(program, "uPlayMode");
    GLint loc_uSlot = glGetUniformLocation(program, "uSlotSec");
    GLint loc_uPC   = glGetUniformLocation(program, "uPresetCount");
    GLint locBorn   = glGetUniformLocation(program, "uBornProgress");
    GLint locDiskStyle = glGetUniformLocation(program, "uDiskRenderMode");
    GLint locRippleOnly = glGetUniformLocation(program, "uRippleOnly");
    GLint locCenterProbe = glGetUniformLocation(program, "uCenterProbe");
    GLint locEmergenceSizeLimit = glGetUniformLocation(program, "uEmergenceSizeLimit");
    GLint locFixedSz  = glGetUniformLocation(program, "uFixedSize");
    GLint locFixedLvl = glGetUniformLocation(program, "uFixedLevel");
    GLint locGrowEnabled = glGetUniformLocation(program, "uGrowEnabled");
    GLint locInitialSize = glGetUniformLocation(program, "uInitialSize");
    GLint locLightingEffect = glGetUniformLocation(program, "uLightingEffect");
    GLint locConsumptionFormula = glGetUniformLocation(program, "uConsumptionFormulaEnabled");
    GLint locConsumeTime = glGetUniformLocation(program, "uConsumeTime");
    GLint locConsumeOrigin = glGetUniformLocation(program, "uConsumeOrigin");
    GLint locConsumeCenter = glGetUniformLocation(program, "uConsumeCenter");
    GLint locFormulaTexture = glGetUniformLocation(program, "uFormulaTexture");
    GLint locFlowMouse = glGetUniformLocation(program, "uFlowMouse");
    GLint locDistortion = glGetUniformLocation(program, "uDistortion");
    GLint locHomeX  = glGetUniformLocation(program, "uHomeX");
    GLint locHomeY  = glGetUniformLocation(program, "uHomeY");
    GLint locFollowMouse = glGetUniformLocation(program, "uFollowMouse");
    GLint locPhase  = glGetUniformLocation(program, "uRandPhase");
    GLint locPresetOff = glGetUniformLocation(program, "uPresetOffset");

    // ---- 随机化初始位置、轨迹和预设 ----
    // 一屏一黑洞: 子进程用 screenIdx 给种子加偏移，确保各屏黑洞行为独立。
    unsigned seed = (unsigned)time(nullptr) + (unsigned)(screenIdx + 1) * 2654435761u;
    if (emergenceMode) seed ^= static_cast<unsigned>(MacGL_GetTime() * 1000.0) ^ static_cast<unsigned>(getpid());
    srand(seed);
    // 随机出生位置：避免边缘，范围 [0.15, 0.85]
    float randHomeX = 0.15f + 0.70f * (float)rand() / (float)RAND_MAX;
    float randHomeY = 0.15f + 0.70f * (float)rand() / (float)RAND_MAX;
    // 随机轨迹相位：0 ~ 2π
    float randPhase = 6.2831853f * (float)rand() / (float)RAND_MAX;
    // 随机预设偏移：0 ~ 60秒（覆盖多个预设周期）
    float randPresetOff = 60.0f * (float)rand() / (float)RAND_MAX;
    MovementSpawn spawn = ResolveMovementSpawn(
        cfg.spawnPosition, randHomeX, randHomeY, randPhase, randPresetOff);
    float homeX = cfg.lightingEffect ? randHomeX : spawn.x;
    float homeY = cfg.lightingEffect ? randHomeY : spawn.y;
    if (emergenceMode && debugLog) {
        fprintf(debugLog,"[Emergence] Regular movement: speed=%.2f followMouse=%d fixedSize=%d fixedLevel=%.3f growEnabled=%d initialSize=%.3f\n",
            cfg.movementSpeed,static_cast<int>(cfg.followMouse),static_cast<int>(cfg.fixedSize),
            cfg.fixedLevel,static_cast<int>(cfg.growEnabled),cfg.initialSize);
        fflush(debugLog);
    }
    float cursorHomeX = homeX;
    float cursorHomeY = homeY;
    float mouseVelX = 0.0f;
    float mouseVelY = 0.0f;
    float phaseOffset = spawn.phaseOffset;
    float presetOffset = spawn.presetOffset;
    if (debugLog) { fprintf(debugLog, "[Init] Spawn: spawnPosition=%d movementSpeed=%.2f home=(%.2f,%.2f) phase=%.2f presetOff=%.1f seed=%u (screenIdx=%d)\n",
                            cfg.spawnPosition, cfg.movementSpeed, homeX, homeY, phaseOffset, presetOffset, seed, screenIdx); fflush(debugLog); }

    glUseProgram(0);

    // ---- 预热捕获并获取多帧确保稳定 ----
    // 捕获帧在 GPU 读取完成前必须保持持有，直到下一帧替换它。
    CVPixelBufferRef heldFrame = nullptr;
    auto uploadFrame = [&](CVPixelBufferRef frame) {
        const bool uploaded = GLTex_UploadPixelBuffer(glTex, cglContext, frame, 0, 0);
        if (uploaded) {
            if (heldFrame) CVPixelBufferRelease(heldFrame);
            heldFrame = frame;
        } else {
            CVPixelBufferRelease(frame);
        }
        return uploaded;
    };
    if (debugLog) { fprintf(debugLog, "[Init] Warming up ScreenCaptureKit capture...\n"); fflush(debugLog); }
    int stableFrames = 0;
    bool primarySnapshotReady = false;
    const int requiredStableFrames = 5;
    int warmupAttempts = 0;
    const int maxWarmupAttempts = 300;

    while ((stableFrames < requiredStableFrames
            || (cfg.lightingEffect && !primarySnapshotReady))
           && warmupAttempts < maxWarmupAttempts) {
        bool gotPri = false;
        if (CVPixelBufferRef frame = SCK_TakeFrame(capture)) {
            gotPri = true;
            const int fw = static_cast<int>(CVPixelBufferGetWidth(frame));
            const int fh = static_cast<int>(CVPixelBufferGetHeight(frame));
            primarySnapshotReady = uploadFrame(frame) && glGetError() == GL_NO_ERROR && fw > 0 && fh > 0;
            stableFrames++;
            if (debugLog) { fprintf(debugLog, "[Warmup] Frame %d/%d pri(%dx%d) uploaded=%d\n", stableFrames, requiredStableFrames, fw, fh, (int)primarySnapshotReady); fflush(debugLog); }
        }
        if (SCK_Failed(capture)) break;
        if (!gotPri) usleep(16000);
        warmupAttempts++;
        MacGL_PollEvents(wgl);
    }

    if (stableFrames >= requiredStableFrames) {
        if (debugLog) { fprintf(debugLog, "[OK] ScreenCaptureKit warmup complete: %d frames\n", stableFrames); fflush(debugLog); }
    } else {
        if (debugLog) { fprintf(debugLog, "[WARN] Only %d frames after %d attempts\n", stableFrames, warmupAttempts); fflush(debugLog); }
    }
    if (stableFrames == 0) {
        // 一帧都没有：几乎总是录屏权限未生效。继续运行只会把灰色占位纹理盖满屏幕。
        if (debugLog) { fprintf(debugLog, "[FAIL] No desktop frame received (check Screen Recording permission)\n"); fclose(debugLog); }
        SCK_Destroy(capture); GLTex_Shutdown(glTex); MacGL_Shutdown(wgl); KillChildRenderers(); return 1;
    }

    if (cfg.lightingEffect && !primarySnapshotReady) {
        cfg.lightingEffect = false;
        if (debugLog) fprintf(debugLog, "[Consumption][WARN] Incomplete desktop snapshot; using base renderer\n");
    }
    if (cfg.lightingEffect && debugLog) {
        fprintf(debugLog, "[Consumption][OK] Frozen connected desktop; movement=%.2f; random spawn to center; formula after actual drain\n",
                ConsumptionMovementSpeed(cfg.movementSpeed, true));
    }

    // ---- 显示窗口（初始化已完成） ----
    if (debugLog) { fprintf(debugLog, "[Init] Showing window...\n"); fflush(debugLog); }
    bool recordingCaptureRuntimeAllowed = cfg.allowRecordingCapture;
    // 原版允许录屏时冻结桌面纹理，是为了避免 WGC 把自己捕获进去形成递归；
    // ScreenCaptureKit 的过滤器始终排除本进程窗口，因此这里桌面保持实时。
    bool recordingCaptureFrozen = false;
    MacGL_SetCaptureExcluded(wgl, !recordingCaptureRuntimeAllowed);
    if (debugLog) {
        fprintf(debugLog, "[Init] Recording capture: %s (Ctrl+Option+R toggles at runtime)\n",
                recordingCaptureRuntimeAllowed ? "allowed" : "excluded by sharing type");
        fflush(debugLog);
    }
    usleep(50000);
    MacGL_PollEvents(wgl);

    // 先渲染一帧保证窗口有内容（用预热阶段已经上传过的纹理，不再重新取帧）
    {
        int fbW=wgl.width, fbH=wgl.height;
        const bool bloomActive = Bloom_BeginScene(bloom, fbW, fbH, cfg.lightingEffect);
        if (cfg.lightingEffect && !bloomActive) {
            cfg.lightingEffect = false;
            if (debugLog) { fprintf(debugLog, "[Consumption][WARN] HDR unavailable; using base renderer\n"); fflush(debugLog); }
        }
        glUseProgram(program);
        glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, GLTex_GetTexture(glTex));
        glUniform1i(locCh0,0);
        glUniform3f(locRes,(float)fbW,(float)fbH,0);
        glUniform1f(locTime,0);
        glUniform1f(locMovementTime,0);
        glUniform4f(locDate,0,0,0,(float)time(nullptr));
        glUniform1f(loc_uHR,cfg.holeRadius); glUniform1f(loc_uDG,cfg.diskGain);
        glUniform1f(loc_uDT,cfg.diskTemp); glUniform1f(loc_uEX,cfg.exposure);
        glUniform1f(loc_uSP,cfg.spd); glUniform1f(loc_uSG,cfg.starGain);
        glUniform1f(loc_uDI,cfg.diskIncl);
        glUniform1i(loc_uPM,cfg.playMode); glUniform1f(loc_uSlot,cfg.slotSec);
        glUniform1i(loc_uPC,cfg.presetCount);
        UploadPresetArrays(program, cfg);
        glUniform1i(locFixedSz, cfg.fixedSize ? 1 : 0);
        glUniform1f(locFixedLvl, cfg.fixedLevel);
        glUniform1i(locGrowEnabled, cfg.growEnabled ? 1 : 0);
        glUniform1f(locInitialSize, cfg.initialSize);
        glUniform1i(locLightingEffect, cfg.lightingEffect ? 1 : 0);
        glUniform1i(locConsumptionFormula, cfg.consumptionFormula ? 1 : 0);
        glUniform1f(locDistortion, cfg.distortion);
        glUniform1f(locConsumeTime, 0.0f);
        glUniform2f(locConsumeOrigin, homeX, homeY);
        glUniform2f(locConsumeCenter, homeX, homeY);
        glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, formulaTexture);
        glUniform1i(locFormulaTexture, 2);
        glActiveTexture(GL_TEXTURE0);
        glUniform1f(locBorn, emergenceMode ? 0.0f : 0.01f);
        glUniform1i(locDiskStyle,cfg.diskRenderMode);
        glUniform1i(locRippleOnly,rippleOnly ? 1 : 0);
        glUniform1i(locCenterProbe,0);
        glUniform1i(locEmergenceSizeLimit,emergenceMode ? 1 : 0);
        glUniform1f(locHomeX, homeX);
        glUniform1f(locHomeY, homeY);
        glUniform1i(locFollowMouse, cfg.followMouse && !cfg.lightingEffect ? 1 : 0);
        glUniform1f(locPhase, phaseOffset);
        glUniform1f(locPresetOff, presetOffset);
        if (cfg.lightingEffect && !DesktopTransport_Render(desktopTransport,program,GLTex_GetTexture(glTex),fbW,fbH,0.0)) {
            cfg.lightingEffect=false;
            glUniform1i(locLightingEffect,0);
            if (debugLog) fprintf(debugLog,"[Consumption][WARN] Transport warmup failed; using base renderer\n");
        }
        glBindVertexArray(vao); glDrawArrays(GL_TRIANGLE_STRIP,0,4); glBindVertexArray(0);
        glUseProgram(0);
        Bloom_EndScene(bloom, fbW, fbH, bloomActive);
        MacGL_SwapBuffers(wgl);
    }
    if (!rippleOnly && !emergenceMode) MacGL_Show(wgl);

    bool recordingHotkeyRegistered = false;
    if (screenIdx < 0 && !rippleOnly) {
        recordingHotkeyRegistered = MacGL_RegisterRecordingHotkey(wgl);
        if (!recordingHotkeyRegistered && debugLog) {
            fprintf(debugLog, "[RecordingCapture] RegisterEventHotKey failed\n");
            fflush(debugLog);
        }
    }
    // ScreenCaptureKit 已通过 showsCursor = NO 排除光标，捕获的纹理不含光标，
    // 不会出现双重光标，系统光标始终保持正常可用。

    if (debugLog) {
        if (frameLimiter.frameRateLimit() == 0)
            fprintf(debugLog, "[Init] Frame rate limit: unlimited (display refresh)\n");
        else
            fprintf(debugLog, "[Init] Frame rate limit: %d FPS\n",
                    frameLimiter.frameRateLimit());
        fflush(debugLog);
        fprintf(debugLog, "[OK] Ready, entering main loop\n");
        fflush(debugLog);
    }

    // ---- Main loop ----
    double startTime = MacGL_GetTime();
    RippleState ripples;
    RippleInput rippleInput;
    bool rippleWindowVisible = false;
    double lastModeRead = startTime-1.0;
    bool hookFailed = false;
    int emergencePulse = 0;
    EmergenceSchedule emergenceSchedule;
    emergenceSchedule.start(startTime);
    double bornStart = startTime;
    const double BORN_DURATION = 0.8;
    const double DIE_DURATION = emergenceMode ? 1.2 : 0.5;
    float bornProgress = 0.01f;
    ConsumptionState consumption;
    double previousFrameTime = startTime;
    float flowMouseX = -10.0f, flowMouseY = -10.0f, flowMouseEnergy = 0.0f;
    bool exiting = false;
    double exitStart = 0;
    float exitInitialScale = 1;
    bool captureFailureLogged = false;

    while (true) {
        if (rippleParent && ProcessGone(rippleParent)) break;
        if (exiting) {
            // 退出渐出：只处理消息，不检查 shouldClose
            MacGL_DrainMessages(wgl);
        } else {
            bool keepRunning = MacGL_PollEvents(wgl);
            if (keepRunning && SCK_Failed(capture)) {
                // 捕获流被系统中止时桌面纹理不再更新：按关闭处理，由菜单栏 App 重新拉起。
                if (!captureFailureLogged && debugLog) { fprintf(debugLog, "[Capture][WARN] Stream stopped; closing renderer\n"); fflush(debugLog); }
                captureFailureLogged = true;
                keepRunning = false;
            }
            if (!keepRunning) {
                exiting = true;
                exitInitialScale = bornProgress;
                exitStart = MacGL_GetTime();
                wgl.active = true;  // 恢复active，让退出动画能渲染
            }
        }
        int fbW, fbH; MacGL_GetFramebufferSize(wgl, &fbW, &fbH);
        glViewport(0, 0, fbW, fbH);

        double now = MacGL_GetTime();
        if (now-lastModeRead >= 0.25) {
            BlackholeConfig effects;
            LoadAdvancedConfig(effects);
            cfg.rippleMode = effects.rippleMode;
            cfg.diskRenderMode = effects.diskRenderMode;
            cfg.rippleSettings = effects.rippleSettings;
            cfg.emergenceWaitMin = effects.emergenceWaitMin;
            cfg.emergenceWaitMax = effects.emergenceWaitMax;
            lastModeRead = now;
        }
        if (emergenceMode && exiting && !emergenceSchedule.active) break;
        if (emergenceMode && !exiting && emergenceSchedule.active
            && EmergenceFrameAt(now-emergenceSchedule.started).finished) {
            MacGL_Hide(wgl); rippleWindowVisible=false;
            if (emergencePreview) {
                if (debugLog) { fprintf(debugLog,"[Emergence][OK] Completed preview at %.3f seconds\n",now-emergenceSchedule.started); fflush(debugLog); }
                break;
            }
            emergenceSchedule.finish(now,cfg.emergenceWaitMin,cfg.emergenceWaitMax,
                static_cast<float>(rand())/RAND_MAX);
            if (debugLog) { fprintf(debugLog,"[Emergence] Waiting %.3f seconds; window hidden\n",emergenceSchedule.next-now); fflush(debugLog); }
        }
        if (emergenceMode && !exiting && emergenceSchedule.ready(now)) {
            emergenceSchedule.start(now); emergencePulse=0;
            const auto nextSpawn=ResolveMovementSpawn(cfg.spawnPosition,
                0.15f+0.70f*static_cast<float>(rand())/RAND_MAX,
                0.15f+0.70f*static_cast<float>(rand())/RAND_MAX,
                6.2831853f*static_cast<float>(rand())/RAND_MAX,
                60.0f*static_cast<float>(rand())/RAND_MAX);
            homeX=nextSpawn.x; homeY=nextSpawn.y;
            cursorHomeX=homeX; cursorHomeY=homeY; mouseVelX=0; mouseVelY=0;
            phaseOffset=nextSpawn.phaseOffset; presetOffset=nextSpawn.presetOffset;
            previousFrameTime=now;
            if (debugLog) { fprintf(debugLog,"[Emergence] New cycle home=(%.4f,%.4f), phase=%.4f\n",homeX,homeY,phaseOffset); fflush(debugLog); }
        }
        const double emergenceAge=emergenceSchedule.active ? now-emergenceSchedule.started : -1.0;
        const auto emergence=EmergenceFrameAt(emergenceAge);
        if (rippleOnly && (exiting || cfg.rippleMode != 1)) break;
        const bool acceptClicks = !exiting && RippleEnabled(cfg.rippleMode,
            !rippleOnly && MacGL_IsVisible(wgl) && (!emergenceMode || emergence.scale > 0.01f));
        if (!rippleInput.enable(acceptClicks) && !hookFailed) {
            if (debugLog) { fprintf(debugLog,"[Ripple][FAIL] Global mouse monitor unavailable\n"); fflush(debugLog); }
            hookFailed = true;
        }
        if ((!acceptClicks && !emergenceMode) || (emergenceMode && !emergenceSchedule.active && cfg.rippleMode!=1)) ripples.clear();
        rippleInput.drain(ripples,wgl.targetX,wgl.targetY,wgl.pointWidth,wgl.pointHeight,now,cfg.rippleSettings);
        ripples.expire(now);
        if ((rippleOnly || (emergenceMode && !emergenceSchedule.active)) && ripples.count == 0) {
            if (rippleWindowVisible) { MacGL_Hide(wgl); rippleWindowVisible=false; }
            usleep(16000);
            continue;
        }
        if (!exiting && MacGL_TakeRecordingHotkey(wgl)) {
            recordingCaptureRuntimeAllowed = !recordingCaptureRuntimeAllowed;
            MacGL_SetCaptureExcluded(wgl, !recordingCaptureRuntimeAllowed);
            fprintf(stderr, "[RecordingCapture] %s via Ctrl+Option+R\n",
                    recordingCaptureRuntimeAllowed ? "allowed" : "excluded");
        }

        bool captureUpdateDue = !recordingCaptureFrozen && !cfg.lightingEffect;

        // 退出时跳过捕获，避免卡顿
        if (!exiting && captureUpdateDue) {
            if (CVPixelBufferRef frame = SCK_TakeFrame(capture)) uploadFrame(frame);
        }

        float t = static_cast<float>(now - (emergenceMode ? emergenceSchedule.started : startTime));
        const double frameSeconds = std::max(0.0, now - previousFrameTime);
        previousFrameTime = now;
        if (cfg.lightingEffect && !exiting) consumption.advance(frameSeconds);
        flowMouseEnergy *= std::exp(-static_cast<float>(frameSeconds) * 3.5f);
        double flowCursorX = 0, flowCursorY = 0;
        if (cfg.lightingEffect && MacGL_GetCursorPos(&flowCursorX, &flowCursorY)) {
            const float mx = static_cast<float>((flowCursorX - wgl.targetX) / std::max(wgl.pointWidth, 1.0));
            const float my = static_cast<float>((flowCursorY - wgl.targetY) / std::max(wgl.pointHeight, 1.0));
            if (mx >= 0.0f && mx <= 1.0f && my >= 0.0f && my <= 1.0f) {
                if (flowMouseX >= 0.0f && frameSeconds > 0.0) {
                    const float distance = std::hypot(mx-flowMouseX, my-flowMouseY);
                    flowMouseEnergy = std::min(1.0f, flowMouseEnergy + distance*12.0f);
                }
                flowMouseX = mx;
                flowMouseY = my;
            } else { flowMouseX = -10.0f; flowMouseY = -10.0f; }
        }
        float ep = (float)time(nullptr);
        float frameHomeX = homeX;
        float frameHomeY = homeY;
        if (cfg.followMouse && !cfg.lightingEffect) {
            float inertia = cfg.mouseInertia;
            if (inertia < 0.0f) inertia = 0.0f;
            if (inertia > 1.0f) inertia = 1.0f;
            float mouseTargetX = cursorHomeX;
            float mouseTargetY = cursorHomeY;

            double cursorX = 0, cursorY = 0;
            if (MacGL_GetCursorPos(&cursorX, &cursorY)) {
                float targetX = (float)((cursorX - wgl.targetX) / ((wgl.pointWidth > 0) ? wgl.pointWidth : 1.0));
                float targetY = (float)((cursorY - wgl.targetY) / ((wgl.pointHeight > 0) ? wgl.pointHeight : 1.0));
                if (targetX < 0.0f) targetX = 0.0f;
                if (targetX > 1.0f) targetX = 1.0f;
                if (targetY < 0.0f) targetY = 0.0f;
                if (targetY > 1.0f) targetY = 1.0f;
                mouseTargetX = targetX;
                mouseTargetY = targetY;

                if (inertia <= 0.0001f) {
                    cursorHomeX = targetX;
                    cursorHomeY = targetY;
                    mouseVelX = 0.0f;
                    mouseVelY = 0.0f;
                } else {
                    float gravityStrength = cfg.limitMouseOvershoot
                        ? (0.0000025f + 0.0000065f * (1.0f - inertia))
                        : (0.0000045f + 0.0000105f * (1.0f - inertia));
                    float gravitySoftening = cfg.limitMouseOvershoot
                        ? (0.030f + 0.045f * inertia)
                        : (0.024f + 0.035f * inertia);
                    float settleRadius = 0.0045f + 0.0065f * inertia;
                    float settleSpeed = 0.00022f + 0.00018f * inertia;
                    float gravityDeadZone = settleRadius * 1.85f;
                    float maxGravityAccel = 0.00075f + 0.00055f * (1.0f - inertia);
                    float maxGravitySpeed = 0.0065f + 0.0035f * (1.0f - inertia);
                    float farReturnStrength = cfg.limitMouseOvershoot
                        ? (0.00055f + 0.00035f * (1.0f - inertia))
                        : (0.00080f + 0.00065f * (1.0f - inertia));
                    float driftKeep = 0.9960f - 0.0050f * (1.0f - inertia);
                    float maxSeparation = 0.26f + 0.30f * inertia;
                    float worldMargin = 0.04f;

                    float toMouseX = targetX - cursorHomeX;
                    float toMouseY = targetY - cursorHomeY;
                    float mouseDist = sqrtf(toMouseX * toMouseX + toMouseY * toMouseY);
                    float currentSpeed = sqrtf(mouseVelX * mouseVelX + mouseVelY * mouseVelY);

                    if (mouseDist < settleRadius && currentSpeed < settleSpeed) {
                        cursorHomeX = targetX;
                        cursorHomeY = targetY;
                        mouseVelX = 0.0f;
                        mouseVelY = 0.0f;
                    } else if (mouseDist > gravityDeadZone) {
                        float dirX = toMouseX / mouseDist;
                        float dirY = toMouseY / mouseDist;
                        float softenedDist = sqrtf(mouseDist * mouseDist + gravitySoftening * gravitySoftening);
                        float gravityAccel = gravityStrength / (softenedDist * softenedDist);
                        if (cfg.limitMouseOvershoot && gravityAccel > maxGravityAccel) gravityAccel = maxGravityAccel;
                        if (mouseDist > maxSeparation) {
                            gravityAccel += (mouseDist - maxSeparation) * farReturnStrength;
                        }
                        mouseVelX += dirX * gravityAccel;
                        mouseVelY += dirY * gravityAccel;
                    }

                    mouseVelX *= driftKeep;
                    mouseVelY *= driftKeep;

                    float gravitySpeed = sqrtf(mouseVelX * mouseVelX + mouseVelY * mouseVelY);
                    if (cfg.limitMouseOvershoot && gravitySpeed > maxGravitySpeed && gravitySpeed > 0.000001f) {
                        float speedScale = maxGravitySpeed / gravitySpeed;
                        mouseVelX *= speedScale;
                        mouseVelY *= speedScale;
                    }

                    cursorHomeX += mouseVelX;
                    cursorHomeY += mouseVelY;

                    float afterX = cursorHomeX - targetX;
                    float afterY = cursorHomeY - targetY;
                    float afterDist = sqrtf(afterX * afterX + afterY * afterY);
                    if (cfg.limitMouseOvershoot && afterDist > maxSeparation && afterDist > 0.000001f) {
                        float limitScale = maxSeparation / afterDist;
                        cursorHomeX = targetX + afterX * limitScale;
                        cursorHomeY = targetY + afterY * limitScale;

                        float outwardX = afterX / afterDist;
                        float outwardY = afterY / afterDist;
                        float outwardVel = mouseVelX * outwardX + mouseVelY * outwardY;
                        if (outwardVel > 0.0f) {
                            mouseVelX -= outwardX * outwardVel * 0.85f;
                            mouseVelY -= outwardY * outwardVel * 0.85f;
                        }
                    }

                    if (cfg.limitMouseOvershoot) {
                        if (cursorHomeX < -worldMargin) {
                            cursorHomeX = -worldMargin;
                            if (mouseVelX < 0.0f) mouseVelX *= -0.25f;
                        } else if (cursorHomeX > 1.0f + worldMargin) {
                            cursorHomeX = 1.0f + worldMargin;
                            if (mouseVelX > 0.0f) mouseVelX *= -0.25f;
                        }
                        if (cursorHomeY < -worldMargin) {
                            cursorHomeY = -worldMargin;
                            if (mouseVelY < 0.0f) mouseVelY *= -0.25f;
                        } else if (cursorHomeY > 1.0f + worldMargin) {
                            cursorHomeY = 1.0f + worldMargin;
                            if (mouseVelY > 0.0f) mouseVelY *= -0.25f;
                        }
                    }
                }
            }
            frameHomeX = cursorHomeX;
            frameHomeY = cursorHomeY;

            if (inertia > 0.0001f) {
                float wanderRadius = (0.018f + 0.057f * inertia) * 0.45f;
                float wanderX = cosf(t * 0.42f + phaseOffset) * wanderRadius;
                float wanderY = sinf(t * 0.33f + phaseOffset * 1.37f) * wanderRadius * 0.65f;
                frameHomeX += wanderX;
                frameHomeY += wanderY;
            }

            if (inertia > 0.0001f) {
                float frameDx = frameHomeX - mouseTargetX;
                float frameDy = frameHomeY - mouseTargetY;
                float frameDist = sqrtf(frameDx * frameDx + frameDy * frameDy);
                float maxSeparation = 0.26f + 0.30f * inertia;
                if (cfg.limitMouseOvershoot && frameDist > maxSeparation && frameDist > 0.000001f) {
                    float frameScale = maxSeparation / frameDist;
                    frameHomeX = mouseTargetX + frameDx * frameScale;
                    frameHomeY = mouseTargetY + frameDy * frameScale;
                }
            }

            if (cfg.limitMouseOvershoot) {
                float renderMargin = 0.0f;
                if (frameHomeX < -renderMargin) frameHomeX = -renderMargin;
                if (frameHomeX > 1.0f + renderMargin) frameHomeX = 1.0f + renderMargin;
                if (frameHomeY < -renderMargin) frameHomeY = -renderMargin;
                if (frameHomeY > 1.0f + renderMargin) frameHomeY = 1.0f + renderMargin;
            }
        }

        // 黑洞生长/湮灭进度
        if (!exiting) {
            bornProgress = (float)((now - bornStart) / BORN_DURATION);
            if (bornProgress > 1.0f) bornProgress = 1.0f;
            if (bornProgress < 0.01f) bornProgress = 0.01f;
        } else {
            bornProgress = exitInitialScale * (1.0f - static_cast<float>((now - exitStart) / DIE_DURATION));
            if (bornProgress < 0.01f) {
                // 先隐藏窗口，让用户感知瞬间结束，后台再清理资源
                MacGL_Hide(wgl);
                break;
            }
        }

        if (emergenceMode) {
            if (!exiting) bornProgress = emergence.scale;
        }
        const bool bloomActive = Bloom_BeginScene(bloom, fbW, fbH, cfg.lightingEffect || ripples.count > 0 || emergenceMode);
        if (cfg.lightingEffect && !bloomActive) {
            cfg.lightingEffect = false;
            if (debugLog) { fprintf(debugLog, "[Consumption][WARN] HDR unavailable; using base renderer\n"); fflush(debugLog); }
        }
        glUseProgram(program);

        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, GLTex_GetTexture(glTex));
        glUniform1i(locCh0, 0);
        glUniform3f(locRes, (float)fbW, (float)fbH, 0.0f);
        glUniform1f(locTime, t);
        const float movementTime = t * ConsumptionMovementSpeed(cfg.movementSpeed, cfg.lightingEffect);
        glUniform1f(locMovementTime, movementTime);
        const float route = std::clamp(movementTime/18.0f,0.0f,1.0f);
        const float routeEase = route*route*(3.0f-2.0f*route);
        glUniform2f(locConsumeCenter,
                    homeX + (0.5f-homeX)*routeEase,
                    homeY + (0.5f-homeY)*routeEase);
        glUniform1f(locConsumeTime, consumption.elapsed());
        glUniform4f(locFlowMouse, flowMouseX, flowMouseY, flowMouseEnergy, 0.0f);
        glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, formulaTexture);
        glUniform1i(locFormulaTexture, 2);
        glActiveTexture(GL_TEXTURE0);
        glUniform4f(locDate, 0,0,0,ep);

        glUniform1f(loc_uHR, cfg.holeRadius);
        glUniform1f(loc_uDG, cfg.diskGain);
        glUniform1f(loc_uDT, cfg.diskTemp);
        glUniform1f(loc_uEX, cfg.exposure);
        glUniform1f(loc_uSP, cfg.spd);
        glUniform1f(loc_uSG, cfg.starGain);
        glUniform1f(loc_uDI, cfg.diskIncl);
        glUniform1i(loc_uPM, cfg.playMode);
        glUniform1f(loc_uSlot, cfg.slotSec);
        glUniform1i(loc_uPC, cfg.presetCount);
        UploadPresetArrays(program, cfg);
        glUniform1i(locFixedSz, cfg.fixedSize ? 1 : 0);
        glUniform1f(locFixedLvl, cfg.fixedLevel);
        glUniform1i(locGrowEnabled, cfg.growEnabled ? 1 : 0);
        glUniform1f(locInitialSize, cfg.initialSize);
        glUniform1i(locLightingEffect, cfg.lightingEffect ? 1 : 0);
        glUniform1i(locConsumptionFormula, cfg.consumptionFormula ? 1 : 0);
        glUniform1f(locDistortion, cfg.distortion);
        glUniform1f(locBorn, bornProgress);
        glUniform1i(locDiskStyle,cfg.diskRenderMode);
        glUniform1i(locRippleOnly,rippleOnly ? 1 : 0);
        glUniform1i(locCenterProbe,0);
        glUniform1i(locEmergenceSizeLimit,emergenceMode ? 1 : 0);
        glUniform1f(locHomeX, frameHomeX);
        glUniform1f(locHomeY, frameHomeY);
        glUniform1i(locFollowMouse, cfg.followMouse && !cfg.lightingEffect ? 1 : 0);
        glUniform1f(locPhase, phaseOffset);
        glUniform1f(locPresetOff, presetOffset);

        if (emergenceMode && emergenceSchedule.active) {
            const double times[] = {0.3,9.5};
            const int directions[] = {1,-1};
            const float strengths[] = {0.55f,0.40f};
            while (emergencePulse < 2 && ((!exiting && emergenceAge >= times[emergencePulse])
                || (exiting && emergencePulse==1))) {
                // 当前帧配置已经上传，仅两次事件读取 Shader 的真实运动中心。
                float center[4] = {};
                glUniform1i(locCenterProbe,1);
                glViewport(0,0,1,1);
                glBindVertexArray(vao);
                glDrawArrays(GL_TRIANGLE_STRIP,0,4);
                glReadPixels(0,0,1,1,GL_RGBA,GL_FLOAT,center);
                glUniform1i(locCenterProbe,0);
                glViewport(0,0,fbW,fbH);
                ripples.add(center[0],1.0f-center[1],exiting ? now : emergenceSchedule.started+times[emergencePulse],
                    strengths[emergencePulse],directions[emergencePulse]);
                if (debugLog) {
                    fprintf(debugLog,"[Emergence] %s water wave at %.3f seconds center=(%.4f,%.4f) radius=%.5f\n",
                        directions[emergencePulse] > 0 ? "Outward" : "Inward",emergenceAge,
                        center[0],center[1],center[2]);
                    fflush(debugLog);
                }
                ++emergencePulse;
            }
        }

        if (cfg.lightingEffect && !DesktopTransport_Render(desktopTransport,program,GLTex_GetTexture(glTex),fbW,fbH,exiting ? 0.0 : frameSeconds)) {
            cfg.lightingEffect=false;
            glUniform1i(locLightingEffect,0);
            if (debugLog) { fprintf(debugLog,"[Consumption][WARN] Transport frame failed; using base renderer\n"); fflush(debugLog); }
        }
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        glBindVertexArray(0);
        glUseProgram(0);

        Bloom_EndScene(bloom, fbW, fbH, bloomActive,&ripples,now,cfg.lightingEffect);

        MacGL_SwapBuffers(wgl);
        if (emergenceMode && !rippleWindowVisible) { MacGL_Show(wgl); rippleWindowVisible=true; }
        if (rippleOnly && !rippleWindowVisible) { MacGL_Show(wgl); rippleWindowVisible=true; }

        frameLimiter.wait();
    }

    DesktopTransport_Destroy(desktopTransport);
    rippleInput.enable(false);
    Bloom_Destroy(bloom);
    if (debugLog) { fclose(debugLog); debugLog = nullptr; }
    if (formulaTexture) glDeleteTextures(1, &formulaTexture);
    GLTex_Shutdown(glTex);
    if (heldFrame) CVPixelBufferRelease(heldFrame);
    SCK_Destroy(capture);
    glDeleteProgram(program);
    glDeleteVertexArrays(1, &vao);
    glDeleteBuffers(1, &vbo);
    MacGL_Shutdown(wgl);

    // 一屏一黑洞: 请求子渲染器关闭，超时后强制结束。
    KillChildRenderers();
    close(rendererLock);
    return 0;
}

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return RendererMain(argc, argv);
    }
}
