// SPDX-License-Identifier: GPL-3.0-or-later
// Executed pairs, not decode candidates. The switch oracle must always retire
// the two instructions independently, even when the threaded block is cached.
void MemoryPairCases(Pair& p) {
    auto pairs = [&] {
        assert(p.oracle.cpu->GetFusionStats().memory_pairs_executed == 0);
        const auto& stats = p.threaded.cpu->GetFusionStats();
        assert(stats.fusions_applied <= stats.fusions_attempted);
        return stats.memory_pairs_executed;
    };
    constexpr u32 a = 0x11223344, b = 0x99aabbcc;
    for (bool thumb : {false, true}) {
        const u32 entry = thumb ? 0x1001 : 0x1000;
        const u32 width = thumb ? 2 : 4;
        // STR r0/r1 then LDR r2/r3 at [r4] and [r4,#4]. B . terminates
        // the block. All five instructions cost one issue tick apiece.
        p.reset(entry);
        if (thumb)
            p.thumb({0x6020, 0x6061, 0x6822, 0x6863, 0xe7fe});
        else
            p.arm({0xe5840000, 0xe5841004, 0xe5942000, 0xe5943004, 0xeafffffe});
        // Reuse the very same decoded block as the data address changes.
        // The last eight bytes fit, but an unaligned or split pair must bail.
        for (u32 addr : {0x2ff8u, 0x3101u, 0x2ffcu, 0x3000u}) {
            p.pc(entry);
            p.reg(4, addr);
            p.reg(0, a ^ addr);
            p.reg(1, b ^ addr);
            const u64 before = pairs(), ticks = p.ticks();
            p.run(5);
            assert(p.reg(2) == (a ^ addr) && p.reg(3) == (b ^ addr));
            assert(p.word(addr) == p.reg(2) && p.word(addr + 4) == p.reg(3));
            assert(p.reg(15) == 0x1000 + 4 * width && p.ticks() == ticks + 5);
            assert(pairs() == before + ((addr == 0x2ff8 || addr == 0x3000) ? 2 : 0));
        }

        // Descending stack slots. ARM uses negative offsets, Thumb uses SP+imm.
        p.reset(entry);
        p.reg(13, thumb ? 0x3000 : 0x3008);
        p.reg(0, a);
        p.reg(1, b);
        if (thumb)
            p.thumb({0x9001, 0x9100, 0x9a01, 0x9b00, 0xe7fe});
        else
            p.arm({0xe50d0004, 0xe50d1008, 0xe51d2004, 0xe51d3008, 0xeafffffe});
        p.run(5);
        assert(pairs() == 2 && p.reg(2) == a && p.reg(3) == b);
        assert(p.word(0x3004) == a && p.word(0x3000) == b);
        p.pc(entry);
        p.reg(13, thumb ? 0x2ffc : 0x3004); // 0x3000 then 0x2ffc
        p.reg(0, b);
        p.reg(1, a);
        p.run(5);
        assert(pairs() == 2 && p.reg(2) == b && p.reg(3) == a);
        assert(p.word(0x3000) == b && p.word(0x2ffc) == a);

        // A load into the address register changes the next effective address.
        p.reset(entry);
        p.reg(4, 0x3000);
        p.word(0x3000, 0x3100);
        p.word(0x3004, a);
        p.word(0x3104, b);
        if (thumb)
            p.thumb({0x6824, 0x6862, 0xe7fe});
        else
            p.arm({0xe5944000, 0xe5942004, 0xeafffffe});
        p.run(3);
        assert(!pairs() && p.reg(4) == 0x3100 && p.reg(2) == b);

        // Code straddling the page boundary cannot pair even with aligned RAM.
        const u32 split = 0x2000 - width;
        p.reset(split | thumb);
        p.reg(4, 0x3000);
        p.word(0x3000, a);
        p.word(0x3004, b);
        if (thumb)
            p.thumb({0x6822, 0x6863, 0xe7fe}, split);
        else
            p.arm({0xe5942000, 0xe5943004, 0xeafffffe}, split);
        p.run(3);
        assert(!pairs() && p.reg(2) == a && p.reg(3) == b);

        p.reset(entry);
        p.reg(4, 0x3000);
        p.word(0x3000, a);
        p.word(0x3004, b);
        if (thumb) {
            p.thumb({0x6822, 0x6863, 0xe7fe});
            p.thumb({0xe77f}, 0x1100); // B 0x1002
        } else {
            p.arm({0xe5942000, 0xe5943004, 0xeafffffe});
            p.arm({0xeaffffbf}, 0x1100); // B 0x1004
        }
        p.run(1); // A short slice must stop between the loads.
        assert(!pairs() && p.reg(2) == a && !p.reg(3) && p.reg(15) == 0x1000 + width);
        p.pc(entry);
        p.run(3);
        assert(pairs() == 1 && p.reg(3) == b);
        p.reg(2, 0);
        p.reg(3, 0);
        p.pc(0x1100 | thumb);
        p.run(3); // A real branch into the second half of the cached pair.
        assert(pairs() == 1 && !p.reg(2) && p.reg(3) == b);

        // Invalidate one byte of instruction two without changing it. A
        // subsequent host write without invalidation exercises byte validation.
        const auto decoded = p.decoded();
        p.both([&](Machine& m) { m.cpu->InvalidateCacheRange(0x1001 + width, 1); });
        p.pc(entry);
        p.run(3);
        assert(p.decoded() == decoded + 1 && pairs() == 2);
        if (thumb)
            p.thumb({0x2309}, 0x1002);
        else
            p.word(0x1004, 0xe3a03009);
        p.pc(entry);
        p.run(3);
        assert(pairs() == 2 && p.reg(2) == a && p.reg(3) == 9);

        // Warm a store pair on data RAM, then make its first word replace
        // the second opcode with MOV r2,#9 through a physical code alias.
        p.reset(entry);
        p.reg(0, thumb ? 0xe7fe2209 : 0xe3a02009);
        p.reg(1, b);
        p.reg(4, 0x3000);
        if (thumb)
            p.thumb({0x2501, 0x6020, 0x6061, 0xe7fe});
        else
            p.arm({0xe5840000, 0xe5841004, 0xeafffffe});
        p.run(thumb ? 4 : 3);
        assert(pairs() == 1 && p.word(0x3004) == b);
        p.both([](Machine& m) { m.memory.table->pointers[5] = m.memory.Map(0x1000); });
        p.pc(entry);
        p.reg(4, 0x5004);
        p.run(thumb ? 4 : 3);
        assert(pairs() == 1 && p.reg(2) == 9 && p.word(0x1004) == p.reg(0));
        assert(p.word(0x1008) == (thumb ? 0u : 0xeafffffeu));
        p.both([](Machine& m) { m.memory.table->pointers[5] = nullptr; });
    }

    // Do not suppress predication or a base writeback by pairing near misses.
    p.reset();
    p.arm({0xe5940000, 0x05941004,      // LDR r0,[r4] / LDREQ r1,[r4,#4] (skipped)
           0xe4942004, 0xe5943000,      // LDR r2,[r4],#4 / LDR r3,[r4]
           0xeafffffe});
    p.reg(4, 0x3000);
    p.word(0x3000, a);
    p.word(0x3004, b);
    p.run(5);
    assert(!pairs() && p.reg(0) == a && !p.reg(1));
    assert(p.reg(2) == a && p.reg(3) == b && p.reg(4) == 0x3004);

    // An MMIO hook may yield after exactly one access. A mapped first
    // transfer followed by MMIO must expose its effects at the second PC.
    for (bool store : {false, true}) {
        for (bool second : {false, true}) {
            p.reset();
            p.reg(4, second ? 0x4ffc : 0x5000);
            p.word(0x4ffc, a);
            if (store) {
                p.reg(0, b);
                p.reg(1, a);
                p.arm({0xe5840000, 0xe5841004, 0xeafffffe});
            } else {
                p.arm({0xe5940000, 0xe5941004, 0xeafffffe});
            }
            p.both([second](Machine& m) {
                m.memory.on_read = [&m, second](u32 addr) {
                    assert(addr == 0x5000 && m.cpu->GetPC() == (second ? 0x1004u : 0x1000u));
                    assert(m.cpu->GetReg(0) == (second ? a : 0u));
                    m.cpu->PrepareReschedule();
                    return b;
                };
                m.memory.on_write = [&m, second](u32 addr, u64 value) {
                    assert(addr == 0x5000 && m.cpu->GetPC() == (second ? 0x1004u : 0x1000u));
                    assert(value == (second ? a : b));
                    m.cpu->PrepareReschedule();
                };
            });
            p.run(100);
            assert(!pairs() && p.ticks() == (second ? 2u : 1u));
            assert(p.reg(15) == (second ? 0x1008u : 0x1004u));
            if (store)
                assert(p.word(0x4ffc) == (second ? b : a));
            else
                assert(p.reg(second ? 1 : 0) == b);
        }
    }
}
