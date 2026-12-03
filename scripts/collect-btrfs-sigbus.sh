#!/usr/bin/env bash
# Read-only evidence collector for SIGBUS & Btrfs checksum corruption crashes.
# Leaves the system completely untouched and cleans up any temporary core file.

set -uo pipefail

TARGET_PID="${1:-}"
TMP_CORE=""

cleanup() {
  if [[ -n "$TMP_CORE" && -f "$TMP_CORE" ]]; then
    rm -f "$TMP_CORE"
  fi
}
trap cleanup EXIT

section() {
  printf '\n==================== %s ====================\n' "$1"
}

section "SYSTEM RESOURCES"
free -h 2>&1 || true
echo ""
df -h 2>&1 || true

section "BTRFS SUBVOLUME MOUNTS (UNIQUE)"
awk '$3 == "btrfs" {
  dev=$1; mnt=$2; opts=$4
  subvol=""; subvolid=""
  n=split(opts, arr, ",")
  for (i=1; i<=n; i++) {
    if (arr[i] ~ /^subvolid=/) subvolid=arr[i]
    if (arr[i] ~ /^subvol=/) subvol=arr[i]
  }
  key=dev " " subvolid " " subvol
  if (!(key in seen)) {
    seen[key]=1
    printf "%s  %-14s  %-16s  (e.g. %s)\n", dev, subvolid, subvol, mnt
  }
}' /proc/mounts 2>/dev/null || echo "No btrfs mounts found"

section "NVME / BLOCK MODELS"
for dev in /sys/block/nvme* /sys/block/sd*; do
  [[ -e "$dev" ]] || continue
  name="$(basename "$dev")"
  model="$(cat "$dev/device/model" 2>/dev/null | xargs || echo "unknown")"
  printf '%s: %s\n' "$name" "$model"
done

section "RECENT CORE DUMPS"
if command -v coredumpctl >/dev/null 2>&1; then
  coredumpctl list --no-pager 2>&1 | tail -n 25 || true
else
  echo "coredumpctl not available"
fi

if [[ -z "$TARGET_PID" ]] && command -v coredumpctl >/dev/null 2>&1; then
  TARGET_PID="$(coredumpctl list --no-pager 2>/dev/null | awk '{
    for (i=4; i<NF; i++) {
      if ($i == "SIGBUS" && $(i+1) == "present") {
        pid = $(i-3)
      }
    }
  } END { print pid }')"
fi

if [[ -n "$TARGET_PID" ]] && command -v coredumpctl >/dev/null 2>&1; then
  section "TARGET SIGBUS COREDUMP INFO (PID $TARGET_PID)"
  INFO_OUT="$(coredumpctl info "$TARGET_PID" --no-pager 2>&1 || true)"
  echo "$INFO_OUT" | head -n 45

  EXEC_PATH="$(echo "$INFO_OUT" | awk -F': ' '/Executable:/ { print $2; exit }' | xargs)"
  CRASH_TS="$(echo "$INFO_OUT" | awk -F': ' '/Timestamp:/ { sub(/ \(.*/, "", $2); print $2; exit }' | xargs)"
  echo ""
  echo "Parsed Executable: ${EXEC_PATH:-unknown}"
  echo "Parsed Timestamp:  ${CRASH_TS:-unknown}"

  if [[ -n "$EXEC_PATH" && -x "$EXEC_PATH" ]] && command -v gdb >/dev/null 2>&1; then
    section "CORE DUMP FAULT ADDRESS & MAPPING OFFSET PROOF"
    TMP_CORE="$(mktemp -t btrfs-sigbus-XXXXXX.core)"
    if coredumpctl dump "$TARGET_PID" --output="$TMP_CORE" >/dev/null 2>&1; then
      GDB_OUT="$(gdb -q "$EXEC_PATH" "$TMP_CORE" -batch \
        -ex 'set debuginfod enabled off' \
        -ex 'p $_siginfo._sifields._sigfault.si_addr' \
        -ex 'info proc mappings' 2>&1 || true)"

      SI_ADDR="$(echo "$GDB_OUT" | awk '/^\$1 = / { print $NF; exit }')"
      echo "Faulting si_addr: ${SI_ADDR:-unresolved}"

      if [[ -n "$SI_ADDR" && "$SI_ADDR" =~ ^0x[0-9a-fA-F]+$ ]]; then
        python3 - "$SI_ADDR" <<'PY' "$GDB_OUT"
import sys, re

si_addr = int(sys.argv[1], 16)
gdb_out = sys.argv[2]

pattern = re.compile(r'^\s*(0x[0-9a-fA-F]+)\s+(0x[0-9a-fA-F]+)\s+(0x[0-9a-fA-F]+)\s+(0x[0-9a-fA-F]+)\s+(.*)$')
matched = False
for line in gdb_out.splitlines():
    m = pattern.match(line)
    if not m:
        continue
    start = int(m.group(1), 16)
    end = int(m.group(2), 16)
    map_off = int(m.group(4), 16)
    fpath = m.group(5).strip()
    if start <= si_addr < end:
        file_off = (si_addr - start) + map_off
        print(f"Matched mapping:  {hex(start)} - {hex(end)} (map offset {hex(map_off)})")
        print(f"Mapped file:      {fpath}")
        print(f"Computed offset:  {hex(file_off)} = {file_off} bytes (decimal)")
        matched = True
        break

if not matched:
    print("No file-backed mapping matched si_addr.")
PY
      fi
    else
      echo "Failed to extract core dump for PID $TARGET_PID"
    fi
  else
    echo "Skipping GDB offset proof (gdb or executable unavailable)."
  fi
fi

section "KERNEL BTRFS & CORRUPTION LOGS (CURRENT BOOT)"
journalctl -k --grep="BTRFS|csum failed|corrupt|uncleanly shut down|I/O error|nvme.*err|Hardware Error|EDAC|mce" --no-pager 2>&1 | tail -n 80 || true

section "BTRFS CSUM FAILURES ACROSS RECENT BOOTS"
if command -v journalctl >/dev/null 2>&1; then
  for b in 0 -1 -2 -3 -4 -5; do
    out="$(journalctl -b "$b" -k --grep="csum failed" --no-pager 2>/dev/null || true)"
    if [[ -n "$out" && "$out" != "-- No entries --" ]]; then
      echo "--- Boot $b (unique root/ino/off) ---"
      echo "$out" | awk '{
        ts=$1" "$2" "$3
        idx=index($0, "csum failed")
        if (idx > 0) {
          key=substr($0, idx)
          if (!(key in seen)) {
            seen[key]=1
            first[key]=ts
          }
          count[key]++
        }
      } END {
        for (k in count) {
          printf "  [%dx, first %s] %s\n", count[k], first[k], k
        }
      }'
    fi
  done
fi

section "AVAILABLE DIAGNOSTIC TOOLS"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -x "$SCRIPT_DIR/ensure-tools.sh" ]]; then
  "$SCRIPT_DIR/ensure-tools.sh" --check || true
else
  for tool in btrfs smartctl nvme gdb; do
    if command -v "$tool" >/dev/null 2>&1; then
      printf '%s: installed (%s)\n' "$tool" "$(command -v "$tool")"
    else
      printf '%s: NOT installed\n' "$tool"
    fi
  done
fi
