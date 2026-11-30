// gl_texture_mac.mm  捕获帧 -> 桌面纹理（原版 gl_texture.cpp 的 macOS 翻译）
#include "gl_texture_mac.h"
#include <IOSurface/IOSurface.h>
#include <OpenGL/CGLIOSurface.h>
#include <cstdio>
#include <vector>

namespace {

const char* kBlitVertex = R"GLSL(#version 330 core
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
)GLSL";

// 帧缓冲第 y 行直接对应捕获帧第 (y - dstY) 行：两者都以屏幕顶部为第 0 行。
const char* kBlitFragment = R"GLSL(#version 330 core
uniform sampler2DRect source;
uniform vec2 offset;
out vec4 fragColor;
void main() {
    fragColor = vec4(texture(source, gl_FragCoord.xy - offset).rgb, 1.0);
}
)GLSL";

GLuint compile(GLenum type, const char* source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok == GL_TRUE) return shader;
    char log[2048] = {};
    glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    fprintf(stderr, "[Tex][FAIL] Blit shader: %s\n", log);
    glDeleteShader(shader);
    return 0;
}

} // namespace

bool GLTex_Init(GLTextureUpload& gt, int width, int height) {
    gt.active = false;
    gt.width  = width;
    gt.height = height;

    glGenTextures(1, &gt.tex);
    glBindTexture(GL_TEXTURE_2D, gt.tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    std::vector<unsigned char> defaultData(static_cast<size_t>(width) * height * 4, 128);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0,
                 GL_BGRA, GL_UNSIGNED_BYTE, defaultData.data());
    glBindTexture(GL_TEXTURE_2D, 0);

    glGenFramebuffers(1, &gt.fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, gt.fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, gt.tex, 0);
    const bool complete = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    glBindFramebuffer(GL_FRAMEBUFFER, 0);

    glGenTextures(1, &gt.surface);
    glGenVertexArrays(1, &gt.vao);

    GLuint vs = compile(GL_VERTEX_SHADER, kBlitVertex);
    GLuint fs = compile(GL_FRAGMENT_SHADER, kBlitFragment);
    if (vs && fs) {
        gt.program = glCreateProgram();
        glAttachShader(gt.program, vs);
        glAttachShader(gt.program, fs);
        glLinkProgram(gt.program);
        GLint linked = GL_FALSE;
        glGetProgramiv(gt.program, GL_LINK_STATUS, &linked);
        if (!linked) { glDeleteProgram(gt.program); gt.program = 0; }
    }
    if (vs) glDeleteShader(vs);
    if (fs) glDeleteShader(fs);
    if (gt.program) {
        gt.locSource = glGetUniformLocation(gt.program, "source");
        gt.locOffset = glGetUniformLocation(gt.program, "offset");
    }

    gt.active = complete && gt.program && glGetError() == GL_NO_ERROR;
    fprintf(stderr, "[Tex] Texture %s: %dx%d (initialized with default content)\n",
            gt.active ? "ready" : "FAILED", width, height);
    return gt.active;
}

bool GLTex_UploadPixelBuffer(GLTextureUpload& gt, CGLContextObj context, CVPixelBufferRef frame,
                             int dstX, int dstY) {
    if (!gt.active || !frame) return false;
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(frame);
    if (!surface) return false;
    const int w = static_cast<int>(IOSurfaceGetWidth(surface));
    const int h = static_cast<int>(IOSurfaceGetHeight(surface));
    if (w <= 0 || h <= 0) return false;

    GLint previousFbo = 0, previousProgram = 0, previousVao = 0, previousActive = 0;
    GLint previousRect = 0, viewport[4] = {};
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &previousFbo);
    glGetIntegerv(GL_CURRENT_PROGRAM, &previousProgram);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &previousVao);
    glGetIntegerv(GL_ACTIVE_TEXTURE, &previousActive);
    glGetIntegerv(GL_VIEWPORT, viewport);
    const GLboolean blend = glIsEnabled(GL_BLEND);
    const GLboolean depth = glIsEnabled(GL_DEPTH_TEST);

    glActiveTexture(GL_TEXTURE0);
    glGetIntegerv(GL_TEXTURE_BINDING_RECTANGLE, &previousRect);
    glBindTexture(GL_TEXTURE_RECTANGLE, gt.surface);
    const CGLError bound = CGLTexImageIOSurface2D(context, GL_TEXTURE_RECTANGLE, GL_RGBA, w, h,
                                                  GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0);
    bool ok = bound == kCGLNoError;
    if (ok) {
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glDisable(GL_BLEND);
        glDisable(GL_DEPTH_TEST);
        glBindFramebuffer(GL_FRAMEBUFFER, gt.fbo);
        glViewport(dstX, dstY, w, h);
        glUseProgram(gt.program);
        glUniform1i(gt.locSource, 0);
        glUniform2f(gt.locOffset, static_cast<float>(dstX), static_cast<float>(dstY));
        glBindVertexArray(gt.vao);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        ok = glGetError() == GL_NO_ERROR;
    } else {
        fprintf(stderr, "[Tex][FAIL] CGLTexImageIOSurface2D error %d\n", static_cast<int>(bound));
    }

    glBindTexture(GL_TEXTURE_RECTANGLE, static_cast<GLuint>(previousRect));
    glBindVertexArray(static_cast<GLuint>(previousVao));
    glUseProgram(static_cast<GLuint>(previousProgram));
    glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(previousFbo));
    glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
    glActiveTexture(static_cast<GLenum>(previousActive));
    if (blend) glEnable(GL_BLEND);
    if (depth) glEnable(GL_DEPTH_TEST);
    return ok;
}

GLuint GLTex_GetTexture(const GLTextureUpload& gt) {
    return gt.tex;
}

void GLTex_Shutdown(GLTextureUpload& gt) {
    if (gt.program) glDeleteProgram(gt.program);
    if (gt.vao) glDeleteVertexArrays(1, &gt.vao);
    if (gt.fbo) glDeleteFramebuffers(1, &gt.fbo);
    if (gt.surface) glDeleteTextures(1, &gt.surface);
    if (gt.tex) glDeleteTextures(1, &gt.tex);
    gt = GLTextureUpload{};
}
