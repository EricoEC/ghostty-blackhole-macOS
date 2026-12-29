// gl_texture_mac.h  原版 gl_texture.h 的 macOS 翻译。
//
// 原版：D3D11 staging -> Map -> glTexSubImage2D 写入桌面纹理的 (dstX,dstY) 区域。
// 这里：捕获帧的 IOSurface 绑定成矩形纹理，用一次 GPU 拷贝写入同一区域。
// 纹理行序与原版一致——第 0 行是屏幕顶部（着色器按 top-down 的 fragCoord 采样）。
#pragma once
#include <GL/gl.h>
#include <CoreVideo/CoreVideo.h>
#include <OpenGL/OpenGL.h>

struct GLTextureUpload {
    GLuint tex      = 0;
    int    width    = 0;
    int    height   = 0;
    bool   active   = false;
    GLuint fbo      = 0;
    GLuint surface  = 0;   // GL_TEXTURE_RECTANGLE，绑定 IOSurface
    GLuint program  = 0;
    GLuint vao      = 0;
    GLint  locSource = -1;
    GLint  locOffset = -1;
};

bool GLTex_Init(GLTextureUpload& gt, int width, int height);

// 把一帧捕获画面写入桌面纹理的子区域（用于主屏/副屏定位，与原版 UploadRegion 相同）。
bool GLTex_UploadPixelBuffer(GLTextureUpload& gt, CGLContextObj context, CVPixelBufferRef frame,
                             int dstX, int dstY);

GLuint GLTex_GetTexture(const GLTextureUpload& gt);

void GLTex_Shutdown(GLTextureUpload& gt);
