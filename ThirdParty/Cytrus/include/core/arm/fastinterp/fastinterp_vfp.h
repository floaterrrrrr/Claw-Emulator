// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

#include <bit>
#include <utility>
#include "core/arm/fastinterp/fastinterp_types.h"
#include "core/arm/skyeye_common/vfp/asm_vfp.h"

namespace Core::FastInterp {
namespace VfpDetail {

// The switch oracle and exceptional threaded operations must be independent of
// host rounding, denormal controls, NaN selection and multiply-add contraction.
// Retain a guard bit, a round bit and the OR of all bits below them.
inline u64 ShiftRightSticky(u64 value, int shift) {
    if (shift == 0)
        return value;
    if (shift >= 64)
        return value != 0;
    return (value >> shift) | ((value << (64 - shift)) != 0);
}

template <typename UInt>
struct Format {
    static constexpr bool single = sizeof(UInt) == 4;
    static constexpr int fraction = single ? 23 : 52;
    static constexpr int bias = single ? 127 : 1023;
    static constexpr UInt sign = UInt{1} << (single ? 31 : 63);
    static constexpr UInt unit = UInt{1} << fraction;
    static constexpr UInt infinity = sign - unit;
    static constexpr UInt quiet = unit >> 1;
    static constexpr UInt default_nan = infinity | quiet;

    static UInt Magnitude(UInt x) {
        return x & ~sign;
    }

    static bool Signaling(UInt x) {
        return Magnitude(x) > infinity && !(x & quiet);
    }

    static UInt Input(UInt x, u32& fpscr) {
        if ((fpscr & FPSCR_FLUSH_TO_ZERO) && Magnitude(x) && Magnitude(x) < unit) {
            fpscr |= FPSCR_IDC;
            return 0; // ARM11 VFPv2 flushes to positive zero.
        }
        return x;
    }

    static UInt PropagateNaN(UInt x, UInt y, u32& fpscr) {
        if (Signaling(x) || Signaling(y))
            fpscr |= FPSCR_IOC;
        if (fpscr & FPSCR_DEFAULT_NAN)
            return default_nan;
        // First signaling NaN takes priority, then the first quiet NaN.
        const bool use_x = Signaling(x) || (!Signaling(y) && Magnitude(x) > infinity);
        return (use_x ? x : y) | quiet;
    }

    struct Finite {
        u64 mantissa;
        int exponent;
    };

    // Only called for finite, nonzero values. Normalize subnormals too.
    static Finite Unpack(UInt x) {
        const int exp = static_cast<int>(Magnitude(x) >> fraction);
        const u64 bits = x & (unit - 1);
        if (exp)
            return {unit | bits, exp - bias};
        const int shift = fraction - (63 - std::countl_zero(bits));
        return {bits << shift, 1 - bias - shift};
    }

    static UInt Round(UInt polarity, u64 bits, int exp, u32& fpscr) {
        // Align the hidden bit after addition, cancellation or multiplication.
        const int shift = (63 - std::countl_zero(bits)) - (fraction + 3);
        bits = shift > 0 ? ShiftRightSticky(bits, shift) : bits << -shift;
        exp += shift;
        const bool tiny = exp < 1 - bias;
        if (tiny) {
            if (fpscr & FPSCR_FLUSH_TO_ZERO) {
                fpscr |= FPSCR_UFC;
                return 0;
            }
            bits = ShiftRightSticky(bits, 1 - bias - exp);
            exp = 1 - bias;
        }

        const u32 mode = fpscr & FPSCR_RMODE_MASK;
        const bool nearest = mode == FPSCR_ROUND_NEAREST;
        const bool away = mode == (polarity ? FPSCR_ROUND_MINUSINF : FPSCR_ROUND_PLUSINF);
        const u64 tail = bits & 7;
        bits >>= 3;
        if (tail) {
            fpscr |= FPSCR_IXC;
            if (tiny)
                fpscr |= FPSCR_UFC;
            if (away || (nearest && (tail > 4 || (tail == 4 && (bits & 1)))))
                ++bits;
        }
        if (bits == 2 * unit) {
            bits >>= 1;
            ++exp;
        }
        if (exp > bias) {
            fpscr |= FPSCR_OFC | FPSCR_IXC;
            return polarity | (nearest || away ? infinity : infinity - 1);
        }
        // The hidden bit adds one to the exponent field for normal numbers.
        const UInt encoded = static_cast<UInt>(exp + bias - 1) << fraction;
        return polarity | (encoded + static_cast<UInt>(bits));
    }

    static UInt Add(UInt x, UInt y, bool subtract, u32& fpscr) {
        x = Input(x, fpscr);
        y = Input(y, fpscr);
        if (Magnitude(x) > infinity || Magnitude(y) > infinity)
            return PropagateNaN(x, y, fpscr);
        if (subtract)
            y ^= sign;
        if (Magnitude(x) < Magnitude(y))
            std::swap(x, y);
        const bool opposite = ((x ^ y) & sign) != 0;
        if (opposite && Magnitude(x) == Magnitude(y)) {
            if (Magnitude(x) == infinity) {
                fpscr |= FPSCR_IOC;
                return default_nan;
            }
            return (fpscr & FPSCR_RMODE_MASK) == FPSCR_ROUND_MINUSINF ? sign : 0;
        }
        if (Magnitude(x) == infinity || Magnitude(y) == 0)
            return x;
        const Finite a = Unpack(x);
        const Finite b = Unpack(y);
        const u64 lhs = a.mantissa << 3;
        const u64 rhs = ShiftRightSticky(b.mantissa << 3, a.exponent - b.exponent);
        return Round(x & sign, opposite ? lhs - rhs : lhs + rhs, a.exponent, fpscr);
    }

    static UInt Multiply(UInt x, UInt y, u32& fpscr) {
        x = Input(x, fpscr);
        y = Input(y, fpscr);
        if (Magnitude(x) > infinity || Magnitude(y) > infinity)
            return PropagateNaN(x, y, fpscr);
        const UInt polarity = (x ^ y) & sign;
        if (Magnitude(x) == infinity || Magnitude(y) == infinity) {
            if (!Magnitude(x) || !Magnitude(y)) {
                fpscr |= FPSCR_IOC;
                return default_nan;
            }
            return polarity | infinity;
        }
        if (!Magnitude(x) || !Magnitude(y))
            return polarity;
        const Finite a = Unpack(x);
        const Finite b = Unpack(y);
        u64 bits;
        if constexpr (single) {
            bits = ShiftRightSticky(a.mantissa * b.mantissa, fraction - 3);
        } else {
            // 53 x 53 bits. The two cross products and carry fit in 54 bits.
            const u64 al = static_cast<u32>(a.mantissa), ah = a.mantissa >> 32;
            const u64 bl = static_cast<u32>(b.mantissa), bh = b.mantissa >> 32;
            const u64 low = al * bl;
            const u64 middle = al * bh + ah * bl + (low >> 32);
            const u64 high = ah * bh + (middle >> 32);
            const u64 bottom = (middle << 32) | static_cast<u32>(low);
            bits = (high << (64 - (fraction - 3))) | ShiftRightSticky(bottom, fraction - 3);
        }
        return Round(polarity, bits, a.exponent + b.exponent, fpscr);
    }

    static void Compare(UInt x, UInt y, bool signal_quiet, u32& fpscr) {
        x = Input(x, fpscr);
        y = Input(y, fpscr);
        fpscr &= ~(FPSCR_NFLAG | FPSCR_ZFLAG | FPSCR_CFLAG | FPSCR_VFLAG);
        if (Magnitude(x) > infinity || Magnitude(y) > infinity) {
            fpscr |= FPSCR_CFLAG | FPSCR_VFLAG;
            if (signal_quiet || Signaling(x) || Signaling(y))
                fpscr |= FPSCR_IOC;
        } else if (x == y || Magnitude(x | y) == 0) {
            fpscr |= FPSCR_ZFLAG | FPSCR_CFLAG;
        } else {
            const bool different_sign = ((x ^ y) & sign) != 0;
            const bool less = different_sign ? (x & sign) != 0 : ((x & sign) ? x > y : x < y);
            fpscr |= less ? FPSCR_NFLAG : FPSCR_CFLAG;
        }
    }

    static void Execute(InterpreterState& state, const DecodedInst& inst) {
        auto read = [&](u32 reg) -> UInt {
            if constexpr (single)
                return state.vfp_regs[reg];
            else
                return state.vfp_regs[2 * reg] | (u64{state.vfp_regs[2 * reg + 1]} << 32);
        };
        u32& fpscr = state.fpscr;
        u32 d = inst.vfp.sd, n = inst.vfp.sn, m = inst.vfp.sm;
        const Opcode op = inst.opcode;
        const bool zero = op == Opcode::VcmpzS || op == Opcode::VcmpzD;
        if (zero || op == Opcode::VcmpS || op == Opcode::VcmpD) {
            Compare(read(d), zero ? 0 : read(m), inst.vfp.flags & 1, fpscr);
            return;
        }

        // VFPv2 short vectors wrap within S banks of eight or D banks of four.
        // Bank zero selects scalar execution for Dst and broadcasts operand M.
        constexpr u32 bank_size = single ? 8 : 4;
        constexpr u32 mask = bank_size - 1;
        const u32 stride = (fpscr & FPSCR_STRIDE_MASK) == FPSCR_STRIDE_MASK ? 2 : 1;
        const auto advance = [=](u32 r) { return (r & ~mask) | ((r + stride) & mask); };
        const u32 len = d < bank_size ? 0 : (fpscr & FPSCR_LENGTH_MASK) >> FPSCR_LENGTH_BIT;
        for (u32 lane = 0; lane <= len; ++lane) {
            UInt result;
            switch (op) {
            case Opcode::VmovS:
            case Opcode::VmovD:
                result = read(m); // Raw transfer, including signaling NaNs.
                break;
            case Opcode::VaddS:
            case Opcode::VaddD:
            case Opcode::VsubS:
            case Opcode::VsubD:
                result = Add(read(n), read(m), op == Opcode::VsubS || op == Opcode::VsubD, fpscr);
                break;
            case Opcode::VmulS:
            case Opcode::VmulD:
            case Opcode::VmlaS:
            case Opcode::VmlaD:
            case Opcode::VmlsS:
            case Opcode::VmlsD:
                // ARM11 rounds the product before accumulating it. VMLS
                // negates that product (even a NaN) before FP addition.
                result = Multiply(read(n), read(m), fpscr);
                if (op == Opcode::VmlsS || op == Opcode::VmlsD)
                    result ^= sign;
                if (op != Opcode::VmulS && op != Opcode::VmulD)
                    result = Add(read(d), result, false, fpscr);
                break;
            default:
                return;
            }
            if constexpr (single) {
                state.vfp_regs[d] = result;
            } else {
                state.vfp_regs[2 * d] = static_cast<u32>(result);
                state.vfp_regs[2 * d + 1] = static_cast<u32>(result >> 32);
            }
            d = advance(d);
            n = advance(n);
            if (m >= bank_size)
                m = advance(m);
        }
    }
};
} // namespace VfpDetail

inline void ExecuteVfpFallback(InterpreterState& state, const DecodedInst& inst) {
    switch (inst.opcode) {
    case Opcode::VaddS:
    case Opcode::VsubS:
    case Opcode::VmulS:
    case Opcode::VmlaS:
    case Opcode::VmlsS:
    case Opcode::VcmpS:
    case Opcode::VcmpzS:
    case Opcode::VmovS:
        VfpDetail::Format<u32>::Execute(state, inst);
        break;
    default:
        VfpDetail::Format<u64>::Execute(state, inst);
        break;
    }
}
} // namespace Core::FastInterp
