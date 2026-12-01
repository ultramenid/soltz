#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# What the running Soltz's window costs the window server: its share of a core with Soltz hidden and with it shown,
# three times each in turn, 6 s a reading. The difference is the window's; everything else on screen is in both.
# Soltz is out of sight for half of some forty seconds and comes back by itself. Leave the screen alone meanwhile.
pid=$(ps -axo pid=,comm= | awk '/build\/Soltz.app\/Contents\/MacOS\/Soltz$/ { print $1; exit }')
[ -n "$pid" ] || { echo "Soltz (build/Soltz.app) is not running" >&2; exit 1; }
ws=$(pgrep -x WindowServer)
hide() { osascript -l JavaScript -e "ObjC.import('AppKit'); var a = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); $1 == 1 ? a.hide : a.unhide;" >/dev/null; }
server() { top -l 2 -s 6 -pid "$ws" -stats cpu | tail -1; }
trap 'hide 0' EXIT
for _ in 1 2 3; do
  hide 1; sleep 1; echo "hidden: window server $(server)%"
  hide 0; sleep 1; echo "shown:  window server $(server)%"
done
