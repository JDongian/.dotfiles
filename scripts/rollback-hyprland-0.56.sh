#!/usr/bin/env bash
# Roll back to Hyprland 0.56 + the hyprlang config if the 0.57/Lua switchover
# goes badly. Run from a TTY (Ctrl+Alt+F2) or any terminal: sudo ./this-script
#
# 0.57 cannot read hyprlang at all (it always builds the Lua config manager,
# even for `-c foo.conf`), so reverting the config alone is not enough: this
# re-activates system generation 105 (2026-09-30), the last one on 0.56.
# Trade-off: that generation also carries Signal 8.21.0, whose build expired.
#
# The store path is pinned by /nix/var/nix/gcroots/hyprland-0.56-fallback so
# garbage collection cannot delete it. To go forward again afterwards, just
# `sudo ./deploy.sh` from master and re-login.
set -euo pipefail

GEN=/nix/store/z531ga1m7147nfmni04f79d5x9zg8rb5-nixos-system-obsidian-26.11.20260816.e5bdc4a

# Hand-restored hyprlang copies (see the TODO in hyprland.lua). Home Manager
# has no backupFileExtension, so these regular files would abort its
# activation where 105 wants to place its symlinks.
for f in /home/joshua/.config/hypr/{hyprland,monitor}.conf; do
    [ -L "$f" ] || rm -f "$f"
done

"$GEN/bin/switch-to-configuration" switch
echo ">>> on Hyprland 0.56 + hyprlang; log out and back in"
