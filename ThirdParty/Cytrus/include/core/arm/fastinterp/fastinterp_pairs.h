// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include "core/arm/fastinterp/fastinterp_types.h"

namespace Core::FastInterp {

// Called only for consecutive descriptors on the same guest code page. Keep
// the second intact so the first can fall back to a single transfer at runtime.
inline bool TryPairMemory(DecodedInst& first, const DecodedInst& second, FusionStats& stats) {
    if (first.opcode != second.opcode || first.cond != 0xE || second.cond != 0xE ||
        first.rd == 15 || second.rd == 15)
        return false;

    bool load;
    u8 base;
    s32 offset, delta;
    switch (first.opcode) {
    case Opcode::LdrImm:
    case Opcode::StrImm:
        // Only the plain immediate opcodes have no indexing or writeback.
        if (first.ls.rn != second.ls.rn)
            return false;
        load = first.opcode == Opcode::LdrImm;
        base = first.ls.rn;
        offset = first.ls.offset;
        delta = second.ls.offset - offset;
        break;
    case Opcode::ThumbLdrImm5:
    case Opcode::ThumbStrImm5:
        if (first.dp.rn != second.dp.rn)
            return false;
        [[fallthrough]];
    case Opcode::ThumbLdrSp:
    case Opcode::ThumbStrSp:
        load = first.opcode == Opcode::ThumbLdrImm5 || first.opcode == Opcode::ThumbLdrSp;
        base = first.opcode == Opcode::ThumbLdrSp || first.opcode == Opcode::ThumbStrSp
                   ? 13
                   : first.dp.rn;
        offset = static_cast<s32>(first.dp.imm);
        delta = static_cast<s32>(second.dp.imm) - offset;
        break;
    default:
        return false;
    }
    ++stats.fusions_attempted;
    if (base == 15 || (load && first.rd == base) || (delta != 4 && delta != -4))
        return false;

    // Normalize Thumb's pre-scaled operands for the same LdrImm/StrImm
    // fallback as ARM. Each descriptor keeps its own size and tick cost.
    first.opcode = load ? Opcode::FusedLdrPair : Opcode::FusedStrPair;
    first.ls.rn = base;
    first.ls.offset = offset;
    first.ls.flags = delta > 0; // Second word is above/below the first.
    return true;
}

} // namespace Core::FastInterp
