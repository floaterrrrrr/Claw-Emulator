# ARM11 dispatch in Claw 1.2.0

## Which core runs

At the 1.1.0 base `09cf283`, the iOS targets set `STRICT_INTERPRETER=1`, `DISABLE_JIT=1` and `HAVE_FASTINTERP=1`. Cytrus selects `Core::FastInterp::ARM_FastInterp` in `ThirdParty/Cytrus/core/core.cpp` using `BuildConfig::UseFastInterpreter`. Both Xcode projects build the same ClawNative sources. The repository's CMake project belongs to Zstd.

FastInterp already used computed goto on this branch. The separate DynCom implementation uses `ARMul_State`, `NumInstrsToExecute`, `InterpreterMainLoop` and the SkyEye VFP handlers. Its range invalidation clears the translation cache. It remains unchanged. FastInterp exposes the same `ARM_Interface` but owns an `InterpreterState` and implements VFP in `handlers/arm_vfp.inc`. The ARM11 guest has no NEON instruction set. Host ARM64 arithmetic helpers remain available.

## Dispatch and timing

- `Run` looks up the guest PC in a four-way set-associative cache. `DecodeBlockInto` decodes ARM, Thumb and Thumb branch pairs, folds pipeline PC operands, and records tick costs. The existing ARM tick matcher, Thumb cost of one per decoded instruction and fused-handler cost table remain in use.
- The enum, label table and switch use the same ordered list in `fastinterp_opcodes.inc`. Clang and GCC select the label table. Other compilers, or builds defining `FASTINTERP_FORCE_SWITCH`, use the switch. The cached instructions contain opcodes and operands. The local table points exclusively to compiled C++ handlers.
- Registers, PC, execution mode and lazy CPSR flags stay local across links. Slow memory operations publish the current instruction PC and return to the scheduler after the transfer retires. SVC publishes the next PC and charges pending ticks once before entering the kernel, then reloads the possibly replaced context.
- Each link checks the remaining guest tick budget, mode and break state. Hot loops cap iterations by the same budget. A short final slice uses an uncached, unfused tail. A multi-cycle instruction retires as a unit. `Step` decodes one guest instruction and disables chaining.
- `System::InvalidateCacheRange` broadcasts to the cores. FastInterp poisons overlapping entries.

## Code changes

Correctness does not depend on a caller invalidating the right range. Each block keeps its original guest bytes, up to 132, and `CodeTracker` decides when to compare them again. A block verified in the current epoch runs without a comparison. These end the epoch:

- the start of every slice, which covers cheats, GPU transfers, DMA, state restores, other cores and any host pointer write made between slices
- every SVC, which covers memory mapping, unmapping, CRO loading and services
- every MMIO or GPU-cached RAM access, because the host may write guest memory during it
- a direct guest store to a host page that backs decoded code. Pages are marked by host address, so stores through a virtual alias count. Both pages of a straddling block are marked, and a page that a remap brings in is marked when its code is compared.

A new direct store path in a handler must call `ObserveStore`. A store into the running block also compares that block at once. A host thread that writes code while a slice runs is only noticed at the next boundary, so services must complete such work through the kernel. A page stays marked until the cache is cleared. If a game later uses it for data, stores to it cost extra comparisons but stay correct.

Links have no fixed count. The tick budget bounds them. SVC and MMIO accesses charge the elapsed ticks before calling the host, so a long chain never shows it a stale clock. GPU-cached RAM is plain memory with a flush, so that access stays in the block unless the flush changed the running code or something requested an exit.

## VFP rounding

Horizon starts each guest thread in round-toward-zero mode, with FZ and DN set. Scalar add, subtract, multiply and multiply-accumulate accept that mode and round-to-nearest. The host always computes in round-to-nearest. For round-toward-zero, the handler recovers the exact rounding error and steps the result one unit toward zero when needed. The interpreter never writes the host FPCR, so there is no mode to restore around SVCs, callbacks or early exits. Comparisons accept every rounding mode. NaNs, infinities, subnormals, underflow, overflow, short vectors, trapped exceptions and the two directed modes toward infinity use the bit-level reference.

## Regression checks

Run `bash Scripts/test-fastinterp-invalidation.sh` and `bash Scripts/test-threaded-arm11.sh` with a C++23 Clang or GCC host compiler. Both run in the Xcode Cloud post-clone script and the build check script.

The differential executable builds the production decoder, handlers, cache, CPU interface and tick matcher. It substitutes host services for the kernel, memory, timer, logging and serialization dependencies. Two CPU instances run the same machine code. The test checks that both dispatch paths actually ran, compares CPU state, memory and ticks, and asserts selected architectural results independently. It covers the user-mode PC and T-bit behavior of the 1.1.0 interpreter. It does not emulate privileged SPSR banks or validate full-system scheduling, GPU behavior, iOS packaging or device performance.

`bash Scripts/benchmark-arm11.sh [revision...]` times the production interpreter on small guest loops and compares the working tree with other git revisions. It reports host ratios only. `Scripts/benchmark.sh` times a mock dispatch loop and cannot detect interpreter regressions.
