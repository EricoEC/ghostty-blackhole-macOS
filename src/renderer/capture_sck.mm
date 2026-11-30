// capture_sck.mm  ScreenCaptureKit 桌面捕获（原版 capture_wgc.cpp 的 macOS 翻译）
#import "capture_sck.h"
#import <Foundation/Foundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <algorithm>
#include <atomic>
#include <mutex>
#include <unistd.h>

@interface BHCaptureSink : NSObject <SCStreamOutput, SCStreamDelegate>
@property (nonatomic) FILE* debugLog;
- (CVPixelBufferRef)takeFrame;
- (BOOL)failed;
@end

@implementation BHCaptureSink {
    std::mutex _lock;
    CVPixelBufferRef _latest;
    std::atomic<bool> _failed;
}

- (instancetype)init {
    if ((self = [super init])) {
        _latest = nullptr;
        _failed = false;
    }
    return self;
}

- (void)dealloc {
    std::lock_guard<std::mutex> guard(_lock);
    if (_latest) CVPixelBufferRelease(_latest);
    _latest = nullptr;
}

- (void)stream:(SCStream*)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sampleBuffer)) return;
    // 只接受完整帧；画面无变化时系统发送 Idle 帧，保持上一帧即可。
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (!attachments || CFArrayGetCount(attachments) == 0) return;
    NSDictionary* info = (__bridge NSDictionary*)CFArrayGetValueAtIndex(attachments, 0);
    NSNumber* status = info[SCStreamFrameInfoStatus];
    if (!status || status.integerValue != SCFrameStatusComplete) return;
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!image) return;
    // 持有像素缓冲期间它不会回到捕获池，GPU 读取时不会被下一帧覆盖。
    CVPixelBufferRetain(image);
    CVPixelBufferRef previous = nullptr;
    {
        std::lock_guard<std::mutex> guard(_lock);
        previous = _latest;
        _latest = image;
    }
    if (previous) CVPixelBufferRelease(previous);
}

- (void)stream:(SCStream*)stream didStopWithError:(NSError*)error {
    _failed = true;
    if (_debugLog) {
        fprintf(_debugLog, "[Capture][FAIL] ScreenCaptureKit stream stopped: %s\n",
                error.localizedDescription.UTF8String ?: "unknown");
        fflush(_debugLog);
    }
}

- (CVPixelBufferRef)takeFrame {
    std::lock_guard<std::mutex> guard(_lock);
    CVPixelBufferRef frame = _latest;
    _latest = nullptr;
    return frame;
}

- (BOOL)failed {
    return _failed.load();
}
@end

struct SCKCapture {
    SCStream* stream = nil;
    BHCaptureSink* sink = nil;
    dispatch_queue_t queue = nullptr;
};

static int displayRefreshRate(CGDirectDisplayID display) {
    int rate = 60;
    if (CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display)) {
        const double hz = CGDisplayModeGetRefreshRate(mode);
        if (hz > 1.0) rate = static_cast<int>(hz + 0.5);
        CGDisplayModeRelease(mode);
    }
    return std::max(30, std::min(rate, 120));
}

SCKCapture* SCK_Create(CGDirectDisplayID displayID, int pixelWidth, int pixelHeight,
                       CGColorSpaceRef colorSpace, FILE* debugLog, std::string* error) {
    __block SCShareableContent* content = nil;
    __block NSError* contentError = nil;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                               onScreenWindowsOnly:YES
                                                 completionHandler:^(SCShareableContent* result, NSError* failure) {
        content = result;
        contentError = failure;
        dispatch_semaphore_signal(ready);
    }];
    if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0 || !content) {
        if (error) {
            *error = contentError
                ? std::string("无法读取可捕获内容（通常是未授予“屏幕与系统音频录制”权限）：")
                  + (contentError.localizedDescription.UTF8String ?: "")
                : std::string("读取可捕获内容超时");
        }
        return nullptr;
    }

    SCDisplay* display = nil;
    for (SCDisplay* candidate in content.displays) {
        if (candidate.displayID == displayID) { display = candidate; break; }
    }
    if (!display) {
        if (error) *error = "ScreenCaptureKit 中找不到目标显示器";
        return nullptr;
    }

    // 排除渲染器自身的窗口，避免把黑洞画面再捕获回来形成反馈。
    NSMutableArray<SCRunningApplication*>* excluded = [NSMutableArray array];
    const pid_t ownPid = getpid();
    for (SCRunningApplication* application in content.applications) {
        if (application.processID == ownPid) [excluded addObject:application];
    }
    SCContentFilter* filter = [[SCContentFilter alloc] initWithDisplay:display
                                                 excludingApplications:excluded
                                                      exceptingWindows:@[]];

    SCStreamConfiguration* configuration = [[SCStreamConfiguration alloc] init];
    configuration.width = static_cast<size_t>(pixelWidth);
    configuration.height = static_cast<size_t>(pixelHeight);
    configuration.pixelFormat = kCVPixelFormatType_32BGRA;
    configuration.showsCursor = NO;
    configuration.queueDepth = 5;
    configuration.minimumFrameInterval = CMTimeMake(1, displayRefreshRate(displayID));
    CFStringRef colorSpaceName = colorSpace ? CGColorSpaceCopyName(colorSpace) : nullptr;
    configuration.colorSpaceName = colorSpaceName ? colorSpaceName : kCGColorSpaceSRGB;

    auto* capture = new SCKCapture();
    capture->sink = [[BHCaptureSink alloc] init];
    capture->sink.debugLog = debugLog;
    capture->queue = dispatch_queue_create("blackhole.capture", DISPATCH_QUEUE_SERIAL);
    capture->stream = [[SCStream alloc] initWithFilter:filter configuration:configuration delegate:capture->sink];
    if (colorSpaceName) CFRelease(colorSpaceName);

    NSError* outputError = nil;
    if (![capture->stream addStreamOutput:capture->sink type:SCStreamOutputTypeScreen
                       sampleHandlerQueue:capture->queue error:&outputError]) {
        if (error) *error = std::string("无法添加捕获输出：") + (outputError.localizedDescription.UTF8String ?: "");
        delete capture;
        return nullptr;
    }

    __block NSError* startError = nil;
    dispatch_semaphore_t started = dispatch_semaphore_create(0);
    [capture->stream startCaptureWithCompletionHandler:^(NSError* failure) {
        startError = failure;
        dispatch_semaphore_signal(started);
    }];
    if (dispatch_semaphore_wait(started, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0 || startError) {
        if (error) {
            *error = startError
                ? std::string("无法启动屏幕捕获：") + (startError.localizedDescription.UTF8String ?: "")
                : std::string("启动屏幕捕获超时");
        }
        delete capture;
        return nullptr;
    }
    if (debugLog) {
        fprintf(debugLog, "[Capture][OK] ScreenCaptureKit display=%u %dx%d @%dHz, self excluded=%lu, cursor hidden\n",
                displayID, pixelWidth, pixelHeight, displayRefreshRate(displayID),
                static_cast<unsigned long>(excluded.count));
        fflush(debugLog);
    }
    return capture;
}

CVPixelBufferRef SCK_TakeFrame(SCKCapture* capture) {
    return capture ? [capture->sink takeFrame] : nullptr;
}

bool SCK_Failed(const SCKCapture* capture) {
    return !capture || [capture->sink failed];
}

void SCK_Destroy(SCKCapture*& capture) {
    if (!capture) return;
    if (capture->stream) {
        dispatch_semaphore_t stopped = dispatch_semaphore_create(0);
        [capture->stream stopCaptureWithCompletionHandler:^(NSError*) { dispatch_semaphore_signal(stopped); }];
        dispatch_semaphore_wait(stopped, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    }
    capture->stream = nil;
    capture->sink = nil;
    delete capture;
    capture = nullptr;
}
