// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef CLAW_RETRO_CORE_H
#define CLAW_RETRO_CORE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
int ClawRetroLoad(int core, uint64_t title, const char* rom, const char* dataDirectory,
                  void* topLayer, void* bottomLayer);
void ClawRetroStop(void);
void ClawRetroRequestStop(void);
void ClawRetroPause(bool value);
void ClawRetroSetPresentationSuspended(bool suspended);
void ClawRetroSetSpeed(int value);
void ClawRetroSetVolume(float value);
void ClawRetroButton(int key, bool pressed);
void ClawRetroAnalog(float x, float y);
void ClawRetroTouch(float x, float y, bool down);
bool ClawRetroState(int slot, bool restore);
// Hardcore Mode: rejects state restores until this session stops.
void ClawRetroBlockStateLoading(void);
int ClawRetroStateStatus(void);
bool ClawRetroIsRunning(void);
bool ClawRetroMemoryReady(void);
// Actual unique GPU-presented rate; the report separately includes core FPS.
double ClawRetroFPS(void);
const char* ClawRetroPerformanceReport(void);
const char* ClawRetroError(void);

typedef struct {
    void* ptr;
    uint64_t start;
    uint64_t select;
    uint64_t disconnect;
    size_t len;
    size_t offset;
} ClawRetroMemDesc;

typedef struct {
    ClawRetroMemDesc descriptors[64];
    uint32_t descriptorCount;
    void* systemRAM;
    size_t systemRAMSize;
    void* saveRAM;
    size_t saveRAMSize;
    void* videoRAM;
    size_t videoRAMSize;
} ClawRetroMemSnapshot;

bool ClawRetroSnapshotMemory(ClawRetroMemSnapshot* outSnapshot);
void ClawRetroRegisterAchievementCallbacks(
    void (*onFrame)(void),
    void (*onIdle)(void),
    void (*onReset)(void),
    bool (*serializeProgress)(uint8_t** outBytes, size_t* outSize, void (**freeFunc)(void*)),
    bool (*deserializeProgress)(const uint8_t* bytes, size_t size));
#ifdef __cplusplus
}
#endif
#endif
