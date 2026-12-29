# Provenance of scsi.cc (clean-room rewrite, 2026-12-28)

Written by the agent that did the rewrite. `work/` was its sealed work directory; `ref/scsi_oracle.ref` was the old implementation, compiled and run-only.

## How it was written
- I wrote scsi.cc from scratch. I did not open the previous scsi.cc or any
  QEMU/emulator/OS SCSI source.
- The only files I opened were `work/scsi.hh` (the interface) and
  `work/scsi_oracle.cc` (the harness). In my own scsi.cc and docs I describe
  the interface in my own words.
- I ran the reference `ref/scsi_oracle.ref` as a black box: I fed it scripts on
  stdin and read stdout and its stderr log line. I never read, disassembled,
  ran `strings` on, or debugged it. I never touched `sealed/` or `ref/scsi_ref.o`.

## Documents consulted
- ANSI X3.131-1994 SCSI-2, as the working draft X3T9.2 Project 375D,
  Revision 10L (7-SEP-93). I wrote most of the code from my own knowledge of
  this standard. To check the section numbers cited in the comments, I fetched
  only its cover sheet and table of contents from the HTML copy at
  https://www.staff.uni-mainz.de/tacke/scsi/ (SCSI2.html,
  SCSI2-contents.html, SCSI2-cover.html). Nothing was downloaded to disk.
  I used the standard for:
  - command opcodes and CDB layouts (groups 0/1/2)
  - allocation length (7.2.6), contingent allegiance (7.6), unit attention (7.9)
  - INQUIRY standard data (8.2.5.1), and the peripheral qualifier 3 / type 0x1f
    reply for an absent LUN
  - MODE SELECT/SENSE 6/10 (8.2.8-8.2.11), the page control field (8.2.10.x),
    mode parameters and the block descriptor (8.3.3)
  - REQUEST SENSE fixed sense format and key/ASC definitions (8.2.14, 8.2.14.3)
  - direct-access commands 9.2.x, and the disk pages: caching 9.3.3.1,
    flexible disk 9.3.3.2, read-write error recovery 9.3.3.6, rigid disk
    geometry 9.3.3.7
  - CD-ROM READ TOC (14.2.11), audio control (14.3.3.1), read error
    recovery (14.3.3.3)
- SPC (SCSI-3 primary commands): only the REPORT LUNS layout, from memory.
- MMC: only to name CD page 0x2a and the READ TOC format field in byte 2, from
  memory. The bytes themselves come from the black-box runs.

I did not consult or glimpse any patents.

## Black-box experiment categories
1. Sweeping every opcode 0x00-0xff on both device types, with zeroed and with
   0xff CDBs. This showed the supported set and that other opcodes fail with
   05/20/00.
2. Unit attention: each opcode as the first command after power-on or `r`.
   Also REQUEST SENSE while a UA is pending, and errors while a UA is pending.
3. LUN != 0 for every opcode, including INQUIRY and REQUEST SENSE, and the
   order of the LUN, UA and opcode checks.
4. Whether sense persists across GOOD commands, and how REQUEST SENSE clears it
   (including allocation length 0 and the DESC bit).
5. INQUIRY: EVPD, page code, CmdDt and allocation-length truncation, on LUN 0
   and on other LUNs.
6. READ CAPACITY on images of many sizes (0 blocks up to more than 2^32
   blocks, sparse) at 512 and 2048 bytes. Also with PMI/LBA fields set.
7. READ/WRITE 6/10:
   - LBA bounds (end of disk, 0xffffffff, 32-bit wrap)
   - transfer length 0 (256 blocks for the 6-byte forms)
   - the LBA mask in the 6-byte CDB
   - read-only disk image versus CD-ROM write protect, and whether that check
     comes before the range check
   - write followed by read-back, short data-out padding, abandoned data-out
8. MODE SENSE 6/10: every page 0x00-0x3f x every PC x DBD x allocation length,
   on a writable disk, a read-only disk and a CD. Also geometry versus image
   size (cylinder formula and clamps), and the 24-bit overflow of the block
   descriptor block count.
9. MODE SELECT 6/10 on disk and CD:
   - block-descriptor length (0, 7, 8, 9, 16, 255, 16-bit)
   - block length values (512, 2048, 1024, 0, values above 16 bits)
   - parameter-list length shorter than header + descriptor
   - PF/SP bits and page bytes
   - effects seen through `s`, READ CAPACITY, MODE SENSE and READ TOC, and
     across `r`
10. READ TOC:
    - format from byte 2 versus byte 9 bits 7..6, and which wins
    - MSF bit, starting track, allocation length
    - lead-out with 512- versus 2048-byte blocks
    - MSF arithmetic overflow (minutes wrap, 32-bit frame wrap)
11. The no-op commands (TUR, REZERO, FORMAT UNIT, SEEK 6/10, RESERVE, RELEASE,
    START STOP, SEND DIAGNOSTIC, PREVENT/ALLOW, VERIFY, SYNC CACHE) with all
    CDB bytes 0xff. Also that PREVENT and START STOP leave no visible state.
12. REPORT LUNS and READ DEFECT DATA: allocation lengths and echoed fields.
13. The differential test `difftest.py`. It uses seeded random CDB scripts,
    systematic sweeps, resets and errors mixed in, and several image sizes
    (0 B to about 8 TB sparse). It also covers power_on_bs default/512/2048
    and a read-only disk. It compares stdout and the final image bytes.

## Forbidden material glimpsed
None, apart from what any run of the reference prints by design:
- its stderr log lines ("scsi: disk '...': N 512-byte blocks",
  "(read-only)", "scsi: unhandled CDB opcode 0x..", "scsi: cannot open")
- the provided scsi.hh header comment, which says the original followed
  qemu 8.2's scsi-hd/scsi-cd. That comment is from the header I was given,
  not from QEMU code.

## Reference behaviours that I believe deviate from SCSI-2 (all reproduced)
1. Sense data is not cleared by a later successful command. It persists until
   REQUEST SENSE or the next error. SCSI-2 7.6 clears it on the next command
   from the same initiator.
2. REQUEST SENSE on LUN != 0 returns LOGICAL UNIT NOT SUPPORTED as data, with
   GOOD status. It leaves LUN 0's held sense alone.
3. REPORT LUNS is supported (SPC, not SCSI-2). It does not check the
   allocation length for the minimum of 16.
4. The unit attention is not reported to REPORT LUNS. SCSI-2 only exempts
   INQUIRY and REQUEST SENSE.
5. Commands with a nonzero LUN field in CDB byte 1 are not rejected. The
   byte-1 LUN is ignored.
6. Reserved CDB bits and fields are never checked. For example:
   - READ CAPACITY with PMI=0 and a nonzero LBA
   - VERIFY with BytChk=1 (no data-out phase is requested)
   - FORMAT UNIT with FmtData=1 (no parameter list is taken)
   - SEND DIAGNOSTIC with a parameter-list length
   - INQUIRY CmdDt
   - the control byte
   SCSI-2 says these should fail with ILLEGAL REQUEST / INVALID FIELD IN CDB.
7. READ(10)/WRITE(10) with an LBA past the end and transfer length 0 succeed
   when LBA == capacity. They fail when LBA > capacity.
8. MODE SENSE:
   - The CD-ROM never returns a block descriptor, even with DBD=0.
   - The CD-ROM's device-specific byte does not report WP.
   - A disk with 0 blocks returns no block descriptor.
   - A block count above 24 bits reads as 0.
   - The caching page reports WCE as changeable, but MODE SELECT never applies
     it.
   - The CD page 01 changeable mask has AWRE set, while the disk's mask is
     all zero.
9. MODE SELECT:
   - It never returns an error. It accepts parameter lists whose lengths don't
     match, any header, any page, and any block length.
   - Only a CD-ROM block length of exactly 512 or 2048 is applied. Anything
     else is ignored silently, instead of failing with INVALID FIELD IN
     PARAMETER LIST.
   - The disk ignores the descriptor entirely.
   - The PF/SP bits are ignored, so SP=1 does not fail with 05/39 the way
     MODE SENSE's saved page does.
10. INQUIRY on a nonexistent LUN returns a version byte of 0 and response
    format 0.
11. READ TOC:
    - It ignores the starting track number. It does not fail for a track
      greater than the last track.
    - Byte 9 bits 7..6 override the byte-2 format.
    - The MSF lead-out wraps the minutes byte modulo 256, and the frame
      count is computed modulo 2^32.
12. READ CAPACITY saturates the last LBA at 0xffffffff instead of returning a
    truncated value. It returns 0 for an empty medium. SCSI-2 has no defined
    answer for either case.
13. Commands on an empty (0-block) medium succeed, except range-checked
    READ/WRITE. There is no NOT READY / MEDIUM NOT PRESENT.
14. The identity strings name a "QEMU" vendor and products, with revision
    "2.5+". This is observable behaviour, reproduced byte for byte.
