// monitors_mac.h  原版 monitors.h 的 macOS 翻译：显示器枚举与选择。
#pragma once
#ifndef __OBJC__
#error "monitors_mac.h is Objective-C++ only"
#endif
#import <Cocoa/Cocoa.h>
#include <vector>

struct MonitorInfo {
    NSScreen* screen = nil;
    NSRect frame = NSZeroRect;       // AppKit 全局坐标（点）
    CGDirectDisplayID display = 0;
    bool isPrimary = false;          // 带菜单栏的主显示器
};

// 枚举所有显示器，主屏排在最前（NSScreen.screens 的第一个就是主屏）。
inline std::vector<MonitorInfo> EnumerateMonitors() {
    std::vector<MonitorInfo> monitors;
    NSArray<NSScreen*>* screens = NSScreen.screens;
    for (NSUInteger i = 0; i < screens.count; ++i) {
        NSScreen* screen = screens[i];
        NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
        monitors.push_back({screen, screen.frame, number ? number.unsignedIntValue : 0, i == 0});
    }
    return monitors;
}

inline MonitorInfo GetPrimaryMonitor() {
    auto monitors = EnumerateMonitors();
    return monitors.empty() ? MonitorInfo{} : monitors.front();
}

// 副屏（第一个非主屏）。若没有则 fallback 到主屏。
inline MonitorInfo GetSecondaryMonitor() {
    auto monitors = EnumerateMonitors();
    for (const auto& monitor : monitors)
        if (!monitor.isPrimary) return monitor;
    return monitors.empty() ? MonitorInfo{} : monitors.front();
}
