// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// One ordered list for the decoder enum, the switch and the label table.
// Intentionally included more than once.
// Special
FASTINTERP_OP(Invalid)
FASTINTERP_OP(Nop)
FASTINTERP_OP(EndBlock) // End of basic block - return to dispatcher

// Data Processing - ALU
FASTINTERP_OP(And)
FASTINTERP_OP(Eor)
FASTINTERP_OP(Sub)
FASTINTERP_OP(Rsb)
FASTINTERP_OP(Add)
FASTINTERP_OP(Adc)
FASTINTERP_OP(Sbc)
FASTINTERP_OP(Rsc)
FASTINTERP_OP(Tst)
FASTINTERP_OP(Teq)
FASTINTERP_OP(Cmp)
FASTINTERP_OP(Cmn)
FASTINTERP_OP(Orr)
FASTINTERP_OP(Mov)
FASTINTERP_OP(Bic)
FASTINTERP_OP(Mvn)

// Data Processing with S flag (update flags)
FASTINTERP_OP(AndS)
FASTINTERP_OP(EorS)
FASTINTERP_OP(SubS)
FASTINTERP_OP(RsbS)
FASTINTERP_OP(AddS)
FASTINTERP_OP(AdcS)
FASTINTERP_OP(SbcS)
FASTINTERP_OP(RscS)
// TstS, TeqS, CmpS, CmnS are always S variants
FASTINTERP_OP(OrrS)
FASTINTERP_OP(MovS)
FASTINTERP_OP(BicS)
FASTINTERP_OP(MvnS)

// Multiply
FASTINTERP_OP(Mul)
FASTINTERP_OP(MulS)
FASTINTERP_OP(Mla)
FASTINTERP_OP(MlaS)
FASTINTERP_OP(Umull)
FASTINTERP_OP(UmullS)
FASTINTERP_OP(Umlal)
FASTINTERP_OP(UmlalS)
FASTINTERP_OP(Smull)
FASTINTERP_OP(SmullS)
FASTINTERP_OP(Smlal)
FASTINTERP_OP(SmlalS)

// Load/Store
FASTINTERP_OP(Ldr)
FASTINTERP_OP(LdrB)
FASTINTERP_OP(LdrH)
FASTINTERP_OP(LdrSB)
FASTINTERP_OP(LdrSH)
FASTINTERP_OP(Str)
FASTINTERP_OP(StrB)
FASTINTERP_OP(StrH)

// Load/Store Multiple
FASTINTERP_OP(Ldm)
FASTINTERP_OP(Stm)

// Branch
FASTINTERP_OP(B)
FASTINTERP_OP(Bl)
FASTINTERP_OP(Bx)
FASTINTERP_OP(Blx)

// Miscellaneous
FASTINTERP_OP(Clz)
FASTINTERP_OP(Swi)
FASTINTERP_OP(Mrs)
FASTINTERP_OP(Msr)

// Extension
FASTINTERP_OP(Sxtb)
FASTINTERP_OP(Sxth)
FASTINTERP_OP(Uxtb)
FASTINTERP_OP(Uxth)

// Byte reversal
FASTINTERP_OP(Rev)
FASTINTERP_OP(Rev16)
FASTINTERP_OP(Revsh)

// Saturating arithmetic
FASTINTERP_OP(Qadd)
FASTINTERP_OP(Qsub)
FASTINTERP_OP(Qdadd)
FASTINTERP_OP(Qdsub)
FASTINTERP_OP(Ssat)
FASTINTERP_OP(Usat)

// Parallel add/sub
FASTINTERP_OP(Sadd16)
FASTINTERP_OP(Ssub16)
FASTINTERP_OP(Sadd8)
FASTINTERP_OP(Ssub8)
FASTINTERP_OP(Uadd16)
FASTINTERP_OP(Usub16)
FASTINTERP_OP(Uadd8)
FASTINTERP_OP(Usub8)

// Unsigned saturating parallel
FASTINTERP_OP(Uqadd16)
FASTINTERP_OP(Uqsub16)
FASTINTERP_OP(Uqadd8)
FASTINTERP_OP(Uqsub8)

// Signed saturating parallel
FASTINTERP_OP(Qadd16)
FASTINTERP_OP(Qsub16)
FASTINTERP_OP(Qadd8)
FASTINTERP_OP(Qsub8)

// Signed halving parallel
FASTINTERP_OP(Shadd16)
FASTINTERP_OP(Shsub16)
FASTINTERP_OP(Shadd8)
FASTINTERP_OP(Shsub8)

// Unsigned halving parallel
FASTINTERP_OP(Uhadd16)
FASTINTERP_OP(Uhsub16)
FASTINTERP_OP(Uhadd8)
FASTINTERP_OP(Uhsub8)

// Extend with Add
FASTINTERP_OP(Sxtab)
FASTINTERP_OP(Sxtab16)
FASTINTERP_OP(Sxtah)
FASTINTERP_OP(Uxtab)
FASTINTERP_OP(Uxtab16)
FASTINTERP_OP(Uxtah)

// Bit field
FASTINTERP_OP(Bfc)
FASTINTERP_OP(Bfi)
FASTINTERP_OP(Sbfx)
FASTINTERP_OP(Ubfx)

// Bit reversal
FASTINTERP_OP(Rbit)

// Move top halfword
FASTINTERP_OP(Movt)

// SIMD/Packed
FASTINTERP_OP(Pkhbt)
FASTINTERP_OP(Pkhtb)
FASTINTERP_OP(Sel)
FASTINTERP_OP(Usad8)
FASTINTERP_OP(Usada8)

// VFP Register Transfer
FASTINTERP_OP(VmovArmToS) // VMOV Sn, Rt (ARM to single)
FASTINTERP_OP(VmovSToArm) // VMOV Rt, Sn (single to ARM)
FASTINTERP_OP(VmovArmToD) // VMOV Dn, Rt, Rt2 (ARM to double)
FASTINTERP_OP(VmovDToArm) // VMOV Rt, Rt2, Dn (double to ARM)
FASTINTERP_OP(Vmrs)   // VMRS Rt, FPSCR
FASTINTERP_OP(Vmsr)   // VMSR FPSCR, Rt

// VFP Data Processing (single precision)
FASTINTERP_OP(VaddS)// VADD.F32
FASTINTERP_OP(VsubS)// VSUB.F32
FASTINTERP_OP(VmulS)// VMUL.F32
FASTINTERP_OP(VdivS)// VDIV.F32
FASTINTERP_OP(VmlaS)// VMLA.F32 (multiply-accumulate)
FASTINTERP_OP(VmlsS)// VMLS.F32 (multiply-subtract)
FASTINTERP_OP(VnmlaS)   // VNMLA.F32
FASTINTERP_OP(VnmlsS)   // VNMLS.F32
FASTINTERP_OP(VnmulS)   // VNMUL.F32
FASTINTERP_OP(VabsS)// VABS.F32
FASTINTERP_OP(VnegS)// VNEG.F32
FASTINTERP_OP(VsqrtS)   // VSQRT.F32
FASTINTERP_OP(VmovS)// VMOV.F32 Sd, Sm (register to register)
FASTINTERP_OP(VmovImmS) // VMOV.F32 Sd, #imm

// VFP Data Processing (double precision)
FASTINTERP_OP(VaddD)// VADD.F64
FASTINTERP_OP(VsubD)// VSUB.F64
FASTINTERP_OP(VmulD)// VMUL.F64
FASTINTERP_OP(VdivD)// VDIV.F64
FASTINTERP_OP(VmlaD)// VMLA.F64
FASTINTERP_OP(VmlsD)// VMLS.F64
FASTINTERP_OP(VnmlaD)   // VNMLA.F64
FASTINTERP_OP(VnmlsD)   // VNMLS.F64
FASTINTERP_OP(VnmulD)   // VNMUL.F64
FASTINTERP_OP(VabsD)// VABS.F64
FASTINTERP_OP(VnegD)// VNEG.F64
FASTINTERP_OP(VsqrtD)   // VSQRT.F64
FASTINTERP_OP(VmovD)// VMOV.F64 Dd, Dm
FASTINTERP_OP(VmovImmD) // VMOV.F64 Dd, #imm

// VFP Comparison
FASTINTERP_OP(VcmpS)  // VCMP.F32
FASTINTERP_OP(VcmpD)  // VCMP.F64
FASTINTERP_OP(VcmpzS) // VCMP.F32 Sd, #0.0
FASTINTERP_OP(VcmpzD) // VCMP.F64 Dd, #0.0

// VFP Conversion
FASTINTERP_OP(VcvtSToInt) // VCVT.S32.F32 or VCVT.U32.F32
FASTINTERP_OP(VcvtIntToS) // VCVT.F32.S32 or VCVT.F32.U32
FASTINTERP_OP(VcvtDToS)   // VCVT.F32.F64
FASTINTERP_OP(VcvtSToD)   // VCVT.F64.F32
FASTINTERP_OP(VcvtDToInt) // VCVT.S32.F64 or VCVT.U32.F64
FASTINTERP_OP(VcvtIntToD) // VCVT.F64.S32 or VCVT.F64.U32

// VFP Load/Store
FASTINTERP_OP(VldrS) // VLDR Sd, [Rn, #imm]
FASTINTERP_OP(VstrS) // VSTR Sd, [Rn, #imm]
FASTINTERP_OP(VldrD) // VLDR Dd, [Rn, #imm]
FASTINTERP_OP(VstrD) // VSTR Dd, [Rn, #imm]

// VFP Load/Store Multiple
FASTINTERP_OP(VldmS) // VLDM {Sd, Sd+1, ...}
FASTINTERP_OP(VstmS) // VSTM {Sd, Sd+1, ...}
FASTINTERP_OP(VldmD) // VLDM {Dd, Dd+1, ...}
FASTINTERP_OP(VstmD) // VSTM {Dd, Dd+1, ...}

// =========================================================================
// Native Thumb16 opcodes
// =========================================================================
// These handlers work directly with Thumb encoding, no ARM conversion.
// Operands are pre-decoded into rd, dp.*, lsm.*, branch.* fields.

// Shift by immediate (format: 000 op imm5 Rm Rd)
FASTINTERP_OP(ThumbLslImm) // LSL Rd, Rm, #imm5
FASTINTERP_OP(ThumbLsrImm) // LSR Rd, Rm, #imm5
FASTINTERP_OP(ThumbAsrImm) // ASR Rd, Rm, #imm5

// Add/Sub register 3-operand (format: 000110x Rm Rn Rd)
FASTINTERP_OP(ThumbAddReg3) // ADD Rd, Rn, Rm
FASTINTERP_OP(ThumbSubReg3) // SUB Rd, Rn, Rm

// Add/Sub 3-bit immediate (format: 000111x imm3 Rn Rd)
FASTINTERP_OP(ThumbAddImm3) // ADD Rd, Rn, #imm3
FASTINTERP_OP(ThumbSubImm3) // SUB Rd, Rn, #imm3

// 8-bit immediate operations (format: 001 op Rd imm8)
FASTINTERP_OP(ThumbMovImm8) // MOV Rd, #imm8
FASTINTERP_OP(ThumbCmpImm8) // CMP Rn, #imm8
FASTINTERP_OP(ThumbAddImm8) // ADD Rd, #imm8
FASTINTERP_OP(ThumbSubImm8) // SUB Rd, #imm8

// Data processing register (format: 010000 op Rm Rd)
FASTINTERP_OP(ThumbAnd)// AND Rd, Rm
FASTINTERP_OP(ThumbEor)// EOR Rd, Rm
FASTINTERP_OP(ThumbLslReg) // LSL Rd, Rs
FASTINTERP_OP(ThumbLsrReg) // LSR Rd, Rs
FASTINTERP_OP(ThumbAsrReg) // ASR Rd, Rs
FASTINTERP_OP(ThumbAdc)// ADC Rd, Rm
FASTINTERP_OP(ThumbSbc)// SBC Rd, Rm
FASTINTERP_OP(ThumbRor)// ROR Rd, Rs
FASTINTERP_OP(ThumbTst)// TST Rn, Rm
FASTINTERP_OP(ThumbNeg)// NEG Rd, Rm (RSB Rd, Rm, #0)
FASTINTERP_OP(ThumbCmpReg) // CMP Rn, Rm
FASTINTERP_OP(ThumbCmn)// CMN Rn, Rm
FASTINTERP_OP(ThumbOrr)// ORR Rd, Rm
FASTINTERP_OP(ThumbMul)// MUL Rd, Rm
FASTINTERP_OP(ThumbBic)// BIC Rd, Rm
FASTINTERP_OP(ThumbMvn)// MVN Rd, Rm

// High register operations (format: 010001 op Rm Rd)
FASTINTERP_OP(ThumbAddHi)  // ADD Rd, Rm (no flags, high regs)
FASTINTERP_OP(ThumbCmpHi)  // CMP Rn, Rm (high regs)
FASTINTERP_OP(ThumbMovHi)  // MOV Rd, Rm (no flags, high regs)
FASTINTERP_OP(ThumbBx) // BX Rm
FASTINTERP_OP(ThumbBlxReg) // BLX Rm

// Load/Store word (format: 0101xx0 Rm Rn Rd / 011xx imm5 Rn Rd)
FASTINTERP_OP(ThumbLdrReg)  // LDR Rd, [Rn, Rm]
FASTINTERP_OP(ThumbStrReg)  // STR Rd, [Rn, Rm]
FASTINTERP_OP(ThumbLdrImm5) // LDR Rd, [Rn, #imm5*4]
FASTINTERP_OP(ThumbStrImm5) // STR Rd, [Rn, #imm5*4]

// Load/Store byte (format: 0101xx1 Rm Rn Rd / 011xx imm5 Rn Rd)
FASTINTERP_OP(ThumbLdrbReg)  // LDRB Rd, [Rn, Rm]
FASTINTERP_OP(ThumbStrbReg)  // STRB Rd, [Rn, Rm]
FASTINTERP_OP(ThumbLdrbImm5) // LDRB Rd, [Rn, #imm5]
FASTINTERP_OP(ThumbStrbImm5) // STRB Rd, [Rn, #imm5]

// Load/Store halfword
FASTINTERP_OP(ThumbLdrhReg)  // LDRH Rd, [Rn, Rm]
FASTINTERP_OP(ThumbStrhReg)  // STRH Rd, [Rn, Rm]
FASTINTERP_OP(ThumbLdrhImm5) // LDRH Rd, [Rn, #imm5*2]
FASTINTERP_OP(ThumbStrhImm5) // STRH Rd, [Rn, #imm5*2]

// Signed load
FASTINTERP_OP(ThumbLdrsb) // LDRSB Rd, [Rn, Rm]
FASTINTERP_OP(ThumbLdrsh) // LDRSH Rd, [Rn, Rm]

// SP-relative load/store (format: 1001x Rd imm8)
FASTINTERP_OP(ThumbLdrSp) // LDR Rd, [SP, #imm8*4]
FASTINTERP_OP(ThumbStrSp) // STR Rd, [SP, #imm8*4]

// PC-relative load (format: 01001 Rd imm8)
FASTINTERP_OP(ThumbLdrPc) // LDR Rd, [PC, #imm8*4]

// Add to SP/PC (format: 1010x Rd imm8)
FASTINTERP_OP(ThumbAddPcImm) // ADD Rd, PC, #imm8*4 (ADR)
FASTINTERP_OP(ThumbAddSpImm) // ADD Rd, SP, #imm8*4

// Adjust SP (format: 10110000x imm7)
FASTINTERP_OP(ThumbAddSpImm7) // ADD SP, #imm7*4
FASTINTERP_OP(ThumbSubSpImm7) // SUB SP, #imm7*4

// Push/Pop (format: 1011x10x reg_list)
FASTINTERP_OP(ThumbPush) // PUSH {reg_list}
FASTINTERP_OP(ThumbPop)  // POP {reg_list}

// Load/Store Multiple (format: 1100x Rn reg_list)
FASTINTERP_OP(ThumbLdmia) // LDMIA Rn!, {reg_list}
FASTINTERP_OP(ThumbStmia) // STMIA Rn!, {reg_list}

// Conditional branch (format: 1101 cond imm8)
FASTINTERP_OP(ThumbBCond) // B<cond> label

// Unconditional branch (format: 11100 imm11)
FASTINTERP_OP(ThumbB) // B label

// Software interrupt
FASTINTERP_OP(ThumbSwi) // SWI imm8

// Sign/Zero extend (format: 10110010xx Rm Rd)
FASTINTERP_OP(ThumbSxth) // SXTH Rd, Rm
FASTINTERP_OP(ThumbSxtb) // SXTB Rd, Rm
FASTINTERP_OP(ThumbUxth) // UXTH Rd, Rm
FASTINTERP_OP(ThumbUxtb) // UXTB Rd, Rm

// Byte reversal (format: 10111010xx Rm Rd)
FASTINTERP_OP(ThumbRev)   // REV Rd, Rm
FASTINTERP_OP(ThumbRev16) // REV16 Rd, Rm
FASTINTERP_OP(ThumbRevsh) // REVSH Rd, Rm

// =========================================================================
// Thumb32 opcodes (BL, VFP, etc.)
// =========================================================================
FASTINTERP_OP(ThumbBl) // BL label (Thumb32)
FASTINTERP_OP(ThumbBlxImm) // BLX label (Thumb32)

// =========================================================================
// Fused instruction opcodes
// =========================================================================
// ARM and Thumb share normalized register/immediate operands.
FASTINTERP_OP(FusedSubsBcc)
FASTINTERP_OP(FusedAddsBcc)
FASTINTERP_OP(FusedCmpBcc)
FASTINTERP_OP(FusedCmnBcc)
FASTINTERP_OP(FusedTstBcc)
FASTINTERP_OP(FusedTeqBcc)
FASTINTERP_OP(FusedAddCmpBcc)
FASTINTERP_OP(FusedLdrPair)
FASTINTERP_OP(FusedStrPair)
FASTINTERP_OP(UnrolledSubsLoop)
FASTINTERP_OP(UnrolledCmpLoop)

// Coprocessor (CP15)
FASTINTERP_OP(Mrc) // MRC p15, ... (read CP15 register)
FASTINTERP_OP(Mcr) // MCR p15, ... (write CP15 register)

// Exclusive load/store
FASTINTERP_OP(Ldrex)  // LDREX Rd, [Rn]
FASTINTERP_OP(Strex)  // STREX Rd, Rm, [Rn]
FASTINTERP_OP(Ldrexb) // LDREXB
FASTINTERP_OP(Strexb) // STREXB
FASTINTERP_OP(Ldrexh) // LDREXH
FASTINTERP_OP(Strexh) // STREXH
FASTINTERP_OP(Ldrexd) // LDREXD Rt, Rt+1, [Rn]
FASTINTERP_OP(Strexd) // STREXD Rd, Rm, Rm+1, [Rn]
FASTINTERP_OP(Clrex)  // CLREX

// Doubleword load/store
FASTINTERP_OP(Ldrd) // LDRD Rd, Rd+1, [Rn, #offset]
FASTINTERP_OP(Strd) // STRD Rd, Rd+1, [Rn, #offset]

// Halfword multiplies (misc space; x/y half selectors in mul.flags)
FASTINTERP_OP(Smulxy)  // SMUL<x><y> Rd, Rm, Rs
FASTINTERP_OP(Smlaxy)  // SMLA<x><y> Rd, Rm, Rs, Rn (sets Q on accumulate overflow)
FASTINTERP_OP(Smulwy)  // SMULW<y> Rd, Rm, Rs
FASTINTERP_OP(Smlawy)  // SMLAW<y> Rd, Rm, Rs, Rn (sets Q on accumulate overflow)
FASTINTERP_OP(Smlalxy) // SMLAL<x><y> RdLo, RdHi, Rm, Rs

// =========================================================================
// Decode-time specialized opcodes
// =========================================================================
// Imm-offset load/store: decode guarantees offset addressing mode,
// immediate offset, rd != 15, rn != 15 (generic opcodes keep the rest)
FASTINTERP_OP(LdrImm)  // LDR Rd, [Rn, #imm]
FASTINTERP_OP(StrImm)  // STR Rd, [Rn, #imm]
FASTINTERP_OP(LdrBImm) // LDRB Rd, [Rn, #imm]
FASTINTERP_OP(StrBImm) // STRB Rd, [Rn, #imm]
FASTINTERP_OP(LdrHImm) // LDRH Rd, [Rn, #imm] (zero-extends, like LdrH)
FASTINTERP_OP(StrHImm) // STRH Rd, [Rn, #imm]

// ARM BLX immediate (always switches ARM->Thumb); target, LR, and
// destination mode are decode-time constants. Blx keeps the register form.
FASTINTERP_OP(BlxImm)

// =========================================================================
// PC-source elimination
// =========================================================================
// LDR literal: word load from an absolute address (ls.offset holds the
// absolute literal-pool address, precomputed at decode). rd==15 branches.
FASTINTERP_OP(LdrLit)

// PC-setup prefix: materializes the pipeline-adjusted PC (imm32) into
// regs[15] and falls through to the next slot. Decode inserts it before the
// rare instructions that read R15 as a source and cannot be folded to a
// constant, so the dispatch loop never has to keep regs[15] current.
// inst_size and ticks are 0 (the following real instruction carries both).
FASTINTERP_OP(PcSetup)
