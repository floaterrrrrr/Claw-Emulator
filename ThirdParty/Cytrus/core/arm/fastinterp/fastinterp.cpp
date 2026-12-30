// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cfenv>
#include <cmath>
#include <cstring>
#include <type_traits>
#if defined(__SSE2__)
#include <xmmintrin.h>
#endif

#include "common/atomic_ops.h"
#include "common/logging/log.h"
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/arm/fastinterp/fastinterp.h"
#include "core/arm/fastinterp/fastinterp_vfp.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"

// ARM11 VFP rounds every product before accumulating it, and the fast path below
// depends on exact rounding errors. Clang may otherwise fuse a*b+c into one
// FMADD on ARM64. These apply to the whole file and survive inlining and LTO.
#ifdef __FAST_MATH__
#error "The ARM11 interpreter requires precise floating-point semantics"
#endif
#ifdef __clang__
#pragma clang fp contract(off)
#pragma clang fp reassociate(off)
#endif

namespace Core::FastInterp {

// Never-null page table. When no page table is set, page_pointers points at
// this zero-initialized array (8MB of BSS nullptrs, zero-fill-on-demand, touched
// only if the guest runs without a page table), so the MEM_* fast paths and the
// unmapped-PC check never need a null test on the array itself.
static u8* empty_page_table[1 << (32 - FASTINTERP_PAGE_BITS)];

// Included inside the namespace: the macros reference LazyFlags and CondPassed.
#ifdef __aarch64__
#include "core/arm/fastinterp/fastinterp_arm64.inc"
#endif

ARM_FastInterp::ARM_FastInterp(Core::System& system, Memory::MemorySystem& memory, u32 id,
                               std::shared_ptr<Core::Timing::Timer> timer)
    : ARM_Interface(id, timer), memory_(memory),
      svc_context_(std::make_unique<Kernel::SVCContext>(system)) {
    LOG_INFO(Core_ARM11, "FastInterp ARM interpreter created for core {}", id);
    context_.regs.fill(0);
    context_.vfp_regs.fill(0);
    context_.cpsr_other = 0x10; // User mode
    context_.fpscr = 0;
    context_.fpexc = 0;
    context_.thumb_mode = false;
    context_.page_pointers = empty_page_table; // Never null
}

ARM_FastInterp::~ARM_FastInterp() = default;

// Log each unique unhandled encoding once: a bad decode in a loop would
// otherwise flood the log on every block entry.
void ARM_FastInterp::LogUnhandledInstruction(u32 pc) {
    static std::array<u32, 64> seen{};
    static u32 seen_count = 0;
    const u32 raw = context_.thumb_mode ? ReadMemory16(pc) : ReadMemory32(pc);
    const u32 key = (raw & 0x0FF000F0) | (context_.thumb_mode ? 0x80000000u : 0);
    for (u32 i = 0; i < seen_count; i++) {
        if (seen[i] == key) {
            return;
        }
    }
    if (seen_count >= seen.size()) {
        return;
    }
    seen[seen_count++] = key;
    LOG_ERROR(Core_ARM11, "Unhandled instruction at PC {:08X}: raw={:08X}, thumb={}, cpsr={:08X}",
              pc, raw, context_.thumb_mode, GetCPSR());
}

namespace {
// Host arithmetic must round to nearest without flushing subnormals. The fast
// path never changes this mode. It derives the guest's round-toward-zero result
// in software, so HLE and memory callbacks always see the host's own mode.
inline bool HostRoundsToNearest() {
#if defined(__aarch64__)
    constexpr u32 traps = FPSCR_IDE | FPSCR_IXE | FPSCR_UFE | FPSCR_OFE | FPSCR_DZE | FPSCR_IOE;
    u64 fpcr;
    asm volatile("mrs %0, fpcr" : "=r"(fpcr));
    return !(fpcr & (FPSCR_RMODE_MASK | FPSCR_FLUSH_TO_ZERO | traps));
#elif defined(__SSE2__)
    constexpr u32 masks = 0x1F80; // All six host exceptions masked.
    constexpr u32 flush = 0x8040; // Flush to zero, denormals are zero.
    return (_mm_getcsr() & (masks | _MM_ROUND_MASK | flush)) == masks;
#else
    return std::fegetround() == FE_TONEAREST;
#endif
}

// A guest VMSR in the same block can change eligibility, so test every time.
template <bool Compare>
inline bool ScalarMode(u32 fpscr) {
    constexpr u32 traps = FPSCR_IDE | FPSCR_IXE | FPSCR_UFE | FPSCR_OFE | FPSCR_DZE | FPSCR_IOE;
    if (fpscr & (FPSCR_LENGTH_MASK | traps))
        return false;
    const u32 rounding = fpscr & FPSCR_RMODE_MASK;
    // Comparison never rounds. Horizon starts every thread in ROUND_TOZERO.
    return Compare || rounding == FPSCR_ROUND_NEAREST || rounding == FPSCR_ROUND_TOZERO;
}

// A product that no compiler may fuse with a later addition. GCC contracts
// across statements and has no equivalent of the Clang pragma above.
template <typename Float>
inline Float RoundedProduct(Float a, Float b) {
#if defined(__GNUC__) && !defined(__clang__) && __GNUC__ >= 11
    return __builtin_assoc_barrier(a * b);
#elif defined(__clang__)
    return a * b;
#else
    volatile Float product = a * b;
    return product;
#endif
}

// Specialize at the dispatch label so normal scalar operations need no
// secondary opcode switch. Leave both destination and FPSCR untouched on
// rejection, including when a product or a final result is exceptional.
template <Opcode Op, typename Float>
inline bool TryScalarVfp(InterpreterState& state, const DecodedInst& inst, bool host_nearest) {
    using Bits = std::conditional_t<sizeof(Float) == 4, u32, u64>;
    using F = VfpDetail::Format<Bits>;
    constexpr bool compare = Op == Opcode::VcmpS || Op == Opcode::VcmpD ||
                             Op == Opcode::VcmpzS || Op == Opcode::VcmpzD;
    constexpr bool zero = Op == Opcode::VcmpzS || Op == Opcode::VcmpzD;
    constexpr bool mul = Op == Opcode::VmulS || Op == Opcode::VmulD;
    constexpr bool mac = Op == Opcode::VmlaS || Op == Opcode::VmlaD ||
                         Op == Opcode::VmlsS || Op == Opcode::VmlsD;
    constexpr bool subtract = Op == Opcode::VsubS || Op == Opcode::VsubD ||
                              Op == Opcode::VmlsS || Op == Opcode::VmlsD;
    if (!host_nearest || !ScalarMode<compare>(state.fpscr))
        return false;
    auto read = [&](u8 reg) {
        Bits bits;
        std::memcpy(&bits, &state.vfp_regs[reg * (sizeof(Bits) / 4)], sizeof(bits));
        return bits;
    };
    auto ordinary = [](Bits bits) {
        const Bits mag = F::Magnitude(bits);
        return mag == 0 || (mag >= F::unit && mag < F::infinity);
    };
    const Bits x = read(compare ? inst.vfp.sd : inst.vfp.sn);
    const Bits y = zero ? 0 : read(inst.vfp.sm);
    if (!ordinary(x) || !ordinary(y))
        return false;
    Float a = std::bit_cast<Float>(x);
    Float b = std::bit_cast<Float>(y);
    if constexpr (compare) {
        const u32 flags = a < b ? FPSCR_NFLAG : a == b ? FPSCR_ZFLAG | FPSCR_CFLAG : FPSCR_CFLAG;
        state.fpscr = (state.fpscr & 0x0FFFFFFFu) | flags;
        return true;
    }

    u32 fpscr = state.fpscr;
    const bool to_zero = (fpscr & FPSCR_RMODE_MASK) == FPSCR_ROUND_TOZERO;
    Float result;
    if constexpr (mul || mac) {
        result = RoundedProduct(a, b); // ARM11 VMLA/VMLS round twice.
        const Bits z = F::Magnitude(std::bit_cast<Bits>(result));
        if (F::Magnitude(x) && F::Magnitude(y)) {
            // Includes flushed-to-zero results and tiny values that rounded
            // up to the smallest normal. Software handles tininess exactly.
            if (z <= F::unit || z >= F::infinity)
                return false;
            if (to_zero || !(fpscr & FPSCR_IXC)) {
                // Compare the rounded product with the exact one in units of
                // the exact product's last bit. They differ by at most half an
                // ulp of the result, so the low 64 bits give the signed error.
                constexpr u64 hidden = u64{1} << F::fraction;
                const auto significand = [](Bits v) { return hidden | (v & (hidden - 1)); };
                const int discarded = F::fraction + F::bias + static_cast<int>(z >> F::fraction) -
                    static_cast<int>(F::Magnitude(x) >> F::fraction) -
                    static_cast<int>(F::Magnitude(y) >> F::fraction);
                const s64 excess = static_cast<s64>((significand(z) << discarded) -
                                                    significand(x) * significand(y));
                if (excess)
                    fpscr |= FPSCR_IXC;
                if (to_zero && excess > 0)
                    result = std::bit_cast<Float>(std::bit_cast<Bits>(result) - 1);
            }
        }
        if constexpr (mac) {
            const Bits acc = read(inst.vfp.sd);
            if (!ordinary(acc))
                return false;
            a = std::bit_cast<Float>(acc);
            b = result;
        }
    }
    if constexpr (!mul) {
        if constexpr (subtract)
            b = -b;
        result = a + b;
        const Bits z = F::Magnitude(std::bit_cast<Bits>(result));
        if (z >= F::infinity || (z <= F::unit && a != -b))
            return false;
        if (to_zero || !(fpscr & FPSCR_IXC)) {
            // FastTwoSum: subtracting the larger addend recovers the exact
            // rounding error of the sum. IXC is sticky.
            if (std::fabs(a) < std::fabs(b))
                std::swap(a, b);
            const Float error = b - (result - a);
            if (error != 0) {
                fpscr |= FPSCR_IXC;
                // Opposite signs mean that rounding moved away from zero.
                const Bits rounded = std::bit_cast<Bits>(result);
                if (to_zero && ((rounded ^ std::bit_cast<Bits>(error)) & F::sign))
                    result = std::bit_cast<Float>(rounded - 1);
            }
        }
    }
    state.fpscr = fpscr;
    std::memcpy(&state.vfp_regs[inst.vfp.sd * (sizeof(Float) / 4)], &result, sizeof(result));
    return true;
}

// Validate the exact bytes, including the second page of a straddling
// instruction. A different core, an alias, or a remap can bypass this CPU's
// own stores. A hash or an address tag alone cannot prove code identity.
template <bool Capture>
bool VisitCode(BasicBlock& block, u8* const* pages, CodeTracker& tracker) {
    u32 pc = block.start_pc;
    u32 remaining = block.end_pc - pc;
    if (!remaining || remaining > block.code.size())
        return false;
    u8* saved = block.code.data();
    while (remaining) {
        const u8* page = pages[pc >> FASTINTERP_PAGE_BITS];
        if (!page)
            return false;
        // Mark on a match too: a remap can move identical code to a new page.
        tracker.Mark(page);
        const u32 offset = pc & FASTINTERP_PAGE_MASK;
        const u32 n = std::min(remaining, FASTINTERP_PAGE_MASK + 1 - offset);
        if constexpr (Capture) {
            std::memcpy(saved, page + offset, n);
        } else if (std::memcmp(saved, page + offset, n) != 0) {
            return false;
        }
        remaining -= n;
        saved += n;
        pc += n;
    }
    block.code_epoch = tracker.Epoch();
    return true;
}

inline bool CanEnter(BasicBlock* block, u32 pc, bool thumb, u8* const* pages,
                     CodeTracker& tracker) {
    return block && block->inst_count && block->start_pc == pc && block->IsThumb() == thumb &&
           block->code_valid &&
           (block->code_epoch == tracker.Epoch() || VisitCode<false>(*block, pages, tracker));
}
} // namespace

void ARM_FastInterp::Run() {
    halted_ = false;
    // Events, DMA, cheats, state restores and the other core all run between
    // slices, and may have written code through any host pointer.
    code_tracker_.Advance();

    // Run until the timer slice is exhausted, flushing ticks per chain so the
    // downcount stays live. This mirrors Dynarmic (which flushes incrementally via its
    // AddTicks callback and stops on the live GetTicksRemaining) rather than DynCom's batched
    // "capture the budget once, flush at the end" model. The live downcount lets events that
    // are force-scheduled mid-slice (ForceExceptionCheck) stop execution promptly instead of
    // being overshot, keeping multi-threaded scheduling aligned with Dynarmic.
    while (!halted_ && !break_flag && timer->GetDowncount() > 0) {
        u32 pc = context_.PC();

        // PC in unmapped memory: consume the slice so other threads still run
        if (!context_.page_pointers[pc >> 12]) {
            static u32 unmapped_pc_count = 0;
            if (unmapped_pc_count++ < 5) {
                LOG_ERROR(Core_ARM11, "PC {:08X} in unmapped memory (thumb={}, lr={:08X})", pc,
                          context_.thumb_mode, context_.regs[14]);
            }
            timer->AddTicks(static_cast<u64>(std::max<s64>(timer->GetDowncount(), 0)));
            break;
        }

        bool cache_hit;
        BasicBlock* block = cache_.LookupOrAllocate(pc, cache_hit);
        if (!cache_hit || !CanEnter(block, pc, context_.thumb_mode, context_.page_pointers, code_tracker_)) {
            DecodeBlockInto(block, pc);
            block->code_valid = VisitCode<true>(*block, context_.page_pointers, code_tracker_);
        }

        const u64 ticks_remaining = timer->GetInstructionBudget();
        if (!ticks_remaining)
            break;
        // Finish an incomplete block without fused ops or dead flags crossing
        // the slice boundary. Do not replace its hot cached copy.
        BasicBlock tail;
        if (block->ticks > ticks_remaining) {
            DecodeBlockInto(&tail, pc, ticks_remaining);
            block = &tail;
        }
        u64 executed = ExecuteBlock(block, ticks_remaining);

        if (executed == 0 && !halted_ && context_.PC() == pc &&
            block->instructions[0].opcode == Opcode::Invalid) {
            // The block truly failed to execute: it decoded to an invalid
            // instruction, which exits without adding ticks.
            // Every other executed==0 return is the SVC handlers' deliberate
            // tick flush - and an SVC may context-switch to a thread whose PC
            // equals this block's start (threads sharing an IPC wrapper), so
            // the PC check alone is not sufficient: without the opcode guard
            // the recovery below would skip the new thread's first instruction.
            LogUnhandledInstruction(pc);
            // Advance PC past the invalid instruction to avoid infinite loop
            context_.SetPC(context_.PC() + block->instructions[0].inst_size);
            executed = 1;
        }

        // Flush this block's ticks to the timer immediately (Dynarmic-style incremental
        // accounting), keeping the downcount live for the loop condition above. SVC blocks
        // flush inside their handler and return executed==0, so they are not double-counted.
        if (executed > 0) {
            timer->AddTicks(executed);
        }
    }
}

void ARM_FastInterp::Step() {
    if (break_flag)
        return;
    // Never reuse or overwrite a cached block for the debugger. A one-tick
    // limit decodes one whole guest instruction, including Thumb-2 and any
    // zero-tick PC prefix. A zero dispatch budget disables all chaining.
    BasicBlock single;
    DecodeBlockInto(&single, context_.PC(), 1);
    const u64 executed = ExecuteBlock(&single, 0);
    if (executed) {
        timer->AddTicks(executed);
    } else if (single.instructions[0].opcode == Opcode::Invalid) {
        context_.SetPC(context_.PC() + single.instructions[0].inst_size);
        timer->AddTicks(1);
    }
}

#if defined(__clang__) || defined(__GNUC__)
#define FASTINTERP_HAS_LABELS 1
#else
#define FASTINTERP_HAS_LABELS 0
#endif

u64 ARM_FastInterp::ExecuteBlock(BasicBlock* block, u64 ticks_remaining) {
#if FASTINTERP_HAS_LABELS && !defined(FASTINTERP_FORCE_SWITCH)
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    if (use_switch_)
        return Dispatch<false>(block, ticks_remaining);
#endif
    return Dispatch<true>(block, ticks_remaining);
#else
    return Dispatch<false>(block, ticks_remaining);
#endif
}

// Both dispatchers use the same operand descriptors and instruction semantics.
// Only the test binary instantiates both paths. No label address leaves this
// function and no guest data is ever executed as host code.
template <bool Threaded>
u64 ARM_FastInterp::Dispatch(BasicBlock* block, u64 ticks_remaining) {
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    last_threaded_ = Threaded;
#endif
#if FASTINTERP_HAS_LABELS && !defined(FASTINTERP_FORCE_SWITCH)
    static const void* const dispatch_table[] = {
#define FASTINTERP_OP(name) &&handle_##name,
#include "core/arm/fastinterp/fastinterp_opcodes.inc"
#undef FASTINTERP_OP
    };
    static_assert(std::size(dispatch_table) == static_cast<size_t>(Opcode::OpcodeCount));
#define DISPATCH_CURRENT()                                              \
    do {                                                                \
        if (Threaded) {                                                 \
            goto *dispatch_table[static_cast<size_t>(inst->opcode)];    \
        } else {                                                        \
            goto switch_dispatch;                                       \
        }                                                               \
    } while (0)
#else
#define DISPATCH_CURRENT() goto switch_dispatch
#endif

    const DecodedInst* inst = block->instructions.data();
    u64 executed = 0;
    bool stop_after_access = false;
    // One read per dispatch: nothing the guest can call changes the host mode.
    [[maybe_unused]] const bool host_nearest = HostRoundsToNearest();

    // The handlers use a local integer register file, CPSR and lazy NZCV.
    // R15 can temporarily hold a pipeline operand. Publish the true PC to
    // external observers without disturbing that operand. No spills at links.
    RegisterState state_ = context_;
    u32 local_pc = state_.PC();
    auto SyncState = [&] {
        static_cast<RegisterState&>(context_) = state_;
        context_.SetPC(local_pc);
    };
    auto CheckCondition = [&](u8 cond) {
        return CondPassed(cond, state_.lazy_flags.GetPacked());
    };

#define GET_PC() local_pc
#define SET_PC(val) (local_pc = (val))
#define DISPATCH()                                       \
    do {                                                 \
        if (stop_after_access)                           \
            goto done;                                   \
        ++inst;                                          \
        DISPATCH_CURRENT();                              \
    } while (0)

#define CHECK_COND()                                                                               \
    do {                                                                                           \
        if (inst->cond != 0xE && !CheckCondition(inst->cond)) {                                    \
            executed += inst->ticks;                                                               \
            SET_PC(GET_PC() + inst->inst_size);                                                    \
            DISPATCH();                                                                            \
        }                                                                                          \
    } while (0)

#define ADVANCE_AND_DISPATCH()                                                                     \
    do {                                                                                           \
        executed += inst->ticks;                                                                   \
        SET_PC(GET_PC() + inst->inst_size);                                                        \
        DISPATCH();                                                                                \
    } while (0)

    // Helper to compute shifted operand 2 (with carry computation for flag-setting ops)
    auto GetOp2 = [&state_, &inst](bool& carry) -> u32 {
        if (inst->dp.rm == 0xFF) {
            // Immediate: flags bit 0 = carry-out is imm bit 31,
            // bit 1 = complemented (ORN stores the inverted immediate)
            if (inst->dp.flags & 1) {
                carry = ((inst->dp.imm >> 31) ^ (inst->dp.flags >> 1)) & 1;
            }
            return inst->dp.imm;
        }
        u32 rm_val = state_.regs[inst->dp.rm];
        if (inst->dp.rs != 0xFF) {
            // Register-specified shift amount
            u8 shift_amt = state_.regs[inst->dp.rs] & 0xFF;
            return state_.ShiftReg(rm_val, inst->dp.shift_type, shift_amt, carry);
        } else {
            // Immediate shift amount
            return state_.ShiftImm(rm_val, inst->dp.shift_type, inst->dp.shift_imm, carry);
        }
    };

    // Fast helper for non-flag-setting operations (skips carry computation)
    auto GetOp2Fast = [&state_, &inst]() -> u32 {
        if (inst->dp.rm == 0xFF) {
            return inst->dp.imm;
        }
        u32 rm_val = state_.regs[inst->dp.rm];
        // Fast path: no shift (LSL #0)
        if (inst->dp.rs == 0xFF && inst->dp.shift_imm == 0 &&
            inst->dp.shift_type == ShiftType::LSL) {
            return rm_val;
        }
        if (inst->dp.rs != 0xFF) {
            u8 shift_amt = state_.regs[inst->dp.rs] & 0xFF;
            if (shift_amt == 0)
                return rm_val;
            return state_.ShiftNoCarry(rm_val, inst->dp.shift_type, shift_amt);
        } else {
            return state_.ShiftNoCarry(rm_val, inst->dp.shift_type, inst->dp.shift_imm);
        }
    };

    // ========================================================================
    // Memory accesses
    // ========================================================================
    u8** const local_page_ptrs = context_.page_pointers;
    auto SlowAccess = [&] {
        // MMIO may inspect registers, invalidate code, request a yield or
        // shorten the live downcount. Retire this transfer, then return to Run.
        SyncState();
        // Charge earlier instructions first, as SVC does. A callback that
        // reads the time or schedules an event must not see a stale clock.
        if (executed) {
            timer->AddTicks(executed);
            executed = 0;
        }
        code_tracker_.Advance();
        stop_after_access = true;
    };
    // The rasterizer keeps plain RAM behind a null page pointer while it holds a
    // cached copy. Such an access may flush the GPU's data into any page, but it
    // cannot replace this context, take time or schedule an event.
    auto IsCachedRam = [&](u32 addr) {
        return page_table_ && page_table_->attributes[addr >> FASTINTERP_PAGE_BITS] ==
                                  Memory::PageType::RasterizerCachedMemory;
    };
    // Finish such an access without leaving the block, unless it changed the
    // code being executed or requested an exit after all.
    auto CachedRamAccess = [&](auto access) {
        SyncState();
        const s64 downcount = timer->GetDowncount();
        access();
        code_tracker_.Advance();
        if (halted_ || break_flag || timer->GetDowncount() != downcount || !block->code_valid ||
            !VisitCode<false>(*block, local_page_ptrs, code_tracker_)) {
            block->code_valid = false;
            stop_after_access = true;
        }
    };
    auto IsActiveCodePage = [&](const u8* page) {
        return page == local_page_ptrs[block->start_pc >> FASTINTERP_PAGE_BITS] ||
               page == local_page_ptrs[(block->end_pc - 1) >> FASTINTERP_PAGE_BITS];
    };
    auto ObserveStore = [&](const u8* page) {
        if (!code_tracker_.Contains(page)) [[likely]]
            return;
        // The next entry validates every other cached block, including links.
        code_tracker_.Advance();
        // Check physical aliases as well as the original virtual addresses.
        if (IsActiveCodePage(page) &&
            (!block->code_valid || !VisitCode<false>(*block, local_page_ptrs, code_tracker_))) {
            block->code_valid = false;
            stop_after_access = true;
        }
    };

    // Never span discontiguous guest pages with a single host memcpy.
    auto Read = [&]<typename T>(u32 addr) -> T {
        const u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        const u32 offset = addr & FASTINTERP_PAGE_MASK;
        if (page && offset + sizeof(T) <= FASTINTERP_PAGE_MASK + 1) [[likely]] {
            T value;
            std::memcpy(&value, page + offset, sizeof(T));
            return value;
        }
        if (offset + sizeof(T) <= FASTINTERP_PAGE_MASK + 1 && IsCachedRam(addr)) {
            T value;
            CachedRamAccess([&] {
                if constexpr (sizeof(T) == 1)
                    value = memory_.Read8(addr);
                else if constexpr (sizeof(T) == 2)
                    value = memory_.Read16(addr);
                else
                    value = memory_.Read32(addr);
            });
            return value;
        }
        SlowAccess();
        if (offset + sizeof(T) > FASTINTERP_PAGE_MASK + 1) {
            T value = 0;
            for (u32 i = 0; i < sizeof(T); ++i)
                value |= static_cast<T>(memory_.Read8(addr + i)) << (8 * i);
            return value;
        }
        if constexpr (sizeof(T) == 1) {
            return memory_.Read8(addr);
        } else if constexpr (sizeof(T) == 2) {
            return memory_.Read16(addr);
        } else {
            return memory_.Read32(addr);
        }
    };
    auto Write = [&]<typename T>(u32 addr, T value) {
        u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        const u32 offset = addr & FASTINTERP_PAGE_MASK;
        if (page && offset + sizeof(T) <= FASTINTERP_PAGE_MASK + 1) [[likely]] {
            std::memcpy(page + offset, &value, sizeof(T));
            ObserveStore(page);
            return;
        }
        if (offset + sizeof(T) <= FASTINTERP_PAGE_MASK + 1 && IsCachedRam(addr)) {
            CachedRamAccess([&] {
                if constexpr (sizeof(T) == 1)
                    memory_.Write8(addr, value);
                else if constexpr (sizeof(T) == 2)
                    memory_.Write16(addr, value);
                else
                    memory_.Write32(addr, value);
            });
            return;
        }
        SlowAccess();
        if (offset + sizeof(T) > FASTINTERP_PAGE_MASK + 1) {
            for (u32 i = 0; i < sizeof(T); ++i)
                memory_.Write8(addr + i, static_cast<u8>(value >> (8 * i)));
        } else if constexpr (sizeof(T) == 1) {
            memory_.Write8(addr, value);
        } else if constexpr (sizeof(T) == 2) {
            memory_.Write16(addr, value);
        } else {
            memory_.Write32(addr, value);
        }
    };
    auto MemRead8 = [&](u32 addr) { return Read.template operator()<u8>(addr); };
    auto MemRead16 = [&](u32 addr) { return Read.template operator()<u16>(addr); };
    auto MemRead32 = [&](u32 addr) { return Read.template operator()<u32>(addr); };
    auto MemWrite8 = [&](u32 addr, u8 value) { Write(addr, value); };
    auto MemWrite16 = [&](u32 addr, u16 value) { Write(addr, value); };
    auto MemWrite32 = [&](u32 addr, u32 value) { Write(addr, value); };

    if (!block->inst_count)
        goto done;
    DISPATCH_CURRENT();

switch_dispatch:
    switch (inst->opcode) {
#define FASTINTERP_OP(name) case Opcode::name: goto handle_##name;
#include "core/arm/fastinterp/fastinterp_opcodes.inc"
#undef FASTINTERP_OP
    default:
        goto handle_Invalid;
    }

    // ========================================================================
    // Instruction Handlers
    // ========================================================================
    // Each handlers/*.inc is #included here and becomes part of Dispatch().
    // The handler environment: `inst`, `executed`, GET_PC()/SET_PC(), the
    // MemRead*/MemWrite* lambdas, GetOp2/GetOp2Fast, and the `chain`/
    // `done` exit labels. Every handler adds its ticks to `executed` and leaves
    // via a DISPATCH macro or `goto chain`/`goto done`; no handler may read
    // regs[15] as a source (see PC-source elimination, fastinterp_decode.cpp).

    // clang-format off: arm_alu.inc defines ALU_DISPATCH for arm_alu_s.inc,
    // so these are not sortable
#include "core/arm/fastinterp/handlers/special.inc"
#include "core/arm/fastinterp/handlers/arm_alu.inc"
#include "core/arm/fastinterp/handlers/arm_alu_s.inc"
#include "core/arm/fastinterp/handlers/arm_multiply.inc"
#include "core/arm/fastinterp/handlers/arm_loadstore.inc"
#include "core/arm/fastinterp/handlers/arm_branch.inc"
#include "core/arm/fastinterp/handlers/arm_misc.inc"
#include "core/arm/fastinterp/handlers/arm_vfp.inc"
#include "core/arm/fastinterp/handlers/thumb16.inc"
#include "core/arm/fastinterp/handlers/thumb32.inc"
#include "core/arm/fastinterp/handlers/fused.inc"
    // clang-format on

chain:
    // Check budget before every link (even a self-loop). A short tail will
    // be decoded by Run. Never follow a poisoned/mode-mismatched direct link.
    // The tick budget bounds the chain. SVCs and slow accesses leave it, so no
    // event can be scheduled in the middle of one. A block that just became hot
    // also leaves, once, to be reoptimized below.
    if (!stop_after_access && !halted_ && !break_flag && executed < ticks_remaining &&
        (block->exec_count + 1 < HOT_BLOCK_THRESHOLD || block->IsHot())) {
        BasicBlock* next = local_pc == block->start_pc ? block : block->chain_target;
        if (!next || next->start_pc != local_pc || !next->inst_count) {
            next = cache_.Lookup(local_pc);
        }
        if (CanEnter(next, local_pc, state_.thumb_mode, local_page_ptrs, code_tracker_) &&
            next->ticks <= ticks_remaining - executed) {
            if (next != block)
                block->chain_target = next;
            ++block->exec_count;
            block = next;
            inst = block->instructions.data();
            DISPATCH_CURRENT();
        }
    }

done:
    SyncState();
    block->exec_count++;
    // Track and reoptimize hot block when threshold is first reached. The chain
    // paths increment exec_count without this check, so a self-chaining block
    // strides past the exact threshold - compare with >= (IsHot() prevents
    // repeat triggers).
    if (block->exec_count >= HOT_BLOCK_THRESHOLD && block->inst_count && !block->IsHot()) {
        block->SetHot();
        fusion_stats_.hot_blocks_detected++;
        if (!disable_reoptimization_) {
            ReoptimizeHotBlock(block);
        }
    }

#undef GET_PC
#undef SET_PC
#undef DISPATCH_CURRENT
#undef DISPATCH
#undef CHECK_COND
#undef ADVANCE_AND_DISPATCH
    return executed;
}

// ============================================================================
// Barrel Shifter
// ============================================================================

// For immediate shifts, amount==0 has special meanings:
// LSL #0 = no shift (carry unchanged), LSR/ASR #0 = #32, ROR #0 = RRX
u32 RegisterState::ShiftImm(u32 value, ShiftType type, u8 amount, bool& carry_out) {
    switch (type) {
    case ShiftType::LSL:
        if (amount == 0) {
            carry_out = lazy_flags.GetC();
            return value;
        }
        if (amount >= 32) {
            carry_out = (amount == 32) ? (value & 1) : false;
            return 0;
        }
        carry_out = (value >> (32 - amount)) & 1;
        return value << amount;

    case ShiftType::LSR:
        // LSR #0 encodes LSR #32
        if (amount == 0) {
            amount = 32;
        }
        if (amount >= 32) {
            carry_out = (amount == 32) ? ((value >> 31) & 1) : false;
            return 0;
        }
        carry_out = (value >> (amount - 1)) & 1;
        return value >> amount;

    case ShiftType::ASR:
        // ASR #0 encodes ASR #32
        if (amount == 0) {
            amount = 32;
        }
        if (amount >= 32) {
            carry_out = (value >> 31) & 1;
            return static_cast<u32>(static_cast<s32>(value) >> 31);
        }
        carry_out = (value >> (amount - 1)) & 1;
        return static_cast<u32>(static_cast<s32>(value) >> amount);

    case ShiftType::ROR:
        if (amount == 0) {
            // RRX: rotate right extended (through carry)
            carry_out = value & 1;
            return (lazy_flags.GetC() ? 0x80000000 : 0) | (value >> 1);
        }
        amount &= 31;
        if (amount == 0) {
            carry_out = (value >> 31) & 1;
            return value;
        }
        carry_out = (value >> (amount - 1)) & 1;
        return (value >> amount) | (value << (32 - amount));

    default:
        carry_out = false;
        return value;
    }
}

u32 RegisterState::ShiftReg(u32 value, ShiftType type, u8 amount, bool& carry_out) {
    // Register-specified shift amount (bottom byte only; amount is already u8)
    if (amount == 0) {
        carry_out = lazy_flags.GetC();
        return value;
    }
    return ShiftImm(value, type, amount, carry_out);
}

// Fast shift without carry computation (for non-flag-setting operations)
u32 RegisterState::ShiftNoCarry(u32 value, ShiftType type, u8 amount) {
    switch (type) {
    case ShiftType::LSL:
        if (amount == 0)
            return value;
        if (amount >= 32)
            return 0;
        return value << amount;

    case ShiftType::LSR:
        if (amount == 0)
            amount = 32; // LSR #0 encodes LSR #32
        if (amount >= 32)
            return 0;
        return value >> amount;

    case ShiftType::ASR:
        if (amount == 0)
            amount = 32; // ASR #0 encodes ASR #32
        if (amount >= 32)
            return static_cast<u32>(static_cast<s32>(value) >> 31);
        return static_cast<u32>(static_cast<s32>(value) >> amount);

    case ShiftType::ROR:
        if (amount == 0) {
            // RRX - need carry for this, fall back to slow path
            bool carry;
            return ShiftImm(value, type, amount, carry);
        }
        amount &= 31;
        if (amount == 0)
            return value;
        return (value >> amount) | (value << (32 - amount));

    default:
        return value;
    }
}

// ============================================================================
// Memory Access
// ============================================================================
// Plain forwards to the memory system, for decode-time access (ExecuteBlock
// uses inline fast paths instead).

u16 ARM_FastInterp::ReadMemory16(u32 addr) {
    if ((addr & FASTINTERP_PAGE_MASK) == FASTINTERP_PAGE_MASK) {
        return memory_.Read8(addr) | (memory_.Read8(addr + 1) << 8);
    }
    return memory_.Read16(addr);
}

u32 ARM_FastInterp::ReadMemory32(u32 addr) {
    if ((addr & FASTINTERP_PAGE_MASK) > FASTINTERP_PAGE_MASK - 3) {
        return ReadMemory16(addr) | (static_cast<u32>(ReadMemory16(addr + 2)) << 16);
    }
    return memory_.Read32(addr);
}

// ============================================================================
// Cache, Page Table & Register Accessors
// ============================================================================

void ARM_FastInterp::ClearInstructionCache() {
    cache_.Clear();
    code_tracker_.Clear();
}

void ARM_FastInterp::InvalidateCacheRange(u32 start_address, std::size_t length) {
    cache_.InvalidateRange(start_address, length);
    code_tracker_.Advance();
}

void ARM_FastInterp::ClearExclusiveState() {
    exclusive_.valid = false;
}

void ARM_FastInterp::SetPageTable(const std::shared_ptr<Memory::PageTable>& page_table) {
    // The kernel calls this on every context switch, almost always with the
    // same page table. Only reset when the address space actually changes;
    // flushing the block cache every switch would re-decode all hot code.
    if (page_table_ == page_table) {
        return;
    }
    page_table_ = page_table;
    if (page_table) {
        context_.page_pointers = page_table->GetPointerArray().data();
    } else {
        context_.page_pointers = empty_page_table; // Never null
    }
    ClearInstructionCache();
}

std::shared_ptr<Memory::PageTable> ARM_FastInterp::GetPageTable() const {
    return page_table_;
}

void ARM_FastInterp::SetPC(u32 addr) {
    context_.thumb_mode = (addr & 1) != 0;
    context_.SetPC(addr & ~1u);
}

u32 ARM_FastInterp::GetPC() const {
    return context_.PC();
}

u32 ARM_FastInterp::GetReg(int index) const {
    return context_.regs[index];
}

void ARM_FastInterp::SetReg(int index, u32 value) {
    context_.regs[index] = value;
}

u32 ARM_FastInterp::GetVFPReg(int index) const {
    return context_.vfp_regs[index];
}

void ARM_FastInterp::SetVFPReg(int index, u32 value) {
    context_.vfp_regs[index] = value;
}

u32 ARM_FastInterp::GetVFPSystemReg(VFPSystemRegister reg) const {
    switch (reg) {
    case VFP_FPSCR:
        return context_.fpscr;
    case VFP_FPEXC:
        return context_.fpexc;
    default:
        return 0;
    }
}

void ARM_FastInterp::SetVFPSystemReg(VFPSystemRegister reg, u32 value) {
    switch (reg) {
    case VFP_FPSCR:
        context_.fpscr = value;
        break;
    case VFP_FPEXC:
        context_.fpexc = value;
        break;
    default:
        break;
    }
}

u32 ARM_FastInterp::GetCPSR() const {
    // Need to materialize lazy flags for const access
    LazyFlags& flags = const_cast<LazyFlags&>(context_.lazy_flags);
    u32 cpsr = flags.GetPacked() | (context_.cpsr_other & 0x0FFFFFFF);
    // Merge T from thumb_mode, as in InterpreterState::GetCPSR
    cpsr = (cpsr & ~(1u << 5)) | (static_cast<u32>(context_.thumb_mode) << 5);
    return cpsr;
}

void ARM_FastInterp::SetCPSR(u32 cpsr) {
    context_.SetCPSR(cpsr);
    context_.thumb_mode = (cpsr >> 5) & 1;
}

u32 ARM_FastInterp::GetCP15Register(CP15Register reg) const {
    switch (reg) {
    case CP15_THREAD_UPRW:
        return context_.cp15_thread_uprw;
    case CP15_THREAD_URO:
        return context_.cp15_thread_uro;
    default:
        return 0;
    }
}

void ARM_FastInterp::SetCP15Register(CP15Register reg, u32 value) {
    switch (reg) {
    case CP15_THREAD_UPRW:
        context_.cp15_thread_uprw = value;
        break;
    case CP15_THREAD_URO:
        context_.cp15_thread_uro = value;
        break;
    default:
        break;
    }
}

void ARM_FastInterp::SaveContext(ThreadContext& ctx) {
    for (int i = 0; i < 16; i++) {
        ctx.cpu_registers[i] = context_.regs[i];
    }
    ctx.cpsr = GetCPSR();
    for (int i = 0; i < 64; i++) {
        ctx.fpu_registers[i] = context_.vfp_regs[i];
    }
    ctx.fpscr = context_.fpscr;
    ctx.fpexc = context_.fpexc;
}

void ARM_FastInterp::LoadContext(const ThreadContext& ctx) {
    for (int i = 0; i < 16; i++) {
        context_.regs[i] = ctx.cpu_registers[i];
    }
    SetCPSR(ctx.cpsr);
    for (int i = 0; i < 64; i++) {
        context_.vfp_regs[i] = ctx.fpu_registers[i];
    }
    context_.fpscr = ctx.fpscr;
    context_.fpexc = ctx.fpexc;
}

void ARM_FastInterp::PrepareReschedule() {
    halted_ = true;
}

} // namespace Core::FastInterp
