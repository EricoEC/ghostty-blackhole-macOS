#define GL_SILENCE_DEPRECATION

#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <Foundation/Foundation.h>

#include "BlackHoleBridge.h"
#include "../fragment_shader_builder.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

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

// ---------------------------------------------------------------------------
// Pet window
// ---------------------------------------------------------------------------

@interface BlackHolePetView : NSView <NSDraggingDestination>
@property (nonatomic, copy) void (^onSwallow)(NSInteger count);
@end

@implementation BlackHolePetView {
    BOOL _dropActive;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (BOOL)isOpaque { return NO; }

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSPasteboard *pasteboard = sender.draggingPasteboard;
    NSArray<NSURL *> *urls = [pasteboard readObjectsForClasses:@[NSURL.class]
                                                       options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count == 0) return NSDragOperationNone;
    if (!_dropActive) {
        _dropActive = YES;
        [self setNeedsDisplay:YES];
    }
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (_dropActive) {
        _dropActive = NO;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender { return YES; }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                                                                     options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    _dropActive = NO;
    [self setNeedsDisplay:YES];
    if (urls.count == 0) return NO;

    NSInteger swallowed = 0;
    for (NSURL *url in urls) {
        NSURL *result = nil;
        NSError *error = nil;
        if ([[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:&result error:&error]) {
            swallowed += 1;
        } else {
            NSLog(@"[Pet] 无法吞入 %@: %@", url.lastPathComponent, error.localizedDescription);
        }
    }
    if (swallowed > 0 && self.onSwallow) self.onSwallow(swallowed);
    return swallowed > 0;
}
@end

namespace {

CALayer *gBackdropLayer = nil;
CIFilter *gBumpFilter = nil;

struct RenderSession {
    BlackHolePetView *view = nil;
    NSWindow *window = nil;
    NSOpenGLContext *context = nil;
    dispatch_source_t watchdog = nil; // Main queue only
    int width = 0;
    int height = 0;
    Clock::time_point launched = Clock::now();
    std::atomic<Clock::time_point> lastPresented{};
    std::atomic<bool> stop{false};
    std::atomic<bool> finished{false};   // render thread has left the GL context
    std::atomic<bool> presentedOnce{false};
    std::mutex configLock;
    BlackHoleConfig config{};
    std::vector<uint8_t> wallpaperPixels; // Main queue writes, render thread uploads
    std::mutex wallpaperLock;
    std::atomic<bool> wallpaperDirty{false};
    std::atomic<bool> wallpaperReady{false};
};

// Session ownership and window visibility belong to the AppKit main thread.
std::shared_ptr<RenderSession> g_session;
const char *g_error = nullptr;

void teardownOnMain(const std::shared_ptr<RenderSession>& session) {
    if (!session) return;
    session->stop.exchange(true);
    if (session->watchdog) {
        dispatch_source_cancel(session->watchdog);
        session->watchdog = nil;
    }
    if (session->context) {
        [session->context clearDrawable];
    }
    if (session->window) {
        session->window.contentView = nil;
        [session->window orderOut:nil];
        session->window = nil;
    }
    session->view = nil;
    session->context = nil;
    gBackdropLayer = nil;
    gBumpFilter = nil;
}

void stopSession(const std::shared_ptr<RenderSession>& session, const char *error) {
    if (!session) return;
    if (session->stop.exchange(true)) return;
    if (error) g_error = error;
    [session->window orderOut:nil];
}

// ---------------------------------------------------------------------------
// Shader helpers
// ---------------------------------------------------------------------------

GLuint compileShader(GLenum type, const std::string& src) {
    GLuint s = glCreateShader(type);
    const char* c = src.c_str();
    glShaderSource(s, 1, &c, nullptr);
    glCompileShader(s);
    GLint ok = GL_FALSE;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char buf[4096] = {};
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
        char buf[4096] = {};
        glGetProgramInfoLog(p, sizeof(buf), nullptr, buf);
        fprintf(stderr, "[GL] Program link error: %s\n", buf);
        glDeleteProgram(p);
        return 0;
    }
    return p;
}

// The pet draws its own deep-space backdrop instead of reading the screen, so
// the app never needs Screen Recording permission.
bool addOverlayMask(std::string& source) {
    const std::string entry = "void mainImage(";
    const std::string radius = "float rh = HOLE_RADIUS * sz;";
    const std::string swallow = "        fragColor = vec4(consumptionRender(uv, center, rh, L), 1.0);";
    const std::string output = "mainImage(c, fc); fragColor=c; }";
    const std::string restExit = "fragColor = texture(iChannel0, uv);\n        return;";
    const auto entryAt = source.find(entry);
    if (entryAt == std::string::npos || source.find(radius) == std::string::npos ||
        source.find(swallow) == std::string::npos || source.find(output) == std::string::npos) return false;

    source.insert(entryAt, R"GLSL(
uniform int uMacDesktopPet = 0;
float macOverlayAlpha = 1.0;
float macEffectMask(vec2 uv, vec2 center, float aspect, float radius) {
    // A desktop pet owns a real window, so the visible disc must contain the
    // whole accretion disk (which reaches ~3 shadow radii), not just the shadow.
    float inner = radius * 1.02;
    float outer = radius * 2.35;
    float distance = length((uv - center) * vec2(aspect, 1.0));
    return 1.0 - smoothstep(inner, outer, distance);
}
)GLSL");

    // A resting hole must not paint an opaque backdrop either.
    const size_t restAt = source.find(restExit);
    if (restAt != std::string::npos) {
        source.replace(restAt, restExit.size(),
                       "if (uMacDesktopPet != 0) { fragColor = vec4(0.0); return; }\n"
                       "        fragColor = texture(iChannel0, uv);\n        return;");
    }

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

// ---------------------------------------------------------------------------
// Procedural deep-space backdrop
// ---------------------------------------------------------------------------

uint32_t rngState = 0x9E3779B9u;
inline float rnd() {
    rngState ^= rngState << 13;
    rngState ^= rngState >> 17;
    rngState ^= rngState << 5;
    return (rngState & 0x00FFFFFFu) / 16777215.0f;
}

std::vector<uint8_t> buildStarfield(int w, int h) {
    std::vector<float> rgb(size_t(w) * h * 3, 0.0f);
    // Deep space base: near-black with a faint violet/blue gradient.
    for (int y = 0; y < h; ++y) {
        float v = float(y) / float(h - 1);
        for (int x = 0; x < w; ++x) {
            float u = float(x) / float(w - 1);
            float d = std::hypot(u - 0.5f, v - 0.45f) * 1.6f;
            float glow = std::exp(-d * d * 2.2f);
            size_t i = (size_t(y) * w + x) * 3;
            rgb[i + 0] = 0.002f + 0.0035f * glow + 0.0015f * v;
            rgb[i + 1] = 0.002f + 0.0028f * glow + 0.0022f * (1.0f - v);
            rgb[i + 2] = 0.004f + 0.0055f * glow + 0.0040f * (1.0f - v);
        }
    }
    // Soft nebulae.
    rngState = 0x1234567u;
    for (int n = 0; n < 7; ++n) {
        float cx = rnd() * w, cy = rnd() * h;
        float rx = (0.10f + rnd() * 0.22f) * w;
        float ry = (0.06f + rnd() * 0.16f) * h;
        float hue = rnd();
        float tint[3] = {
            0.35f + 0.45f * hue,
            0.18f + 0.30f * (1.0f - hue),
            0.55f + 0.35f * hue,
        };
        float amp = 0.006f + rnd() * 0.012f;
        for (int y = 0; y < h; ++y) {
            float dy = (y - cy) / ry;
            for (int x = 0; x < w; ++x) {
                float dx = (x - cx) / rx;
                float f = std::exp(-(dx * dx + dy * dy) * 1.6f);
                if (f < 0.002f) continue;
                size_t i = (size_t(y) * w + x) * 3;
                rgb[i + 0] += tint[0] * amp * f;
                rgb[i + 1] += tint[1] * amp * f;
                rgb[i + 2] += tint[2] * amp * f;
            }
        }
    }
    // Stars: mostly faint, a few bright with a soft halo.
    rngState = 0xB16B00B5u;
    const int starCount = std::max(600, (w * h) / 2200);
    for (int s = 0; s < starCount; ++s) {
        int sx = int(rnd() * w), sy = int(rnd() * h);
        float mag = std::pow(rnd(), 3.0f);
        float bright = 0.20f + 0.95f * mag;
        float temp = rnd();
        float sr = 0.75f + 0.25f * temp;
        float sg = 0.80f + 0.15f * temp;
        float sb = 1.0f;
        int radius = mag > 0.72f ? 2 : 1;
        for (int dy = -radius; dy <= radius; ++dy) {
            for (int dx = -radius; dx <= radius; ++dx) {
                int px = (sx + dx + w) % w;
                int py = (sy + dy + h) % h;
                float falloff = (radius == 2) ? std::exp(-float(dx * dx + dy * dy) * 0.55f) : 1.0f;
                size_t i = (size_t(py) * w + px) * 3;
                rgb[i + 0] += sr * bright * falloff;
                rgb[i + 1] += sg * bright * falloff;
                rgb[i + 2] += sb * bright * falloff;
            }
        }
    }
    std::vector<uint8_t> out(size_t(w) * h * 4);
    for (size_t p = 0, n = size_t(w) * h; p < n; ++p) {
        for (int c = 0; c < 3; ++c) {
            float v = rgb[p * 3 + c];
            v = v / (1.0f + v); // soft roll-off keeps bright stars from clipping hard
            out[p * 4 + c] = uint8_t(std::clamp(v * 255.0f, 0.0f, 255.0f));
        }
        out[p * 4 + 3] = 255;
    }
    return out;
}

GLuint uploadStarfield() {
    const int w = 1024, h = 1024;
    std::vector<uint8_t> pixels = buildStarfield(w, h);
    GLuint tex = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    // Escaping rays sample far outside the sheet; mirroring keeps the field
    // seamless instead of smearing the border pixels across the window.
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_MIRRORED_REPEAT);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_MIRRORED_REPEAT);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    return tex;
}

// ---------------------------------------------------------------------------
// Window setup
// ---------------------------------------------------------------------------


// ---------------------------------------------------------------------------
// Desktop wallpaper as the lens backdrop
// ---------------------------------------------------------------------------
// Reading the wallpaper file needs no privacy grant: the pet never looks at the
// screen. Cropping the wallpaper to the window's own screen rect means the
// lensed image lines up with what surrounds the window, so the hole reads as a
// real puncture in the desktop instead of a sticker.
bool buildWallpaperPixels(NSRect windowFrame, NSRect screenFrame, NSScreen *screen,
                          int outW, int outH, std::vector<uint8_t>& out) {
    if (outW <= 0 || outH <= 0 || screenFrame.size.width <= 0 || screenFrame.size.height <= 0) return false;
    NSURL *url = [[NSWorkspace sharedWorkspace] desktopImageURLForScreen:screen];
    if (!url) return false;
    NSImage *image = [[NSImage alloc] initWithContentsOfURL:url];
    if (!image) return false;
    CGImageRef cg = [image CGImageForProposedRect:NULL context:NULL hints:NULL];
    if (!cg) return false;
    const size_t imgW = CGImageGetWidth(cg), imgH = CGImageGetHeight(cg);
    if (imgW < 8 || imgH < 8) return false;

    // macOS draws the wallpaper aspect-filled across the whole screen.
    const double sw = screenFrame.size.width, sh = screenFrame.size.height;
    const double scale = std::max(sw / double(imgW), sh / double(imgH));
    const double drawnW = imgW * scale, drawnH = imgH * scale;
    const double offX = (sw - drawnW) * 0.5, offY = (sh - drawnH) * 0.5;

    const double wx = windowFrame.origin.x - screenFrame.origin.x;
    const double wyTop = sh - (windowFrame.origin.y - screenFrame.origin.y) - windowFrame.size.height;

    CGRect src = CGRectMake((wx - offX) / scale, (wyTop - offY) / scale,
                            windowFrame.size.width / scale, windowFrame.size.height / scale);
    src.origin.x = std::max(0.0, std::min(src.origin.x, double(imgW) - 1.0));
    src.origin.y = std::max(0.0, std::min(src.origin.y, double(imgH) - 1.0));
    src.size.width = std::max(1.0, std::min(src.size.width, double(imgW) - src.origin.x));
    src.size.height = std::max(1.0, std::min(src.size.height, double(imgH) - src.origin.y));

    CGImageRef cropped = CGImageCreateWithImageInRect(cg, CGRectIntegral(src));
    if (!cropped) return false;

    out.assign(size_t(outW) * outH * 4, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(out.data(), outW, outH, 8, size_t(outW) * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) { CGImageRelease(cropped); return false; }
    // Flip so data row 0 is the image top: the shader samples v=0 at the top.
    CGContextTranslateCTM(ctx, 0, outH);
    CGContextScaleCTM(ctx, 1, -1);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, outW, outH), cropped);
    CGContextRelease(ctx);
    CGImageRelease(cropped);

    // The lens backdrop must read as deep space, not as a bright wallpaper
    // poster: dim it and sink the rim into black so the accretion disk and the
    // photon ring stay the brightest things on screen.
    const float cx = outW * 0.5f, cy = outH * 0.5f;
    const float invW = 1.0f / float(std::min(outW, outH));
    const float dimEnv = getenv("BLACKHOLE_DIM") ? float(atof(getenv("BLACKHOLE_DIM"))) : 0.42f;
    for (int y = 0; y < outH; ++y) {
        for (int x = 0; x < outW; ++x) {
            const float dx = (x + 0.5f - cx) * invW;
            const float dy = (y + 0.5f - cy) * invW;
            const float r = std::sqrt(dx * dx + dy * dy) * 2.0f;
            const float t = std::clamp((r - 0.30f) / 0.55f, 0.0f, 1.0f);
            const float k = dimEnv * (1.0f - 0.92f * t * t);
            const size_t i = (size_t(y) * outW + x) * 4;
            for (int c = 0; c < 3; ++c) {
                out[i + c] = uint8_t(std::clamp(float(out[i + c]) * k, 0.0f, 255.0f));
            }
        }
    }
    // A photo wallpaper is low-frequency: lensing it just smears. Sprinkling
    // real stars on top gives the geodesics something sharp to bend into arcs,
    // which is what makes the distortion read at all.
    {
        uint32_t seed = 0xC0FFEE11u;
        auto rr = [&seed]() {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
            return (seed & 0x00FFFFFFu) / 16777215.0f;
        };
        const int count = std::max(400, (outW * outH) / 900);
        for (int i = 0; i < count; ++i) {
            const int x = int(rr() * outW), y = int(rr() * outH);
            const float mag = std::pow(rr(), 3.2f);
            const float b = 0.10f + 0.90f * mag;
            const float warm = rr();
            const size_t px = (size_t(y) * outW + x) * 4;
            for (int c = 0; c < 3; ++c) {
                const float tint = (c == 0) ? (0.80f + 0.20f * warm)
                                 : (c == 1) ? (0.84f + 0.08f * warm) : 1.0f;
                out[px + c] = uint8_t(std::clamp(float(out[px + c]) + 255.0f * b * tint, 0.0f, 255.0f));
            }
        }
    }
    return true;
}

GLuint uploadWallpaper(const std::vector<uint8_t>& pixels, int w, int h) {
    GLuint tex = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_MIRRORED_REPEAT);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_MIRRORED_REPEAT);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    return tex;
}

static NSSize petSize() {
    const char *env = getenv("BLACKHOLE_PET_SIZE");
    CGFloat side = env ? atof(env) : 720.0;
    side = std::clamp(side, 240.0, 900.0);
    return NSMakeSize(side, side);
}

static NSScreen *primaryScreen() {
    // screens.firstObject is the display with the menu bar; mainScreen follows
    // the key window and can sit on a secondary display.
    return NSScreen.screens.firstObject ?: NSScreen.mainScreen;
}

static NSRect defaultPetFrame() {
    NSScreen *screen = primaryScreen();
    if (!screen) return NSMakeRect(0, 0, 440, 440);
    const NSSize size = petSize();
    const NSRect visible = screen.visibleFrame;
    return NSMakeRect(NSMidX(visible) - size.width / 2.0,
                      NSMinY(visible) + 80,
                      size.width, size.height);
}


// ---------------------------------------------------------------------------
// Live backdrop distortion (no screen-capture permission required)
// ---------------------------------------------------------------------------
void attachBackdrop(NSView *host, NSSize size) {
    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    if (!backdropClass) return;
    CALayer *backdrop = [[backdropClass alloc] init];
    backdrop.frame = CGRectMake(0, 0, size.width, size.height);
    backdrop.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;

    // One bump only dents the backdrop. Compounding pinches with shrinking
    // radii drives the field toward a 1/r funnel, which is what makes text
    // stretch into concentric arcs the way a real lens does.
    const double side = std::min(size.width, size.height);
    NSMutableArray *chain = [NSMutableArray array];
    const double radii[] = {0.165, 0.125, 0.090, 0.060, 0.036};
    for (int i = 0; i < 5; ++i) {
        CIFilter *f = [CIFilter filterWithName:@"CIBumpDistortion"];
        if (!f) continue;
        [f setValue:[CIVector vectorWithX:size.width * 0.5 Y:size.height * 0.5] forKey:kCIInputCenterKey];
        [f setValue:@(side * radii[i]) forKey:kCIInputRadiusKey];
        [f setValue:@(-1.0) forKey:kCIInputScaleKey];
        [chain addObject:f];
    }
    backdrop.filters = chain;
    backdrop.masksToBounds = NO;
    [host.layer addSublayer:backdrop];
    gBackdropLayer = backdrop;
    gBumpFilter = chain.firstObject;
}

void updateBackdropForWindow(NSWindow *window) {
    if (!gBackdropLayer || !gBumpFilter) return;
    const CGFloat w = window.frame.size.width, h = window.frame.size.height;
    gBackdropLayer.frame = CGRectMake(0, 0, w, h);
    const double side = std::min(w, h);
    for (CIFilter *f in gBackdropLayer.filters) {
        [f setValue:[CIVector vectorWithX:w * 0.5 Y:h * 0.5] forKey:kCIInputCenterKey];
    }
    (void)side;
}

const char *prepareWindow(RenderSession& session, NSRect frame) {
    const NSOpenGLPixelFormatAttribute attributes[] = {
        NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion4_1Core,
        NSOpenGLPFAAccelerated, NSOpenGLPFADoubleBuffer,
        NSOpenGLPFAColorSize, 24, NSOpenGLPFAAlphaSize, 8,
        NSOpenGLPFADepthSize, 0, 0
    };
    NSOpenGLPixelFormat *format = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    if (!format) return "无法建立 OpenGL 像素格式。";
    session.context = [[NSOpenGLContext alloc] initWithFormat:format shareContext:nil];
    CGLContextObj context = session.context.CGLContextObj;
    if (!context) return "无法建立 OpenGL 图形上下文。";

    session.window = [[NSWindow alloc] initWithContentRect:frame
                                                styleMask:NSWindowStyleMaskBorderless
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    NSWindow *window = session.window;
    window.releasedWhenClosed = NO;
    window.opaque = NO;
    window.hasShadow = NO;
    window.backgroundColor = NSColor.clearColor;
    window.level = NSFloatingWindowLevel; // a pet floats above app windows
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorStationary |
                                NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorIgnoresCycle;
    window.ignoresMouseEvents = NO; // drag + file drop need real mouse input
    window.movableByWindowBackground = YES;
    window.hidesOnDeactivate = NO;
    [window setFrameAutosaveName:@"BlackHolePetFrame"];
    BlackHolePetView *view = [[BlackHolePetView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    view.wantsLayer = YES;
    view.layer.backgroundColor = NSColor.clearColor.CGColor;
    view.onSwallow = ^(NSInteger count) {
        if (count > 0) {
            [[NSNotificationCenter defaultCenter] postNotificationName:@"BlackHolePetDidSwallow"
                                                                object:nil
                                                              userInfo:@{@"count": @(count)}];
        }
    };
    session.view = view;
    window.contentView = view;

    // The compositor hands a CABackdropLayer the pixels actually behind this
    // window — other apps' text included — with no screen-recording grant. A
    // bump distortion turns that backdrop into a real gravitational funnel,
    // which is the whole point of the effect.
    attachBackdrop(view, frame.size);

    // GL renders only the shadow and the disk, above the distorted backdrop.
    NSView *glView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    glView.wantsLayer = YES;
    glView.layer.backgroundColor = NSColor.clearColor.CGColor;
    glView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [view addSubview:glView];

    [window orderFront:nil];

    // A stale autosaved frame must never park the pet off-screen: it has to be
    // fully inside the visible area and the size must match the current setting.
    if (NSScreen *scr = primaryScreen()) {
        NSRect vis = scr.visibleFrame;
        NSRect f = window.frame;
        f.size = petSize();
        if (!NSContainsRect(vis, f)) {
            f = defaultPetFrame();
        }
        f.origin.x = std::clamp(f.origin.x, NSMinX(vis), std::max(NSMinX(vis), NSMaxX(vis) - f.size.width));
        f.origin.y = std::clamp(f.origin.y, NSMinY(vis), std::max(NSMinY(vis), NSMaxY(vis) - f.size.height));
        [window setFrame:f display:NO];
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [session.context setView:glView];
#pragma clang diagnostic pop
    [session.context update];

    const GLint transparent = 0;
    const GLint backingSize[] = {session.width, session.height};
    if (CGLSetParameter(context, kCGLCPSurfaceOpacity, &transparent) != kCGLNoError ||
        CGLSetParameter(context, kCGLCPSurfaceBackingSize, backingSize) != kCGLNoError ||
        CGLEnable(context, kCGLCESurfaceBackingSize) != kCGLNoError) {
        return "无法配置透明桌宠窗口。";
    }
    return nullptr;
}

// ---------------------------------------------------------------------------
// Render loop
// ---------------------------------------------------------------------------

const char *renderFrames(RenderSession& session, CGLContextObj context) {
    const int fbW = session.width;
    const int fbH = session.height;
    std::string fragSource;
    bool consumptionAvail = false;
    if (!BuildFragmentShader(fragSource, stderr, consumptionAvail, true) || !addOverlayMask(fragSource)) {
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

    const GLuint skyTex = uploadStarfield();
    GLuint blackTex = 0;
    {
        const uint8_t zero[4] = {0, 0, 0, 255};
        glGenTextures(1, &blackTex);
        glBindTexture(GL_TEXTURE_2D, blackTex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, zero);
    }
    GLuint wallpaperTex = 0;
    session.wallpaperDirty.store(true);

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

    // Pet-mode calibration: the shader was written for a full-screen canvas, so
    // pin the hole to the window centre and shrink it to a pet-sized object.
    GLint locBorn = glGetUniformLocation(mainProgram, "uBornProgress");
    GLint locFixedSize = glGetUniformLocation(mainProgram, "uFixedSize");
    GLint locFixedLevel = glGetUniformLocation(mainProgram, "uFixedLevel");
    GLint locGrowEnabled = glGetUniformLocation(mainProgram, "uGrowEnabled");
    GLint locInitialSize = glGetUniformLocation(mainProgram, "uInitialSize");
    GLint locFollowMouse = glGetUniformLocation(mainProgram, "uFollowMouse");
    GLint locHomeX = glGetUniformLocation(mainProgram, "uHomeX");
    GLint locHomeY = glGetUniformLocation(mainProgram, "uHomeY");
    GLint locDistortion = glGetUniformLocation(mainProgram, "uDistortion");
    GLint locEmergence = glGetUniformLocation(mainProgram, "uEmergenceSizeLimit");
    GLint locRandPhase = glGetUniformLocation(mainProgram, "uRandPhase");

    const char *dumpPath = getenv("BLACKHOLE_DUMP");
    int dumpedFrame = -1;

    const float gainScale = getenv("BLACKHOLE_GAIN_SCALE") ? atof(getenv("BLACKHOLE_GAIN_SCALE")) : 0.45f;
    const float expoScale = getenv("BLACKHOLE_EXPO_SCALE") ? atof(getenv("BLACKHOLE_EXPO_SCALE")) : 0.72f;
    int presetOverride = getenv("BLACKHOLE_PRESET") ? atoi(getenv("BLACKHOLE_PRESET")) : -1;
    auto startTime = Clock::now();
    auto previousFrame = startTime;
    int frameIndex = 0;
    const char *error = nullptr;

    while (!session.stop) {
        BlackHoleConfig cfg;
        {
            std::lock_guard<std::mutex> lock(session.configLock);
            cfg = session.config;
        }

        const auto now = Clock::now();
        const float t = std::chrono::duration<float>(now - startTime).count();
        const double elapsed = std::chrono::duration<double>(now - previousFrame).count();
        previousFrame = now;

        glUseProgram(mainProgram);
        glViewport(0, 0, fbW, fbH);
        glClearColor(0, 0, 0, 0);
        glClear(GL_COLOR_BUFFER_BIT);

        glUniform3f(locRes, static_cast<float>(fbW), static_cast<float>(fbH), 1.0f);
        glUniform1f(locTime, t);
        glUniform1f(locMovement, t);
        glUniform1f(locConsumeTime, t);
        glUniform1i(locPet, 1);
        glUniform1i(locFormulaEnabled, 0);
        glUniform1i(locTransportReady, 0);
        glUniform1i(locTransportPhaseReady, 0);
        if (session.wallpaperDirty.exchange(false) && session.wallpaperReady.load()) {
            std::lock_guard<std::mutex> lock(session.wallpaperLock);
            if (wallpaperTex) { glDeleteTextures(1, &wallpaperTex); wallpaperTex = 0; }
            if (!session.wallpaperPixels.empty()) {
                wallpaperTex = uploadWallpaper(session.wallpaperPixels, fbW, fbH);
            }
        }
        if (locCh0 >= 0) {
            glActiveTexture(GL_TEXTURE0);
            // With a live backdrop layer the shader must paint only the hole:
            // a black sky keeps the disk and the shadow, everything else stays
            // transparent so the distorted backdrop shows through.
            const GLuint sky = gBackdropLayer ? blackTex : (wallpaperTex ? wallpaperTex : skyTex);
            glBindTexture(GL_TEXTURE_2D, sky);
            glUniform1i(locCh0, 0);
        }
        const int effectMode = getenv("BLACKHOLE_EFFECT") ? atoi(getenv("BLACKHOLE_EFFECT")) : cfg.effect;
        if (locLightingEffect >= 0) glUniform1i(locLightingEffect, effectMode == 1 ? 1 : 0);

        int pIdx = presetOverride >= 0 ? presetOverride : ((cfg.presetIndex >= 0 && cfg.presetIndex < 16) ? cfg.presetIndex : 0);
        pIdx = std::clamp(pIdx, 0, 15);
        const DiskPreset& p = DEFAULT_PRESETS[pIdx];

        // A pet is a fixed-size object on screen; ignore the fill-the-screen
        // growth curve and keep the disk comfortably inside the window.
        // rh = TOKEN_AREA_MAX-derived radius * (HOLE_RADIUS / 0.08), so a dial
        // of ~0.031 lands the shadow at ~0.155 of the window side.
        const float petRadius = cfg.holeRadius > 0 ? std::clamp(cfg.holeRadius, 0.012f, 0.028f) : 0.024f;
        if (locHoleRadius >= 0) glUniform1f(locHoleRadius, petRadius);
        if (locBorn >= 0) glUniform1f(locBorn, 1.0f);
        if (locFixedSize >= 0) glUniform1i(locFixedSize, 1);
        if (locFixedLevel >= 0) glUniform1f(locFixedLevel, 1.0f);
        if (locGrowEnabled >= 0) glUniform1i(locGrowEnabled, 0);
        if (locInitialSize >= 0) glUniform1f(locInitialSize, 1.0f);
        if (locFollowMouse >= 0) glUniform1i(locFollowMouse, 1);
        if (locHomeX >= 0) glUniform1f(locHomeX, 0.5f);
        if (locHomeY >= 0) glUniform1f(locHomeY, 0.5f);
        if (locDistortion >= 0) glUniform1f(locDistortion, 1.0f);
        if (locEmergence >= 0) glUniform1i(locEmergence, 0);
        if (locRandPhase >= 0) glUniform1f(locRandPhase, 0.0f);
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
        const float petGain = p.gain * gainScale;
        const float petExpo = p.expo * expoScale;
        if (locPresetGain >= 0) glUniform1fv(locPresetGain, 1, &petGain);
        if (locPresetContr >= 0) glUniform1fv(locPresetContr, 1, &p.contr);
        if (locPresetWind >= 0) glUniform1fv(locPresetWind, 1, &p.wind);
        if (locPresetSpd >= 0) glUniform1fv(locPresetSpd, 1, &p.speed);
        if (locPresetExpo >= 0) glUniform1fv(locPresetExpo, 1, &petExpo);
        if (locPresetStar >= 0) glUniform1fv(locPresetStar, 1, &p.star);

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
        session.presentedOnce.store(true);

        if (dumpPath) {
            const int wanted = getenv("BLACKHOLE_DUMP_FRAME") ? atoi(getenv("BLACKHOLE_DUMP_FRAME")) : 45;
            if (dumpedFrame < 0 && std::abs(frameIndex - wanted) <= 1) {
                std::vector<uint8_t> px(size_t(fbW) * fbH * 4);
                glBindFramebuffer(GL_FRAMEBUFFER, 0);
                glReadPixels(0, 0, fbW, fbH, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
                std::string png = std::string(dumpPath);
                FILE *f = fopen(png.c_str(), "wb");
                if (f) {
                    // 32-bit BMP: no dependency on an image library, straight from GL.
                    const int rowBytes = fbW * 4;
                    const int imageSize = rowBytes * fbH;
                    const int fileSize = 54 + imageSize;
                    uint8_t header[54] = {};
                    header[0] = 'B'; header[1] = 'M';
                    memcpy(header + 2, &fileSize, 4);
                    const int offset = 54; memcpy(header + 10, &offset, 4);
                    const int dib = 40; memcpy(header + 14, &dib, 4);
                    memcpy(header + 18, &fbW, 4);
                    memcpy(header + 22, &fbH, 4);
                    const uint16_t planes = 1, bpp = 32; memcpy(header + 26, &planes, 2); memcpy(header + 28, &bpp, 2);
                    memcpy(header + 34, &imageSize, 4);
                    fwrite(header, 1, 54, f);
                    for (int y = fbH - 1; y >= 0; --y) {
                        fwrite(px.data() + size_t(y) * rowBytes, 1, rowBytes, f);
                    }
                    fclose(f);
                }
                dumpedFrame = frameIndex;
                fprintf(stderr, "[GL] dumped frame %d to %s\n", frameIndex, dumpPath);
            }
        }
        frameIndex += 1;

        const int targetFps = std::clamp(cfg.fpsLimit > 0 ? cfg.fpsLimit : 30, 15, 60);
        std::this_thread::sleep_until(now + std::chrono::microseconds(1000000 / targetFps));
    }

    if (blackTex) glDeleteTextures(1, &blackTex);
    if (wallpaperTex) glDeleteTextures(1, &wallpaperTex);
    glDeleteTextures(1, &skyTex);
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
        session->finished.store(true);

        // One cleanup path only. The block captures a raw pointer-free snapshot
        // so a concurrent stop cannot leave us with a dangling window.
        dispatch_async(dispatch_get_main_queue(), ^{
            auto active = g_session;
            if (!active || active != session) { return; }
            stopSession(session, error);
            teardownOnMain(session);
            g_session.reset();
        });
    }
}

} // namespace

extern "C" {

NSString * const BlackHolePetDidSwallowFiles = @"BlackHolePetDidSwallow";

void BlackHole_GetDefaultConfig(BlackHoleConfig* cfg) {
    if (!cfg) return;
    cfg->mode = 0;          // 桌宠常驻
    cfg->effect = 1;        // 持续吞噬（壁纸输运）
    cfg->presetIndex = 3;   // Face-on Ember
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
    cfg->exitOnActivity = false;
}

bool BlackHole_Start(const BlackHoleConfig* cfg) {
    if (g_session) return !g_session->stop;
    g_error = nullptr;

    auto session = std::make_shared<RenderSession>();
    if (cfg) session->config = *cfg;
    else BlackHole_GetDefaultConfig(&session->config);

    const NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    const CGFloat scale = screen ? std::min<CGFloat>(screen.backingScaleFactor, 2.0) : 1.0;
    const NSSize size = petSize();
    session->width = std::max(1, static_cast<int>(std::lround(size.width * scale)));
    session->height = std::max(1, static_cast<int>(std::lround(size.height * scale)));

    if (const char *error = prepareWindow(*session, defaultPetFrame())) {
        teardownOnMain(session);
        g_error = error;
        return false;
    }
    CGLContextObj context = session->context.CGLContextObj;

    g_session = session;

    {
        std::vector<uint8_t> pixels;
        const NSScreen *target = session->window.screen ?: screen;
        if (target && buildWallpaperPixels(session->window.frame, target.frame,
                                           const_cast<NSScreen *>(target),
                                           session->width, session->height, pixels)) {
            std::lock_guard<std::mutex> lock(session->wallpaperLock);
            session->wallpaperPixels = std::move(pixels);
            session->wallpaperReady.store(true);
        }
    }

    // The lens backdrop must follow the window: moving the pet re-crops the
    // wallpaper for the new screen rect, so the distorsion stays aligned.
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidMoveNotification
                                                      object:session->window
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        auto active = g_session;
        if (!active || !active->window) return;
        NSScreen *scr = active->window.screen ?: NSScreen.mainScreen;
        if (!scr) return;
        std::vector<uint8_t> pixels;
        if (buildWallpaperPixels(active->window.frame, scr.frame, scr, active->width, active->height, pixels)) {
            std::lock_guard<std::mutex> lock(active->wallpaperLock);
            active->wallpaperPixels = std::move(pixels);
            active->wallpaperReady.store(true);
            active->wallpaperDirty.store(true);
        }
    }];

    // Keep the pet on screen when displays change.
    NSWindow *window = session->window;
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidChangeScreenParametersNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        auto active = g_session;
        if (!active || !active->window) return;
        NSRect frame = active->window.frame;
        NSScreen *target = active->window.screen ?: NSScreen.mainScreen;
        if (!target) return;
        NSRect visible = target.visibleFrame;
        frame.origin.x = std::clamp(frame.origin.x, NSMinX(visible), std::max(NSMinX(visible), NSMaxX(visible) - frame.size.width));
        frame.origin.y = std::clamp(frame.origin.y, NSMinY(visible), std::max(NSMinY(visible), NSMaxY(visible) - frame.size.height));
        [active->window setFrame:frame display:NO];
    }];
    (void)window;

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
    if (!g_session) return;
    auto session = g_session;
    stopSession(session, nullptr);
    // Releasing the CGL context under a running render thread crashes inside
    // glDeleteTextures, so give the loop a bounded chance to leave first.
    for (int i = 0; i < 400 && !session->finished.load(); ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    teardownOnMain(session);
    g_session.reset();
    g_error = nullptr;
}

void BlackHole_SetVisible(bool visible) {
    if (!g_session || !g_session->window) return;
    if (visible) [g_session->window orderFront:nil];
    else [g_session->window orderOut:nil];
}

void BlackHole_CenterPet(void) {
    if (!g_session || !g_session->window) return;
    NSScreen *screen = g_session->window.screen ?: NSScreen.mainScreen;
    if (!screen) return;
    NSRect visible = screen.visibleFrame;
    NSRect frame = g_session->window.frame;
    frame.origin.x = NSMidX(visible) - frame.size.width / 2.0;
    frame.origin.y = NSMinY(visible) + 80;
    [g_session->window setFrame:frame display:YES];
    [g_session->window saveFrameUsingName:@"BlackHolePetFrame"];
}

BlackHoleState BlackHole_GetState(void) {
    if (!g_session) return BlackHoleStateStopped;
    if (g_session->stop) return BlackHoleStateStopping;
    return g_session->presentedOnce.load() ? BlackHoleStateRunning : BlackHoleStateStarting;
}

const char* BlackHole_GetError(void) { return g_error; }

double BlackHole_GetIdleSeconds(void) {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,
                                                  kCGAnyInputEventType);
}

const char* BlackHole_GetPresetName(int index) {
    if (index >= 0 && index < 16) return DEFAULT_PRESET_NAMES[index];
    return "Custom";
}

}
