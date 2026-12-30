// SPDX-License-Identifier: GPL-3.0-or-later
void BranchPairCases(Pair& p) {
    const auto pairs = [&] {
        assert(p.oracle.cpu->GetFusionStats().branch_pairs_executed == 0);
        return p.threaded.cpu->GetFusionStats().branch_pairs_executed;
    };

    // R1 = 1, R8 = 3. Start with C, V and sticky Q set. Compare/test must
    // leave their operands intact. The three-operand ALUs write R2, the
    // two-operand Thumb immediates write R0. Check all 14 conditions against
    // independently specified flags, including both outcomes for every pair.
    constexpr u32 keep = 0xdecafbad;
    struct Case {
        u32 op, input, r0, r2, nzcv;
    };
    constexpr Case cases[] = {
        {0xe3500001, 1, 1, keep, 6},                   // CMP r0,#1
        {0xe1500001, 0x80000000, 0x80000000, keep, 3}, // CMP r0,r1
        {0xe3700001, 0xffffffff, 0xffffffff, keep, 6}, // CMN r0,#1
        {0xe1700001, 0x7fffffff, 0x7fffffff, keep, 9}, // CMN r0,r1
        {0xe3100001, 2, 2, keep, 7},                   // TST r0,#1
        {0xe3100101, 0x40000000, 0x40000000, keep, 1}, // TST r0,#0x40000000 clears C
        {0xe3100102, 0x80000000, 0x80000000, keep, 11}, // TST r0,#0x80000000 sets C
        {0xe1100001, 1, 1, keep, 3},                   // TST r0,r1
        {0xe3300001, 1, 1, keep, 7},                   // TEQ r0,#1
        {0xe1300001, 0x80000000, 0x80000000, keep, 11}, // TEQ r0,r1
        {0xe2502001, 0, 0, 0xffffffff, 8},             // SUBS r2,r0,#1
        {0xe0502001, 1, 1, 0, 6},                      // SUBS r2,r0,r1
        {0xe2902001, 0x7fffffff, 0x7fffffff, 0x80000000, 9}, // ADDS r2,r0,#1
        {0xe0902001, 0xffffffff, 0xffffffff, 0, 6},     // ADDS r2,r0,r1
        {0x2801, 1, 1, keep, 6},                       // CMP r0,#1
        {0x4288, 0x80000000, 0x80000000, keep, 3},     // CMP r0,r1
        {0x4588, 0, 0, keep, 2},                       // CMP r8,r1
        {0x42c8, 0x7fffffff, 0x7fffffff, keep, 9},     // CMN r0,r1
        {0x4208, 0, 0, keep, 7},                       // TST r0,r1
        {0x3801, 0, 0xffffffff, keep, 8},              // SUBS r0,#1
        {0x3001, 0x7fffffff, 0x80000000, keep, 9},     // ADDS r0,#1
        {0x1e42, 1, 1, 0, 6},                          // SUBS r2,r0,#1
        {0x1c42, 0xffffffff, 0xffffffff, 0, 6},         // ADDS r2,r0,#1
        {0x1a42, 0, 0, 0xffffffff, 8},                 // SUBS r2,r0,r1
        {0x1842, 0x7fffffff, 0x7fffffff, 0x80000000, 9}, // ADDS r2,r0,r1
    };
    for (const auto& [op, input, r0, r2, flags] : cases) {
        const bool thumb = op <= 0xffff;
        const u32 width = thumb ? 2 : 4;
        const bool n = flags & 8, z = flags & 4, c = flags & 2, v = flags & 1;
        const bool taken[] = {z, !z, c, !c, n, !n, v, !v, c && !z, !c || z,
                              n == v, n != v, !z && n == v, z || n != v};
        for (u32 cond = 0; cond < 14; ++cond) {
            p.reset(thumb ? 0x1001 : 0x1000);
            p.cpsr(p.cpsr() | 0x38000000);
            p.reg(0, input);
            p.reg(1, 1);
            p.reg(2, keep);
            p.reg(8, 3);
            const u32 branch = thumb ? (0xd000 | (cond << 8)) : (0x0a000000 | (cond << 28));
            if (thumb)
                p.thumb({static_cast<u16>(op), static_cast<u16>(branch)});
            else
                p.arm({op, branch});
            const auto cost = Core::TicksForInstruction(thumb, op) +
                              Core::TicksForInstruction(thumb, branch);
            p.run(cost);
            assert(pairs() == 1 && p.ticks() == cost);
            assert(p.reg(0) == r0 && p.reg(2) == r2 && p.reg(1) == 1 && p.reg(8) == 3);
            assert(p.cpsr() == ((flags << 28) | 0x08000010 | (thumb ? 32 : 0)));
            assert(p.reg(15) == 0x1000 + width * (taken[cond] ? 3 : 2));
        }
    }

    // A skipped conditional producer must not replace the flags tested by BNE.
    p.reset();
    p.cpsr(0x40000010);
    p.arm({0x12500001, 0x1a000000}); // SUBSNE r0,r0,#1 / BNE
    p.run(2);
    assert(!pairs() && p.reg(0) == 0 && p.cpsr() == 0x40000010 && p.reg(15) == 0x1008);

    // ADD r2,r0,#1 / CMP r2,r1 (or r2, testing aliasing) / BNE.
    // Only the suffix may fuse if the page ends after ADD. No combination
    // is legal if it ends after CMP.
    for (u32 pc : {0x1ff4u, 0x1ff8u, 0x1ffcu}) {
        for (bool alias : {false, true}) {
            p.reset(pc);
            p.reg(0, 1);
            p.reg(1, 1);
            p.arm({0xe2802001, alias ? 0xe1520002u : 0xe1520001u, 0x1a000000}, pc);
            p.run(3);
            const auto& stats = p.threaded.cpu->GetFusionStats();
            assert(stats.add_cmp_bcc_fusions == (pc == 0x1ff4));
            assert(stats.cmp_bcc_fusions == (pc == 0x1ffc));
            assert(pairs() == (pc != 0x1ff8) && p.ticks() == 3);
            assert(p.reg(0) == 1 && p.reg(2) == 2 && p.reg(15) == pc + (alias ? 12 : 16));
            assert(p.cpsr() >> 28 == (alias ? 6u : 2u));
        }
    }

    // Both loops repeatedly compare 2 against 1. CMP r0,r1 is eligible
    // for hot specialization. SUBS r2,r0,#1 is not a countdown of r2.
    for (bool compare : {false, true}) {
        p.reset();
        p.reg(0, 2);
        p.reg(1, 1);
        p.arm({compare ? 0xe1500001u : 0xe2502001u, 0x1afffffd});
        p.run(2200);
        assert(pairs() == 1100 && p.reg(15) == 0x1000 && p.cpsr() >> 28 == 2);
        assert(p.reg(0) == 2 && p.reg(2) == (compare ? 0u : 1u));
        assert(p.threaded.cpu->GetFusionStats().hot_blocks_reoptimized == compare);
        p.reg(0, 1);
        p.run(2);
        assert(p.reg(15) == 0x1008 && p.cpsr() >> 28 == 6 && p.reg(2) == 0);
    }

    for (bool thumb : {false, true}) {
        const u32 width = thumb ? 2 : 4;
        const u32 entry = thumb ? 0x1001 : 0x1000;
        // The TST must read the pending carry/overflow from ADDS.
        p.reset(entry);
        p.reg(0, 0x7fffffff);
        p.reg(1, 1);
        if (thumb)
            p.thumb({0x1c42, 0x4208, 0xd600});
        else
            p.arm({0xe2902001, 0xe1100001, 0x6a000000});
        p.run(3);
        assert(pairs() == 1 && p.cpsr() >> 28 == 1 && p.reg(15) == 0x1000 + 4 * width);

        // Compare the last legal pair on a page with a straddling pair.
        for (bool split : {false, true}) {
            const u32 pc = 0x2000 - width * (split ? 1 : 2);
            p.reset(pc | thumb);
            p.reg(0, 2);
            if (thumb)
                p.thumb({0x3801, 0xd100}, pc);
            else
                p.arm({0xe2500001, 0x1a000000}, pc);
            p.run(2);
            assert(pairs() == (split ? 0u : 1u) && p.ticks() == 2);
            assert(p.reg(0) == 1 && p.reg(15) == pc + 3 * width);
        }

        // Exhaust a slice between SUBS and BNE on the final iteration.
        p.reset(entry);
        p.reg(0, 4);
        if (thumb)
            p.thumb({0x3801, 0xd1fd});
        else
            p.arm({0xe2500001, 0x1afffffd});
        p.run(7);
        assert(pairs() == 3 && p.ticks() == 7 && p.reg(15) == 0x1000 + width);
        assert(p.reg(0) == 0 && p.cpsr() >> 28 == 6);
        p.run(1);
        assert(pairs() == 3 && p.ticks() == 8 && p.reg(15) == 0x1000 + 2 * width);

        // Branch directly to BNE inside the cached pair. With Z clear it
        // must branch back to SUBS without decrementing the counter.
        p.pc(0x1010 | thumb);
        p.cpsr(p.cpsr() & ~(1u << 30));
        if (thumb)
            p.thumb({0xe7f7}, 0x1010);
        else
            p.arm({0xeafffffb}, 0x1010);
        p.run(2);
        assert(pairs() == 3 && p.reg(0) == 0 && p.reg(15) == 0x1000);

        // Evict on a one-byte overlap with the second instruction, even
        // when its bytes are unchanged. Then change only the branch to BEQ
        // without notifying the CPU, exercising code validation on re-entry.
        const u64 before = p.decoded();
        p.both([&](Machine& m) { m.cpu->InvalidateCacheRange(0x1000 + width + 1, 1); });
        p.reg(0, 3);
        p.run(2);
        assert(p.decoded() == before + 1 && p.reg(15) == 0x1000);
        if (thumb)
            p.thumb({0xd0fd}, 0x1002);
        else
            p.word(0x1004, 0x0afffffd);
        p.run(2);
        assert(p.decoded() == before + 2 && pairs() == 5);
        assert(p.reg(0) == 1 && p.reg(15) == 0x1000 + 2 * width);

        // STR(H) in the active block rewrites the upcoming BNE to BEQ.
        p.reset(entry);
        p.reg(0, 2);
        p.reg(2, thumb ? 0xd000 : 0x0a000000);
        p.reg(3, 0x1000 + 2 * width);
        if (thumb)
            p.thumb({0x801a, 0x3801, 0xd100});
        else
            p.arm({0xe5832000, 0xe2500001, 0x1a000000});
        p.run(3);
        assert(pairs() == 1 && p.ticks() == 3 && p.reg(0) == 1);
        assert(p.reg(15) == 0x1000 + 3 * width && p.cpsr() >> 28 == 2);
    }
}
