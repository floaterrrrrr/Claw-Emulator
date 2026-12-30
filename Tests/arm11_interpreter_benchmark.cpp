// SPDX-License-Identifier: GPL-3.0-or-later
// Times the production ARM11 decoder, dispatcher and handlers on small guest
// loops. Host ratios compare revisions; they do not predict iPhone frame rate.
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>
#include <limits>
#include <memory>
#include <bit>
#include "core/core.h"
#include "core/arm/fastinterp/fastinterp.h"

namespace {
constexpr u32 Code = 0x1000, Data = 0x3000, Iterations = 200000;
// Horizon gives every new guest thread this mode: RZ, FZ, DN and sticky IXC.
constexpr u32 HorizonMode = 0x03C00010, NearestMode = 0x03000010;

struct Loop {
    const char* name;
    u32 fpscr;
    std::initializer_list<u32> body;
};

double Measure(const Loop& loop) {
    Core::System system;
    Memory::MemorySystem memory;
    auto timer = std::make_shared<Core::Timing::Timer>();
    auto cpu = std::make_unique<Core::FastInterp::ARM_FastInterp>(system, memory, 0, timer);
    memory.Map(Code);
    memory.Map(Data);
    cpu->SetPageTable(memory.table);

    u32 at = Code;
    for (u32 word : loop.body) {
        memory.Write32(at, word);
        at += 4;
    }
    memory.Write32(at, 0xe2500001); // SUBS r0,r0,#1
    at += 4;
    const u32 offset = (Code - at - 8) / 4;
    memory.Write32(at, 0x1a000000 | (offset & 0xffffff)); // BNE Code
    memory.Write32(at + 4, 0xeafffffe);                   // B .

    double best = std::numeric_limits<double>::infinity();
    for (int sample = 0; sample < 4; ++sample) {
        cpu->SetCPSR(0x10);
        cpu->SetPC(Code);
        cpu->SetReg(0, Iterations);
        cpu->SetReg(3, Data);
        cpu->SetVFPSystemReg(VFP_FPSCR, loop.fpscr);
        for (int i = 0; i < 32; ++i)
            cpu->SetVFPReg(i, std::bit_cast<u32>(1.1f + 0.037f * i));
        for (u32 i = 0; i < 8; ++i)
            memory.Write32(Data + 4 * i, std::bit_cast<u32>(0.7f + 0.13f * i));
        const auto start = std::chrono::steady_clock::now();
        for (u32 slice = 0; cpu->GetReg(0); ++slice) {
            if (slice > Iterations) {
                std::fprintf(stderr, "%s did not finish\n", loop.name);
                std::exit(1);
            }
            timer->SetDowncount(20000);
            cpu->Run();
        }
        const std::chrono::duration<double, std::nano> time =
            std::chrono::steady_clock::now() - start;
        best = std::min(best, time.count() / Iterations);
    }
    return best;
}
} // namespace

int main() {
    const Loop loops[] = {
        {"integer, 5 ops", HorizonMode, {0xe0811002, 0xe0222001, 0xe0833002}},
        {"integer, 17 ops", HorizonMode,
         {0xe0811002, 0xe0222001, 0xe0844002, 0xe0811002, 0xe0222001, 0xe0844002, 0xe0811002,
          0xe0222001, 0xe0844002, 0xe0811002, 0xe0222001, 0xe0844002, 0xe0811002, 0xe0222001,
          0xe0844002}},
        {"load/store", HorizonMode, {0xe5931000, 0xe5932004, 0xe0811002, 0xe5831008}},
        // VADD, VMUL, VMLA, VSUB
        {"float, Horizon mode", HorizonMode, {0xee302a01, 0xee222a01, 0xee002a01, 0xee303a41}},
        {"float, nearest", NearestMode, {0xee302a01, 0xee222a01, 0xee002a01, 0xee303a41}},
        {"double, Horizon mode", HorizonMode, {0xee302b01, 0xee222b01, 0xee002b01, 0xee303b41}},
        {"float compare", HorizonMode, {0xeeb40a41, 0xeef1fa10}}, // VCMP, VMRS
        // Two VLDR, VMUL, two VMLA, VSTR: the shape of a matrix row.
        {"float dot product", HorizonMode,
         {0xed930a00, 0xed931a01, 0xee202a01, 0xee002a01, 0xee012a01, 0xed832a02}},
    };
    for (const Loop& loop : loops)
        std::printf("%s|%.3f\n", loop.name, Measure(loop));
}
