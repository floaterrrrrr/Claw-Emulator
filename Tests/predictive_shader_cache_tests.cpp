// SPDX-License-Identifier: GPL-3.0-or-later
#include "ShaderCache/Predictions.hpp"
#include "ShaderCache/Storage.hpp"
#include <thread>
#include "VulkanPipelineBlob.hpp"
#include "ParallelLoader/Telemetry.hpp"
#include <cassert>
#include <fstream>

using namespace Claw::ShaderCache;

static void Learning(const std::string& path) {
    Predictions first(7, 100);
    for (unsigned i = 1; i <= 20; ++i) first.Observe(i);
    for (unsigned i = 0; i < 60; ++i) first.Observe(19);
    for (unsigned i = 0; i < 10; ++i) {
        first.Observe(17);
        first.Observe(20);
    }
    assert(!first.Save(path + "/missing"));
    assert(first.Dirty() && first.Save(path) && !first.Dirty());
    std::ofstream(path + ".tmp") << "interrupted";
    Predictions second(7, 100);
    assert(second.Load(path) && !second.Dirty());
    for (unsigned i = 1; i <= Predictions::BootCount; ++i) assert(second.Next() == i);
    assert(second.Next() == 19);
    second.Observe(17);
    assert(second.Next() == 20); // learned transition ahead of popularity
    assert(second.Next() == 17);
    second.Observe(11);
    assert(second.Next(false) == 15); // four distinct first uses ahead
    assert(!second.Next(false)); // no unprompted popularity work in reserve
    assert(second.Save(path));
    Predictions third(7, 100);
    assert(third.Load(path));
    assert(third.Next() == 17 && third.Next() == 11);
    assert(!Predictions(8, 100).Load(path));
    assert(!Predictions(7, 101).Load(path));
    std::ofstream(path, std::ios::binary) << std::string(Predictions::MaxBytes + 5, '!');
    assert(!Predictions(7, 100).Load(path));
}

static void CorruptOrStale() {
    Predictions p(1, 2);
    for (unsigned i = 1; i <= Predictions::Capacity + 12; ++i) p.Observe(i);
    auto bytes = p.Snapshot();
    assert(bytes.size() == Predictions::MaxBytes);
    Predictions restored(1, 2);
    assert(restored.Restore(bytes));
    unsigned seen = 0;
    while (restored.Next()) ++seen;
    assert(seen == Predictions::Capacity * 3 / 4);
    assert(!restored.Restore(bytes));

    Predictions cold(1, 2);
    for (auto pos : {0u, 8u, 16u, 24u, 32u, 200u}) {
        bytes[pos] ^= 1;
        assert(!cold.Restore(bytes));
        bytes[pos] ^= 1;
    }
    bytes.pop_back();
    assert(!cold.Restore(bytes) && !cold.Next() && !cold.Dirty());
    cold.Observe(9);
    auto bad = cold.Snapshot();
    bad.back() = 1; // reserved field with valid checksum
    auto checksum = Digest(std::span(bad).subspan(sizeof(Predictions::Header)));
    std::memcpy(bad.data() + offsetof(Predictions::Header, checksum), &checksum, sizeof(checksum));
    assert(!Predictions(1, 2).Restore(bad));

    const uint8_t uuid[]{1, 2, 3}, other[]{3, 2, 1};
    const auto id = DeviceVersion(5, "engine", 1, 2, 3, uuid);
    assert(id != DeviceVersion(6, "engine", 1, 2, 3, uuid));
    assert(id != DeviceVersion(5, "change", 1, 2, 3, uuid));
    assert(id != DeviceVersion(5, "engine", 1, 3, 3, uuid));
    assert(id != DeviceVersion(5, "engine", 1, 2, 4, uuid));
    assert(id != DeviceVersion(5, "engine", 1, 2, 3, other));
    auto blob = Claw::EncodePipelineBlob(bytes, "shader", 3, id);
    assert(Claw::DecodePipelineBlob(blob, "shader", 3, id));
    assert(!Claw::DecodePipelineBlob(blob, "shader", 3, id + 1));
    blob.back() ^= 1;
    assert(!Claw::DecodePipelineBlob(blob, "shader", 3, id));
}

static void Admission() {
    WarmBudget b;
    assert(!b.Allow(true, false, false));
    assert(b.Allow(true, false, true));
    b.Issued();
    assert(!b.Allow(true, false, true));
    for (int i = 0; i < 100; ++i) assert(!b.Allow(false, false, false));
    assert(!b.Allow(false, false, true));
    assert(!b.Allow(false, false, true));
    assert(b.Allow(false, false, true));
    b.Issued();
    b.Completed(9.2);
    for (int i = 0; i < 120; ++i) assert(!b.Allow(false, false, true));
    assert(!b.Allow(false, true, true));
    for (int i = 0; i < 29; ++i) assert(!b.Allow(false, false, true));
    unsigned admitted = 2;
    for (int i = 0; i < 3000; ++i) {
        assert(b.AllowRanked() == (admitted < 96));
        if (b.Allow(false, false, true)) { b.Issued(); ++admitted; }
    }
    assert(admitted == 128 && !b.AllowRanked());

    Claw::Perf::FrameTelemetry perf;
    Claw::Perf::Window window;
    perf.Frame(9, 16.7, window);
    assert(!perf.ConsumeLoadSpike());
    perf.Frame(14, 17, window);
    assert(perf.ConsumeLoadSpike() && !perf.ConsumeLoadSpike());
    perf.GPU(1.0, 1.007);
    assert(perf.ConsumeLoadSpike());
    perf.Record(&Claw::Perf::Window::pipelineWait, 2.0);
    assert(perf.ConsumeLoadSpike() && !perf.shaderStalls.load());
    perf.Record(&Claw::Perf::Window::pipelineWait, 9.0);
    assert(perf.shaderStalls.load() == 1);
    assert(perf.ConsumeLoadSpike());
}

static void DiskLifecycle(const fs::path& root) {
    Control gate;
    const auto original = gate.Epoch();
    assert(gate.Allowed(original));
    gate.Enable(false);
    assert(!gate.Allowed(original) && !gate.Acquire(original));
    gate.Enable(true);
    assert(gate.Acquire(original));

    Storage disk{root / "Caches", root / "Support", root / "Documents"};
    assert(disk.Scan().ok && disk.Scan().bytes == 0);
    const auto pica = disk.support / "ShaderCache/vulkan/transferable";
    const auto legacy = disk.documents / "EmulationData/shaders/vulkan/transferable";
    const auto metal = disk.caches / "ClawMetal";
    for (auto& dir : {pica, legacy, metal}) fs::create_directories(dir);
    for (auto& path : {pica / "0004000000012345_vs.vkch", legacy / "0004000000012345_pl_temp.vkch",
                       metal / "presentation-abcdef1234567890.bin", disk.caches / "vulkan_pipelines.bin",
                       disk.caches / "0004000000012345.warm", disk.caches / "0004000000012345.warm.tmp"})
        std::ofstream(path) << "abcd";
    const fs::path untouched[] = {pica / "save.state", disk.documents / "game.3ds",
        legacy / "save.bin", disk.caches / "foreign.warm", metal / "presentation-other.bin",
        disk.documents / "vulkan_pipelines.bin", pica / "unknown.vkch"};
    for (auto& path : untouched) std::ofstream(path) << "preserve";
    fs::create_symlink(untouched[0], pica / "ffffffffffffffff_fs.vkch");
    fs::create_directory(pica / "ffffffffffffffff_gs.vkch");
    assert(disk.Scan().ok && disk.Scan().bytes == 24);

    auto running = gate.Acquire(original);
    std::atomic<bool> finished{};
    std::thread clearing([&] {
        assert(disk.Clear(gate));
        finished.store(true);
    });
    while (gate.Epoch() == original) std::this_thread::yield();
    assert(!finished && !gate.Allowed(original) && !gate.Allowed(gate.Epoch()));
    running.unlock();
    clearing.join();
    assert(!gate.Acquire(original)); // stale work cannot re-create deleted files
    assert(gate.Acquire(gate.Epoch()));
    for (auto& path : untouched) assert(fs::file_size(path) == 8);
    assert(fs::is_symlink(pica / "ffffffffffffffff_fs.vkch"));
    assert(fs::is_directory(pica / "ffffffffffffffff_gs.vkch"));
    assert(disk.Scan().ok && !disk.Scan().bytes);
    assert(disk.Clear(gate));
}

int main(int argc, char** argv) {
    assert(argc == 2);
    DiskLifecycle(fs::absolute(argv[1]) / "CacheTest");
    Learning(std::string(argv[1]) + "/title.warm");
    CorruptOrStale();
    Admission();
    std::puts("PASS: per-title prediction, transitions, bounded storage, invalidation and frame budgets");
}
