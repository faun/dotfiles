#!/usr/bin/env bash
# Seed machine-local files from their tracked examples on first setup. These
# files are never tracked in dotfiles, so an example is only copied when the
# target doesn't exist yet; an existing file is left untouched.

set -eou pipefail

cd "$(dirname "$0")" || exit 1
cd .. || exit 1
DIR="$(pwd)"

seed() {
  local source="$1" target="$2"
  if [[ -e "$target" || -L "$target" ]]; then
    echo "$target already exists, leaving it alone"
  else
    mkdir -p "$(dirname "$target")"
    cp "$source" "$target"
    echo "Seeded $target from $source"
  fi
}

seed "$DIR/local.sh.example" "${HOME:?}/.local.sh"
seed "$DIR/config/mise/config.toml.example" "${XDG_CONFIG_HOME:-$HOME/.config}/mise/config.toml"
seed "$DIR/config/zsh/completions.zsh.example" "${XDG_CONFIG_HOME:-$HOME/.config}/zsh/completions.zsh"
