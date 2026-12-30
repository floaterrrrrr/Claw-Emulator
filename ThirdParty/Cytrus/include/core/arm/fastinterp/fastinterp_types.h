// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include "common/common_types.h"
#include "core/arm/fastinterp/fastinterp_flags.h"

namespace Core::FastInterp {

// ============================================================================
// Instruction Opcodes
// ============================================================================
// Each opcode corresponds to a handler in the dispatch table.

enum class Opcode : u16 {
#define FASTINTERP_OP(name) name,
#include "core/arm/fastinterp/fastinterp_opcodes.inc"
#undef FASTINTERP_OP
    OpcodeCount
};

// ============================================================================
// Pre-decoded Instruction Representation
// ============================================================================
// Operands are extracted at decode time so handlers never re-parse encodings.

/// Shift type for barrel shifter operations
enum class ShiftType : u8 {
    LSL = 0, // Logical shift left
    LSR = 1, // Logical shift right
    ASR = 2, // Arithmetic shift right
    ROR = 3, // Rotate right (includes RRX when amount is 0)
};

/// Addressing mode for load/store
enum class AddrMode : u8 {
    Offset,    // [Rn, #offset]
    PreIndex,  // [Rn, #offset]!
    PostIndex, // [Rn], #offset
};

/// Pre-decoded instruction
struct DecodedInst {
    Opcode opcode; // 2 bytes
    u8 cond;       // 1 byte: Condition code (0-14, 15=unconditional)
    u8 rd;         // 1 byte: Destination register

    union {
        // Data processing format
        struct {
            u8 rn;                // First source register
            u8 rm;                // Second source register (0xFF = immediate operand)
            u8 rs;                // Shift amount register (0xFF = immediate shift)
            ShiftType shift_type; // Type of shift
            u8 shift_imm;         // Immediate shift amount (0-31)
            u8 flags;             // Bit flags for variants
            u32 imm;              // Immediate value (already rotated)
        } dp;

        // Multiply format
        struct {
            u8 rn;    // Accumulator register (for MLA, etc.)
            u8 rm;    // First multiply operand
            u8 rs;    // Second multiply operand
            u8 rdhi;  // High destination (for long multiply)
            u8 flags; // Halfword multiplies: bit0 = x (Rm half), bit1 = y (Rs half)
        } mul;

        // Load/Store format
        struct {
            u8 rn;                // Base register
            u8 rm;                // Index register (0xFF = immediate offset)
            AddrMode mode;        // Addressing mode
            ShiftType shift_type; // Shift for register offset
            u8 shift_imm;         // Shift amount
            u8 flags;             // U (add/sub), W (writeback), etc.
            u8 rt2;               // Second transfer register (Ldrd/Strd only;
                                  // rd+1 in ARM, independent Rt2 in Thumb32)
            s32 offset;           // Immediate offset (signed, already computed)
        } ls;

        // Load/Store Multiple format
        struct {
            u8 rn;        // Base register
            u8 count;     // Popcount of reg_list (precomputed at decode)
            u16 reg_list; // Bitmask of registers
            u8 flags;     // P,U,S,W bits
            s8 base_off;  // Base-to-first-access offset (folds increment/before)
            s16 wb_delta; // Writeback delta: +count*4 or -count*4
        } lsm;

        // Branch format
        struct {
            u32 target; // Absolute branch target (precomputed at decode)
            u8 rm;      // Register for BX/BLX reg; BlxImm: destination T bit
            u32 lr;     // Link-register value (precomputed for Bl/BlxImm/
                        // ThumbBl/ThumbBlxImm)
        } branch;

        // VFP format
        struct {
            u8 sd;      // Destination S/D register (0-31 for S, 0-15 for D)
            u8 sn;      // First source register
            u8 sm;      // Second source register
            u8 rt;      // ARM register for transfers
            u8 rt2;     // Second ARM register (for double transfers)
            u8 rn;      // Base register for load/store
            s16 offset; // Load/store offset (in bytes)
            u8 flags;   // Bit 0: unsigned (for VCVT), Bit 1: to_integer, etc.
        } vfp;

        // VFP immediate format (VmovImmS/D): fully expanded modified-immediate
        // constant precomputed at decode
        struct {
            u8 sd;  // Destination register (same byte slot as vfp.sd)
            u32 lo; // F32 bits / low word of F64 bits
            u32 hi; // High word of F64 bits (VmovImmD only)
        } vimm;

        // Fused instruction format
        // Combines ALU operation + conditional branch into single handler
        struct {
            u8 rn; // First operand register (for SUBS/CMP)
            u8 rm; // Second operand register (0xFF=imm no rotation, 0xFE=imm with rotation)
            u8 branch_cond;    // Condition for the branch (0=EQ, 1=NE, etc.)
            u32 imm;           // Immediate operand (for SUBS Rd,Rn,#imm or CMP Rn,#imm)
            u32 branch_target; // Absolute taken-branch target (precomputed at decode)
        } fused;

        // Generic 32-bit immediate
        u32 imm32;
    };

    // Guest bytes retired by this descriptor, including a fused terminal branch.
    u8 inst_size;

    // Tick cost for this instruction (matches Dynarmic's variable tick model)
    u8 ticks;
};

static_assert(sizeof(DecodedInst) == 20, "DecodedInst should be 20 bytes");

// ============================================================================
// Basic Block Structure
// ============================================================================

/// Maximum instruction slots per block: 31 real instructions + 1 reserved for
/// the EndBlock terminator every block carries (DISPATCH has no bounds check).
/// Most game blocks are 5-15 instructions; 31 handles 95%+ of blocks
constexpr size_t MAX_BLOCK_SIZE = 32;

// Range invalidation uses this conservative upper bound. Fusion now only
// combines already decoded slots, never extending the original guest range.
// Keep the existing eight bytes of headroom for the cache's short-range probe.
constexpr u32 MAX_BLOCK_GUEST_BYTES = (MAX_BLOCK_SIZE - 1) * 4 + 8;

/// Block flags
constexpr u16 BLOCK_FLAG_THUMB = 0x01;       // Block contains Thumb code
constexpr u16 BLOCK_FLAG_HOT = 0x02;         // Block has been marked as hot
constexpr u16 BLOCK_FLAG_REOPTIMIZED = 0x04; // Block has been reoptimized

/// Threshold for considering a block "hot" (frequently executed)
constexpr u32 HOT_BLOCK_THRESHOLD = 1000;

/// Basic block of decoded instructions
struct BasicBlock {
    u32 start_pc;   // Starting PC of this block
    u32 end_pc;     // Ending PC (exclusive)
    u16 inst_count; // Number of real instructions (the EndBlock terminator at
                    // instructions[inst_count] is not counted)
    u16 flags;      // Block flags

    // Guest ticks for one complete pass (before any hot-loop unrolling).
    u32 ticks;

    // Execution counter for hot path detection
    u32 exec_count;

    // Chain target for block chaining (kept in the header so the chain fast
    // path and the other hot header fields share a cache line)
    BasicBlock* chain_target; // Next block for chaining

    // CodeTracker epoch in which `code` last matched guest memory.
    u64 code_epoch;

    // Decoded instructions (inline for cache locality)
    std::array<DecodedInst, MAX_BLOCK_SIZE> instructions;

    // Exact guest bytes for validating direct links, remaps, and stores through
    // aliases or other CPUs. Never compare page pointers as a code identity.
    std::array<u8, MAX_BLOCK_GUEST_BYTES> code;
    bool code_valid;

    bool IsThumb() const {
        return flags & BLOCK_FLAG_THUMB;
    }
    void SetThumb(bool thumb) {
        flags = (flags & ~BLOCK_FLAG_THUMB) | (thumb ? BLOCK_FLAG_THUMB : 0);
    }
    bool IsHot() const {
        return flags & BLOCK_FLAG_HOT;
    }
    void SetHot() {
        flags |= BLOCK_FLAG_HOT;
    }
    bool IsReoptimized() const {
        return flags & BLOCK_FLAG_REOPTIMIZED;
    }
    void SetReoptimized() {
        flags |= BLOCK_FLAG_REOPTIMIZED;
    }
};

// ============================================================================
// Fusion Statistics
// ============================================================================
// Tracks fusion opportunities and hit rates for performance analysis.

struct FusionStats {
    u64 blocks_decoded{0};         // Total blocks decoded
    u64 fusions_attempted{0};      // Fusion opportunities detected
    u64 fusions_applied{0};        // Fusions actually applied
    u64 hot_blocks_detected{0};    // Blocks that exceeded hot threshold
    u64 hot_blocks_reoptimized{0}; // Blocks that were reoptimized after becoming hot
    u64 dead_flags_eliminated{0};  // Flag-setters downgraded to non-flag-setting forms

    // Per-pattern fusion counts
    u64 subs_bcc_fusions{0};    // SUBS + Bcc fusions
    u64 cmp_bcc_fusions{0};     // CMP + Bcc fusions
    u64 tst_bcc_fusions{0};     // TST + Bcc fusions
    u64 teq_bcc_fusions{0};     // TEQ + Bcc fusions
    u64 add_cmp_bcc_fusions{0}; // ADD + CMP + Bcc fusions
    u64 thumb_fusions{0};       // All Thumb fusions
    u64 adds_bcc_fusions{0};
    u64 cmn_bcc_fusions{0};
    u64 memory_pairs{0};
#ifdef FASTINTERP_DIFFERENTIAL_TEST
    // Execution evidence, separate from speculative whole-block decoding.
    u64 branch_pairs_executed{0};
    u64 memory_pairs_executed{0};
    u64 vfp_fast_executed{0};
    u64 vfp_fallback_executed{0};
#endif

    void Reset() {
        *this = {};
    }
};

// ============================================================================
// Interpreter State
// ============================================================================
// This structure holds all CPU state, optimized for cache locality.
// Hot fields (registers, PC, flags) are placed first.

/// Page table constants (duplicated here to avoid including memory.h)
constexpr int FASTINTERP_PAGE_BITS = 12;
constexpr u32 FASTINTERP_PAGE_MASK = (1 << FASTINTERP_PAGE_BITS) - 1;

struct RegisterState {
    // Hot path: Guest registers (64 bytes - fits in one cache line)
    std::array<u32, 16> regs; // R0-R15 (R15 = PC)

    // Lazy flags (separate from CPSR for fast access)
    LazyFlags lazy_flags;

    // CPSR (non-flag bits: mode, interrupt masks, etc.)
    u32 cpsr_other; // CPSR without NZCV flags

    // Execution state
    bool thumb_mode;

    u32 ShiftImm(u32 value, ShiftType type, u8 amount, bool& carry_out);
    u32 ShiftReg(u32 value, ShiftType type, u8 amount, bool& carry_out);
    u32 ShiftNoCarry(u32 value, ShiftType type, u8 amount);

    // Helper to get/set PC
    u32 PC() const {
        return regs[15];
    }
    void SetPC(u32 pc) {
        regs[15] = pc;
    }

    // Build full CPSR from lazy flags and other bits
    u32 GetCPSR() {
        u32 cpsr = lazy_flags.GetPacked() | (cpsr_other & 0x0FFFFFFF);
        // Sync T bit from thumb_mode (branch handlers update thumb_mode
        // but not cpsr_other, so we must merge here)
        cpsr = (cpsr & ~(1u << 5)) | (static_cast<u32>(thumb_mode) << 5);
        return cpsr;
    }

    // Set CPSR (splits into flags and other)
    void SetCPSR(u32 cpsr) {
        lazy_flags.SetPacked(cpsr);
        cpsr_other = cpsr & 0x0FFFFFFF;
    }
};

// Keep cold coprocessor state in place when dispatching a register snapshot.
struct InterpreterState : RegisterState {
    // Raw pointer array of the current PageTable, or the all-null
    // empty_page_table (fastinterp.cpp) when no table is set. Never null, so
    // the memory fast paths only test the per-page entry.
    u8** page_pointers{nullptr};

    // VFP registers (256 bytes)
    std::array<u32, 64> vfp_regs; // D0-D31 as 32-bit halves
    u32 fpscr;
    u32 fpexc;

    // CP15 registers
    u32 cp15_thread_uprw;
    u32 cp15_thread_uro;
};

} // namespace Core::FastInterp
