#!/usr/bin/env bash
# Symlink diagnose-btrfs-sigbus into Antigravity / OpenCode / Hermes skill directories.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_NAME="diagnose-btrfs-sigbus"

MODE="auto"
UNINSTALL=0

for arg in "$@"; do
  case "$arg" in
    --agents)      MODE="agents" ;;
    --antigravity) MODE="antigravity" ;;
    --hermes)      MODE="hermes" ;;
    --opencode)    MODE="opencode" ;;
    --all)         MODE="all" ;;
    --uninstall)   UNINSTALL=1 ;;
    -h|--help)
      echo "Usage: $0 [--agents|--antigravity|--hermes|--opencode|--all] [--uninstall]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

TARGETS=()
case "$MODE" in
  agents)      TARGETS=("$HOME/.agents/skills") ;;
  antigravity) TARGETS=("$HOME/.gemini/config/skills") ;;
  hermes)      TARGETS=("$HOME/.hermes/skills") ;;
  opencode)    TARGETS=("$HOME/.config/opencode/skills") ;;
  all)         TARGETS=("$HOME/.agents/skills" "$HOME/.gemini/config/skills" "$HOME/.hermes/skills" "$HOME/.config/opencode/skills") ;;
  auto)
    TARGETS=("$HOME/.agents/skills")
    [[ -d "$HOME/.gemini/config" ]] && TARGETS+=("$HOME/.gemini/config/skills")
    [[ -d "$HOME/.hermes" ]] && TARGETS+=("$HOME/.hermes/skills")
    [[ -d "$HOME/.config/opencode" ]] && TARGETS+=("$HOME/.config/opencode/skills")
    ;;
esac

for target_dir in "${TARGETS[@]}"; do
  dst="$target_dir/$SKILL_NAME"
  if [[ "$UNINSTALL" -eq 1 ]]; then
    if [[ -L "$dst" && "$(readlink -f "$dst")" == "$(readlink -f "$REPO_DIR")" ]]; then
      rm -f "$dst"
      echo "Removed: $dst"
    fi
  else
    mkdir -p "$target_dir"
    if [[ -e "$dst" && ! -L "$dst" ]]; then
      echo "Skipping $dst (already exists and is not a symlink)" >&2
      continue
    fi
    ln -sfn "$REPO_DIR" "$dst"
    echo "Linked: $dst -> $REPO_DIR"
  fi
done
