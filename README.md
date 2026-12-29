# superdupersparc

An out-of-order SPARC V8 core in SystemVerilog, with the instruction-set
simulator and SPARCstation-20 (sun4m) device models used to check it.

- **RTL**: the core (`core.sv`, `exec.sv`, `decode_sparc.sv`, ...), its
  L1 caches and L2 (`l1i.sv`, `l1d.sv`, `l2.sv`) and an SRMMU modeled on
  the TI SuperSPARC (Viking) (`mmu.sv`, `tlb.sv`). The core started as a
  port of r9999, a MIPS out-of-order core, which itself grew out of
  rv64core.
- **`sparc_iss`**: the SPARC V8 instruction-set simulator (`interpret.cc`).
  It runs Linux user programs, bare-metal tests, and (`--rom`) Sun's OBP and
  whole operating systems on the sun4m device models.
- **`ooo_core`**: the Verilator model of the RTL, co-simulated against the ISS
  instruction by instruction (`top.cc`). It starts from an ELF or from an
  ss10sim checkpoint.
- **Kodiak** ([dsheffie/kodiak](https://github.com/dsheffie/kodiak)) is the
  SS-20 SoC around this core. It runs on an Ultra96-v2 FPGA and boots SunOS
  4.1.4, Solaris 2.5.1, NetBSD and NeXTSTEP 3.3.

## Building and testing

    make                          # ooo_core (Verilator + the checker ISS)
    sparc_tests/run.sh            # ISS tests (needs clang and binutils-sparc64-linux-gnu)
    sparc_tests/rtl_regress.sh    # directed RTL tests under co-sim
    sparc_tests/cosim_os.py ...   # co-sim from random points in an OS run

The ISS needs capstone and Boost (program_options, serialization). On macOS,
MacPorts provides those and libelf.

## Acknowledgments

The core is documented well enough to build from the manuals. The system
around it is not, and much of what this repository knows about the SS-20's
devices comes from other people's reverse engineering and driver work. We had
no SS-20 to test on, so their work stood in for the real hardware. Thank you:

- **QEMU** (https://www.qemu.org). The sun4m device models here (`esp.cc`,
  `sun4m.cc`, `tcx.cc`, `lance.cc`) are ports of QEMU's MIT-licensed models
  by Fabrice Bellard, Hervé Poussineau, Mark Cave-Ayland, Robert Reif,
  Jocelyn Mayer and Antony T. Curtis; see `LICENSES/MIT-QEMU.txt`. qemu's
  SS-20 machine running Sun's OBP was also the reference the ISS was
  validated against (`sparc_tests/obp_diff.sh`).
- **Linux**. The DBRI model (`dbri.cc`) follows the register and command
  semantics in Linux's `sound/sparc/dbri.c` (Rudolf Koenig, Brent Baccala,
  Martin Habets). The CG14 model (`cg14.cc`) uses the register layout in
  Linux's `drivers/video/fbdev/cg14.c` (David S. Miller). Only behaviour was
  taken; no driver code is in this tree.
- **NetBSD**. Its sparc kernel boots on the core, and its CG14 driver
  documents the pixel-depth modes `cg14.cc` uses.
- **OpenBIOS**, whose sparc32 firmware boots Linux on the ISS.
- **Sun's OpenBoot PROM 2.25** for the SS-10/20. It is what the ISS, the
  RTL and the FPGA boot. It is Sun's proprietary code and is not in this
  repository.
- **Texas Instruments and Sun's manuals**: the Viking (TMS390Z50) user
  documentation, the SPARC Architecture Manual Version 8 and the SPARC MBus
  interface specification. The SRMMU and its fault reporting follow them.
- **capstone** (Nguyen Anh Quynh and contributors) for the disassembler.
- **Dhrystone 2.1** (Reinhold P. Weicker), in `sparc_tests/dhrystone`.
- **Gaisler's GRLIB** LEON3 system tests. They are GPL, are downloaded at
  build time, and are not in this tree (`sparc_tests/grlib/build.sh`). Only
  the test binary is linked with them.
- **Csmith** (Xuejun Yang, Yang Chen, Eric Eide, John Regehr) generates the
  random C programs used for co-sim (`sparc_tests/csmith`).

## How this tree was kept clear of license problems

The goal is that the RTL contains no GPL or LGPL code, and that the C++
models say plainly where they came from.

- A provenance scan compared every file against the open-source projects it
  might draw on (QEMU, Linux, NetBSD, MAME, glibc). It used shared code
  n-grams, comment phrases and identifiers, then read each candidate pair
  side by side.
- Two LGPL-derived pieces turned up:
  - `osx_elf.h`, a copy of glibc's `elf.h` used only on macOS. It was
    removed; macOS builds use MacPorts' libelf instead.
  - `mmu_bus_error()` in `interpret.cc`, which followed QEMU's
    `sparc_raise_mmu_fault`. It was rewritten clean-room: the old body was
    sealed away, and a fresh agent that had never seen it wrote the new one
    from the Viking manual and SPARC V8 Appendix H, running the old binary
    only as a black box. The rewrite follows the Viking more closely than
    QEMU's model did (the BE bit, no CS for memory ASIs, the Table 4-10
    overwrite rules). The RTL was changed to match and re-verified by
    booting SunOS, Solaris, NetBSD and NeXTSTEP on the FPGA.
- `scsi.cc`, the SCSI disk and CD-ROM target, had been written to follow
  QEMU's LGPL `scsi-disk.c`. It was rewritten clean-room the same way: a
  fresh agent worked from the SCSI-2 standard and reproduced the old model's
  observable bytes through a compiled, run-only oracle. That includes the
  identity strings OSes and existing disk labels already know ("QEMU
  HARDDISK"), which are behaviour, not code. A differential test of about
  3.75 million commands found no differences. Its record is
  `docs/scsi-cleanroom-provenance.md`.
- The MIT ports from QEMU were already in the tree. They now carry QEMU's
  notices and copyright holders.
- The RTL matches QEMU's behaviour in a few places, for example the width of
  the ASI 0x4c breakpoint register and the MMU's reset state. Those were
  written fresh in SystemVerilog; no QEMU code was translated into the RTL.

## License

BSD 3-Clause (`LICENSE`), except the QEMU-derived device models, which keep
QEMU's MIT license (`LICENSES/MIT-QEMU.txt`).
