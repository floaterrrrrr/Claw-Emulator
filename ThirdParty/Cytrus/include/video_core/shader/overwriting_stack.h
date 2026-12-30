// Copyright 2026 Claw contributors
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstddef>

namespace Pica::Shader {

/// A stack of at most N entries that lives in place. Pushing onto a full stack drops the oldest
/// entry, like the PICA200's control-flow stacks. N must be a power of two.
template <typename T, std::size_t N>
class OverwritingStack {
    static_assert(N != 0 && (N & (N - 1)) == 0);

public:
    void push_back(const T& entry) {
        top = (top + 1) & (N - 1);
        entries[top] = entry;
        if (count < N) {
            ++count;
        }
    }

    void pop_back() {
        top = (top - 1) & (N - 1);
        --count;
    }

    T& back() {
        return entries[top];
    }

    bool empty() const {
        return count == 0;
    }

    std::size_t size() const {
        return count;
    }

private:
    // Left uninitialized: only entries that were pushed are read.
    std::array<T, N> entries;
    std::size_t top{N - 1};
    std::size_t count{};
};

} // namespace Pica::Shader
