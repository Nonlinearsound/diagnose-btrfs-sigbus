# Interpretation Reference: Btrfs Checksum Corruption & SIGBUS

## 1. Decoding the Typical Error Signature

| Message | Role | Technical Meaning |
| --- | --- | --- |
| `Bus error (core dumped)` / `Signal: 7 (BUS)` `si_code: BUS_ADRERR` | **Root symptom** | The process accessed a memory-mapped (`mmap`) page backed by a file, and the kernel could not fault the page in due to an underlying I/O error or file truncation. |
| `pread64: Input/output error (5)` (Crashpad) | **Secondary effect** | After the process already crashed, Chromium/Electron's Crashpad handler tried to read `/proc/<pid>/mem` across the bad mapping and received `EIO` (errno 5). |
| `elf_dynamic_array_reader.h:64] tag not found` (Crashpad) | **Benign noise** | Crashpad walking ELF dynamic sections (often vDSO or minimal libraries) during crash capture. Not a crash cause. |
| `BTRFS warning: csum failed root <R> ino <I> off <O> csum <got> expected csum <exp> mirror 1` | **Smoking gun** | Btrfs verified the CRC32C/xxhash/SHA256 checksum of the read block and found a mismatch. Because `mirror 1` is the only copy (single profile), Btrfs refuses to hand corrupt data to userspace and returns `EIO`. |
| `BTRFS error: bdev <dev> errs: wr 0, rd 0, flush 0, corrupt <N>, gen 0` | **Counter** | Cumulative device error stats persisted in Btrfs metadata. `corrupt` increments every time a bad checksum is read (multiple retries during one crash can increment it several times at once). |

## 2. Proving File-to-Checksum Identity

When `gdb` inspects a `SIGBUS` core dump:

1. `p $_siginfo._sifields._sigfault.si_addr` gives the faulting virtual address
   (e.g., `0x7f0eb8970000`).
2. `info proc mappings` lists `Start Addr`, `End Addr`, `Size`, `Offset`, `File`.
3. Locate the row where `Start Addr <= si_addr < End Addr`.
4. Compute:
   ```text
   byte_offset = (si_addr - Start Addr) + Mapping Offset
   ```
5. Convert `byte_offset` from hex to decimal and compare with `off <bytes>` in
   `BTRFS warning ... csum failed ... off <bytes>`.

An exact byte match proves 100% that the mapped file at that exact offset is
the corrupted Btrfs inode—even if the sandbox or permissions prevent `find -inum`
from traversing that directory.

## 3. Distinguishing `SIGBUS` Causes

Not every `SIGBUS` is Btrfs corruption:

- **Btrfs `csum failed` at the exact crash second** -> Disk/filesystem checksum
  corruption (`EIO` on page fault).
- **No kernel storage errors, `/dev/shm` or `/tmp` at 100% (`df -h`)** -> Shared
  memory exhaustion (common with Chromium/Electron in small containers or tight
  `tmpfs` mounts).
- **Package update happened at the exact crash second** -> A mapped binary or
  shared library/asset was overwritten in-place or truncated during upgrade.
- **Unaligned access (`si_code: BUS_ADRALN`)** -> Application/compiler bug
  (rare on x86-64).

## 4. Interpreting `btrfs scrub` Output

- **`Error summary: csum=1`, `Uncorrectable: 1`**: Only one corrupted block
  exists across the entire scrubbed filesystem. Check `journalctl -k --grep=BTRFS`
  for the matching `root <R> inode <I> offset <O>`.
- **`skipping scrub of block group ... due to active swapfile`**: Completely
  normal. Btrfs swapfiles are `nodatacow`/`nodatasum` and are always skipped by
  scrub and balance.
- **Earlier corrupted inodes no longer appear in scrub**: The files that held
  those corrupted extents were deleted or overwritten since the earlier log
  entry. Still treat multiple historical independent `csum failed` events as a
  warning sign to check hardware (SMART + RAM).
- **Snapshots**: If a read-only snapshot (e.g., Snapper/Limine) still references
  the same physical extent as a deleted live file, `btrfs scrub` will continue
  reporting that extent until the snapshot is deleted/pruned.
- **Resetting stats**: `sudo btrfs device stats -z /` zeroes the persistent
  counters so subsequent `sudo btrfs device stats /` checks immediately reveal
  any *new* `corruption_errs`.

## 5. Interpreting SMART Output (NVMe & SATA)

### NVMe Drives (`smartctl -a /dev/nvme0`)

- **Healthy indicators:**
  - `SMART overall-health self-assessment test result: PASSED`
  - `Critical Warning: 0x00`
  - `Media and Data Integrity Errors: 0`
  - `Available Spare` well above `Available Spare Threshold` (typically 100% vs. 10%)
  - `Percentage Used` low (0–80%)
  - `Temperature` normal (typically 25–65 C)
- **Common False Alarm — `Error Information Log Entries`:**
  - Always inspect the actual `Error Information (NVMe Log 0x01)` rows!
  - Entries with `SQId = 0` (Admin Queue), `LBA = 0`, and messages like
    `Invalid Field in Command` or `Invalid Namespace or Format` on older
    NVMe `<1.2` drives (e.g., Samsung PM951) are **benign**: modern Linux
    kernels and tools probe newer NVMe commands/namespace queries that older
    firmware rejects. They do **not** indicate media corruption.
  - Real media issues appear on I/O queues (`SQId > 0`) with non-zero LBAs or
    status messages like `Unrecovered Read Error`, `Media and Data Integrity`,
    or `Internal Error`, accompanied by `Media and Data Integrity Errors > 0`.
- **Power & Shutdown Indicators:**
  - High `Unsafe Shutdowns` correlates with hard power-offs, freezes, or failed
    suspends (`journalctl`: `system.journal corrupted or uncleanly shut down`).
  - Very high `Power Cycles` relative to `Power On Hours` is common on laptops
    with aggressive NVMe APST / suspend power management and is usually benign
    by itself.

### SATA / AHCI Drives (`smartctl -a /dev/sda`)

- Watch `Reallocated_Sector_Ct`, `Current_Pending_Sector`,
  `Offline_Uncorrectable`, and `UDMA_CRC_Error_Count` (cable/controller issue).
  Any non-zero pending/uncorrectable sectors indicate real drive trouble.

### Package Availability

- **Arch Linux / Omarchy:** `sudo pacman -S smartmontools` (or `nvme-cli` for
  `sudo nvme smart-log /dev/nvme0`).
- **Debian / Ubuntu:** `sudo apt install smartmontools`.
- **Fedora:** `sudo dnf install smartmontools`.

## 6. RAM vs. SSD vs. Power Triage Matrix

| Btrfs `csum failed` | NVMe/SATA Media Errors | Kernel I/O Errors (`rd`/`wr`) | Most Likely Root Cause |
| --- | --- | --- | --- |
| 1+ blocks | `> 0` or `Critical Warning != 0` | Often `> 0` | **Failing SSD/HDD.** Back up immediately and replace drive. |
| Multiple distinct files/subvolumes over time | `0` (`PASSED`) | `0` | **RAM bitflips** (non-ECC memory flipping a bit before write or during read; SSD sees valid data and logs no media error) and/or **Unsafe Shutdowns** on a drive without power-loss protection. Recommend `MemTest86+` and monitoring `btrfs device stats`. |
| Single file right after crash/power loss | `0` (`PASSED`) | `0` | Possibly **unsafe shutdown / unflushed write** or isolated cosmic/RAM bitflip. Delete/restore file, zero stats, monitor. |
