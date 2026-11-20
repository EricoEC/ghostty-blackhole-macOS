#define GL_SILENCE_DEPRECATION
#include <OpenGL/gl3.h>
#include "../desktop_transport.h"
#include <algorithm>
#include <cmath>
#include <fstream>
#include <sstream>
#include <vector>

namespace {
constexpr int columns = 512, rows = 1080;

std::string readSource(const char* path) {
    std::ifstream file(path, std::ios::binary);
    std::ostringstream text;
    text << file.rdbuf();
    return text.str();
}

const char* fullscreen = R"GLSL(#version 330 core
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
)GLSL";

GLuint compile(GLenum type, const char* source, FILE* log) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        if (log) {
            char message[2048] = {};
            glGetShaderInfoLog(shader, sizeof(message), nullptr, message);
            std::fprintf(log, "[Transport] Shader compile failed: %s\n", message);
        }
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint link(GLuint vs, GLuint fs, FILE* log) {
    GLuint program = glCreateProgram();
    glAttachShader(program, vs);
    glAttachShader(program, fs);
    glLinkProgram(program);
    GLint ok = GL_FALSE;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    glDeleteShader(vs);
    glDeleteShader(fs);
    if (!ok) {
        if (log) {
            char message[2048] = {};
            glGetProgramInfoLog(program, sizeof(message), nullptr, message);
            std::fprintf(log, "[Transport] Program link failed: %s\n", message);
        }
        glDeleteProgram(program);
        return 0;
    }
    return program;
}

GLuint program(const char* vsSource, const char* fsSource, FILE* log) {
    GLuint vs = compile(GL_VERTEX_SHADER, vsSource, log);
    GLuint fs = compile(GL_FRAGMENT_SHADER, fsSource, log);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return 0;
    }
    return link(vs, fs, log);
}

void sampler(GLuint program, const char* name, int unit, GLuint texture) {
    glActiveTexture(GL_TEXTURE0 + unit);
    glBindTexture(GL_TEXTURE_2D, texture);
    glUniform1i(glGetUniformLocation(program, name), unit);
}

bool target(GLuint& texture, GLuint& fbo, int width, int height, GLenum internalFormat, const void* data = nullptr) {
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexImage2D(GL_TEXTURE_2D, 0, internalFormat, width, height, 0, GL_RGBA, GL_FLOAT, data);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    return glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
}
} // namespace

struct DesktopTransport {
    int width = 0;
    int height = 0;
    GLuint step = 0;
    GLuint mesh = 0;
    GLuint vao = 0;
    GLuint quadBuffer = 0;
    GLuint state[2] = {};
    GLuint stateFbo[2] = {};
    int current = 0;
    GLuint parameter = 0;
    GLuint parameterFbo = 0;
    GLuint image = 0;
    GLuint imageFbo = 0;
    GLuint depth = 0;
    std::vector<float> readback;
    bool drained = false;
    double checkTime = 0.0;
    double formulaAge = 0.0;
    double phase = 0.0;
};

DesktopTransport* DesktopTransport_Create(int width, int height, FILE* log) {
    if (width <= 0 || height <= 0) return nullptr;
    auto* f = new DesktopTransport();
    f->width = width;
    f->height = height;

    GLint previousFbo = 0, previousVao = 0, previousBuffer = 0, previousTexture = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &previousFbo);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &previousVao);
    glGetIntegerv(GL_ARRAY_BUFFER_BINDING, &previousBuffer);
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &previousTexture);

    std::string stepSource = readSource("shaders/desktop_transport_step.glsl");
    std::string meshSource = readSource("shaders/desktop_transport_mesh.glsl");
    std::string fragSource = readSource("shaders/desktop_transport_fragment.glsl");

    const std::string palette = readSource("shaders/consumption_palette.glsl");
    const auto versionEnd = fragSource.find('\n');
    if (!stepSource.empty()) {
        f->step = program(fullscreen, stepSource.c_str(), log);
    }
    if (!meshSource.empty() && !palette.empty() && versionEnd != std::string::npos) {
        fragSource.insert(versionEnd + 1, palette + "\n");
        f->mesh = program(meshSource.c_str(), fragSource.c_str(), log);
    }
    if (!f->step || !f->mesh) {
        if (log) std::fprintf(log, "[Transport] Missing or invalid shader resources.\n");
        DesktopTransport_Destroy(f);
        return nullptr;
    }

    glGenVertexArrays(1, &f->vao);
    glBindVertexArray(f->vao);
    const float quad[] = {-1, -1, 3, -1, -1, 3};
    glGenBuffers(1, &f->quadBuffer);
    glBindBuffer(GL_ARRAY_BUFFER, f->quadBuffer);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), nullptr);
    glEnableVertexAttribArray(0);

    f->readback.resize(static_cast<size_t>(columns + 1) * (rows + 1) * 4);
    const float aspect = static_cast<float>(width) / height;
    for (int y = 0; y <= rows; ++y) {
        for (int x = 0; x <= columns; ++x) {
            size_t p = static_cast<size_t>(y * (columns + 1) + x) * 4;
            f->readback[p] = static_cast<float>(x) / columns * aspect;
            f->readback[p + 1] = 1.0f - static_cast<float>(y) / rows;
            f->readback[p + 2] = 0;
            f->readback[p + 3] = 1;
        }
    }

    bool ok = true;
    for (int i = 0; i < 2; ++i) {
        ok = target(f->state[i], f->stateFbo[i], columns + 1, rows + 1, GL_RGBA32F, f->readback.data()) && ok;
    }
    ok = target(f->parameter, f->parameterFbo, 4, 1, GL_RGBA32F) && ok;
    ok = target(f->image, f->imageFbo, width, height, GL_RGBA32F) && ok;

    glGenTextures(1, &f->depth);
    glBindTexture(GL_TEXTURE_2D, f->depth);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, width, height, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, nullptr);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, f->depth, 0);

    ok = (glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) && ok;
    ok = (glGetError() == GL_NO_ERROR) && ok;

    glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(previousFbo));
    glBindVertexArray(static_cast<GLuint>(previousVao));
    glBindBuffer(GL_ARRAY_BUFFER, static_cast<GLuint>(previousBuffer));
    glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(previousTexture));

    if (!ok) {
        DesktopTransport_Destroy(f);
        return nullptr;
    }
    if (log) std::fprintf(log, "[Transport][OK] Connected mesh %dx%d, persistent RGBA32F state\n", columns, rows);
    return f;
}

bool DesktopTransport_Render(DesktopTransport* f, unsigned program, unsigned desktop, int width, int height, double seconds) {
    if (!f || width != f->width || height != f->height || !std::isfinite(seconds) || seconds < 0) return false;
    GLint previousFbo = 0, viewport[4] = {}, previousVao = 0, active = 0, bindings[3] = {}, depthFunc = 0;
    GLfloat clear[4] = {};
    GLboolean depthMask = GL_TRUE;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &previousFbo);
    glGetIntegerv(GL_VIEWPORT, viewport);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &previousVao);
    glGetIntegerv(GL_ACTIVE_TEXTURE, &active);
    glGetIntegerv(GL_DEPTH_FUNC, &depthFunc);
    glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMask);
    glGetFloatv(GL_COLOR_CLEAR_VALUE, clear);
    const bool depthEnabled = glIsEnabled(GL_DEPTH_TEST), blendEnabled = glIsEnabled(GL_BLEND), cullEnabled = glIsEnabled(GL_CULL_FACE);

    for (int i = 0; i < 3; ++i) {
        glActiveTexture(GL_TEXTURE0 + i);
        glGetIntegerv(GL_TEXTURE_BINDING_2D, &bindings[i]);
    }
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);
    glDisable(GL_CULL_FACE);

    glBindVertexArray(f->vao);
    glBindFramebuffer(GL_FRAMEBUFFER, f->parameterFbo);
    glViewport(0, 0, 4, 1);
    glUseProgram(program);
    glUniform1i(glGetUniformLocation(program, "uTransportPass"), 1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glUniform1i(glGetUniformLocation(program, "uTransportPass"), 0);

    double dt = std::min(seconds, 0.1);
    float materialParameters[12] = {};
    glReadPixels(1, 0, 3, 1, GL_RGBA, GL_FLOAT, materialParameters);
    float speed = materialParameters[2] > 100.0f ? materialParameters[11] : 5.0f;
    if (!std::isfinite(speed)) speed = 0;
    f->phase += dt * static_cast<double>(speed) / 5.0;

    int steps = std::max(1, static_cast<int>(std::ceil(dt * 60.0)));
    if (!f->drained && dt > 0) {
        glUseProgram(f->step);
        sampler(f->step, "parameters", 1, f->parameter);
        glUniform2f(glGetUniformLocation(f->step, "stepInfo"), static_cast<float>(dt / steps), static_cast<float>(width) / height);
        glViewport(0, 0, columns + 1, rows + 1);
        for (int i = 0; i < steps; ++i) {
            glBindFramebuffer(GL_FRAMEBUFFER, f->stateFbo[1 - f->current]);
            sampler(f->step, "stateTexture", 0, f->state[f->current]);
            glDrawArrays(GL_TRIANGLES, 0, 3);
            f->current = 1 - f->current;
        }
        f->checkTime += dt;
        if (f->checkTime >= 0.5) {
            f->checkTime = 0;
            glBindTexture(GL_TEXTURE_2D, f->state[f->current]);
            glGetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_FLOAT, f->readback.data());
            f->drained = true;
            for (size_t p = 3; p < f->readback.size(); p += 4) {
                if (!std::isfinite(f->readback[p]) || f->readback[p] > 0.5f) {
                    f->drained = false;
                    break;
                }
            }
        }
    }

    if (f->drained) f->formulaAge = std::min(f->formulaAge + dt, 4.0);
    glBindFramebuffer(GL_FRAMEBUFFER, f->imageFbo);
    glViewport(0, 0, width, height);
    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_LESS);
    glDepthMask(GL_TRUE);
    glClearColor(0, 0, 0, 0);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

    if (!f->drained) {
        glUseProgram(f->mesh);
        sampler(f->mesh, "stateTexture", 0, f->state[f->current]);
        sampler(f->mesh, "desktopTexture", 1, desktop);
        sampler(f->mesh, "parameters", 2, f->parameter);
        glUniform1f(glGetUniformLocation(f->mesh, "aspect"), static_cast<float>(width) / height);
        glDrawArrays(GL_TRIANGLES, 0, columns * rows * 6);
    }

    const bool ok = glGetError() == GL_NO_ERROR;
    glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(previousFbo));
    glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
    glBindVertexArray(static_cast<GLuint>(previousVao));
    for (int i = 0; i < 3; ++i) {
        glActiveTexture(GL_TEXTURE0 + i);
        glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(bindings[i]));
    }

    glUseProgram(program);
    sampler(program, "uTransportTexture", 3, f->image);
    glUniform1i(glGetUniformLocation(program, "uTransportReady"), 1);
    glUniform1f(glGetUniformLocation(program, "uTransportFormula"), DesktopTransport_FormulaMix(f));
    glUniform1f(glGetUniformLocation(program, "uTransportPhase"), static_cast<float>(f->phase));
    glUniform1i(glGetUniformLocation(program, "uTransportPhaseReady"), 1);
    glActiveTexture(static_cast<GLenum>(active));

    if (depthEnabled) glEnable(GL_DEPTH_TEST); else glDisable(GL_DEPTH_TEST);
    if (blendEnabled) glEnable(GL_BLEND); else glDisable(GL_BLEND);
    if (cullEnabled) glEnable(GL_CULL_FACE); else glDisable(GL_CULL_FACE);
    glDepthFunc(static_cast<GLenum>(depthFunc));
    glDepthMask(depthMask);
    glClearColor(clear[0], clear[1], clear[2], clear[3]);
    return ok;
}

unsigned DesktopTransport_Texture(const DesktopTransport* f) { return f ? f->image : 0; }
unsigned DesktopTransport_StateTexture(const DesktopTransport* f) { return f ? f->state[f->current] : 0; }

float DesktopTransport_FormulaMix(const DesktopTransport* f) {
    float x = f ? static_cast<float>(f->formulaAge / 4.0) : 0;
    return x * x * (3.0f - 2.0f * x);
}

void DesktopTransport_Destroy(DesktopTransport*& f) {
    if (!f) return;
    if (f->step) glDeleteProgram(f->step);
    if (f->mesh) glDeleteProgram(f->mesh);
    glDeleteFramebuffers(2, f->stateFbo);
    glDeleteFramebuffers(1, &f->parameterFbo);
    glDeleteFramebuffers(1, &f->imageFbo);
    glDeleteTextures(2, f->state);
    glDeleteTextures(1, &f->parameter);
    glDeleteTextures(1, &f->image);
    glDeleteTextures(1, &f->depth);
    glDeleteVertexArrays(1, &f->vao);
    glDeleteBuffers(1, &f->quadBuffer);
    delete f;
    f = nullptr;
}
