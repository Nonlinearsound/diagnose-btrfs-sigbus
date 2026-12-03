---
name: diagnose-btrfs-sigbus
description: >-
  Diagnose Linux SIGBUS / Bus error crashes and Btrfs checksum corruption
  (csum failed, pread64 Input/output error, btrfs scrub uncorrectable errors,
  and NVMe/SATA SMART triage). Use when an application crashes with SIGBUS,
  Crashpad reports pread64 EIO, the kernel logs BTRFS csum failed / corrupt
  errors, or the user shares btrfs scrub or smartctl output for analysis.
---

# Diagnose Btrfs Checksum Corruption & SIGBUS Crashes

A repeatable, evidence-first runbook for investigating `SIGBUS` (`Bus error`)
crashes on Btrfs systems, proving whether a specific file block failed its
Btrfs checksum, evaluating `btrfs scrub` and `smartctl` output, and guiding the
user safely through remediation and hardware triage.

## Operating Rules

1. **Reply in the user's language.** These instructions are in English for
   portability; always write explanations and reports in the language the user
   used.
2. **Read-only by default.** Never delete files, install packages, reset device
   stats, or modify system configuration unless the user explicitly asks. End
   initial diagnostic reports by confirming that nothing on the system was
   changed.
3. **Protect core-dump privacy.** Core dumps contain raw process memory
   (tokens, passwords, private data). Always extract to a fresh `mktemp` path
   and delete it immediately via `trap 'rm -f "$core"' EXIT`.
4. **Separate proof from inference.** Never state a hypothesis as a fact.
   Clearly distinguish what logs, addresses, offsets, and counters **prove**
   from what you **infer** about deeper hardware causes.
5. **Call out false alarms explicitly.** Users often panic over harmless
   secondary messages (Crashpad `elf_dynamic_array_reader: tag not found`,
   Btrfs `skipping scrub ... due to active swapfile`, or NVMe `<1.2` Admin Queue
   `Invalid Field in Command` log entries). Explain clearly why they are benign.

## Missing Diagnostic Tools Policy

The collector script automatically runs `./scripts/ensure-tools.sh --check`
(strictly read-only) to detect the distro's package manager (`pacman`, `apt`,
`dnf`, `zypper`, `apk`) and identify missing tools (`smartctl`/`smartmontools`,
`gdb`, `btrfs-progs`, optional `nvme-cli`).

Whenever a missing tool is needed for a deeper check (such as `smartctl` for
SSD SMART health or `gdb` for core-dump offset proof):

1. **Never install packages silently on your own.** Always let the user decide
   how they want missing tools handled:
   - **Ask before installing (default):** Confirm each missing package first
     (or run `./scripts/ensure-tools.sh --ask --tools smartctl`).
   - **Automatic installation for this diagnosis:** Only if the user explicitly
     chooses automatic installation, run
     `./scripts/ensure-tools.sh --auto --tools <list>`.
   - **Manual / skip:** Provide the exact distro-specific install command
     printed by `ensure-tools.sh --check` so the user can install it themselves,
     or skip that step and proceed with available evidence.
2. **Only suggest what is actually needed.** For example, do not push optional
   `nvme-cli` when `smartmontools` already covers NVMe SMART triage.

---

## Workflow

### Phase 1: Collect Read-Only Evidence

Run the bundled read-only collector script (optionally passing a specific PID):

```bash
bash ./scripts/collect-btrfs-sigbus.sh [PID]
```

If running commands manually instead of the script, gather:

1. **Crash inventory & details:**
   - `coredumpctl list --no-pager` (identify whether `SIGBUS` is a one-off or a
     recurring pattern)
   - `coredumpctl info <pid> --no-pager` (confirm `Signal: 7 (BUS)`,
     `si_code: BUS_ADRERR`, exact timestamp, executable, and command line)
2. **Resource sanity check:**
   - `free -h` and `df -h` (rule out RAM/OOM or `/dev/shm` / tmpfs exhaustion)
3. **Kernel Btrfs & storage correlation:**
   - `journalctl -k --since "<crash-5s>" --until "<crash+5s>" --no-pager`
   - `journalctl -k --grep="BTRFS|csum failed|corrupt|uncleanly shut down" --no-pager`
   - Check earlier boots (`journalctl --list-boots` and `journalctl -b <idx> -k --grep="BTRFS"`)
     to see whether corruption affected **one** inode or **multiple** inodes/subvolumes.
4. **Subvolume resolution:**
   - `grep btrfs /proc/mounts` (map `subvolid` such as `256` -> `/@`, `257` -> `/@home`)
5. **Exact Core-Dump Offset Proof (the gold-standard check):**
   Extract `si_addr` and `info proc mappings` from the core dump using `gdb` in
   batch mode, find the file mapping `[start, end)` containing `si_addr`, and
   compute:
   ```text
   file_offset = (si_addr - mapping_start) + mapping_file_offset
   ```
   Compare the decimal value of `file_offset` directly against `off <bytes>` in
   the kernel's `BTRFS warning ... csum failed root <subvolid> ino <ino> off <bytes>`
   message. An exact byte match proves beyond doubt which file caused the crash.

### Phase 2: Deliver the Initial Diagnostic Report

Consult [interpretation.md](./references/interpretation.md) and structure your
response with high clarity and precision:

1. **Executive Summary** (1–2 sentences): State plainly whether this is an
   application/OS bug or a Btrfs filesystem/storage corruption issue.
2. **Error Message Breakdown (Line by Line)**: Translate every line the user
   pasted, clearly separating the root crash (`SIGBUS` / `BUS_ADRERR`) from
   secondary crash-reporter side effects (`pread64: Input/output error (5)`,
   `elf_dynamic_array_reader.h: tag not found`).
3. **Concrete Proof on This Machine**:
   - Exact faulting address, mapped file path, and computed decimal offset.
   - Exact matching Btrfs kernel log line (`root`, `ino`, `off`, `mirror 1`).
   - Recurrence count (e.g., *N* out of *N* `SIGBUS` crashes hitting the same
     corrupted offset).
   - Confirmation that RAM, swap, and disk space were not exhausted.
4. **System-Wide Context & Deeper Causes (Proof vs. Inference)**:
   - Report any **other** corrupted inodes/subvolumes found across boots, the
     Btrfs `corrupt` counter, and any `uncleanly shut down` journal warnings.
   - Explain what is **inferred** (e.g., RAM bitflips vs. SSD/NVMe issue vs.
     unclean shutdowns) without overstating certainty.
5. **Data-Loss Assessment & Recommended Next Steps**:
   - Classify the damaged file (disposable cache/Safe Browsing store vs. user
     data vs. system package file that can be reinstalled).
   - Give the exact safe remediation command for the corrupted file (only when
     the owning application is closed).
   - Recommend the two non-destructive verification commands for the user to
     run next:
     1. Full filesystem verification: `sudo btrfs scrub start -B /` followed by
        `journalctl -k --grep=BTRFS`
     2. Drive SMART check: `sudo smartctl -a /dev/nvme0` (or the actual block
        device; mention package installation if missing, e.g., `smartmontools`
        on Arch/Omarchy).
     3. Back up critical data before major repairs, and consider a RAM test
        (`MemTest86+`) if multiple independent checksum errors occurred.

### Phase 3: Interpret `btrfs scrub` Output (When User Shares It)

When the user replies with `btrfs scrub` output and kernel logs:

1. Check `Error summary` (`csum`, `Corrected`, `Uncorrectable`) and `Total to scrub`.
2. Match every scrub `checksum error at logical ... root <r> inode <i> offset <o>`
   against the previously identified file.
   - If `csum=1` and it matches **only** the already-known file: reassure the
     user that no other live file on the filesystem is currently corrupted, and
     explain that earlier corrupted inodes from past boots were already deleted
     or overwritten.
   - If additional inodes appear: resolve their paths (e.g. `sudo btrfs inspect-internal inode-resolve <ino> <mountpoint>`) and classify each (cache, package, or user data).
3. Explain `skipping scrub of block group ... due to active swapfile` as normal.
4. Remind the user about **Btrfs snapshots**: if a snapshot still references the
   corrupted extent, future scrubs will continue reporting that 1 error until
   the snapshot expires or is removed, even after deleting the live file.
5. Offer optional post-fix counter reset (`sudo btrfs device stats -z /`) so any
   **new** `corruption_errs` in the future are immediately visible.

### Phase 4: Interpret `smartctl` / NVMe SMART Output (When User Shares It)

Read [interpretation.md](./references/interpretation.md) before evaluating SMART
data. Always check and explain:

1. **Overall health & wear:** `SMART overall-health`, `Critical Warning`,
   `Available Spare`, `Percentage Used`, `Temperature`, `Data Units Written`,
   `Power On Hours`.
2. **Real media errors:** `Media and Data Integrity Errors` (NVMe) or
   `Reallocated_Sector_Ct` / `Current_Pending_Sector` / `Offline_Uncorrectable`
   (SATA).
3. **Benign NVMe Error Log entries:** Inspect the `Error Information` table
   before alarming the user. High `Error Information Log Entries` where entries
   are `SQId 0` (Admin Queue), `LBA 0`, `Invalid Field in Command` or
   `Invalid Namespace or Format` on older NVMe `<1.2` drives are **harmless**
   host-kernel feature probes, not data corruption.
4. **Power/shutdown hygiene:** Highlight elevated `Unsafe Shutdowns` (and
   correlate with `uncleanly shut down` journal entries).
5. **Synthesized Triage (RAM vs. SSD vs. Power):**
   - If `Media and Data Integrity Errors > 0` or `Critical Warning != 0`: drive
     hardware degradation is likely -> prioritize immediate backup & drive
     replacement.
   - If `Media and Data Integrity Errors == 0` and SMART `PASSED` despite
     multiple Btrfs `csum failed` events: explain clearly why **RAM bitflips**
     (corrupting data in memory between checksum calculation and disk write/read)
     become the leading suspect, alongside `Unsafe Shutdowns` on drives without
     power-loss protection.
6. **Practical Action Plan:** Give a concise 3-step closing checklist:
   (1) fix/delete the single corrupted file, (2) reset and monitor
   `btrfs device stats`, (3) run `MemTest86+` (especially if any new
   `corruption_errs` appear).
