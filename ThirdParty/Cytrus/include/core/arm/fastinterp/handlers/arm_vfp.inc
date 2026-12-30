// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// VFP (Floating Point) handlers: Register transfers (VmovArmToS, etc.),
//     Single precision (VaddS, VsubS, etc.), Double precision (VaddD, etc.),
//     Comparison (VcmpS, VcmpD, etc.), Conversion (VcvtSToInt, etc.),
//     Load/Store (VldrS, VstrS, VldrD, VstrD)

// Helper macros for VFP register access (bit_cast/memcpy: no aliasing UB).
// #undef'd at the bottom of this file.
#define VFP_S_READ(idx) (std::bit_cast<float>(context_.vfp_regs[(idx)]))
#define VFP_S_WRITE(idx, val) \
    (context_.vfp_regs[(idx)] = std::bit_cast<u32>(static_cast<float>(val)))
#define VFP_S_READ_U32(idx) (context_.vfp_regs[(idx)])
#define VFP_S_WRITE_U32(idx, val) (context_.vfp_regs[(idx)] = (val))

// D-registers are stored as two consecutive u32 halves in vfp_regs
#define VFP_D_READ(idx) ([&]() { \
    double value; \
    std::memcpy(&value, &context_.vfp_regs[(idx) * 2], sizeof(value)); \
    return value; \
}())
#define VFP_D_WRITE(idx, val) do { \
    double vfp_d_tmp_ = (val); \
    std::memcpy(&context_.vfp_regs[(idx) * 2], &vfp_d_tmp_, sizeof(vfp_d_tmp_)); \
} while(0)

// VFP Register Transfer: VMOV ARM to single VFP
handle_VmovArmToS:
    CHECK_COND();
    VFP_S_WRITE_U32(inst->vfp.sd, state_.regs[inst->vfp.rt]);
    ADVANCE_AND_DISPATCH();

handle_VmovSToArm:
    CHECK_COND();
    state_.regs[inst->vfp.rt] = VFP_S_READ_U32(inst->vfp.sd);
    ADVANCE_AND_DISPATCH();

handle_VmovArmToD:
    CHECK_COND();
    context_.vfp_regs[inst->vfp.sd * 2] = state_.regs[inst->vfp.rt];
    context_.vfp_regs[inst->vfp.sd * 2 + 1] = state_.regs[inst->vfp.rt2];
    ADVANCE_AND_DISPATCH();

handle_VmovDToArm:
    CHECK_COND();
    state_.regs[inst->vfp.rt] = context_.vfp_regs[inst->vfp.sd * 2];
    state_.regs[inst->vfp.rt2] = context_.vfp_regs[inst->vfp.sd * 2 + 1];
    ADVANCE_AND_DISPATCH();

handle_Vmrs:
    CHECK_COND();
    if (inst->vfp.rt == 15) {
        // Move FPSCR flags to CPSR (APSR_nzcv); SetPacked masks to bits 31-28
        state_.lazy_flags.SetPacked(context_.fpscr);
    } else {
        state_.regs[inst->vfp.rt] = context_.fpscr;
    }
    ADVANCE_AND_DISPATCH();

handle_Vmsr:
    CHECK_COND();
    context_.fpscr = state_.regs[inst->vfp.rt];
    ADVANCE_AND_DISPATCH();

// The switch dispatcher always calls the independent bit-level reference.
// Arithmetic rejection occurs before any FPSCR or destination modification.
#define SCALAR_VFP(op, type)                                      \
handle_##op:                                                      \
    CHECK_COND();                                                 \
    if constexpr (Threaded) {                                     \
        if (TryScalarVfp<Opcode::op, type>(context_, *inst, host_nearest)) \
            goto vfp_scalar_done;                                 \
    }                                                             \
    goto vfp_fallback

SCALAR_VFP(VaddS, float);
SCALAR_VFP(VsubS, float);
SCALAR_VFP(VmulS, float);
SCALAR_VFP(VmlaS, float);
SCALAR_VFP(VmlsS, float);
SCALAR_VFP(VcmpS, float);
SCALAR_VFP(VcmpzS, float);
SCALAR_VFP(VaddD, double);
SCALAR_VFP(VsubD, double);
SCALAR_VFP(VmulD, double);
SCALAR_VFP(VmlaD, double);
SCALAR_VFP(VmlsD, double);
SCALAR_VFP(VcmpD, double);
SCALAR_VFP(VcmpzD, double);
#undef SCALAR_VFP

// VMOV is a raw bit transfer, even for NaNs. Only short vectors need
// register-bank iteration. ARM/core transfers never use the vector length.
handle_VmovS:
    CHECK_COND();
    if constexpr (!Threaded)
        goto vfp_fallback;
    if (context_.fpscr & FPSCR_LENGTH_MASK)
        goto vfp_fallback;
    VFP_S_WRITE_U32(inst->vfp.sd, VFP_S_READ_U32(inst->vfp.sm));
    goto vfp_scalar_done;

handle_VmovD: {
    CHECK_COND();
    if constexpr (!Threaded)
        goto vfp_fallback;
    if (context_.fpscr & FPSCR_LENGTH_MASK)
        goto vfp_fallback;
    const u32 lo = context_.vfp_regs[inst->vfp.sm * 2];
    const u32 hi = context_.vfp_regs[inst->vfp.sm * 2 + 1];
    context_.vfp_regs[inst->vfp.sd * 2] = lo;
    context_.vfp_regs[inst->vfp.sd * 2 + 1] = hi;
    goto vfp_scalar_done;
}

vfp_fallback:
    ExecuteVfpFallback(context_, *inst);
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    ++fusion_stats_.vfp_fallback_executed;
#endif
    ADVANCE_AND_DISPATCH();

vfp_scalar_done:
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    ++fusion_stats_.vfp_fast_executed;
#endif
    ADVANCE_AND_DISPATCH();

handle_VdivS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, VFP_S_READ(inst->vfp.sn) / VFP_S_READ(inst->vfp.sm));
    ADVANCE_AND_DISPATCH();

handle_VnmlaS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, -VFP_S_READ(inst->vfp.sd) -
        RoundedProduct(VFP_S_READ(inst->vfp.sn), VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnmlsS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, -VFP_S_READ(inst->vfp.sd) +
        RoundedProduct(VFP_S_READ(inst->vfp.sn), VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnmulS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, -(VFP_S_READ(inst->vfp.sn) * VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VabsS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, std::fabs(VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnegS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, -VFP_S_READ(inst->vfp.sm));
    ADVANCE_AND_DISPATCH();

handle_VsqrtS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, std::sqrt(VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

// Expanded constant precomputed at decode into vimm.lo
handle_VmovImmS:
    CHECK_COND();
    VFP_S_WRITE_U32(inst->vimm.sd, inst->vimm.lo);
    ADVANCE_AND_DISPATCH();

handle_VdivD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, VFP_D_READ(inst->vfp.sn) / VFP_D_READ(inst->vfp.sm));
    ADVANCE_AND_DISPATCH();

handle_VnmlaD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, -VFP_D_READ(inst->vfp.sd) -
        RoundedProduct(VFP_D_READ(inst->vfp.sn), VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnmlsD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, -VFP_D_READ(inst->vfp.sd) +
        RoundedProduct(VFP_D_READ(inst->vfp.sn), VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnmulD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, -(VFP_D_READ(inst->vfp.sn) * VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VabsD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, std::fabs(VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VnegD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, -VFP_D_READ(inst->vfp.sm));
    ADVANCE_AND_DISPATCH();

handle_VsqrtD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, std::sqrt(VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

// Expanded constant precomputed at decode into vimm.lo/hi
handle_VmovImmD:
    CHECK_COND();
    context_.vfp_regs[inst->vimm.sd * 2] = inst->vimm.lo;
    context_.vfp_regs[inst->vimm.sd * 2 + 1] = inst->vimm.hi;
    ADVANCE_AND_DISPATCH();

handle_VcvtSToInt:
    CHECK_COND();
    {
        float val = VFP_S_READ(inst->vfp.sm);
        // VCVT truncates towards zero; the cast does that directly. Out-of-range/NaN
        // values rely on ARM64 fcvtzs/fcvtzu saturation, matching VFP semantics.
        s32 result;
        if (inst->vfp.flags & 1) {
            // Unsigned
            result = static_cast<s32>(static_cast<u32>(val));
        } else {
            // Signed
            result = static_cast<s32>(val);
        }
        VFP_S_WRITE_U32(inst->vfp.sd, static_cast<u32>(result));
    }
    ADVANCE_AND_DISPATCH();

handle_VcvtIntToS:
    CHECK_COND();
    {
        u32 bits = VFP_S_READ_U32(inst->vfp.sm);
        float result;
        if (inst->vfp.flags & 1) {
            // Unsigned
            result = static_cast<float>(bits);
        } else {
            // Signed
            result = static_cast<float>(static_cast<s32>(bits));
        }
        VFP_S_WRITE(inst->vfp.sd, result);
    }
    ADVANCE_AND_DISPATCH();

handle_VcvtDToS:
    CHECK_COND();
    VFP_S_WRITE(inst->vfp.sd, static_cast<float>(VFP_D_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VcvtSToD:
    CHECK_COND();
    VFP_D_WRITE(inst->vfp.sd, static_cast<double>(VFP_S_READ(inst->vfp.sm)));
    ADVANCE_AND_DISPATCH();

handle_VcvtDToInt:
    CHECK_COND();
    {
        double val = VFP_D_READ(inst->vfp.sm);
        // VCVT truncates towards zero; the cast does that directly. Out-of-range/NaN
        // values rely on ARM64 fcvtzs/fcvtzu saturation, matching VFP semantics.
        s32 result;
        if (inst->vfp.flags & 1) {
            // Unsigned
            result = static_cast<s32>(static_cast<u32>(val));
        } else {
            // Signed
            result = static_cast<s32>(val);
        }
        VFP_S_WRITE_U32(inst->vfp.sd, static_cast<u32>(result));
    }
    ADVANCE_AND_DISPATCH();

handle_VcvtIntToD:
    CHECK_COND();
    {
        u32 bits = VFP_S_READ_U32(inst->vfp.sm);
        double result;
        if (inst->vfp.flags & 1) {
            // Unsigned
            result = static_cast<double>(bits);
        } else {
            // Signed
            result = static_cast<double>(static_cast<s32>(bits));
        }
        VFP_D_WRITE(inst->vfp.sd, result);
    }
    ADVANCE_AND_DISPATCH();

handle_VldrS:
    CHECK_COND();
    {
        u32 addr = state_.regs[inst->vfp.rn] + inst->vfp.offset;
        VFP_S_WRITE_U32(inst->vfp.sd, MemRead32(addr));
    }
    ADVANCE_AND_DISPATCH();

handle_VstrS:
    CHECK_COND();
    {
        u32 addr = state_.regs[inst->vfp.rn] + inst->vfp.offset;
        MemWrite32(addr, VFP_S_READ_U32(inst->vfp.sd));
    }
    ADVANCE_AND_DISPATCH();

// Eight-byte alignment guarantees a mapped double fits in this RAM page.
// Preserve the two ordered word accesses on MMIO and split-page transfers.
handle_VldrD: {
    CHECK_COND();
    const u32 addr = state_.regs[inst->vfp.rn] + inst->vfp.offset;
    auto* dst = &context_.vfp_regs[inst->vfp.sd * 2];
    if constexpr (Threaded) {
        const u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (page && !(addr & 7)) {
            std::memcpy(dst, page + (addr & FASTINTERP_PAGE_MASK), sizeof(u64));
            ADVANCE_AND_DISPATCH();
        }
    }
    dst[0] = MemRead32(addr);
    dst[1] = MemRead32(addr + 4);
    ADVANCE_AND_DISPATCH();
}

handle_VstrD: {
    CHECK_COND();
    const u32 addr = state_.regs[inst->vfp.rn] + inst->vfp.offset;
    const auto* src = &context_.vfp_regs[inst->vfp.sd * 2];
    if constexpr (Threaded) {
        u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (page && !(addr & 7)) {
            std::memcpy(page + (addr & FASTINTERP_PAGE_MASK), src, sizeof(u64));
            ObserveStore(page);
            ADVANCE_AND_DISPATCH();
        }
    }
    MemWrite32(addr, src[0]);
    MemWrite32(addr + 4, src[1]);
    ADVANCE_AND_DISPATCH();
}

// vfp.sd = first Sd register, vfp.sn = count, vfp.rn = base register
// vfp.flags: bit 0 = writeback, bit 1 = DB mode
handle_VldmS:
    CHECK_COND();
    {
        u32 count = inst->vfp.sn;
        u32 first_reg = inst->vfp.sd;
        bool writeback = inst->vfp.flags & 1;
        bool decrement = inst->vfp.flags & 2;
        u32 base = state_.regs[inst->vfp.rn];
        u32 addr = decrement ? (base - count * 4) : base;

        for (u32 i = 0; i < count; i++) {
            VFP_S_WRITE_U32(first_reg + i, MemRead32(addr));
            addr += 4;
        }

        if (writeback) {
            state_.regs[inst->vfp.rn] = decrement ? (base - count * 4) : (base + count * 4);
        }
    }
    ADVANCE_AND_DISPATCH();

handle_VstmS:
    CHECK_COND();
    {
        u32 count = inst->vfp.sn;
        u32 first_reg = inst->vfp.sd;
        bool writeback = inst->vfp.flags & 1;
        bool decrement = inst->vfp.flags & 2;
        u32 base = state_.regs[inst->vfp.rn];
        u32 addr = decrement ? (base - count * 4) : base;

        for (u32 i = 0; i < count; i++) {
            MemWrite32(addr, VFP_S_READ_U32(first_reg + i));
            addr += 4;
        }

        if (writeback) {
            state_.regs[inst->vfp.rn] = decrement ? (base - count * 4) : (base + count * 4);
        }
    }
    ADVANCE_AND_DISPATCH();

handle_VldmD:
    CHECK_COND();
    {
        u32 count = inst->vfp.sn;
        u32 first_reg = inst->vfp.sd;
        bool writeback = inst->vfp.flags & 1;
        bool decrement = inst->vfp.flags & 2;
        u32 base = state_.regs[inst->vfp.rn];
        u32 addr = decrement ? (base - count * 8) : base;

        for (u32 i = 0; i < count; i++) {
            context_.vfp_regs[(first_reg + i) * 2] = MemRead32(addr);
            context_.vfp_regs[(first_reg + i) * 2 + 1] = MemRead32(addr + 4);
            addr += 8;
        }

        if (writeback) {
            state_.regs[inst->vfp.rn] = decrement ? (base - count * 8) : (base + count * 8);
        }
    }
    ADVANCE_AND_DISPATCH();

handle_VstmD:
    CHECK_COND();
    {
        u32 count = inst->vfp.sn;
        u32 first_reg = inst->vfp.sd;
        bool writeback = inst->vfp.flags & 1;
        bool decrement = inst->vfp.flags & 2;
        u32 base = state_.regs[inst->vfp.rn];
        u32 addr = decrement ? (base - count * 8) : base;

        for (u32 i = 0; i < count; i++) {
            MemWrite32(addr, context_.vfp_regs[(first_reg + i) * 2]);
            MemWrite32(addr + 4, context_.vfp_regs[(first_reg + i) * 2 + 1]);
            addr += 8;
        }

        if (writeback) {
            state_.regs[inst->vfp.rn] = decrement ? (base - count * 8) : (base + count * 8);
        }
    }
    ADVANCE_AND_DISPATCH();

#undef VFP_S_READ
#undef VFP_S_WRITE
#undef VFP_S_READ_U32
#undef VFP_S_WRITE_U32
#undef VFP_D_READ
#undef VFP_D_WRITE
