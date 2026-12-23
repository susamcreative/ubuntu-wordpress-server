#!/usr/bin/env bash
#
# update.sh — install all package updates, and update oh-my-zsh when it is there
#
# USAGE:  ./apps/update.sh
#
# Security updates install themselves (docs/Initial Setup.md). This gets the rest.
#
set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"
case "${1:-}" in -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;; esac
refuse_root

sudo apt update
sudo apt full-upgrade -y
sudo apt autoremove -y
sudo apt autoclean

zsh_dir="$HOME/.oh-my-zsh"
[ ! -x "$zsh_dir/tools/upgrade.sh" ] || ZSH="$zsh_dir" zsh "$zsh_dir/tools/upgrade.sh"
for dir in plugins/zsh-syntax-highlighting themes/powerlevel10k; do
    [ ! -d "$zsh_dir/custom/$dir" ] || git -C "$zsh_dir/custom/$dir" pull
done
[ ! -f /var/run/reboot-required ] || warning "Restart the server to finish: sudo reboot"
