#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# What the next terminal engine's own process costs, in its demo's window shown behind the others:
#   sh scripts/engine-cost.sh          a spinner's frame 12 times a second, as an agent prints while it works
#   sh scripts/engine-cost.sh quiet    a prompt and nothing after it
# Three spans of 8 s: CPU ms, wakeups and energy, each per second. Run it with nothing else of the demo's open.
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT
if [ "$1" = quiet ]; then
  printf '#!/bin/sh\nprintf "idle $ "\nexec sleep 600\n' > "$work/shell"
else
  cat > "$work/shell" <<'SPIN'
#!/bin/sh
i=0
while :; do
  case $((i % 4)) in 0) c='|';; 1) c='/';; 2) c='-';; 3) c='\\';; esac
  printf '\r%s working %d' "$c" "$i"
  i=$((i + 1))
  sleep 0.083
done
SPIN
fi
chmod +x "$work/shell"
(cd "$root/Packages/SoltzRender" && swift build -c release 2>&1 | grep -E "error:") && exit 1
SHELL="$work/shell" "$root/Packages/SoltzRender/.build/release/SoltzRenderDemo" --behind &
pid=$!
sleep 3
for _ in 1 2 3; do python3 -I "$root/scripts/energy.py" "$pid" 8; done
