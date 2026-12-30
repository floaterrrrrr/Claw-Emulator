// SPDX-License-Identifier: GPL-3.0-or-later
#include <bit>
#include <cassert>
#include <cfenv>
#include <iostream>
#include <memory>
#include <random>
#include "core/core.h"
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/arm/fastinterp/fastinterp.h"
#include "core/arm/fastinterp/fastinterp_vfp.h"

#if (!defined(__GNUC__) && !defined(__clang__)) || defined(FASTINTERP_FORCE_SWITCH)
#error "Differential tests require both switch and computed-goto dispatch"
#endif
#ifdef NDEBUG
#error "Run the ARM11 tests with assertions enabled"
#endif

using Core::FastInterp::ARM_FastInterp;

namespace {
struct Machine {
    Core::System system;
    Memory::MemorySystem memory;
    std::shared_ptr<Core::Timing::Timer> timer = std::make_shared<Core::Timing::Timer>();
    std::unique_ptr<ARM_FastInterp> cpu = std::make_unique<ARM_FastInterp>(system, memory, 0, timer);

    explicit Machine(bool portable) {
        for (u32 pc = 0x1000; pc <= 0x4000; pc += 4096)
            memory.Map(pc);
        cpu->SetPageTable(memory.table);
        cpu->UseSwitchForTest(portable);
    }

    void reset(u32 entry) {
        for (auto& page : memory.table->storage)
            page->fill(0);
        *timer = {};
        system.on_svc = {};
        memory.on_read = {};
        memory.on_write = {};
        cpu->ClearInstructionCache();
        cpu->ClearExclusiveState();
        cpu->ResetFusionStats();
        cpu->LoadContext({});
        cpu->SetCPSR(0x10);
        cpu->SetPC(entry);
    }
};

struct Pair {
    Machine oracle{true}, threaded{false};

    template <typename F>
    void both(F fn) {
        fn(oracle);
        fn(threaded);
    }

    void check() {
        Core::ARM_Interface::ThreadContext a{}, b{};
        oracle.cpu->SaveContext(a);
        threaded.cpu->SaveContext(b);
        if (threaded.timer->ticks != 0) {
            assert(!oracle.cpu->LastDispatchWasThreaded());
            assert(threaded.cpu->LastDispatchWasThreaded());
        }
        assert(a.cpu_registers == b.cpu_registers && a.cpsr == b.cpsr);
        assert(a.fpu_registers == b.fpu_registers && a.fpscr == b.fpscr && a.fpexc == b.fpexc);
        assert(oracle.timer->ticks == threaded.timer->ticks);
        assert(oracle.timer->GetDowncount() == threaded.timer->GetDowncount());
        assert(oracle.cpu->GetFusionStats().blocks_decoded ==
               threaded.cpu->GetFusionStats().blocks_decoded);
        const auto& left = oracle.memory.table->storage;
        const auto& right = threaded.memory.table->storage;
        assert(left.size() == right.size());
        for (std::size_t i = 0; i < left.size(); ++i)
            assert(*left[i] == *right[i]);
    }

    void reset(u32 entry = 0x1000) { both([&](Machine& m) { m.reset(entry); }); }
    void pc(u32 address) { both([&](Machine& m) { m.cpu->SetPC(address); }); }
    void reg(int i, u32 value) { both([&](Machine& m) { m.cpu->SetReg(i, value); }); }
    u32 reg(int i) const { return threaded.cpu->GetReg(i); }
    void cpsr(u32 value) { both([&](Machine& m) { m.cpu->SetCPSR(value); }); }
    u32 cpsr() const { return threaded.cpu->GetCPSR(); }
    void vfp(int i, u32 bits) { both([&](Machine& m) { m.cpu->SetVFPReg(i, bits); }); }
    u32 vfp(int i) const { return threaded.cpu->GetVFPReg(i); }
    void word(u32 at, u32 value) { both([&](Machine& m) { m.memory.Write32(at, value); }); }
    u32 word(u32 at) const { return threaded.memory.Read32(at); }
    u64 ticks() const { return threaded.timer->ticks; }
    u64 decoded() const { return threaded.cpu->GetFusionStats().blocks_decoded; }
    void arm(std::initializer_list<u32> words, u32 at = 0x1000) {
        for (auto w : words) {
            word(at, w);
            at += 4;
        }
    }
    void thumb(std::initializer_list<u16> words, u32 at = 0x1000) {
        for (auto w : words) {
            both([&](Machine& m) { m.memory.Write16(at, w); });
            at += 2;
        }
    }
    void step(unsigned n = 1) {
        while (n--) {
            both([](Machine& m) { m.cpu->Step(); });
            check();
        }
    }
    void run(s64 budget) {
        both([&](Machine& m) {
            m.timer->SetDowncount(budget);
            m.cpu->Run();
        });
        check();
    }
};

#include "arm11_instruction_cases.inc"
#include "arm11_branch_pairs.inc"
#include "arm11_memory_pairs.inc"
#include "arm11_vfp_cases.inc"
#include "arm11_code_tracking.inc"

void InvalidationCases(Pair& p) {
    // Verify eviction independently of content validation: invalidate the
    // original bytes first. A zero-length or adjacent range must remain hot.
    struct Range { u32 start; std::size_t length; bool hit; };
    for (auto [start, length, hit] : {
             Range{0x1ffc, 0, false}, Range{0x1ff8, 4, false}, Range{0x2004, 1, false},
             Range{0x1ffd, 1, true}, Range{0x1fff, 2, true}, Range{0x2003, 1, true},
             Range{0x1f00, 256, true}, Range{0x1f00, 257, true}, Range{0, 0x3000, true},
             Range{0, static_cast<std::size_t>(1ULL << 32), true}}) {
        p.reset(0x1ffc);
        p.arm({0xe3a00001, 0xeafffffd}, 0x1ffc); // MOV r0,#1 / B 0x1ffc
        p.run(2);
        assert(p.reg(0) == 1 && p.reg(15) == 0x1ffc);
        const u64 before = p.decoded();
        p.both([&](Machine& m) { m.cpu->InvalidateCacheRange(start, length); });
        p.run(2);
        assert(p.decoded() == before + hit);
        p.word(0x1ffc, 0xe3a00002);
        p.run(2); // Host patch with no explicit invalidation.
        assert(p.reg(0) == 2 && p.decoded() == before + hit + 1);
    }

    // Patch the second halfword of a Thumb BL spanning two guest pages.
    p.reset(0x1fff);
    p.thumb({0xf000, 0xf802}, 0x1ffe);
    p.run(1);
    assert(p.reg(15) == 0x2006);
    p.thumb({0xf804}, 0x2000);
    p.both([](Machine& m) { m.cpu->InvalidateCacheRange(0x2001, 1); });
    p.pc(0x1fff);
    p.run(1);
    assert(p.reg(15) == 0x200a && p.decoded() == 2);

    // STR rewrites the very next instruction. ADDS after the store originally
    // killed the flags of SUBS. The replacement MOV must observe those flags.
    for (bool alias : {false, true}) {
        p.reset();
        if (alias) {
            p.both([](Machine& m) { m.memory.table->pointers[5] = m.memory.Map(0x1000); });
        }
        p.reg(0, 0xe3a02002);
        p.reg(1, alias ? 0x5008 : 0x1008);
        p.arm({0xe2533001, 0xe5810000, 0xe2922001, 0xeafffffe});
        p.run(1 + Core::TicksForInstruction(false, 0xe5810000) + 1);
        assert(p.reg(2) == 2 && p.reg(15) == 0x100c && (p.cpsr() >> 28) == 8);
        p.both([](Machine& m) { m.memory.table->pointers[5] = nullptr; });
    }

    // Direct STM and successful STREX must retire their own writes before
    // falling through to a modified opcode. A failed STREX leaves it intact.
    for (bool exclusive : {false, true}) {
        p.reset();
        p.reg(0, 0xe3a0200b);
        p.reg(1, 0x1008);
        if (exclusive)
            p.arm({0xe1913f9f, 0xe1814f90, 0xe3a02001, 0xeafffffe});
        else
            p.arm({0xe1a00000, 0xe8810001, 0xe3a02001, 0xeafffffe});
        p.run(20);
        assert(p.reg(2) == 11 && p.word(0x1008) == 0xe3a0200b);
        if (exclusive)
            assert(p.reg(3) == 0xe3a02001 && p.reg(4) == 0);
    }
    p.reset();
    p.reg(0, 0xe3a0200b);
    p.reg(1, 0x1004);
    p.arm({0xe1814f90, 0xe3a02001, 0xeafffffe});
    p.run(20);
    assert(p.reg(4) == 1 && p.reg(2) == 1);

    // Thumb STMIA writes two Thumb instructions in the active block.
    p.reset(0x1001);
    p.reg(0, 0xe7fe2207);
    p.reg(4, 0x1004);
    p.thumb({0xc401, 0x2101, 0x2200, 0xe7fe});
    p.run(3);
    assert(p.reg(1) == 1 && p.reg(2) == 7 && p.reg(4) == 0x1008);

    // A new mapping at the same virtual address must retire fresh code.
    p.reset();
    p.arm({0xe3a00001, 0xeafffffd});
    p.arm({0xe3a00002, 0xeafffffd}, 0x3000);
    p.run(2);
    p.both([](Machine& m) { std::swap(m.memory.table->pointers[1], m.memory.table->pointers[3]); });
    p.run(2);
    assert(p.reg(0) == 2);
    p.both([](Machine& m) { std::swap(m.memory.table->pointers[1], m.memory.table->pointers[3]); });

    // An unaligned data transfer must not run off the host page.
    p.reset();
    p.reg(0, 0x12345678);
    p.reg(1, 0x2fff);
    p.arm({0xe5810000, 0xe5912000});
    p.step(2);
    assert(p.reg(2) == 0x12345678 && p.word(0x2fff) == p.reg(2));

    // A direct link must not follow its original target after that target was
    // decoded, linked, and then poisoned by a range invalidation.
    p.reset();
    p.arm({0xea00003e}); // B 0x1100
    p.arm({0xe3a02001, 0xeaffffbd}, 0x1100); // MOV / B 0x1000
    p.run(12);
    assert(p.reg(15) == 0x1000 && p.reg(2) == 1);
    p.word(0x1100, 0xe3a02007);
    p.both([](Machine& m) { m.cpu->InvalidateCacheRange(0x1100, 4); });
    p.run(3);
    assert(p.reg(2) == 7);
    p.word(0x1100, 0xe3a02009);
    p.run(3);
    assert(p.reg(2) == 9);
}

void SliceCases(Pair& p) {
    p.reset();
    p.arm({0xe2800001, 0xeafffffd}); // ADD r0,r0,#1 / B 0x1000
    p.both([](Machine& m) { m.cpu->SetBreakFlag(); });
    p.run(100);
    p.step();
    assert(!p.ticks() && p.reg(0) == 0);
    p.both([](Machine& m) { m.cpu->ClearBreakFlag(); });
    p.run(0);
    assert(!p.ticks() && p.reg(15) == 0x1000);
    for (int budget : {1, 2, 3, 33, 34, 35, 1000}) {
        const auto old = p.ticks();
        p.run(budget);
        assert(p.ticks() == old + budget);
        assert(p.reg(0) == (p.ticks() + 1) / 2);
        assert(p.reg(15) == 0x1000 + 4 * (p.ticks() & 1));
    }
    // A cached self-loop must not turn a debugger step into a chain.
    p.pc(0x1004);
    p.step();
    assert(p.reg(15) == 0x1000);

    p.reset(0x1001);
    p.thumb({0x3801, 0xd1fd}); // SUBS / BNE self. Become hot enough to unroll.
    p.reg(0, 10000);
    p.run(4000);
    assert(p.reg(0) == 8000 && p.ticks() == 4000);
    assert(p.threaded.cpu->GetFusionStats().hot_blocks_reoptimized != 0);
    p.run(7);
    assert(p.reg(0) == 7996 && p.ticks() == 4007 && p.reg(15) == 0x1002);

    for (double scale : {0.5, 1.0, 2.0}) {
        p.reset();
        p.both([&](Machine& m) { m.timer->cpu_clock_scale = scale; });
        p.arm({0xe2800001, 0xeafffffd});
        p.run(8);
        assert(p.ticks() == static_cast<u64>(8 / scale));
        assert(p.reg(0) == p.ticks() / 2 && p.threaded.timer->GetDowncount() == 0);
    }

    // BLX lr must consume the pre-link value of LR.
    p.reset();
    p.reg(14, 0x2001);
    p.arm({0xe12fff3e});
    p.step();
    assert(p.reg(14) == 0x1004 && p.reg(15) == 0x2000 && (p.cpsr() & 32));

    // BX to the same address changes the decode mode even on a self-link.
    p.reset();
    p.reg(0, 0x1001);
    p.arm({0xe12fff10});
    const u64 cost = Core::TicksForInstruction(false, 0xe12fff10);
    p.run(cost + 1);
    // Re-decoding in Thumb mode is necessary before spending that last tick.
    assert(p.decoded() >= 2 && p.ticks() == cost + 1 && (p.cpsr() & 32));
    p.pc(0x1001);
    p.thumb({0x210a, 0xe7fe});
    p.run(1);
    assert(p.reg(1) == 10 && p.reg(15) == 0x1002);

    // Slow reads must expose the live PC and flags. A reschedule or timer
    // interrupt requested from the memory hook stops before the next opcode.
    for (bool yield : {true, false}) {
        p.reset();
        p.reg(1, 0x6000);
        p.arm({0xe2500001, 0xe5912000, 0xe2933001, 0xeafffffe});
        p.both([yield](Machine& m) {
            m.memory.on_read = [&m, yield](u32 addr) {
                assert(addr == 0x6000 && m.cpu->GetPC() == 0x1004);
                assert(m.cpu->GetReg(0) == 0xffffffff && m.cpu->GetCPSR() >> 28 == 8);
                if (yield)
                    m.cpu->PrepareReschedule();
                else
                    m.timer->SetDowncount(0);
                return 0x12345678u;
            };
        });
        p.run(100);
        assert(p.reg(2) == 0x12345678 && !p.reg(3) && p.reg(15) == 0x1008);
        assert(p.ticks() == 1 + Core::TicksForInstruction(false, 0xe5912000));
    }

    // A write hook can invalidate the active descriptors and request a yield.
    p.reset();
    p.reg(1, 0x6000);
    p.arm({0xe3a00007, 0xe5810000, 0xe3a02001, 0xeafffffe});
    p.both([](Machine& m) {
        m.memory.on_write = [&m](u32 address, u64 value) {
            assert(address == 0x6000 && value == 7 && m.cpu->GetPC() == 0x1004);
            m.memory.Write32(0x1008, 0xe3a02009);
            m.cpu->InvalidateCacheRange(0x1008, 4);
            m.cpu->PrepareReschedule();
        };
    });
    p.run(100);
    assert(p.reg(2) == 0 && p.reg(15) == 0x1008);
    p.run(1);
    assert(p.reg(2) == 9);

    // An SVC commits all pending time once and can replace the entire context.
    for (bool thumb : {false, true}) {
        p.reset(thumb ? 0x1001 : 0x1000);
        if (thumb)
            p.thumb({0x2007, 0xdf42});
        else
            p.arm({0xe3a00007, 0xef000042});
        p.both([thumb](Machine& m) {
            m.system.on_svc = [&m, thumb](u32 number) {
                assert(number == 0x42 && m.cpu->GetReg(0) == 7);
                assert(m.cpu->GetPC() == (thumb ? 0x1004u : 0x1008u));
                assert(m.timer->ticks == (thumb ? 2u : 9u));
                m.cpu->SetReg(0, 99);
                m.cpu->SetPC(0x1000);
                m.cpu->ClearInstructionCache();
                m.cpu->PrepareReschedule();
            };
        });
        p.run(100);
        assert(p.reg(0) == 99 && p.reg(15) == 0x1000);
        assert(p.ticks() == (thumb ? 2u : 9u));
    }
}
} // namespace

int main() {
    Pair p;
    InstructionCases(p);
    BranchPairCases(p);
    MemoryPairCases(p);
    VfpCases(p);
    InvalidationCases(p);
    SliceCases(p);
    CodeTrackingCases(p);
    std::cout << "PASS: ARM11 unfused switch vs threaded branch, memory, VFP, invalidation and slice parity\n";
}
