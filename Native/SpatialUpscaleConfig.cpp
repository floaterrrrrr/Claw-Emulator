// SPDX-License-Identifier: GPL-3.0-or-later
#include "SpatialUpscaleConfig.hpp"
#include "MobileThermal.hpp"
#include <mutex>

namespace Claw {
namespace {
std::shared_ptr<SpatialUpscaleConfig> current;
std::mutex current_mutex;
}
void ConfigureSpatialUpscale(int input_scale, std::shared_ptr<MetalPresentation> display) {
    // Legacy fixed-ratio interop fixtures have no independent display surface.
    auto next = display ? std::make_shared<SpatialUpscaleConfig>(input_scale)
                        : input_scale == 2 || input_scale == 3
                    ? std::make_shared<SpatialUpscaleConfig>(2) : nullptr;
    if (next) next->display = std::move(display);
    std::lock_guard lock{current_mutex};
    // Release the old Metal session after unlocking. A display tick only
    // contends with the pointer swap, never GPU resource destruction.
    current.swap(next);
}
void SpatialUpscaleConfig::Fail(std::string reason) {
    std::lock_guard lock{failure_mutex};
    if (failed.load()) return;
    failure_reason = std::move(reason);
    failed.store(true);
}
std::string SpatialUpscaleConfig::FailureReason() const {
    std::lock_guard lock{failure_mutex};
    return failure_reason;
}
std::string SpatialUpscaleFailureReason() {
    const auto config = GetSpatialUpscaleConfig();
    return config ? config->FailureReason() : std::string{};
}
std::shared_ptr<SpatialUpscaleConfig> GetSpatialUpscaleConfig() {
    std::lock_guard lock{current_mutex};
    return current;
}
int SpatialUpscaleInputScale() {
    if (MobileThermallyLimited()) return 0;
    const auto config = GetSpatialUpscaleConfig();
    return config && !config->failed.load() ? config->input_scale : 0;
}
int SpatialUpscaleStatus() {
    if (MobileThermallyLimited()) return 0; // Temporarily bypassed, not failed.
    const auto config = GetSpatialUpscaleConfig();
    if (!config) return 0;
    if (config->failed.load()) return -1;
    return config->encoded.load() ? 1 : 2;
}
} // namespace Claw
