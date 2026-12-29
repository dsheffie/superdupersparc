# Instruction-fetch bus errors in the RTL (future plan, not started)

Status (2026-12-28): deferred. Do it only if a real workload needs it.

## The gap

The ISS (`interpret.cc`, the fetch path that calls `mmu_bus_error(..., is_exec)`)
models an instruction fetch whose translation succeeds but whose physical
address nothing answers:
- with the MMU on, trap 0x21 (instruction_access_error);
- the FSR records FT 5, AT 2 or 3 (instruction, by PSR.S) and BE; it does not
  set FAV, and the FAR is left alone (Viking 4.11.11.4, 4.13.4.3);
- Viking Table 4-10: a fetch error never replaces a pending data fault, and
  sets OW over a pending instruction fault;
- NF does not mask it;
- with the MMU off, it is recorded and does not trap; the fetched word (0)
  executes.

The RTL has none of this. A fill reply with `mem_rsp_bad` reaches the L1I as
`l1_mem_rsp_bad` (l2.sv `r_rsp_bad`), but only the L1D's uncached-load path
reads it. The L1I installs and executes whatever data came back. A zero word
is `unimp`, so the RTL would take trap 0x02 where the ISS takes 0x21.

`l1i.sv` `w_idev_fault` (machine.vh `SUN4M_IFETCH_PA`) already turns a
*translated* fetch from device space, meaning outside memory space and the
PROM, into an instruction access exception without a bus read. What is left:
- fetches with the MMU off;
- addresses in memory space (below 4 GB) where nothing answers, e.g. Kodiak's
  256 MB to 4 GB, which goes to the ARM window and bus-errors there.

## Why it can wait

No OS recovers from it:
- Linux sparc32: trap 0x21 is `BAD_TRAP` (ttable_32.S).
- NetBSD: `mem_access_fault4m` prints a diagnostic and, with FAV clear, uses
  the PC as the address; the result is a signal or a panic.

It takes broken code to hit it: a kernel bug, executing from mapped device
space, or firmware jumping into a hole. Until then, the ISS prints
`ISS: bad phys addr for ifetch: pa ... pc ...` (rate-limited, in both
superdupersparc and ss10sim), so a co-sim divergence after one is
self-explaining.

## Design: a bad bit that travels back with the reply

This is r9999's pattern: a faulting fetch becomes a pseudo-instruction
(`FETCH_ADDR_ERROR` / `FETCH_MISALIGNED`) that carries the fault to the ROB,
where it is taken precisely at retire.

1. **l2.sv.** Confirm that an L1I fill of an address nothing answers goes
   through `UNCACHE_LOAD`, where `n_rsp_bad = mem_rsp_bad` is already set, and
   that such a line is never installed in the L2. This is the one unknown:
   trace the cached-fill path for a non-RAM address first.
2. **l1i.sv.** On a fill reply with `l1_mem_rsp_bad`, do not install the line.
   Push that fetch alone with a new `bus_err` flag in `insn_fetch_t` and hold
   (`n_ihold`), as the `w_ifault` push does today. MMU off: record it, but use
   the data as returned (no trap), as the ISS does.
3. **core.sv.** The flagged fetch becomes a faulted ROB entry. At retire it
   takes trap 0x21; today `is_bus_err` always gives 0x29. Report it to the MMU
   through the fault port: FT 5, AT {0,1,S}, no FAV.
4. **mmu.sv.** Add the instruction class to the bus-error overwrite rule
   (currently data-only, `w_pend_data`).
5. **Tests.** `ooo_core` in ELF mode never bus-errors, so run the fetch cases
   of the clean-room bus-error test (`~/fpga/sparc_mmu_cleanroom/test`, cases
   5, 11 and 13) from ss10sim checkpoints. Then the OBP co-sim (no-diag NVRAM;
   the diag NVRAM never reaches memory sizing), and a Kodiak bitstream booting
   SunOS 4.1.4, Solaris 2.5.1, NetBSD 10.2 and NeXTSTEP 3.3.

The platforms already raise `mem_rsp_bad` for unassigned addresses (top.cc
`dev_line_access`, Kodiak's ARM window through ss10sim's sun4m.cc), so nothing
platform-side changes.
