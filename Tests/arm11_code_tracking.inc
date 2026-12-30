// SPDX-License-Identifier: GPL-3.0-or-later
// Code is compared with guest memory once per epoch. These cases modify code
// through every route and never call InvalidateCacheRange, so a route that
// fails to end the epoch leaves a stale block running.
constexpr u32 SetOne = 0xe3a02001, SetSeven = 0xe3a02007; // MOV r2,#1 / #7
constexpr u32 Return = 0xe12fff1e, Park = 0xeafffffe;     // BX lr / B .

constexpr u32 Call(u32 from, u32 to) {
    return 0xeb000000 | (((to - from - 8) >> 2) & 0xffffff);
}

// Call 0x2000, run `middle`, call 0x2000 again and park, all in one slice.
void CallTwice(Pair& p, std::initializer_list<u32> middle) {
    p.word(0x2000, SetOne);
    p.word(0x2004, Return);
    u32 at = 0x1000;
    p.word(at, Call(at, 0x2000));
    for (u32 word : middle)
        p.word(at += 4, word);
    at += 4;
    p.word(at, Call(at, 0x2000));
    p.word(at + 4, Park);
}

void GuestStoreCases(Pair& p) {
    const std::initializer_list<u32> arm[] = {
        {0xe5865000},             // STR r5,[r6]
        {0xe7865001},             // STR r5,[r6,r1]
        {0xe5c65000},             // STRB
        {0xe1c650b0},             // STRH
        {0xe8860020},             // STM r6,{r5}
        {0xe88600a0},             // STM r6,{r5,r7}
        {0xe5865000, 0xe5867004}, // Adjacent STR pair, fused
        {0xe5867004, 0xe5865000}, // Descending pair
        {0xed860a00},             // VSTR s0
        {0xed860b00},             // VSTR d0
        {0xec860b02},             // VSTM r6,{d0}
        {0xe1963f9f, 0xe1864f95}, // LDREX, STREX r4,r5,[r6]
    };
    for (bool alias : {false, true}) {
        for (const auto& store : arm) {
            p.reset();
            if (alias)
                p.both([](Machine& m) { m.memory.table->pointers[5] = m.memory.Map(0x2000); });
            CallTwice(p, store);
            p.reg(5, SetSeven);
            p.reg(6, alias ? 0x5000 : 0x2000);
            p.reg(7, Return);
            p.vfp(0, SetSeven);
            p.vfp(1, Return);
            p.run(200);
            assert(p.reg(2) == 7);
            p.both([](Machine& m) { m.memory.table->pointers[5] = nullptr; });
        }
        // STR, STRH, STRB, STMIA r6!,{r5} and PUSH {r5}
        for (u16 store : {0x6035, 0x8035, 0x7035, 0xc620, 0xb420}) {
            p.reset(0x1001);
            if (alias)
                p.both([](Machine& m) { m.memory.table->pointers[5] = m.memory.Map(0x2000); });
            // BL 0x2000 / store / BL 0x2000 / B .
            p.thumb({0xf000, 0xfffe, store, 0xf000, 0xfffb, 0xe7fe});
            p.thumb({0x2201, 0x4770}, 0x2000); // MOVS r2,#1 / BX lr
            p.reg(5, 0x47702207);
            p.reg(6, alias ? 0x5000 : 0x2000);
            p.reg(13, alias ? 0x5004 : 0x2004);
            p.run(200);
            assert(p.reg(2) == 7);
            p.both([](Machine& m) { m.memory.table->pointers[5] = nullptr; });
        }
    }

    // Rewriting the same bytes, or data beside the code, keeps the block.
    for (u32 address : {0x2000u, 0x2800u}) {
        p.reset();
        CallTwice(p, {0xe5865000});
        p.reg(5, SetOne);
        p.reg(6, address);
        p.run(200);
        assert(p.reg(2) == 1);
        const auto decoded = p.decoded();
        p.pc(0x1000);
        p.run(200);
        assert(p.decoded() == decoded);
    }
}

void CrossPageCases(Pair& p) {
    // One block covers 0x1ff8..0x2007. Patch each side from a third page.
    for (u32 target : {0x1ffcu, 0x2000u}) {
        p.reset(0x3000);
        p.arm({0xe3a01001, 0xe3a02001, 0xe3a03001, Return}, 0x1ff8);
        p.arm({Call(0x3000, 0x1ff8), 0xe5865000, Call(0x3008, 0x1ff8), Park}, 0x3000);
        p.reg(5, target == 0x2000 ? 0xe3a03007 : 0xe3a02007);
        p.reg(6, target);
        p.run(200);
        assert(p.reg(1) == 1);
        assert(p.reg(2) == (target == 0x2000 ? 1 : 7) && p.reg(3) == (target == 0x2000 ? 7 : 1));
    }
    // The running block patches its own second page, two instructions ahead.
    p.reset(0x1ff8);
    p.arm({0xe5865000, 0xe3a02001, 0xe3a03001, Park}, 0x1ff8);
    p.reg(5, 0xe3a03007);
    p.reg(6, 0x2000);
    p.run(200);
    assert(p.reg(2) == 1 && p.reg(3) == 7);

    // The kernel replaces only the second page of the block.
    p.reset(0x3000);
    p.arm({0xe3a01001, 0xe3a02001, 0xe3a03001, Return}, 0x1ff8);
    p.arm({0xe3a03007, Return}, 0x4000);
    p.arm({Call(0x3000, 0x1ff8), 0xef000001, Call(0x3008, 0x1ff8), Park}, 0x3000);
    p.both([](Machine& m) {
        m.system.on_svc = [&m](u32) {
            std::swap(m.memory.table->pointers[2], m.memory.table->pointers[4]);
        };
    });
    p.run(200);
    assert(p.reg(2) == 1 && p.reg(3) == 7);
    p.both([](Machine& m) { std::swap(m.memory.table->pointers[2], m.memory.table->pointers[4]); });
}

void KernelCases(Pair& p) {
    // DMA or a service writes through a host pointer inside an SVC.
    for (bool thumb : {false, true}) {
        p.reset(thumb ? 0x1001 : 0x1000);
        if (thumb) {
            p.thumb({0xf000, 0xfffe, 0xdf01, 0xf000, 0xfffb, 0xe7fe});
            p.thumb({0x2201, 0x4770}, 0x2000);
        } else {
            CallTwice(p, {0xef000001});
        }
        p.both([thumb](Machine& m) {
            m.system.on_svc = [&m, thumb](u32) {
                m.memory.Write32(0x2000, thumb ? 0x47702207 : SetSeven);
            };
        });
        p.run(200);
        assert(p.reg(2) == 7);
    }

    // Unmapping code and mapping other code at the same address.
    p.reset();
    CallTwice(p, {0xef000001});
    p.arm({SetSeven, Return}, 0x3000);
    p.both([](Machine& m) {
        m.system.on_svc = [&m](u32) {
            std::swap(m.memory.table->pointers[2], m.memory.table->pointers[3]);
        };
    });
    p.run(200);
    assert(p.reg(2) == 7);
    p.both([](Machine& m) { std::swap(m.memory.table->pointers[2], m.memory.table->pointers[3]); });

    // A remap can bring in identical code on a page never decoded from. A
    // later guest store to that new page must still be noticed.
    p.reset();
    p.arm({Call(0x1000, 0x2000), 0xef000001, Call(0x1008, 0x2000), 0xe5865000,
           Call(0x1010, 0x2000), Park});
    p.arm({SetOne, Return}, 0x2000);
    p.arm({SetOne, Return}, 0x4000);
    p.reg(5, SetSeven);
    p.reg(6, 0x2000);
    p.both([](Machine& m) {
        m.system.on_svc = [&m](u32) {
            std::swap(m.memory.table->pointers[2], m.memory.table->pointers[4]);
        };
    });
    p.run(200);
    assert(p.reg(2) == 7);
    p.both([](Machine& m) { std::swap(m.memory.table->pointers[2], m.memory.table->pointers[4]); });
}

void SlowAccessCases(Pair& p) {
    using Memory::PageType;
    const auto attribute = [&](PageType type) {
        p.both([type](Machine& m) { m.memory.table->attributes[6] = type; });
    };
    // Touching MMIO or GPU-cached RAM can make the host write code anywhere.
    for (PageType type : {PageType::Unmapped, PageType::RasterizerCachedMemory}) {
        for (u32 access : {0xe5983000u, 0xe5883000u}) { // LDR / STR r3,[r8]
            p.reset();
            attribute(type);
            CallTwice(p, {access});
            p.reg(8, 0x6000);
            p.both([](Machine& m) {
                m.memory.on_read = [&m](u32) { return m.memory.Write32(0x2000, SetSeven), 5u; };
                m.memory.on_write = [&m](u32, u64) { m.memory.Write32(0x2000, SetSeven); };
            });
            p.run(200);
            assert(p.reg(2) == 7);
        }

        // It can also replace the next instruction of the running block.
        p.reset();
        attribute(type);
        p.reg(8, 0x6000);
        p.arm({0xe5983000, SetOne, Park});
        p.both([](Machine& m) {
            m.memory.on_read = [&m](u32) { return m.memory.Write32(0x1004, SetSeven), 5u; };
        });
        p.run(200);
        assert(p.reg(2) == 7 && p.reg(3) == 5);

        // A callback that requests a reschedule stops before the next opcode.
        p.reset();
        attribute(type);
        p.reg(8, 0x6000);
        p.arm({0xe5983000, SetOne, Park});
        p.both([](Machine& m) {
            m.memory.on_read = [&m](u32) { return m.cpu->PrepareReschedule(), 5u; };
        });
        p.run(200);
        assert(p.reg(2) == 0 && p.reg(3) == 5 && p.reg(15) == 0x1004);
    }

    // Cached RAM must stay inside the block: no time is charged mid-block.
    // MMIO sees all time spent so far, even after a long chain of blocks.
    for (bool cached : {false, true}) {
        p.reset();
        attribute(cached ? PageType::RasterizerCachedMemory : PageType::Unmapped);
        p.reg(8, 0x6000);
        p.reg(0, 100);
        // Loop 100 times over two linked blocks, then read.
        p.arm({0xeaffffff, 0xe2500001, 0x1afffffc, 0xe5983000, SetOne, Park});
        p.both([](Machine& m) { m.memory.on_read = [](u32) { return 5u; }; });
        p.run(1000); // Decoding a new block leaves the chain. Do that first.
        p.pc(0x1000);
        p.reg(0, 100);
        p.reg(2, 0);
        p.reg(3, 0);
        p.both([cached](Machine& m) {
            m.memory.on_read = [&m, cached](u32) {
                assert(m.cpu->GetPC() == 0x100c && m.cpu->GetReg(0) == 0);
                assert(m.timer->ticks == (cached ? 1000u : 1300u));
                return 5u;
            };
        });
        p.run(1000);
        assert(p.ticks() == 2000 && p.reg(2) == 1 && p.reg(3) == 5);
    }
    attribute(PageType::Unmapped);
}

void BetweenSliceCases(Pair& p) {
    // A cheat, GPU transfer or the other core patches code between slices.
    p.reset();
    p.arm({SetOne, 0xeafffffd});
    p.run(10);
    assert(p.reg(2) == 1);
    p.word(0x1000, SetSeven);
    p.run(10);
    assert(p.reg(2) == 7);

    // A state restore puts back both the old code and the old registers.
    std::array<Core::ARM_Interface::ThreadContext, 2> saved{};
    p.reset();
    p.arm({SetOne, 0xeafffffd});
    p.run(10);
    p.oracle.cpu->SaveContext(saved[0]);
    p.threaded.cpu->SaveContext(saved[1]);
    const auto oracle_page = *p.oracle.memory.table->storage[0];
    const auto threaded_page = *p.threaded.memory.table->storage[0];
    p.word(0x1000, SetSeven);
    p.run(10);
    assert(p.reg(2) == 7);
    *p.oracle.memory.table->storage[0] = oracle_page;
    *p.threaded.memory.table->storage[0] = threaded_page;
    p.oracle.cpu->LoadContext(saved[0]);
    p.threaded.cpu->LoadContext(saved[1]);
    p.run(10);
    assert(p.reg(2) == 1);

    // Restoring a state also clears the cache, as may an SVC. Pages must be
    // marked again when their code is decoded again.
    p.reset();
    CallTwice(p, {0xe5865000});
    p.reg(5, SetOne);
    p.reg(6, 0x2000);
    p.run(200);
    p.both([](Machine& m) { m.cpu->ClearInstructionCache(); });
    p.pc(0x1000);
    p.reg(5, SetSeven);
    p.run(200);
    assert(p.reg(2) == 7);
}

void CodeTrackingCases(Pair& p) {
    GuestStoreCases(p);
    CrossPageCases(p);
    KernelCases(p);
    SlowAccessCases(p);
    BetweenSliceCases(p);
}
