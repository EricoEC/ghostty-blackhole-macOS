// config_io.cpp  原版 gui_config.cpp 中与 ImGui 无关的配置读写部分，逐行摘出。
// 渲染器（--render）只需要这些函数；配置面板在 macOS 上由菜单栏 App 提供。
#include "gui_config.h"
#include "movement_settings.h"
#include <cstring>
#include <cstdio>
#include <cstdlib>

static const DiskPreset DEFAULT_PRESETS[] = {
    // 原始8个
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.90f, 0.60f, 2.5f, 2.2f, 1.6f, 7.0f, 5.0f, 1.40f, 0.0f},   // Inferno
    {4500, 1.52f, 0.10f, 2.2f, 7.0f, 0.85f, 0.35f, 2.0f, 1.4f, 0.5f, 7.0f, 5.0f, 1.20f, 0.0f},   // Gargantua
    {3800, 0.55f,-0.30f, 2.2f, 6.0f, 0.45f, 0.90f, 3.5f, 1.6f, 0.4f, 3.0f, 2.5f, 1.10f, 0.0f},   // M87* Donut
    {6500, 0.30f, 0.00f, 3.0f,10.0f, 0.50f, 0.80f, 2.5f, 1.0f, 1.1f, 7.0f, 5.0f, 1.00f, 0.0f},   // Face-on Ember
    {15000,1.30f, 0.35f, 3.0f,14.0f, 0.35f, 1.00f, 4.0f, 1.2f, 1.3f, 8.0f, 5.0f, 0.80f, 0.0f},   // Quasar
    {18000,1.05f, 0.55f, 3.0f,16.0f, 0.30f, 1.00f, 5.0f, 1.0f, 1.5f, 9.0f, 6.0f, 0.75f, 0.0f},   // Blazar
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.00f, 1.00f, 2.5f, 0.0f, 1.6f, 7.0f, 5.0f, 1.00f, 0.6f},   // Pure Lens
    {5500, 1.50f, 0.35f, 1.8f, 8.0f, 0.90f, 0.60f, 2.5f, 2.2f, 1.6f, 7.0f, 5.0f, 1.40f, 0.0f},   // Inferno 2
    // 其余默认预设
    {8000, 1.20f,-0.50f, 2.5f, 7.0f, 0.70f, 0.75f, 2.8f, 1.8f, 1.4f, 8.0f, 5.5f, 1.30f, 0.0f},   // Azure Spiral
    {12000,0.80f, 0.45f, 2.8f,12.0f, 0.40f, 0.95f, 3.5f, 1.5f, 1.2f, 8.5f, 5.0f, 0.90f, 0.0f},   // Ghost Halo
    {5000, 0.10f, 0.00f, 2.0f, 9.0f, 0.85f, 0.50f, 2.0f, 1.3f, 1.5f, 6.0f, 4.5f, 1.10f, 0.0f},   // Top-down Galaxy
    {22000,1.40f, 0.70f, 3.5f,18.0f, 0.25f, 1.00f, 4.5f, 0.9f, 1.7f,10.0f, 6.5f, 0.70f, 0.0f},   // White Dwarf Beam
    {4200, 1.48f, 0.15f, 1.9f, 7.5f, 0.80f, 0.45f, 2.2f, 2.0f, 0.8f, 6.5f, 4.8f, 1.25f, 0.0f},   // Solar Forge
    {9000, 0.45f,-0.15f, 2.6f,11.0f, 0.55f, 0.85f, 3.0f, 1.1f, 1.3f, 7.5f, 5.2f, 1.05f, 0.0f},   // Obsidian Eye
};

static constexpr int DEFAULT_PRESET_COUNT = sizeof(DEFAULT_PRESETS) / sizeof(DEFAULT_PRESETS[0]);
void InitDefaultPresets(BlackholeConfig& cfg) {
    cfg.presetCount = DEFAULT_PRESET_COUNT;
    for (int i = 0; i < DEFAULT_PRESET_COUNT; i++) cfg.presets[i] = DEFAULT_PRESETS[i];
}

static const char* PRESET_NAMES[DEFAULT_PRESET_COUNT] = {
    "Inferno", "Gargantua", "M87* Donut", "Face-on Ember",
    "Quasar", "Blazar", "Pure Lens", "Inferno 2",
    "Azure Spiral", "Ghost Halo",
    "Top-down Galaxy", "White Dwarf Beam", "Solar Forge", "Obsidian Eye"
};


// ---- Save/Load presets to local file ----
void SavePresetsToFile(const BlackholeConfig& cfg, const char names[64][64]) {
    FILE* f = fopen("blackhole_presets.txt", "w");
    if (!f) return;
    fprintf(f, "# Blackhole Presets v4\n");
    fprintf(f, "%d %d %.3f %d %d %d %d %.3f %d %d\n", cfg.mode, cfg.idleSec, cfg.slotSec, cfg.playMode, (int)cfg.videoAsIdle, (int)cfg.autoStart, (int)cfg.fixedSize, cfg.fixedLevel, cfg.captureMode, cfg.displayMode);
    fprintf(f, "%d\n", cfg.presetCount);
    for (int i = 0; i < cfg.presetCount; i++) {
        const DiskPreset& p = cfg.presets[i];
        fprintf(f, "%s\n", names[i]);
        fprintf(f, "%.0f %.2f %.2f %.1f %.1f %.2f %.2f %.1f %.2f %.2f %.1f %.1f %.2f %.3f\n",
            p.temp, p.incl, p.roll, p.inner, p.outer,
            p.opac, p.dopp, p.beam, p.gain, p.contr,
            p.wind, p.speed, p.expo, p.star);
    }
    fclose(f);
}

bool LoadPresetsFromFile(BlackholeConfig& cfg, char names[64][64]) {
    FILE* f = fopen("blackhole_presets.txt", "r");
    if (!f) return false;
    char line[256];
    if (!fgets(line, sizeof(line), f)) { fclose(f); return false; } // skip comment
    // 检查版本号：低于 v4 则用新默认预设
    if (!strstr(line, "v4")) {
        fclose(f);
        InitDefaultPresets(cfg);
        for (int i = 0; i < cfg.presetCount && i < DEFAULT_PRESET_COUNT; i++) {
            strncpy(names[i], PRESET_NAMES[i], 63);
            names[i][63] = 0;
        }
        return false;
    }
    if (!fgets(line, sizeof(line), f)) { fclose(f); return false; }
    // Try v4 format (mode idleSec slotSec playMode videoAsIdle autoStart fixedSize fixedLevel captureMode displayMode)
    int mode=1, idle=300, pmode=1, vidAsIdle=0, autoSt=0, fixedSz=0, capMode=-1, dispMode=0; float ss=5.25f, fixedLvl=1.0f;
    int nf = sscanf(line, "%d %d %f %d %d %d %d %f %d %d", &mode, &idle, &ss, &pmode, &vidAsIdle, &autoSt, &fixedSz, &fixedLvl, &capMode, &dispMode);
    if (nf >= 3) {
        cfg.mode = mode; cfg.idleSec = idle; cfg.slotSec = ss; cfg.playMode = pmode;
        cfg.videoAsIdle = (nf >= 5) ? (bool)vidAsIdle : false;
        cfg.autoStart = (nf >= 6) ? (bool)autoSt : false;
        cfg.fixedSize = (nf >= 7) ? (bool)fixedSz : false;
        cfg.fixedLevel = (nf >= 8) ? fixedLvl : 1.0f;
        cfg.captureMode = (nf >= 9) ? capMode : -1;
        cfg.displayMode = (nf >= 10) ? dispMode : 0;
        if (!fgets(line, sizeof(line), f)) { fclose(f); return false; }
    } else {
        cfg.mode = 1; cfg.idleSec = 300; cfg.slotSec = 5.25f; cfg.playMode = 1;
        cfg.videoAsIdle = false; cfg.autoStart = false;
        cfg.fixedSize = false; cfg.fixedLevel = 1.0f; cfg.captureMode = -1; cfg.displayMode = 0;
    }
    int count = atoi(line);
    if (count < 1 || count > 64) { fclose(f); return false; }
    for (int i = 0; i < count; i++) {
        if (!fgets(line, sizeof(line), f)) break;
        line[strcspn(line, "\r\n")] = 0;
        strncpy(names[i], line, 63);
        names[i][63] = 0;
        if (!fgets(line, sizeof(line), f)) break;
        DiskPreset& p = cfg.presets[i];
        sscanf(line, "%f %f %f %f %f %f %f %f %f %f %f %f %f %f",
            &p.temp, &p.incl, &p.roll, &p.inner, &p.outer,
            &p.opac, &p.dopp, &p.beam, &p.gain, &p.contr,
            &p.wind, &p.speed, &p.expo, &p.star);
    }
    cfg.presetCount = count;
    fclose(f);
    return true;
}


// ---- Advanced config: holeRadius/diskGain/... overrides ----
void SaveAdvancedConfig(const BlackholeConfig& cfg) {
    FILE* f = fopen("blackhole_advanced.txt", "w");
    if (!f) return;
    fprintf(f, "# Blackhole Advanced Overrides\n");
    fprintf(f, "holeRadius=%.3f\n", cfg.holeRadius);
    fprintf(f, "diskGain=%.3f\n",   cfg.diskGain);
    fprintf(f, "rippleMode=%d\n", NormalizeEffectMode(cfg.rippleMode));
    fprintf(f, "diskRenderMode=%d\n", NormalizeEffectMode(cfg.diskRenderMode));
    fprintf(f, "diskTemp=%.1f\n",   cfg.diskTemp);
    fprintf(f, "exposure=%.3f\n",   cfg.exposure);
    fprintf(f, "spd=%.3f\n",        cfg.spd);
    fprintf(f, "starGain=%.3f\n",   cfg.starGain);
    fprintf(f, "diskIncl=%.3f\n",   cfg.diskIncl);
    fprintf(f, "followMouse=%d\n",  cfg.followMouse ? 1 : 0);
    fprintf(f, "mouseInertia=%.3f\n", cfg.mouseInertia);
    fprintf(f, "limitMouseOvershoot=%d\n", cfg.limitMouseOvershoot ? 1 : 0);
    fprintf(f, "spawnPosition=%d\n", cfg.spawnPosition);
    fprintf(f, "movementSpeed=%.3f\n", cfg.movementSpeed);
    fprintf(f, "lightingEffect=%d\n", cfg.lightingEffect ? 1 : 0);
    fprintf(f, "consumptionFormula=%d\n", cfg.consumptionFormula ? 1 : 0);
    fprintf(f, "emergenceEnabled=%d\n", cfg.emergenceEnabled ? 1 : 0);
    fprintf(f, "emergenceWaitMin=%.1f\nemergenceWaitMax=%.1f\n", cfg.emergenceWaitMin,cfg.emergenceWaitMax);
    fprintf(f, "rippleAmplitude=%.3f\nrippleOscillations=%d\nrippleSpread=%d\n",
        cfg.rippleSettings.amplitude,cfg.rippleSettings.oscillations,cfg.rippleSettings.spread);
    fprintf(f, "distortion=%.3f\n", cfg.distortion);
    fprintf(f, "allowRecordingCapture=%d\n", cfg.allowRecordingCapture ? 1 : 0);
    fprintf(f, "growEnabled=%d\n",  cfg.growEnabled ? 1 : 0);
    fprintf(f, "initialSize=%.3f\n", cfg.initialSize);
    fprintf(f, "frameRateLimit=%d\n", NormalizeFrameRateLimit(cfg.frameRateLimit));
    fclose(f);
}

void LoadAdvancedConfig(BlackholeConfig& cfg) {
    cfg.rippleMode = 0;
    cfg.diskRenderMode = 0;
    cfg.rippleSettings = {1,1,1};
    cfg.emergenceEnabled = false;
    cfg.emergenceWaitMin = 10; cfg.emergenceWaitMax = 25;
    FILE* f = fopen("blackhole_advanced.txt", "r");
    if (!f) return;  // file not found, keep defaults (-1.0)
    char line[256];
    bool hasLightingEffect = false;
    bool hasSpawnPosition = false;
    bool legacyRandomPath = true;
    while (fgets(line, sizeof(line), f)) {
        // skip comments and empty lines
        if (line[0] == '#' || line[0] == '\n' || line[0] == '\r') continue;
        constexpr char frameRateLimitKey[] = "frameRateLimit=";
        if (strncmp(line, frameRateLimitKey, sizeof(frameRateLimitKey) - 1) == 0) {
            cfg.frameRateLimit = ParseFrameRateLimitText(
                line + sizeof(frameRateLimitKey) - 1);
            continue;
        }
        char key[64] = {0};
        if (strncmp(line, "rippleMode=", 11) == 0) { cfg.rippleMode = ParseEffectMode(line+11); continue; }
        if (strncmp(line, "diskRenderMode=", 15) == 0) { cfg.diskRenderMode = ParseEffectMode(line+15); continue; }
        char valueText[160] = {};
        if (sscanf(line,"%63[^=]=%159[^\r\n]",key,valueText)==2) {
            if (strcmp(key,"rippleAmplitude")==0) { cfg.rippleSettings.amplitude=ParseEffectNumber(valueText,1,0,2); continue; }
            if (strcmp(key,"rippleOscillations")==0) { cfg.rippleSettings.oscillations=ParseEffectInteger(valueText,1,1,6); continue; }
            if (strcmp(key,"rippleSpread")==0) { cfg.rippleSettings.spread=ParseEffectMode(valueText); continue; }
            if (strcmp(key,"emergenceEnabled")==0) { cfg.emergenceEnabled=ParseEffectMode(valueText)==1; continue; }
            if (strcmp(key,"emergenceWaitMin")==0) { cfg.emergenceWaitMin=ParseEffectNumber(valueText,10,1,300); continue; }
            if (strcmp(key,"emergenceWaitMax")==0) { cfg.emergenceWaitMax=ParseEffectNumber(valueText,25,1,300); continue; }
        }
        float val = -1.0f;
        if (sscanf(line, "%63[^=]=%f", key, &val) == 2) {
            if (strcmp(key, "holeRadius") == 0) cfg.holeRadius = val;
            else if (strcmp(key, "holeSize") == 0) cfg.holeRadius = (val <= 0.0f || val == 1.0f) ? -1.0f : (0.08f * val);
            else if (strcmp(key, "diskGain") == 0)   cfg.diskGain   = val;
            else if (strcmp(key, "diskTemp") == 0)   cfg.diskTemp   = val;
            else if (strcmp(key, "exposure") == 0)   cfg.exposure   = val;
            else if (strcmp(key, "spd") == 0)        cfg.spd        = val;
            else if (strcmp(key, "animationSpeed") == 0) cfg.spd    = (val <= 0.0f || val == 1.0f) ? -1.0f : val;
            else if (strcmp(key, "starGain") == 0)   cfg.starGain   = val;
            else if (strcmp(key, "diskIncl") == 0)   cfg.diskIncl   = val;
            else if (strcmp(key, "followMouse") == 0) cfg.followMouse = (val != 0.0f);
            else if (strcmp(key, "mouseInertia") == 0) {
                if (val < 0.0f) val = 0.0f;
                if (val > 1.0f) val = 1.0f;
                cfg.mouseInertia = val;
            }
            else if (strcmp(key, "limitMouseOvershoot") == 0) cfg.limitMouseOvershoot = (val != 0.0f);
            else if (strcmp(key, "spawnPosition") == 0) {
                cfg.spawnPosition = NormalizeSpawnPosition((int)val);
                hasSpawnPosition = true;
            }
            else if (strcmp(key, "movementSpeed") == 0) cfg.movementSpeed = ClampMovementSpeed(val);
            else if (strcmp(key, "randomPath") == 0) legacyRandomPath = (val != 0.0f);
            else if (strcmp(key, "lightingEffect") == 0) { cfg.lightingEffect = (val != 0.0f); hasLightingEffect = true; }
            else if (strcmp(key, "consumptionFormula") == 0) cfg.consumptionFormula = (val != 0.0f);
            else if (strcmp(key, "screenSwallow") == 0 && !hasLightingEffect) cfg.lightingEffect = (val != 0.0f);
            else if (strcmp(key, "swallowStrength") == 0) { /* 旧配置兼容：强度参数已废弃。 */ }
            else if (strcmp(key, "distortion") == 0) {
                if (val < 0.0f) val = 0.0f;
                cfg.distortion = val;
            }
            else if (strcmp(key, "allowRecordingCapture") == 0) cfg.allowRecordingCapture = (val != 0.0f);
            else if (strcmp(key, "growEnabled") == 0) cfg.growEnabled = (val != 0.0f);
            else if (strcmp(key, "initialSize") == 0) {
                if (val < 0.01f) val = 0.01f;
                if (val > 1.0f) val = 1.0f;
                cfg.initialSize = val;
            }
        }
    }
    fclose(f);
    if (!hasSpawnPosition) {
        cfg.spawnPosition = legacyRandomPath
            ? static_cast<int>(SpawnPosition::Random)
            : static_cast<int>(SpawnPosition::RightTop);
    }
}
