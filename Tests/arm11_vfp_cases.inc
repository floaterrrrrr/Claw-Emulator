// SPDX-License-Identifier: GPL-3.0-or-later
// Pair::check compares all register and memory bits, including NaN payloads.
// Also assert independent architectural results so a shared bug cannot pass.
template <typename Float, typename Bits>
void VfpPrecisionCases(Pair& p) {
    constexpr bool wide = sizeof(Float) == 8;
    constexpr u32 cp = wide ? 0x100u : 0u;
    // Same raw register slots in both precisions: s4,s0,s2 or d2,d0,d1.
    constexpr u32 add = 0xee302a01 | cp, sub = 0xee302a41 | cp;
    constexpr u32 mul = 0xee202a01 | cp, mla = 0xee002a01 | cp, mls = 0xee002a41 | cp;
    constexpr u32 cmp = 0xeeb40a41 | cp, cmpe = 0xeeb40ac1 | cp;
    constexpr u32 runfast = FPSCR_DEFAULT_NAN | FPSCR_FLUSH_TO_ZERO;
    constexpr auto bits = [](Float value) { return std::bit_cast<Bits>(value); };
    constexpr Bits one = bits(1), two = bits(2), three = bits(3);
    constexpr Bits sign = bits(-1) ^ one;
    constexpr Bits smallest_normal = Bits{1} << (wide ? 52 : 23);
    constexpr Bits infinity = one * 2 + smallest_normal;
    constexpr Bits default_nan = infinity | (smallest_normal >> 1);
    constexpr Bits qnan = default_nan | 0x123, snan = infinity | 0x123;
    constexpr Bits half_ulp = bits(wide ? 0x1p-53 : 0x1p-24);

    auto put = [&](int index, Bits value) {
        p.vfp(index, static_cast<u32>(value));
        if constexpr (wide)
            p.vfp(index + 1, static_cast<u32>(value >> 32));
    };
    auto get = [&](int index) {
        Bits value = p.vfp(index);
        if constexpr (wide)
            value |= static_cast<Bits>(p.vfp(index + 1)) << 32;
        return value;
    };
    auto fpscr = [&] { return p.threaded.cpu->GetVFPSystemReg(VFP_FPSCR); };
    auto prepare = [&](u32 mode, Bits x, Bits y, Bits acc) {
        p.reset();
        p.both([&](Machine& m) { m.cpu->SetVFPSystemReg(VFP_FPSCR, mode); });
        put(0, x);
        put(2, y);
        put(4, acc);
    };
    enum class Path { Fast, Fallback };
    auto execute = [&](u32 opcode, Path path) {
        p.arm({opcode});
        p.step();
        assert(p.ticks() == Core::TicksForInstruction(false, opcode) && p.reg(15) == 0x1004);
        assert(p.oracle.cpu->GetFusionStats().vfp_fast_executed == 0);
        const auto& stats = p.threaded.cpu->GetFusionStats();
        assert(stats.vfp_fast_executed + stats.vfp_fallback_executed == 1);
        if (path == Path::Fast)
            assert(stats.vfp_fast_executed == 1);
        if (path == Path::Fallback)
            assert(stats.vfp_fallback_executed == 1);
    };
    auto arithmetic = [&](u32 opcode, u32 mode, Bits x, Bits y, Bits acc, Bits expected,
                          u32 exceptions, Path path) {
        prepare(mode, x, y, acc);
        execute(opcode, path);
        assert(get(4) == expected && fpscr() == (mode | exceptions));
        assert(get(0) == x && get(2) == y && p.cpsr() == 0x10);
    };
    auto compare = [&](u32 opcode, u32 mode, Bits x, Bits y, u32 flags, Path path) {
        prepare(mode | FPSCR_ZFLAG | FPSCR_DZC, x, y, 0);
        execute(opcode, path);
        assert(fpscr() == (mode | FPSCR_DZC | flags) && p.cpsr() == 0x10);
        p.word(0x1004, 0xeef1fa10); // VMRS APSR_nzcv,FPSCR
        p.step();
        assert(p.cpsr() == (0x10 | (flags & 0xf0000000)));
    };

    // Horizon starts every thread rounding toward zero. That mode must be fast.
    constexpr u32 horizon = runfast | FPSCR_ROUND_TOZERO;
    for (u32 mode : {0u, runfast, horizon, horizon | FPSCR_IXC}) {
        arithmetic(add, mode, three, two, 0, bits(5), 0, Path::Fast);
        arithmetic(sub, mode, three, two, 0, one, 0, Path::Fast);
        arithmetic(mul, mode, three, two, 0, bits(6), 0, Path::Fast);
        arithmetic(mla, mode, three, two, bits(8), bits(14), 0, Path::Fast);
        arithmetic(mls, mode, three, two, bits(8), two, 0, Path::Fast);
        compare(cmp, mode, three, two, FPSCR_CFLAG, Path::Fast);
        compare(cmp, mode, two, three, FPSCR_NFLAG, Path::Fast);
        compare(cmp, mode, two, two, FPSCR_ZFLAG | FPSCR_CFLAG, Path::Fast);
    }

    // The product (1+epsilon)*(1-epsilon) rounds to 1 before accumulation.
    // A contracted multiply-add yields a nonzero residue and loses IXC.
    arithmetic(mla, 0, one + 1, one - 2, sign | one, 0, FPSCR_IXC, Path::Fast);
    arithmetic(mls, 0, one + 1, one - 2, one, 0, FPSCR_IXC, Path::Fast);
    arithmetic(add, 0, one, half_ulp, 0, one, FPSCR_IXC, Path::Fast);
    // VNMLS (n*m - d) and VNMLA (-d - n*m) round the product too. This fails
    // on ARM64, or any FMA host, if the compiler fuses the two operations.
    for (auto [opcode, acc] : {std::pair{0xee102a01u, one}, std::pair{0xee102a41u, sign | one}}) {
        prepare(0, one + 1, one - 2, acc);
        p.arm({opcode | cp});
        p.step();
        assert((get(4) & ~sign) == 0);
    }
    arithmetic(add, FPSCR_ROUND_PLUSINF, one, half_ulp, 0, one + 1, FPSCR_IXC, Path::Fallback);
    arithmetic(sub, FPSCR_ROUND_MINUSINF, sign | one, half_ulp, 0, sign | (one + 1),
               FPSCR_IXC, Path::Fallback);
    // Nearest would round these away from zero, in either direction of sign.
    arithmetic(add, FPSCR_ROUND_TOZERO, one, half_ulp + 1, 0, one, FPSCR_IXC, Path::Fast);
    arithmetic(sub, horizon, one, bits(wide ? 0x1p-60 : 0x1p-30), 0, one - 1, FPSCR_IXC,
               Path::Fast);
    arithmetic(sub, horizon, sign | one, half_ulp + 1, 0, sign | one, FPSCR_IXC, Path::Fast);
    arithmetic(mul, horizon, one + 1, one - 2, 0, one - 1, FPSCR_IXC, Path::Fast);
    arithmetic(mul, horizon, sign | (one + 1), one - 2, 0, sign | (one - 1), FPSCR_IXC,
               Path::Fast);
    // Both roundings of a chained operation are toward zero: 1 - (1 - ulp/2).
    arithmetic(mls, horizon, one + 1, one - 2, one, half_ulp, FPSCR_IXC, Path::Fast);
    arithmetic(mul, horizon, infinity - 1, two, 0, infinity - 1, FPSCR_OFC | FPSCR_IXC,
               Path::Fallback);
    // Comparison does not round, so no rounding mode may slow it down.
    for (u32 mode : {static_cast<u32>(FPSCR_ROUND_PLUSINF), static_cast<u32>(FPSCR_ROUND_MINUSINF),
                     horizon})
        compare(cmp, mode, two, three, FPSCR_NFLAG, Path::Fast);

    arithmetic(add, 0, qnan, one, 0, qnan, 0, Path::Fallback);
    arithmetic(mul, runfast, one, qnan, 0, default_nan, 0, Path::Fallback);
    arithmetic(mla, 0, one, two, snan, qnan, FPSCR_IOC, Path::Fallback);
    arithmetic(add, 0, infinity, two, 0, infinity, 0, Path::Fallback);
    arithmetic(mul, 0, infinity - 1, two, 0, infinity, FPSCR_OFC | FPSCR_IXC, Path::Fallback);
    constexpr u32 unordered = FPSCR_CFLAG | FPSCR_VFLAG;
    compare(cmp, 0, qnan, one, unordered, Path::Fallback);
    compare(cmp, 0, one, snan, unordered | FPSCR_IOC, Path::Fallback);
    compare(cmpe, runfast, qnan, one, unordered | FPSCR_IOC, Path::Fallback);
    compare(cmp, 0, sign, 0, FPSCR_ZFLAG | FPSCR_CFLAG, Path::Fast);
    compare(0xeeb50a40 | cp, 0, sign | one, 0, FPSCR_NFLAG, Path::Fast); // VCMP #0

    arithmetic(add, 0, 1, 1, 0, 2, 0, Path::Fallback);
    arithmetic(add, runfast, 1, one, 0, one, FPSCR_IDC, Path::Fallback);
    arithmetic(mul, 0, smallest_normal, bits(0.5), 0, smallest_normal / 2, 0, Path::Fallback);
    arithmetic(mul, runfast, smallest_normal, bits(0.5), 0, 0, FPSCR_UFC, Path::Fallback);

    // LEN disables the scalar fast path even when the bank-zero destination
    // forces a single result. A spurious extra lane would replace the sentinel.
    prepare(1u << FPSCR_LENGTH_BIT, one, two, 0);
    put(wide ? 6 : 5, qnan);
    execute(add, Path::Fallback);
    assert(get(4) == three && get(wide ? 6 : 5) == qnan);

    // LEN=1 executes two lanes outside bank zero. VADD s8,s16,s2 or d4,d8,d1
    // broadcasts the scalar M operand, with STRIDE affecting N and D only.
    for (u32 stride : {0u, static_cast<u32>(FPSCR_STRIDE_MASK)}) {
        const u32 mode = (1u << FPSCR_LENGTH_BIT) | stride;
        const int step = (wide ? 2 : 1) * (stride ? 2 : 1);
        prepare(mode, 0, two, 0);
        put(16, one);
        put(16 + step, three);
        execute(0xee384a01 | cp, Path::Fallback);
        assert(get(8) == three && get(8 + step) == bits(5) && fpscr() == mode);
        if (stride)
            assert(get(8 + step / 2) == 0);
    }

    // Raw transfers preserve even signalling NaN payloads with DN and FZ on.
    prepare(runfast, 0, 0, 0);
    p.reg(3, 0x3000);
    p.word(0x2ff8, static_cast<u32>(snan));
    if constexpr (wide)
        p.word(0x2ffc, static_cast<u32>(snan >> 32));
    p.arm({0xed130a02 | cp, 0xeeb02a40 | cp, 0xed832a02 | cp}); // VLDR, VMOV, VSTR
    p.step(3);
    assert(get(0) == snan && get(4) == snan && fpscr() == runfast);
    assert(p.word(0x3008) == static_cast<u32>(snan));
    if constexpr (wide)
        assert(p.word(0x300c) == static_cast<u32>(snan >> 32));

    assert(p.threaded.cpu->GetFusionStats().vfp_fast_executed == 1); // VMOV

    // Short-vector VMOV must visit both lanes and preserve their raw payloads.
    prepare(1u << FPSCR_LENGTH_BIT, 0, 0, 0);
    put(16, snan);
    put(wide ? 18 : 17, sign);
    execute(0xeeb04a48 | cp, Path::Fallback); // VMOV s8,s16 or d4,d8
    assert(get(8) == snan && get(wide ? 10 : 9) == sign);
    assert(fpscr() == (1u << FPSCR_LENGTH_BIT));

    // Failed EQ must not quiet a signaling NaN or change FPSCR.
    prepare(runfast, snan, one, three);
    p.arm({add & 0x0fffffff, cmpe & 0x0fffffff});
    p.step(2);
    assert(get(4) == three && fpscr() == runfast);
    assert(p.threaded.cpu->GetFusionStats().vfp_fast_executed == 0);
    assert(p.threaded.cpu->GetFusionStats().vfp_fallback_executed == 0);

    // Re-enter one cached block with a different VMSR operand. Eligibility
    // depends on the live FPSCR, not the mode at decode or at block entry.
    prepare(0, one, two, 0);
    constexpr u32 vmsr = 0xeee10a10, end = 0xeafffffe;
    p.arm({vmsr, add, end});
    const u64 ticks = Core::TicksForInstruction(false, vmsr) + Core::TicksForInstruction(false, add)
                    + Core::TicksForInstruction(false, end);
    p.run(ticks);
    assert(get(4) == three && p.threaded.cpu->GetFusionStats().vfp_fast_executed == 1);
    const auto cached = p.decoded();
    p.pc(0x1000);
    p.reg(0, FPSCR_ROUND_PLUSINF);
    put(2, half_ulp);
    p.run(ticks);
    assert(p.decoded() == cached && p.ticks() == 2 * ticks);
    assert(get(4) == one + 1 && fpscr() == (static_cast<u32>(FPSCR_ROUND_PLUSINF) | FPSCR_IXC));
    assert(p.threaded.cpu->GetFusionStats().vfp_fallback_executed == 1);
}

// Random operands, biased toward the values where rounding, flushing, NaN and
// signed-zero rules differ. The oracle is the independent bit-level reference.
template <typename Float, typename Bits>
void VfpRandomCases(Pair& p) {
    using F = Core::FastInterp::VfpDetail::Format<Bits>;
    constexpr bool wide = sizeof(Float) == 8;
    constexpr u32 cp = wide ? 0x100u : 0u;
    std::mt19937_64 random(0x434c4157 + wide);

    auto operand = [&](Bits near) -> Bits {
        const u64 r = random();
        const Bits sign = r & 1 ? F::sign : 0;
        const Bits payload = static_cast<Bits>(random()) & (F::unit - 1);
        const auto normal = [&](u64 exponent) {
            return static_cast<Bits>(exponent) << F::fraction;
        };
        switch ((r >> 1) % 16) {
        case 0: return sign;                                      // Signed zero
        case 1: return sign | (payload ? payload : 1);            // Denormal
        case 2: return sign | F::infinity;
        case 3: return sign | F::infinity | F::quiet | payload;   // Quiet NaN
        case 4: return sign | F::infinity | ((payload & (F::quiet - 1)) + 1); // Signaling NaN
        case 5: return sign | (F::unit + (payload & 3));          // Smallest normals
        case 6: return sign | (F::infinity - 1 - (payload & 3));  // Largest finite
        case 7: return sign | normal(1 + (r >> 8) % 60) | payload; // Tiny products, sums
        case 8: return sign | normal(F::bias - 3 + (r >> 8) % 6); // Exact powers of two
        case 9: return near ^ F::sign ^ (payload & 3);            // Cancellation
        case 10: // Few significant bits: ties and exact results
            return sign | normal(F::bias - 30 + (r >> 8) % 60) |
                   (payload & (F::unit - (F::unit >> 4)));
        case 11: // Products that straddle the smallest normal
            return sign | normal(F::bias / 2 - 2 + (r >> 8) % 5) | payload;
        default: return sign | normal(F::bias - 30 + (r >> 8) % 60) | payload;
        }
    };

    constexpr u32 runfast = FPSCR_DEFAULT_NAN | FPSCR_FLUSH_TO_ZERO;
    constexpr u32 zero = FPSCR_ROUND_TOZERO;
    const u32 modes[] = {zero | runfast, zero | runfast | FPSCR_IXC,
                         zero, zero | FPSCR_FLUSH_TO_ZERO,
                         zero | FPSCR_DEFAULT_NAN, runfast, 0u,
                         FPSCR_ROUND_PLUSINF, FPSCR_ROUND_MINUSINF | runfast};
    // VADD, VSUB, VMUL, VMLA, VMLS, VCMP, VCMPE, VCMP #0
    const u32 opcodes[] = {0xee302a01, 0xee302a41, 0xee202a01, 0xee002a01,
                           0xee002a41, 0xeeb40a41, 0xeeb40ac1, 0xeeb50a40};
    for (u32 opcode : opcodes) {
        p.reset();
        p.arm({opcode | cp});
        for (u32 mode : modes) {
            p.both([](Machine& m) { m.cpu->ResetFusionStats(); });
            for (int i = 0; i < 1500; ++i) {
                const Bits x = operand(0), y = operand(x), acc = operand(y);
                p.both([&](Machine& m) {
                    int slot = 0;
                    for (Bits value : {x, y, acc}) {
                        m.cpu->SetVFPReg(slot, static_cast<u32>(value));
                        if constexpr (wide)
                            m.cpu->SetVFPReg(slot + 1, static_cast<u32>(value >> 32));
                        slot += 2;
                    }
                    m.cpu->SetVFPSystemReg(VFP_FPSCR, mode);
                    m.cpu->SetPC(0x1000);
                });
                p.step(); // Compares every register, FPSCR and memory bit.
            }
            const auto& stats = p.threaded.cpu->GetFusionStats();
            assert(p.oracle.cpu->GetFusionStats().vfp_fast_executed == 0);
            assert(stats.vfp_fast_executed + stats.vfp_fallback_executed == 1500);
            const u32 rounding = mode & FPSCR_RMODE_MASK;
            const bool comparison = (opcode & 0xffb00000) == 0xeeb00000;
            if (comparison || rounding == FPSCR_ROUND_NEAREST || rounding == FPSCR_ROUND_TOZERO)
                assert(stats.vfp_fast_executed > 300 && stats.vfp_fallback_executed > 100);
            else
                assert(stats.vfp_fast_executed == 0);
        }
    }

    // Check the shared expectations against this host's own directed rounding.
    struct HostRounding {
        int saved = std::fegetround();
        ~HostRounding() { std::fesetround(saved); }
    };
    for (int i = 0; i < 20000; ++i) {
        const auto ordinary = [&] {
            const u64 r = random();
            return std::bit_cast<Float>(static_cast<Bits>(
                (r & 1 ? F::sign : 0) | (static_cast<Bits>(F::bias - 20 + (r >> 1) % 40) << F::fraction) |
                (static_cast<Bits>(random()) & (F::unit - 1))));
        };
        const volatile Float a = ordinary(), b = ordinary();
        volatile Float expected;
        {
            HostRounding guard;
            const int failed = std::fesetround(FE_TOWARDZERO);
            assert(!failed);
            if (i & 1)
                expected = a * b;
            else
                expected = a + b;
        }
        u32 fpscr = FPSCR_ROUND_TOZERO;
        const Bits x = std::bit_cast<Bits>(Float(a)), y = std::bit_cast<Bits>(Float(b));
        const Bits actual = i & 1 ? F::Multiply(x, y, fpscr) : F::Add(x, y, false, fpscr);
        assert(actual == std::bit_cast<Bits>(Float(expected)));
    }

    // The interpreter must work under any host mode and must never change it.
    for (int host : {FE_TONEAREST, FE_TOWARDZERO, FE_UPWARD, FE_DOWNWARD}) {
        p.reset();
        p.both([](Machine& m) { m.cpu->SetVFPSystemReg(VFP_FPSCR, FPSCR_ROUND_TOZERO); });
        for (int slot = 0; slot < 6; ++slot)
            p.vfp(slot, 0x3f9d70a4 + slot);
        p.arm({0xee302a01 | cp, 0xee202a01 | cp, 0xee002a01 | cp, 0xeafffffe});
        HostRounding guard;
        const int failed = std::fesetround(host);
        assert(!failed);
        p.run(100);
        assert(std::fegetround() == host);
        const auto& stats = p.threaded.cpu->GetFusionStats();
        assert((host == FE_TONEAREST ? stats.vfp_fast_executed : stats.vfp_fallback_executed) == 3);
    }
}

void VfpCases(Pair& p) {
    VfpPrecisionCases<float, u32>(p);
    VfpPrecisionCases<double, u64>(p);
    VfpRandomCases<float, u32>(p);
    VfpRandomCases<double, u64>(p);

    // A word-aligned double can straddle independently mapped guest pages.
    p.reset();
    p.reg(3, 0x2ffc);
    p.reg(4, 0x3ffc);
    p.word(0x2ffc, 0x89abcdef);
    p.word(0x3000, 0xfff01234);
    p.arm({0xed930b00, 0xed840b00}); // VLDR d0,[r3] / VSTR d0,[r4]
    p.step(2);
    assert(p.word(0x3ffc) == 0x89abcdef && p.word(0x4000) == 0xfff01234);

    // An aligned VSTR into the active block replaces both words of a
    // previously decoded CMP/BNE. The stale taken branch must never run.
    p.reset();
    p.reg(4, 0x1008);
    p.vfp(0, 0xe3500000); // CMP r0,#0
    p.vfp(1, 0x1a000000); // BNE (falls through)
    constexpr u32 store = 0xed840b00;
    p.arm({store, 0xe3a00000, 0xe3500001, 0x1a000001});
    p.run(Core::TicksForInstruction(false, store) + 3);
    assert(p.reg(15) == 0x1010 && p.cpsr() >> 28 == 6);
    assert(p.threaded.cpu->GetFusionStats().branch_pairs_executed == 1);
}
