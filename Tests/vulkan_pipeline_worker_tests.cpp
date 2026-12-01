// SPDX-License-Identifier: GPL-3.0-or-later
#include "common/async_handle.h"
#include "common/thread_worker.h"
#include "video_core/renderer_vulkan/pipeline_worker_policy.h"
#include <cassert>
#include <chrono>
#include <future>
#include <iostream>

// Exercise the real worker without linking platform-specific thread naming.
namespace Common {
void SetCurrentThreadName(const char*) {}
}

int main() {
    using namespace std::chrono_literals;
    static_assert(Vulkan::PipelineWorkerCount(true, 0) == 1);
    static_assert(Vulkan::PipelineWorkerCount(true, 2) == 1);
    static_assert(Vulkan::PipelineWorkerCount(true, 32) == 1);
    static_assert(Vulkan::PipelineWorkerCount(false, 4) == 4);

    Common::ThreadWorker shaders{2, "Test shaders"};
    Common::ThreadWorker pipelines{Vulkan::PipelineWorkerCount(true, 2), "Test pipelines"};
    assert(pipelines.NumWorkers() == 1);
    for (unsigned generation = 0; generation < 8; ++generation) {
        Common::AsyncHandle shader;
        std::promise<void> release_shader;
        std::promise<void> first_job_started;
        const auto started = first_job_started.get_future();
        const auto release = release_shader.get_future().share();
        std::atomic<unsigned> completed{}, active{};
        auto cache_owner = std::make_unique<unsigned>(generation);
        const auto* const owner = cache_owner.get();
        shaders.QueueWork([&] {
            release.wait();
            shader.MarkDone();
        });
        for (unsigned job = 0; job < 128; ++job) {
            pipelines.QueueWork([&, owner, generation, job] {
                if (job == 0) first_job_started.set_value();
                shader.WaitDone();
                // No two compiler calls overlap; the captured owner remains
                // alive through the last queued job, including restore reloads.
                assert(active.fetch_add(1) == 0);
                assert(*owner == generation);
                std::this_thread::yield();
                ++completed;
                assert(active.fetch_sub(1) == 1);
            });
        }
        assert(started.wait_for(5s) == std::future_status::ready);
        auto drained = std::async(std::launch::async, [&] { pipelines.WaitForRequests(); });
        // The queue may be non-empty or its first job may be running. A drain
        // must wait for both, even while that job awaits shader completion.
        assert(drained.wait_for(20ms) == std::future_status::timeout);
        release_shader.set_value();
        shaders.WaitForRequests();
        assert(drained.wait_for(5s) == std::future_status::ready);
        drained.get();
        assert(completed == 128 && active == 0);
        cache_owner.reset(); // safe to destroy/recreate only after the drain
    }
    std::cout << "PASS: single MoltenVK compiler, shader readiness, complete worker drains and owner reloads\n";
}
