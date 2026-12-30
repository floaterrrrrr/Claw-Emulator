// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "core/core.h"

namespace Kernel {
class SVCContext {
public:
    explicit SVCContext(Core::System& system) : system_(system) {}
    void CallSVC(u32 number) {
        system_.on_svc(number);
    }

private:
    Core::System& system_;
};
} // namespace Kernel
