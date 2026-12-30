// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Every flag/branch group ends the block. Even fallthrough can chain
// directly without dispatching Bcc or the synthetic EndBlock.
handle_FusedAddCmpBcc:
    // ADD, then CMP of the new Rd (Rm may alias Rd).
    state_.regs[inst->rd] = state_.regs[inst->fused.rn] + inst->fused.imm;

handle_FusedSubsBcc:
handle_FusedCmpBcc:
handle_FusedAddsBcc:
handle_FusedCmnBcc: {
    const auto& f = inst->fused;
    const u32 a = state_.regs[inst->opcode == Opcode::FusedAddCmpBcc ? inst->rd : f.rn];
    const u32 b = f.rm == 0xFF ? f.imm : state_.regs[f.rm];
    const bool add = inst->opcode == Opcode::FusedAddsBcc || inst->opcode == Opcode::FusedCmnBcc;
    u32 result, nzcv;
#ifdef __aarch64__
    if (add) {
        ARM64_ADDS(result, a, b, nzcv);
    } else {
        ARM64_SUBS(result, a, b, nzcv);
    }
#else
    result = add ? a + b : a - b;
    const u32 carry = add ? result < a : a >= b;
    const u32 overflow = ((a ^ result) & (add ? b ^ result : a ^ b)) >> 31;
    nzcv = (result & 0x80000000u) | (static_cast<u32>(result == 0) << 30) |
           (carry << 29) | (overflow << 28);
#endif
    if (inst->opcode == Opcode::FusedSubsBcc || inst->opcode == Opcode::FusedAddsBcc)
        state_.regs[inst->rd] = result;
    state_.lazy_flags.SetPacked(nzcv);
    goto fused_branch;
}

handle_FusedTstBcc:
handle_FusedTeqBcc: {
    const auto& f = inst->fused;
    const u32 a = state_.regs[f.rn];
    const u32 b = f.rm >= 0xFE ? f.imm : state_.regs[f.rm];
    const u32 result = inst->opcode == Opcode::FusedTstBcc ? a & b : a ^ b;
    // Materialize the previous V, and C unless a rotated ARM immediate
    // provided the shifter carry. Thumb register tests preserve both.
    u32 cv = state_.lazy_flags.GetPacked() & 0x30000000u;
    if (f.rm == 0xFE)
        cv = (cv & 0x10000000u) | ((b >> 2) & 0x20000000u);
    state_.lazy_flags.SetPacked((result & 0x80000000u) |
                                (static_cast<u32>(result == 0) << 30) | cv);
    goto fused_branch;
}

fused_branch:
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    ++fusion_stats_.branch_pairs_executed;
#endif
    executed += inst->ticks;
    SET_PC(CondPassed(inst->fused.branch_cond, state_.lazy_flags.nzcv)
               ? inst->fused.branch_target : GET_PC() + inst->inst_size);
    goto chain;

// The hot countdown rewrite requires Rd == Rn. Each iteration still
// consumes the original pair's combined guest cost, even for a short slice.
handle_UnrolledSubsLoop: {
    const u32 limit = static_cast<u32>(std::min<u64>(16, (ticks_remaining - executed) / inst->ticks));
    const u32 imm = inst->fused.imm;
    u32 value = state_.regs[inst->rd];
    u32 iterations = 0;
    if (imm == 1) {
        iterations = value && value < limit ? value : limit;
        value -= iterations;
    } else {
        do {
            value -= imm;
            ++iterations;
        } while (value && iterations < limit);
    }
    state_.regs[inst->rd] = value;
    state_.lazy_flags.op = FlagOp::Sub;
    state_.lazy_flags.result = value;
    state_.lazy_flags.operand1 = value + imm;
    state_.lazy_flags.operand2 = imm;
    executed += iterations * inst->ticks;
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    fusion_stats_.branch_pairs_executed += iterations;
#endif
    if (!value)
        SET_PC(GET_PC() + inst->inst_size);
    goto chain;
}

handle_UnrolledCmpLoop: {
    // A spin loop has no writeback. Poll the chain boundary each time.
    const u32 a = state_.regs[inst->fused.rn];
    const u32 b = state_.regs[inst->fused.rm];
    state_.lazy_flags.op = FlagOp::Cmp;
    state_.lazy_flags.result = a - b;
    state_.lazy_flags.operand1 = a;
    state_.lazy_flags.operand2 = b;
    executed += inst->ticks;
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    ++fusion_stats_.branch_pairs_executed;
#endif
    if (a == b)
        SET_PC(GET_PC() + inst->inst_size);
    goto chain;
}
