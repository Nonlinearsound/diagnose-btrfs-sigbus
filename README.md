# diagnose-btrfs-sigbus

A portable [Agent Skill](https://agentskills.io) for evidence-based diagnosis of
Linux `SIGBUS` (`Bus error`) crashes caused by **Btrfs checksum corruption**
(`csum failed`, Crashpad `pread64: Input/output error (5)`), including guided
`btrfs scrub` and NVMe/SATA `smartctl` evaluation.

Compatible with **Antigravity (`agy`)**, **OpenCode**, **Hermes**, and any other
AI agent supporting the `SKILL.md` standard.

> Looking for broader Linux crash triage (OOM, ext4/XFS, MCE/EDAC, thermal,
> GPU, power)? See the companion skill:
> [`Nonlinearsound/diagnose-linux-hw-crash`](https://github.com/Nonlinearsound/diagnose-linux-hw-crash).

## What It Does

1. **Read-Only Evidence Collection (`scripts/collect-btrfs-sigbus.sh`):**
   - Collects `coredumpctl` crash history, resources (`free -h`, `df -h`), unique
     Btrfs `subvolid` mounts, drive models, and cross-boot Btrfs `csum failed`
     logs.
   - Extracts the faulting virtual address (`si_addr`) and `info proc mappings`
     via `gdb` (always cleaning up the temporary core file via `mktemp` +
     `trap`), computes `(si_addr - mapping_start) + map_offset`, and proves a
     byte-exact match against the kernel's `BTRFS csum failed ... off <bytes>`.
2. **Clear, Structured Reporting (`SKILL.md` & `references/interpretation.md`):**
   - Translates pasted errors line by line, separating root causes (`SIGBUS`)
     from benign/secondary Crashpad noise (`pread64: Input/output error (5)`,
     `elf_dynamic_array_reader: tag not found`).
   - Strictly separates **proven facts** from **deeper hardware hypotheses**.
   - Flags common false alarms explicitly (e.g., Btrfs swapfile scrub skip
     warnings, NVMe `<1.2` Admin Queue `Invalid Field in Command` log entries).
3. **Guided `btrfs scrub` & SMART Triage:**
   - Interprets `btrfs scrub` results (including snapshot retention and device
     stats reset).
   - Evaluates NVMe/SATA `smartctl` output and cleanly separates SSD failure
     from RAM bitflips and `Unsafe Shutdowns`.
4. **Controlled Tool Checks (`scripts/ensure-tools.sh`):**
   - Automatically detects your package manager (`pacman`, `apt`, `dnf`,
     `zypper`, `apk`) and checks for `btrfs`, `smartctl`, `gdb`, and optional
     `nvme`.
   - Strictly read-only by default (`--check`); supports interactive confirmation
     (`--ask`) or explicit automatic installation (`--auto`) only when chosen by
     the user.

## Installation

```bash
git clone https://github.com/Nonlinearsound/diagnose-btrfs-sigbus.git ~/Projects/diagnose-btrfs-sigbus
~/Projects/diagnose-btrfs-sigbus/install.sh
```

`./install.sh` automatically symlinks this skill into every detected agent
directory:
- `~/.agents/skills/diagnose-btrfs-sigbus` (Antigravity & OpenCode)
- `~/.gemini/config/skills/diagnose-btrfs-sigbus` (Antigravity global discovery across Git repos)
- `~/.hermes/skills/diagnose-btrfs-sigbus` (Hermes)
- `~/.config/opencode/skills/diagnose-btrfs-sigbus` (OpenCode, if `~/.config/opencode` exists)

Options:

```bash
./install.sh --agents       # ~/.agents/skills
./install.sh --antigravity  # ~/.gemini/config/skills
./install.sh --hermes       # ~/.hermes/skills
./install.sh --opencode     # ~/.config/opencode/skills
./install.sh --all          # create and link all four targets
./install.sh --uninstall    # remove symlinks created by this repo
```

## Usage

- **Automatic:** Paste a `SIGBUS` / `Bus error`, `BTRFS csum failed`,
  `btrfs scrub`, or `smartctl` output into Antigravity, OpenCode, or Hermes.
- **Explicit:** Invoke `/diagnose-btrfs-sigbus` (or ask the agent to use the
  `diagnose-btrfs-sigbus` skill).
- **Standalone script:** Run `./scripts/collect-btrfs-sigbus.sh [PID]` directly
  in a terminal for a read-only diagnostic report.
