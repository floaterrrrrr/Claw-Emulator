// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <functional>
#include "common/common_types.h"

namespace Core {
class System {
public:
    std::function<void(u32)> on_svc;
};
} // namespace Core
