// frame_limiter_mac.cpp  原版 frame_limiter.cpp 的 macOS 翻译。
// 帧率规整、文本解析和截止时间推进逻辑与原版逐行一致；
// 只把 Windows 可等待计时器换成 mach_absolute_time + nanosleep。
#include "frame_limiter.h"

#include <algorithm>
#include <cerrno>
#include <cctype>
#include <climits>
#include <cmath>
#include <cstdlib>
#include <ctime>
#include <mach/mach_time.h>
#include <sched.h>

int NormalizeFrameRateLimit(int value)
{
    if (value == 0) return 0;
    return std::clamp(value, kMinimumFrameRateLimit, kMaximumFrameRateLimit);
}

int ParseFrameRateLimitText(const char *text)
{
    if (!text) return kDefaultFrameRateLimit;

    errno = 0;
    char *end = nullptr;
    const long long value = std::strtoll(text, &end, 10);
    if (end == text) return kDefaultFrameRateLimit;

    while (*end != '\0' && std::isspace(static_cast<unsigned char>(*end))) ++end;
    if (*end != '\0') return kDefaultFrameRateLimit;

    if (errno == ERANGE) return value == LLONG_MIN
        ? kMinimumFrameRateLimit
        : kMaximumFrameRateLimit;
    if (errno != 0) return kDefaultFrameRateLimit;
    if (value == 0) return 0;
    if (value < kMinimumFrameRateLimit) return kMinimumFrameRateLimit;
    if (value > kMaximumFrameRateLimit) return kMaximumFrameRateLimit;
    return static_cast<int>(value);
}

FrameDeadlineDecision AdvanceFrameDeadline(int frameRateLimit,
                                           double nowSeconds,
                                           double previousDeadlineSeconds)
{
    const int normalizedLimit = NormalizeFrameRateLimit(frameRateLimit);
    if (normalizedLimit == 0) return {false, nowSeconds};

    const double framePeriodSeconds = 1.0 / static_cast<double>(normalizedLimit);
    const bool invalidDeadline = !std::isfinite(previousDeadlineSeconds)
        || previousDeadlineSeconds <= 0.0;
    const bool missedByMoreThanOnePeriod =
        nowSeconds - previousDeadlineSeconds > framePeriodSeconds;

    if (invalidDeadline || missedByMoreThanOnePeriod) {
        return {true, nowSeconds + framePeriodSeconds};
    }
    return {true, previousDeadlineSeconds + framePeriodSeconds};
}

FrameLimiter::FrameLimiter(int frameRateLimit)
    : m_frameRateLimit(NormalizeFrameRateLimit(frameRateLimit))
{
}

FrameLimiter::~FrameLimiter() = default;

void FrameLimiter::setFrameRateLimit(int frameRateLimit)
{
    const int normalizedLimit = NormalizeFrameRateLimit(frameRateLimit);
    if (normalizedLimit == m_frameRateLimit) return;
    m_frameRateLimit = normalizedLimit;
    reset();
}

int FrameLimiter::frameRateLimit() const
{
    return m_frameRateLimit;
}

void FrameLimiter::reset()
{
    m_nextDeadlineSeconds = 0.0;
}

void FrameLimiter::wait()
{
    const double currentSeconds = nowSeconds();
    const FrameDeadlineDecision decision = AdvanceFrameDeadline(
        m_frameRateLimit, currentSeconds, m_nextDeadlineSeconds);
    m_nextDeadlineSeconds = decision.nextDeadlineSeconds;
    if (decision.shouldWait) waitUntil(decision.nextDeadlineSeconds);
}

double FrameLimiter::nowSeconds()
{
    static mach_timebase_info_data_t timebase = [] {
        mach_timebase_info_data_t info = {};
        mach_timebase_info(&info);
        return info;
    }();
    return static_cast<double>(mach_absolute_time()) * timebase.numer
        / timebase.denom / 1e9;
}

void FrameLimiter::waitUntil(double deadlineSeconds)
{
    // nanosleep 的唤醒精度与 Windows 高精度可等待计时器相当；
    // 剩余的亚毫秒部分用短暂让出补齐，避免累积漂移。
    double remainingSeconds = deadlineSeconds - nowSeconds();
    if (remainingSeconds <= 0.0) return;
    if (remainingSeconds > 0.0015) {
        const double sleepSeconds = remainingSeconds - 0.001;
        timespec request = {};
        request.tv_sec = static_cast<time_t>(sleepSeconds);
        request.tv_nsec = static_cast<long>((sleepSeconds - request.tv_sec) * 1e9);
        while (nanosleep(&request, &request) != 0 && errno == EINTR) {}
    }
    while (nowSeconds() < deadlineSeconds) sched_yield();
}
