// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef CLAW_NATIVE_CLAW_CORE_H
#define CLAW_NATIVE_CLAW_CORE_H
#include <stdbool.h>
#include <stdint.h>
#include "Retro/RetroCore.h"
#include "SkinArchive.h"
#include "ROMArchiveImport.h"
#ifdef __cplusplus
extern "C" {
#endif
// Load/stop run on the frontend's serial worker queue. Layers remain alive until stop completes.
int Claw3DSLoad(const char* rom, const char* dataDirectory, void* topLayer, void* bottomLayer,
             int resolution, int cpuClock, bool asyncShaders, int displayOptions);
// Extract the decrypted, bootable main NCCH from a base-game CIA into a staged .app file.
// 0 success, 1 invalid archive, 2 encrypted, 3 update/DLC/non-game, 4 read/write failure.
int Claw3DSExtractCIA(const char* source, const char* destination);
int Claw3DSMaximumResolution(void);
int Claw3DSActiveResolution(void);
bool Claw3DSFrameGenerationSupported(void);
void Claw3DSSetFrameGeneration120Hz(bool enabled);
void Claw3DSWarmMetalPipelines(void);
void Claw3DSSetPredictiveShaderCaching(bool enabled);
int64_t Claw3DSShaderCacheSize(void);
bool Claw3DSClearShaderCache(void);
void ClawAdviseLaunchRead(const char* path);
bool Claw3DSDisplayTick(void* layer, double timestamp, double period);
bool Claw3DSConsumeRefreshRequest(void);
bool Claw3DSConsumePhaseResyncRequest(void);
void Claw3DSResetDisplay(void);
int Claw3DSActiveEffects(void);
typedef struct {
    double game, display, generated;
    // Game FPS for refresh pacing, or 0 until a full second follows a reset.
    double pacing;
    const char *frameStatus, *spatialStatus, *midpointStats;
} ClawDisplayStats;
ClawDisplayStats Claw3DSDisplayStats(void);
// Frame intervals since the previous call, for every core. 3DS measures the
// game's own frames; the other systems measure presented frames.
typedef struct { unsigned frames, slow; double averageMS, worstMS; } ClawFrameTimes;
ClawFrameTimes ClawTakeFrameTimes(void);
void ClawResetFrameTimes(void);
bool Claw3DSMetalFXSupported(void);
// 0 off, 2 ready, 1 active, -1 unavailable (original Vulkan image).
int Claw3DSMetalFXStatus(void);
const char* Claw3DSMetalFXError(void);
const char* Claw3DSLastError(void);
void Claw3DSStop(void);
// Nonblocking request; Claw3DSStop on the serial worker performs the join/cleanup.
void Claw3DSRequestStop(void);
void Claw3DSPause(bool paused);
void Claw3DSSetPresentationSuspended(bool suspended, bool external);
bool Claw3DSPresentationIsDrained(void);
void Claw3DSRequestPipelineCacheSave(void);
void Claw3DSSetFastForward(bool enabled);
// 1/2/4x targets; 4x intentionally mutes game audio.
void Claw3DSSetSpeed(int multiplier);
void Claw3DSSetVolume(float volume);
void Claw3DSSetDisableRightEyeRender(bool enabled);
void Claw3DSSetAsyncShaderCompilation(bool enabled);
void Claw3DSReloadCheats(uint64_t titleID);
bool Claw3DSHasActiveCheats(void);
void Claw3DSMemoryPressure(void);
// UIKit publishes 0 nominal / 1 fair / 2 serious / 3 critical. No settings
// mutation or GPU wait occurs here; the owner applies it at a safe boundary.
void Claw3DSSetThermalState(int state);
int Claw3DSAppliedThermalState(void);
uint64_t Claw3DSAvailableMemoryBytes(void);
// Requests run at an emulation-thread boundary, including while paused.
uint64_t Claw3DSCurrentTitle(void);
// Startup recommendations share the engine's capability-checked policy.
const char* Claw3DSDeviceModel(void);
int Claw3DSDefaultResolution(void);
int Claw3DSDefaultMetalFXInput(void);
bool Claw3DSSaveState(int slot);
bool Claw3DSLoadState(int slot);
bool Claw3DSRestoreDisplayReady(void);
// Optional RGBA preview of the last captured save. Call with NULL to query
// size, then copy on the frontend worker. No pointer into core memory escapes.
int Claw3DSCopySavePreview(uint64_t title, int slot, void* bytes, int capacity, int* width, int* height);
// 0 idle, 1 pending, 2 saved, 3 restored, -1 failed.
int Claw3DSStateStatus(void);
const char* Claw3DSStateError(void);
bool Claw3DSIsRunning(void);
// Status 16 is a normal guest/core shutdown request, not a file-lock failure.
bool Claw3DSDidRequestShutdown(void);
// Shared limits keep the Swift surfaces and native renderer in agreement.
int Claw3DSResolutionScale(int requested);
int Claw3DSPresentationScale(int requested);
typedef struct { float x, y; } Claw3DSTouchPoint;
// Returns {-1,-1} for an invalid surface or non-finite input.
Claw3DSTouchPoint Claw3DSMapTouch(float x, float y, float viewWidth, float viewHeight,
                          int framebufferWidth, int framebufferHeight);
void Claw3DSButton(int button, bool pressed);
void Claw3DSAnalog(float x, float y);
void Claw3DSTouch(float x, float y, bool down);
double Claw3DSFPS(void);
double Claw3DSSpeed(void);
// Last running sample, retained while the menu is paused. No ROM paths or user IDs.
const char* Claw3DSPerformanceReport(void);

// RetroAchievements (rcheevos) Softcore bridge for DS, GBA, GBC, GB, NES.
typedef void (*ClawRALoginCallback)(bool succeeded,
                                    const char* displayName,
                                    const char* username,
                                    const char* token,
                                    uint32_t hardcorePoints,
                                    uint32_t softcorePoints,
                                    const char* errorMessage,
                                    void* context);
typedef void (*ClawRAGameLoadCallback)(bool succeeded,
                                       uint32_t gameID,
                                       const char* title,
                                       uint32_t unlockedCount,
                                       uint32_t totalCount,
                                       uint32_t unlockedPoints,
                                       uint32_t totalPoints,
                                       const char* errorMessage,
                                       void* context);
typedef void (*ClawRAUnlockCallback)(uint32_t achievementID,
                                     const char* title,
                                     const char* description,
                                     uint32_t points,
                                     float rarity,
                                     const char* badgeURL,
                                     uint32_t unlockedCount,
                                     uint32_t totalCount,
                                     uint32_t unlockedPoints,
                                     uint32_t totalPoints);

typedef void (*ClawRAUnlockedItemCallback)(uint32_t achievementID,
                                           const char* title,
                                           const char* description,
                                           uint32_t points,
                                           const char* badgeURL,
                                           bool hardcore,
                                           int64_t unlockTime,
                                           void* context);

typedef enum ClawRAUnlockState {
    ClawRAUnlockStateLocked = 0,
    ClawRAUnlockStateSoftcore = 1,
    ClawRAUnlockStateHardcore = 2
} ClawRAUnlockState;

// One achievement of the running game. Pointers are valid only in the callback.
typedef struct ClawRAAchievement {
    uint32_t achievementID;
    uint32_t points;
    const char* title;
    const char* description;
    const char* badgeURL;
    const char* measuredProgress; // "12/50", empty when nothing is measured
    float measuredPercent;        // 0 to 100
    ClawRAUnlockState unlockState;
    bool earned;                  // unlocked in the mode being played
    uint8_t category;             // RC_CLIENT_ACHIEVEMENT_CATEGORY_*
    uint8_t bucket;               // RC_CLIENT_ACHIEVEMENT_BUCKET_*
    int64_t unlockTime;
} ClawRAAchievement;

typedef void (*ClawRAAchievementCallback)(const ClawRAAchievement* achievement, void* context);

void ClawRAInitialize(void);
void ClawRASetHardcoreEnabled(bool enabled);
void ClawRASetRichPresenceEnabled(bool enabled);
void ClawRASetUnlockCallback(ClawRAUnlockCallback callback);
void ClawRAEnumerateUnlockedAchievements(ClawRAUnlockedItemCallback callback, void* context);
// Safe on any thread. Returns false when no game is loaded.
bool ClawRAEnumerateAchievements(ClawRAAchievementCallback callback, void* context);
void ClawRALoginWithPassword(const char* username,
                             const char* password,
                             ClawRALoginCallback callback,
                             void* context);
void ClawRALoginWithToken(const char* username,
                          const char* token,
                          ClawRALoginCallback callback,
                          void* context);
void ClawRALogout(void);
void ClawRALoadGame(uint32_t consoleID,
                    const char* romPath,
                    ClawRAGameLoadCallback callback,
                    void* context);
void ClawRAUnloadGame(void);
#ifdef __cplusplus
}
#endif

#endif // CLAW_NATIVE_CLAW_CORE_H
