// formula_texture_mac.mm  原版 formula_texture.cpp 的 macOS 翻译。
// GDI + Cambria Math 斜体 -> CoreText；公式内容、字号、基线坐标与图集尺寸全部照搬。
#include "formula_texture.h"
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <cstring>
#include <vector>

namespace {

// 原版 CreateFontW(-21, ..., italic=TRUE, "Cambria Math")：GDI 对没有斜体字形的
// 数学字体做合成倾斜。这里按同样方式选字体并施加倾斜矩阵。
CTFontRef CreateFormulaFont() {
    const CGAffineTransform oblique = CGAffineTransformMake(1, 0, 0.21, 1, 0, 0);
    NSArray<NSString*>* families = @[@"Cambria Math", @"STIX Two Math"];
    for (NSString* family in families) {
        CTFontRef font = CTFontCreateWithName((__bridge CFStringRef)family, 21.0, &oblique);
        if (!font) continue;
        NSString* actual = CFBridgingRelease(CTFontCopyFamilyName(font));
        if ([actual isEqualToString:family]) return font;
        CFRelease(font);
    }
    return CTFontCreateWithName(CFSTR("Times New Roman"), 21.0, &oblique);
}

} // namespace

GLuint CreateFormulaTexture() {
    constexpr int width = 1024, height = 1024;
    // CGBitmapContext 的内存第 0 行是图像顶部，与原版自顶向下的 DIB 相同。
    std::vector<unsigned char> bits(static_cast<size_t>(width) * height * 4, 0);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef dc = CGBitmapContextCreate(bits.data(), width, height, 8, width * 4, colorSpace,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    CTFontRef font = CreateFormulaFont();
    if (!dc || !font) {
        if (font) CFRelease(font);
        if (dc) CGContextRelease(dc);
        return 0;
    }
    CGContextSetShouldAntialias(dc, true);
    CGContextSetShouldSmoothFonts(dc, false);

    const CGFloat gray = 245.0 / 255.0;
    CGColorRef color = CGColorCreateSRGB(gray, gray, gray, 1.0);
    NSDictionary* attributes = @{
        (__bridge NSString*)kCTFontAttributeName: (__bridge id)font,
        (__bridge NSString*)kCTForegroundColorAttributeName: (__bridge id)color,
    };
    const char* equations[] = {
        "Gμν + Λ gμν = 8πG Tμν / c⁴",
        "E = mc²     rₛ = 2GM / c²",
        "iℏ ∂Ψ/∂t = ĤΨ",
        "S = kʙ c³ A / 4Gℏ",
        "∇·E = ρ/ε₀     ∇·B = 0",
        "Δx Δp ≥ ℏ/2",
        "Rμν - ½ R gμν = κ Tμν",
        "eⁱπ + 1 = 0    ∫ f(x) dx",
        "ds² = -c²dt² + dx²",
        "Tₕ = ℏc³ / 8πGMkʙ",
        "Ω² = GM / r³",
        "∂ρ/∂t + ∇·(ρv) = 0"
    };
    for (int row = 0; row < 20; ++row) {
        for (int column = 0; column < 2; ++column) {
            NSString* text = [NSString stringWithUTF8String:equations[(row * 5 + column * 7) % 12]];
            NSAttributedString* string = [[NSAttributedString alloc] initWithString:text attributes:attributes];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
            // 原版 TA_BASELINE：(x, y) 是自顶向下坐标里的基线位置。
            const CGFloat x = column * 512 + 12 + (row % 3) * 9;
            const CGFloat baselineFromTop = row * 51 + 37;
            CGContextSetTextPosition(dc, x, height - baselineFromTop);
            CTLineDraw(line, dc);
            CFRelease(line);
        }
    }
    CGContextFlush(dc);
    CGColorRelease(color);
    CFRelease(font);
    CGContextRelease(dc);

    GLuint texture = 0;
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, bits.data());
    glGenerateMipmap(GL_TEXTURE_2D);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_REPEAT);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_REPEAT);
    // 纹理名字非零不代表显存分配成功，失败时让调用方退回基础效果。
    if (glGetError() != GL_NO_ERROR) {
        if (texture) glDeleteTextures(1, &texture);
        texture = 0;
    }
    return texture;
}
