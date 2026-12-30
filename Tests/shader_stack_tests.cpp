#include <cstdint>
#include <cstdio>
#include <deque>
#include <random>

#include "video_core/shader/overwriting_stack.h"

template <std::size_t N>
static bool Compare(std::uint32_t seed) {
    std::mt19937 random{seed};
    Pica::Shader::OverwritingStack<std::uint32_t, N> stack;
    std::deque<std::uint32_t> expected;
    for (int step = 0; step < 100000; ++step) {
        // Lean towards pushing in some stretches so that the stack often overflows.
        const bool push = random() % 8 < ((step / 64) % 2 ? 6u : 3u);
        if (push) {
            const std::uint32_t value = random();
            stack.push_back(value);
            expected.push_back(value);
            if (expected.size() > N) {
                expected.pop_front();
            }
        } else if (!expected.empty()) {
            stack.pop_back();
            expected.pop_back();
        }
        if (stack.size() != expected.size() || stack.empty() != expected.empty() ||
            (!expected.empty() && stack.back() != expected.back())) {
            std::fprintf(stderr, "FAIL: %zu entries, step %d\n", N, step);
            return false;
        }
        if (!expected.empty() && random() % 4 == 0) {
            // The interpreter counts loops down in place.
            --stack.back();
            --expected.back();
        }
    }
    return true;
}

int main() {
    if (!Compare<4>(1) || !Compare<8>(2)) {
        return 1;
    }
    std::puts("PASS: shader control-flow stacks keep the newest entries, including after overflow");
}
