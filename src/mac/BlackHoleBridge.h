#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#include <stdbool.h>

typedef struct {
    int mode;           // 0 = Always on Desktop (桌宠常驻), 1 = Idle Screensaver (空闲屏保)
    int effect;         // 0 = 仅透镜 (Lens), 1 = 持续吞噬 (Swallow), 2 = 随机浮现 (Emergence)
    int presetIndex;    // 0..15 对应预设
    float holeRadius;   // -1.0 表示使用预设值，否则 0.05 ~ 0.5
    float diskGain;     // -1.0 表示使用预设值
    float diskTemp;     // -1.0 表示使用预设值
    float exposure;     // -1.0 表示使用预设值
    float speed;        // -1.0 表示使用预设值
    float starGain;     // -1.0 表示使用预设值
    float diskIncl;     // -1.0 表示使用预设值
    int fpsLimit;       // 15, 30, 60, 0=不限
    bool followMouse;   // 是否跟随鼠标
    bool enableRipple;  // 是否开启鼠标波纹
    int idleSec;        // 空闲检测触发秒数
    bool exitOnActivity;// 在空闲屏保模式下，鼠标/键盘活动时是否退出/隐藏
} BlackHoleConfig;

// 获取默认配置
void BlackHole_GetDefaultConfig(BlackHoleConfig* cfg);

// 运行状态、启停和参数更新由 AppKit 主线程调用。
bool BlackHole_Start(const BlackHoleConfig* cfg);

// 运行时动态更新参数
void BlackHole_UpdateConfig(const BlackHoleConfig* cfg);

// 停止并关闭渲染窗口
void BlackHole_Stop(void);

typedef enum {
    BlackHoleStateStopped,
    BlackHoleStateStarting,
    BlackHoleStateRunning,
    BlackHoleStateStopping,
} BlackHoleState;

BlackHoleState BlackHole_GetState(void);
const char* BlackHole_GetError(void);
double BlackHole_GetIdleSeconds(void);

// 检查是否已授予屏幕录制权限
bool BlackHole_HasScreenPermission(void);

// 请求屏幕录制权限（唤起系统弹窗或系统设置）
bool BlackHole_RequestScreenPermission(void);

// 获取当前预设名称（0..15）
const char* BlackHole_GetPresetName(int index);

#ifdef __cplusplus
}
#endif
