// ripple_input_mac.h  原版 ripple_input.h 的 macOS 翻译。
// WH_MOUSE_LL 低级鼠标钩子 -> NSEvent 全局鼠标监听（鼠标事件不需要辅助功能权限）。
// 回调只记录坐标，渲染从不在回调里进行；drain 的换算公式与原版逐字相同。
#pragma once
#ifndef __OBJC__
#error "ripple_input_mac.h is Objective-C++ only"
#endif
#import <Cocoa/Cocoa.h>
#include "render_effects.h"
#include "mac_gl.h"

class RippleInput {
public:
    RippleInput() = default;
    ~RippleInput() { enable(false); }
    RippleInput(const RippleInput&) = delete;
    RippleInput& operator=(const RippleInput&) = delete;
    bool enable(bool active) {
        if (!active) {
            if (monitor_) [NSEvent removeMonitor:monitor_];
            monitor_ = nil; pending_ = 0;
            return true;
        }
        if (monitor_) return true;
        RippleInput* owner = this;
        monitor_ = [NSEvent addGlobalMonitorForEventsMatchingMask:
                        NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown
                                                          handler:^(NSEvent* event) {
            // 全局事件没有所属窗口，locationInWindow 即屏幕坐标。
            if (owner->pending_ < RippleState::capacity)
                owner->points_[owner->pending_++] = MacGL_ToTopLeft(event.locationInWindow);
        }];
        return monitor_ != nil;
    }
    // x/y/width/height：窗口左上角与尺寸，全局左上原点坐标（点）。
    void drain(RippleState& state, double x, double y, double width, double height, double now,
               const RippleSettings& settings = {}) {
        for (int i=0;i<pending_;++i) {
            const float nx = static_cast<float>((points_[i].x-x)/std::max(width,1.0));
            const float ny = static_cast<float>((points_[i].y-y)/std::max(height,1.0));
            if (nx>=0 && nx<=1 && ny>=0 && ny<=1) state.addClick(nx,1.0f-ny,now,settings);
        }
        pending_ = 0;
    }
private:
    id monitor_ = nil;
    NSPoint points_[RippleState::capacity]{};
    int pending_ = 0;
};
