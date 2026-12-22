#!/usr/bin/env zsh
set -euo pipefail

# Set directory of this file to SCRIPT_DIR
SCRIPT_DIR=${${(%):-%N}:A:h}

# Ensure base dirs exist
mkdir -p "$HOME/.local/bin"
mkdir -p "$HOME/.config"
mkdir -p "$HOME/.config/ghostty"
mkdir -p "$HOME/.config/karabiner"
mkdir -p "$HOME/.config/nvim"
mkdir -p "$HOME/.config/tmux"
mkdir -p "$HOME/.config/git"
mkdir -p "$HOME/.zsh"

echo "Restoring dotfiles and configs from repo to system…"

# ghostty config -> ~/.config/ghostty/
if [[ -d "$SCRIPT_DIR/ghostty" ]]; then
  mkdir -p "$HOME/.config/ghostty"
  cp -a "$SCRIPT_DIR/ghostty/." "$HOME/.config/ghostty/"
  echo "✓ ghostty/*"
fi

# karabiner -> ~/.config/karabiner/karabiner.json
if [[ -f "$SCRIPT_DIR/karabiner/karabiner.json" ]]; then
  cp "$SCRIPT_DIR/karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"
  echo "✓ karabiner.json"
fi

# .zshrc -> ~
if [[ -f "$SCRIPT_DIR/zsh/.zshrc" ]]; then
  cp "$SCRIPT_DIR/zsh/.zshrc" "$HOME/.zshrc"
  echo "✓ .zshrc"
fi

# nvim -> ~/.config/nvim
if [[ -d "$SCRIPT_DIR/nvim" ]]; then
  rsync -a --delete "$SCRIPT_DIR/nvim/" "$HOME/.config/nvim/"
  echo "✓ nvim"
fi

# tmux -> ~/.config/tmux
if [[ -d "$SCRIPT_DIR/tmux" ]]; then
  rsync -a --delete "$SCRIPT_DIR/tmux/" "$HOME/.config/tmux/"
  echo "✓ tmux"
fi

# gitignore -> ~/.config/git/ignore
if [[ -f "$SCRIPT_DIR/git/ignore" ]]; then
  cp "$SCRIPT_DIR/git/ignore" "$HOME/.config/git/ignore"
  git config --global core.excludesFile "$HOME/.config/git/ignore"
  echo "✓ git/ignore"
fi

# git performance config -> ~/.config/git/performance.conf
if [[ -f "$SCRIPT_DIR/git/performance.conf" ]]; then
  cp "$SCRIPT_DIR/git/performance.conf" "$HOME/.config/git/performance.conf"

  # Ensure the include exists once
  if ! git config --global --get-all include.path | grep -Fxq "$HOME/.config/git/performance.conf"; then
    git config --global --add include.path "$HOME/.config/git/performance.conf"
  fi

  echo "✓ git/performance.conf"
fi

# monorepo -> ~/.config/monorepo
if [[ -d "$SCRIPT_DIR/monorepo" ]]; then
  mkdir -p "$HOME/.config/monorepo"
  cp -a "$SCRIPT_DIR/monorepo/." "$HOME/.config/monorepo/"
  echo "✓ monorepo/*"
fi

# ccyank (used by the nvim and tmux yank bindings); reruns update it
if command -v cargo >/dev/null 2>&1; then
  if cargo install --quiet --locked --git https://github.com/pfnilsson/ccyank; then
    echo "✓ ccyank"
  else
    echo "⚠︎ ccyank install failed; yanks from Claude fall back to guessing" >&2
  fi
else
  echo "⚠︎ 'cargo' not found (install Rust via https://rustup.rs); skipping ccyank" >&2
fi

# Rectangle settings (macOS) -> com.knollsoft.Rectangle
if [[ -f "$SCRIPT_DIR/rectangle/RectangleSettings.plist" ]]; then
  if command -v defaults >/dev/null 2>&1; then
    # Import plist into Rectangle's domain
    defaults import com.knollsoft.Rectangle "$SCRIPT_DIR/rectangle/RectangleSettings.plist" || true
    echo "✓ Rectangle settings imported"
  else
    echo "⚠︎ 'defaults' not found; skipping Rectangle import" >&2
  fi
fi

# Spotlight must not index ~/Projects (macOS only).
check_spotlight_excludes_projects() {
  local dir="$HOME/Projects"
  [[ "$(uname -s)" == "Darwin" ]] || return 0
  [[ -d "$dir" ]] || return 0
  command -v mdfind >/dev/null 2>&1 || return 0

  # Nothing to do if Spotlight is off for the whole volume.
  if mdutil -s "$dir" 2>/dev/null | grep -qi "indexing disabled"; then
    echo "✓ Spotlight: indexing disabled for the volume"
    return 0
  fi

  # Ask the index itself: look up sampled files by exact name and see whether
  # Spotlight returns their path. (`mdfind -count "kMDItemFSName == '*'"` always
  # returns 0, and `mdls` reads attributes straight from disk even for files
  # that are not indexed, so neither works as the signal.)
  local -a sample
  sample=("${(@f)$(find "$dir" -maxdepth 4 -type f -not -path '*/.*' -not -name '*"*' 2>/dev/null | head -30)}")
  [[ -n "${sample[1]:-}" ]] || return 0

  local indexed=0 f
  for f in "${sample[@]}"; do
    if mdfind -onlyin "$dir" "kMDItemFSName == \"${f:t}\"" 2>/dev/null | grep -Fxq "$f"; then
      indexed=$((indexed + 1))
    fi
  done
  if [[ "$indexed" -eq 0 ]]; then
    echo "✓ Spotlight: ~/Projects is excluded"
    return 0
  fi

  local red="" yellow="" bold="" reset=""
  if [[ -t 1 ]]; then
    red=$'\e[1;97;41m'; yellow=$'\e[1;33m'; bold=$'\e[1m'; reset=$'\e[0m'
  fi
  echo
  echo "${red} ✗ SPOTLIGHT IS INDEXING ~/Projects ${reset}  (${indexed} of ${#sample} sampled files are indexed)"
  echo "${yellow}  This burns ~55% of a CPU core around the clock on the monorepo worktrees.${reset}"
  echo "${bold}  Fix (one-time, manual):${reset}"
  echo "    System Settings → Spotlight → Search Privacy → ${bold}+${reset} → add ${bold}~/Projects${reset}"
  echo "  Then re-run this script; it should print '✓ Spotlight: ~/Projects is excluded'."
  echo
  SPOTLIGHT_WARNING=1
}

SPOTLIGHT_WARNING=0
check_spotlight_excludes_projects || true

echo "All done ✅"
if [[ "$SPOTLIGHT_WARNING" == "1" ]]; then
  if [[ -t 1 ]]; then
    echo $'\e[1;33m⚠︎  Spotlight still indexes ~/Projects — see the warning above.\e[0m'
  else
    echo "⚠︎  Spotlight still indexes ~/Projects — see the warning above."
  fi
fi
