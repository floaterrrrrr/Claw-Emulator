// SPDX-License-Identifier: GPL-3.0-or-later
// Encoded guest instructions go through the real decoder. Pair compares both
// dispatchers after each step. Check selected results independently as well.
void InstructionCases(Pair& p) {
    constexpr u32 n = 1u << 31, z = 1u << 30, c = 1u << 29, v = 1u << 28;
    constexpr u32 q = 1u << 27, t = 1u << 5;
    const auto flags = [&] { return p.cpsr() & (n | z | c | v | q); };

    p.reset();
    p.reg(0, 0x7fffffff);
    p.arm({0xe2901001, 0x63a02007, 0x73a02009, // ADDS r1,r0,#1 / MOVVS / MOVVC
           0xe0913001, 0xe2a34003, 0xe2535001}); // ADDS r3,r1,r1 / ADC / SUBS
    p.step();
    assert(p.reg(1) == 0x80000000 && flags() == (n | v));
    p.step(2);
    assert(p.reg(2) == 7);
    p.step();
    assert(p.reg(3) == 0 && flags() == (z | c | v));
    p.step(2);
    assert(p.reg(4) == 4 && p.reg(5) == 0xffffffff && flags() == n);

    // Immediate shift zero encodes LSR #32 or RRX. Register ROR by 32
    // preserves the value and supplies bit 31 as the outgoing carry.
    p.reset();
    p.cpsr(p.cpsr() | v);
    p.reg(0, 0x80000001);
    p.reg(5, 32);
    p.arm({0xe1b01080, 0xe1b02020, 0xe1b03060, 0xe1b04570, 0xe1b06510});
    p.step();
    assert(p.reg(1) == 2 && flags() == (c | v));
    p.step();
    assert(p.reg(2) == 0 && flags() == (z | c | v));
    p.step();
    assert(p.reg(3) == 0xc0000000 && flags() == (n | c | v));
    p.step();
    assert(p.reg(4) == 0x80000001 && flags() == (n | c | v));
    p.reg(5, 33);
    p.step();
    assert(p.reg(6) == 0 && flags() == (z | v)); // LSL by more than 32

    p.reset();
    p.reg(0, 0x7fffffff);
    p.reg(1, 3);
    p.arm({0xe0020190, 0xe0843190, // MUL r2,r0,r1 / UMULL r3,r4,r0,r1
           0xe1015050, 0xe6a76010, 0xe1217050}); // QADD / SSAT #8 / QSUB
    p.step(2);
    assert(p.reg(2) == 0x7ffffffd && p.reg(3) == p.reg(2) && p.reg(4) == 1);
    p.step();
    assert(p.reg(5) == 0x7fffffff && flags() == q);
    p.step(2);
    assert(p.reg(6) == 127 && p.reg(7) == 0x7ffffffc && flags() == q);

    p.reset(0x1001);
    p.reg(0, 0x80000001);
    p.reg(2, 4);
    p.thumb({0x0041, 0x4151, 0x4351, 0x291c, // LSLS / ADCS / MULS / CMP #28
             0xd100, 0xd000, 0x2100, 0x3905}); // BNE / BEQ / MOVS / SUBS
    p.step();
    assert(p.reg(1) == 2 && flags() == c);
    p.step(2);
    assert(p.reg(1) == 28);
    p.step(2);
    assert(p.reg(15) == 0x100a && flags() == (z | c));
    p.step(2);
    assert(p.reg(15) == 0x1010 && p.reg(1) == 23 && flags() == c);

    // Exercise both the contiguous and split-page transfer paths.
    for (bool thumb : {false, true}) {
        for (u32 base : {0x2400u, 0x2ffcu}) {
            p.reset(thumb ? 0x1001 : 0x1000);
            p.reg(0, 0x76543210);
            p.reg(1, 0xfedcba98);
            p.reg(4, base);
            p.reg(5, base);
            // STMIA r4!,{r0,r1} / LDMIA r5!,{r2,r3} / STR r3,[r4,#4] / LDR r6,[r4,#4]
            if (thumb)
                p.thumb({0xc403, 0xcd0c, 0x6063, 0x6866});
            else
                p.arm({0xe8a40003, 0xe8b5000c, 0xe5843004, 0xe5946004});
            p.step();
            assert(p.word(base) == p.reg(0) && p.word(base + 4) == p.reg(1));
            p.step();
            assert(p.reg(2) == p.reg(0) && p.reg(3) == p.reg(1));
            assert(p.reg(4) == base + 8 && p.reg(5) == base + 8);
            p.step(2);
            assert(p.word(base + 12) == p.reg(1) && p.reg(6) == p.reg(1));
        }
    }

    p.reset();
    p.reg(0, 0x2001);
    p.arm({0xea000000, 0xe3a01001, 0xeb000000, 0xe12fff30, 0xe12fff1e});
    p.thumb({0x4770}, 0x2000);
    p.step(2); // B 0x1008 / BL 0x1010
    assert(p.reg(15) == 0x1010 && p.reg(14) == 0x100c && p.reg(1) == 0);
    p.step(2); // BX lr / BLX r0
    assert(p.reg(15) == 0x2000 && p.reg(14) == 0x1010 && (p.cpsr() & t));
    p.step(); // Thumb BX lr
    assert(p.reg(15) == 0x1010 && !(p.cpsr() & t));

    p.reset(0x1001);
    p.thumb({0xf000, 0xf802, 0xf000, 0xe802, 0x4770});
    p.step(); // Thumb BL 0x1008
    assert(p.reg(15) == 0x1008 && p.reg(14) == 0x1005 && (p.cpsr() & t));
    p.step(2); // BX lr / Thumb BLX 0x100c
    assert(p.reg(15) == 0x100c && p.reg(14) == 0x1009 && !(p.cpsr() & t));

    p.reset();
    p.reg(0, 0x3000);
    p.word(0x3000, 0x2001);
    p.arm({0xe590f000}); // LDR pc,[r0]
    p.step();
    assert(p.reg(15) == 0x2000 && (p.cpsr() & t));

    // Preserve FastInterp's user-mode PC and T behavior for these encodings.
    // Its guest context has no banked privileged SPSR.
    p.reset();
    p.reg(0, 0x3000);
    p.word(0x3000, 0x01234567);
    p.word(0x3004, 0x2001);
    p.arm({0xe8f08002}); // LDMIA r0!,{r1,pc}^
    p.step();
    assert(p.reg(0) == 0x3008 && p.reg(1) == 0x01234567);
    assert(p.reg(15) == 0x2000 && (p.cpsr() & t));
    p.reset();
    p.reg(14, 0x2005);
    p.arm({0xe25ef004}); // SUBS pc,lr,#4
    p.step();
    assert(p.reg(15) == 0x2000 && (p.cpsr() & t) && flags() == c);

    p.reset();
    p.vfp(0, std::bit_cast<u32>(1.25f));
    p.vfp(1, std::bit_cast<u32>(2.5f));
    const auto set_double = [&](int d, double value) {
        const u64 bits = std::bit_cast<u64>(value);
        p.vfp(2 * d, static_cast<u32>(bits));
        p.vfp(2 * d + 1, static_cast<u32>(bits >> 32));
    };
    set_double(2, -1.5);
    set_double(3, 4.0);
    p.arm({0xee301a20, 0xee224b03, // VADD.F32 s2,s0,s1 / VMUL.F64 d4,d2,d3
           0xeeb41a40, 0xeef1fa10}); // VCMP.F32 s2,s0 / VMRS APSR_nzcv,FPSCR
    p.step(2);
    assert(p.vfp(2) == std::bit_cast<u32>(3.75f));
    assert((static_cast<u64>(p.vfp(9)) << 32 | p.vfp(8)) == std::bit_cast<u64>(-6.0));
    p.step(2);
    assert(flags() == c);

    // Run a whole block so the condition paths observe deferred flags without
    // an intervening register/context read from the differential test.
    p.reset();
    p.arm({0xe3a00001, 0xe2900001, 0xe3500002, 0x03a01009, 0x13a02005, 0xea000000});
    p.run(6);
    assert(p.reg(0) == 2 && p.reg(1) == 9 && p.reg(2) == 0 && p.reg(15) == 0x101c);
}
