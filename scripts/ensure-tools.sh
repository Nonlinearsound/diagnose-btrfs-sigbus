#!/usr/bin/env bash
# Check and optionally install missing diagnostic tools for diagnose-btrfs-sigbus.
# Default mode is strictly read-only (--check).
#
# Usage:
#   ensure-tools.sh [--check | --ask | --auto] [--tools smartctl,gdb,btrfs,nvme]

set -euo pipefail

MODE="check"
SELECTED_TOOLS=""
DEFAULT_TOOLS=(btrfs smartctl gdb nvme)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE="check"; shift ;;
    --ask)   MODE="ask"; shift ;;
    --auto)  MODE="auto"; shift ;;
    --tools)
      [[ $# -ge 2 ]] || { echo "Missing value for --tools" >&2; exit 1; }
      SELECTED_TOOLS="$2"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ensure-tools.sh [--check | --ask | --auto] [--tools tool1,tool2,...]

Modes:
  --check   Read-only check (default). Prints installed/missing status and exact install command.
  --ask     Interactively asks before installing each missing package.
  --auto    Installs missing packages automatically (only when explicitly requested by the user).

Supported tools: btrfs, smartctl, gdb, nvme
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

detect_pkg_mgr() {
  if command -v pacman >/dev/null 2>&1; then
    echo "pacman"
  elif command -v apt-get >/dev/null 2>&1; then
    echo "apt"
  elif command -v dnf >/dev/null 2>&1; then
    echo "dnf"
  elif command -v zypper >/dev/null 2>&1; then
    echo "zypper"
  elif command -v apk >/dev/null 2>&1; then
    echo "apk"
  else
    echo "unknown"
  fi
}

tool_tier() {
  case "$1" in
    btrfs|smartctl|gdb) echo "recommended" ;;
    nvme)               echo "optional" ;;
    *)                  echo "optional" ;;
  esac
}

tool_to_pkg() {
  local tool="$1"
  local mgr="$2"
  case "$tool" in
    btrfs)    echo "btrfs-progs" ;;
    smartctl) echo "smartmontools" ;;
    gdb)      echo "gdb" ;;
    nvme)     echo "nvme-cli" ;;
    *)        echo "$tool" ;;
  esac
}

install_cmd_preview() {
  local mgr="$1"
  shift
  local pkgs=("$@")
  case "$mgr" in
    pacman) echo "sudo pacman -S ${pkgs[*]}" ;;
    apt)    echo "sudo apt-get update && sudo apt-get install -y ${pkgs[*]}" ;;
    dnf)    echo "sudo dnf install -y ${pkgs[*]}" ;;
    zypper) echo "sudo zypper install -y ${pkgs[*]}" ;;
    apk)    echo "sudo apk add ${pkgs[*]}" ;;
    *)      echo "# Install packages manually: ${pkgs[*]}" ;;
  esac
}

run_install() {
  local mgr="$1"
  shift
  local pkgs=("$@")
  local sudo_prefix=()
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    sudo_prefix=(sudo)
  fi

  case "$mgr" in
    pacman)
      if [[ "$MODE" == "auto" ]]; then
        "${sudo_prefix[@]}" pacman -S --needed --noconfirm "${pkgs[@]}"
      else
        "${sudo_prefix[@]}" pacman -S --needed "${pkgs[@]}"
      fi
      ;;
    apt)
      "${sudo_prefix[@]}" apt-get update
      if [[ "$MODE" == "auto" ]]; then
        "${sudo_prefix[@]}" apt-get install -y "${pkgs[@]}"
      else
        "${sudo_prefix[@]}" apt-get install "${pkgs[@]}"
      fi
      ;;
    dnf)
      if [[ "$MODE" == "auto" ]]; then
        "${sudo_prefix[@]}" dnf install -y "${pkgs[@]}"
      else
        "${sudo_prefix[@]}" dnf install "${pkgs[@]}"
      fi
      ;;
    zypper)
      if [[ "$MODE" == "auto" ]]; then
        "${sudo_prefix[@]}" zypper --non-interactive install "${pkgs[@]}"
      else
        "${sudo_prefix[@]}" zypper install "${pkgs[@]}"
      fi
      ;;
    apk)
      "${sudo_prefix[@]}" apk add "${pkgs[@]}"
      ;;
    *)
      echo "Unsupported package manager. Please install manually: ${pkgs[*]}" >&2
      return 1
      ;;
  esac
}

PKG_MGR="$(detect_pkg_mgr)"
DISTRO="unknown"
if [[ -r /etc/os-release ]]; then
  DISTRO="$(awk -F= '/^PRETTY_NAME=/ { gsub(/^"|"$/, "", $2); print $2; exit }' /etc/os-release)"
fi

if [[ -n "$SELECTED_TOOLS" ]]; then
  IFS=',' read -r -a TOOLS <<< "$SELECTED_TOOLS"
else
  TOOLS=("${DEFAULT_TOOLS[@]}")
fi

echo "Distro:          $DISTRO"
echo "Package manager: $PKG_MGR"

MISSING_TOOLS=()
MISSING_PKGS=()
RECOMMENDED_MISSING_PKGS=()

for tool in "${TOOLS[@]}"; do
  tool="${tool// /}"
  [[ -n "$tool" ]] || continue
  pkg="$(tool_to_pkg "$tool" "$PKG_MGR")"
  tier="$(tool_tier "$tool")"
  if command -v "$tool" >/dev/null 2>&1; then
    printf '  %-10s [%-11s] installed (%s)\n' "$tool" "$tier" "$(command -v "$tool")"
  else
    printf '  %-10s [%-11s] MISSING   (package: %s)\n' "$tool" "$tier" "$pkg"
    MISSING_TOOLS+=("$tool")
    MISSING_PKGS+=("$pkg")
    if [[ "$tier" == "recommended" ]]; then
      RECOMMENDED_MISSING_PKGS+=("$pkg")
    fi
  fi
done

if [[ "${#MISSING_PKGS[@]}" -eq 0 ]]; then
  echo "All checked diagnostic tools are installed."
  exit 0
fi

echo ""
if [[ "${#RECOMMENDED_MISSING_PKGS[@]}" -gt 0 ]]; then
  echo "Install recommended missing tools:"
  echo "  $(install_cmd_preview "$PKG_MGR" "${RECOMMENDED_MISSING_PKGS[@]}")"
fi
echo "Install all missing tools:"
echo "  $(install_cmd_preview "$PKG_MGR" "${MISSING_PKGS[@]}")"

case "$MODE" in
  check)
    exit 0
    ;;
  ask)
    TO_INSTALL=()
    for i in "${!MISSING_TOOLS[@]}"; do
      tool="${MISSING_TOOLS[$i]}"
      pkg="${MISSING_PKGS[$i]}"
      tier="$(tool_tier "$tool")"
      read -r -p "Install '$pkg' (for $tool, $tier)? [y/N] " reply
      if [[ "$reply" =~ ^[YyJj]$ ]]; then
        TO_INSTALL+=("$pkg")
      fi
    done
    if [[ "${#TO_INSTALL[@]}" -eq 0 ]]; then
      echo "No packages selected. System left unchanged."
      exit 0
    fi
    run_install "$PKG_MGR" "${TO_INSTALL[@]}"
    ;;
  auto)
    echo "Installing missing packages automatically: ${MISSING_PKGS[*]}"
    run_install "$PKG_MGR" "${MISSING_PKGS[@]}"
    ;;
esac
