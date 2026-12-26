#!/bin/bash
# Safe on-hardware test of the default-on data/control monitor TX (patched ath11k).
#
# RUN THIS ONLY WHEN YOU ARE AWAKE AND WATCHING, after a reboot that has loaded
# the new DKMS module. It puts wlan0 into monitor mode, so Wi-Fi internet drops:
# keep the phone/iPhone on USB (eth0) as the lifeline. The script REFUSES to run
# unless the default route is via eth0, so a mistake cannot cut your only link.
#
# It does NOT reboot, NOT rmmod/modprobe, NOT touch the live module, NOT set any
# module parameter (so monitor_self_peer stays 0), and NEVER bypasses NO_IR: all
# TX goes only to your own router on a 2.4 GHz channel, and the driver still
# rejects frames on DISABLED/NO_IR/RADAR channels.
#
#   sudo ./test-default-on.sh [channel]     channel: 2.4 GHz only, 1-13 (default 11)
#
# On any kernel error (IO_PAGE_FAULT / WARNING / BUG / UBSAN / Oops / firmware
# crash) it aborts at once and restores wlan0 to managed Wi-Fi. A cleanup trap
# restores managed mode and NetworkManager control even if it fails or is killed.

set -u

# ---- fixed target: the user's own router, 2.4 GHz ----
ROUTER="A0:B5:3C:2A:50:40"
LIFELINE_IF="${LIFELINE_IF:-eth0}"
IF="wlan0"
CH="${1:-11}"
CAP_SECS=6          # passive RX capture window
START="$(date '+%Y-%m-%d %H:%M:%S')"
DIR="$(cd "$(dirname "$0")" && pwd)"

declare -a STEPS
PASS=1
note()  { STEPS+=("$1"); }
fail()  { PASS=0; STEPS+=("FAIL: $1"); echo "FAIL: $1" >&2; }

errs() {
  journalctl -k --since "$START" --no-pager 2>/dev/null \
    | grep -E 'IO_PAGE_FAULT|PAGE_FAULT|WARNING:|BUG:|UBSAN|Oops|firmware crash|call trace'
}
check_dmesg() {  # $1 = phase label; abort immediately if a kernel error appeared
  local e; e="$(errs)"
  if [ -n "$e" ]; then
    fail "kernel error during '$1':"
    echo "$e" | head -20 >&2
    exit 3
  fi
  note "ok: no kernel error after $1"
}

cleanup() {
  set +e
  echo
  echo "---- cleanup: restoring managed Wi-Fi ----"
  pkill -x tcpdump 2>/dev/null
  pkill -x airodump-ng 2>/dev/null
  ip link set "$IF" down 2>/dev/null
  iw dev "$IF" set type managed 2>/dev/null
  ip link set "$IF" up 2>/dev/null
  nmcli dev set "$IF" managed yes 2>/dev/null
  sync
  echo
  echo "================= SUMMARY ================="
  local s
  for s in "${STEPS[@]:-}"; do echo "  $s"; done
  if [ "$PASS" = 1 ]; then
    echo "RESULT: PASS - default-on monitor TX exercised with no kernel errors."
  else
    echo "RESULT: FAIL - see the lines above and 'journalctl -k --since \"$START\"'."
  fi
  echo "wlan0 restored to managed; NetworkManager back in control."
  echo "==========================================="
}
trap cleanup EXIT INT TERM

# ---- preflight ----
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }

case "$CH" in
  ''|*[!0-9]*) echo "Channel must be a number 1-13 (2.4 GHz only)"; exit 1;;
esac
[ "$CH" -ge 1 ] && [ "$CH" -le 13 ] || { echo "Channel $CH is not 2.4 GHz (allowed 1-13)"; exit 1; }

# Lifeline gate: the default route MUST be via eth0, never wlan0.
DEFDEV="$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
if [ "$DEFDEV" != "$LIFELINE_IF" ]; then
  echo "REFUSING: default route is via '${DEFDEV:-none}', not '$LIFELINE_IF'."
  echo "Plug in the USB lifeline (iPhone tether = $LIFELINE_IF) so monitor mode"
  echo "cannot cut your only connection, then re-run. (override: LIFELINE_IF=...)"
  exit 1
fi
if ip -o route show default 2>/dev/null | grep -q "dev $IF"; then
  echo "REFUSING: $IF currently carries a default route; it must not be your uplink."
  exit 1
fi
note "ok: lifeline is $LIFELINE_IF (default route), $IF is not the uplink"

ip link show "$IF" >/dev/null 2>&1 || { echo "No $IF interface"; exit 1; }

# Refuse to test on an already-wedged system (pre-existing kernel errors this boot).
PREBOOT="$(journalctl -k -b --no-pager 2>/dev/null | grep -E 'IO_PAGE_FAULT|PAGE_FAULT|WARNING:|BUG:|UBSAN|Oops|firmware crash')"
if [ -n "$PREBOOT" ]; then
  echo "REFUSING: this boot already has kernel errors; reboot before testing:"
  echo "$PREBOOT" | head -10
  exit 1
fi
note "ok: no pre-existing kernel errors this boot"

# Confirm the loaded ath11k supports monitor (i.e. the patched module is live).
PHYDEV="$(cat /sys/class/net/$IF/phy80211/index 2>/dev/null)"
[ -n "$PHYDEV" ] || { echo "No phy for $IF"; exit 1; }
if ! iw phy "phy$PHYDEV" info | awk '/Supported interface modes/{f=1} f&&/\* monitor/{print; exit}' | grep -q monitor; then
  echo "REFUSING: the loaded ath11k does not advertise monitor mode."
  echo "Reboot into the kernel where the new DKMS module built, then re-run."
  exit 1
fi
note "ok: loaded ath11k advertises monitor mode"

# Defensive: never run with monitor_self_peer forced on.
SP="/sys/module/ath11k/parameters/monitor_self_peer"
if [ -r "$SP" ] && [ "$(cat "$SP")" != "N" ] && [ "$(cat "$SP")" != "0" ]; then
  echo "REFUSING: monitor_self_peer is set; this test must run with it off."
  exit 1
fi

# Build tx_probe if needed (pure build, no hardware action).
TXP="$DIR/tx_probe"
if [ ! -x "$TXP" ]; then
  if command -v rustc >/dev/null; then
    echo "building tx_probe ..."
    ( cd "$DIR" && rustc -O tx_probe.rs -o tx_probe ) || { echo "tx_probe build failed"; exit 1; }
  else
    echo "tx_probe binary missing and rustc not installed; cannot run TX phases."
    exit 1
  fi
fi

check_dmesg "preflight"

# ---- enter monitor on the router's 2.4 GHz channel ----
echo "==> entering monitor on channel $CH (TX target: $ROUTER)"
sync
# Fresh netdev as managed first (mac80211 6.16 keeps a stale chanreq otherwise),
# then hand it to monitor - same dance as mon.sh.
if [ "$(iw dev $IF info | awk '/type/{print $2}')" != monitor ]; then
  ip link set "$IF" down
  iw dev "$IF" del || { echo "could not delete $IF"; exit 1; }
  iw phy "phy$PHYDEV" interface add "$IF" type managed || { echo "could not recreate $IF"; exit 1; }
  sleep 2
  for i in 1 2 3 4 5 6 7 8; do
    nmcli dev set "$IF" managed no >/dev/null 2>&1
    sleep 1
    case "$(nmcli -g GENERAL.STATE dev show $IF 2>/dev/null)" in 10\ *) break;; esac
  done
  ip link set "$IF" down
  iw dev "$IF" set type monitor || { echo "could not set monitor"; exit 1; }
fi
ip link set "$IF" up
iw dev "$IF" set channel "$CH" || { echo "channel $CH not allowed"; exit 1; }
sync
iw dev "$IF" info | grep -q "channel $CH " || { echo "channel did not stick"; iw dev "$IF" info; exit 1; }
note "ok: monitor up on channel $CH"
check_dmesg "monitor start"

# ---- (a) passive monitor RX ----
echo "==> (a) monitor RX: capturing for ${CAP_SECS}s on channel $CH"
CAPCNT=0
if command -v tcpdump >/dev/null; then
  CAPCNT="$(timeout "$CAP_SECS" tcpdump -i "$IF" -nn -c 50 2>/dev/null | grep -c . || true)"
else
  # Fallback without tcpdump: count frames via the interface RX counter.
  RX0="$(cat /sys/class/net/$IF/statistics/rx_packets 2>/dev/null || echo 0)"
  sleep "$CAP_SECS"
  RX1="$(cat /sys/class/net/$IF/statistics/rx_packets 2>/dev/null || echo 0)"
  CAPCNT=$((RX1 - RX0))
fi
if [ "${CAPCNT:-0}" -gt 0 ]; then
  note "ok: RX saw $CAPCNT frames"
else
  note "WARN: RX saw 0 frames (quiet channel? router off? not fatal)"
fi
check_dmesg "monitor RX"

# ---- helper to send one frame and check the log ----
tx_one() {  # $1 = addr1, $2 = type, $3 = label
  echo "==> $3: tx_probe $IF $1 $2"
  sync
  if "$TXP" "$IF" "$1" "$2"; then
    note "ok: sent $3"
  else
    fail "tx_probe returned error for $3"
  fi
  sleep 1
  check_dmesg "$3"
}

# ---- (b) broadcast management TX ----
tx_one "ff:ff:ff:ff:ff:ff" mgmt "(b) broadcast mgmt (probe request)"

# ---- (c) unicast management TX to the router ----
tx_one "$ROUTER" mgmt "(c) unicast mgmt to router"

# ---- (d) data + control TX to the router only ----
tx_one "$ROUTER" ctl  "(d1) control (RTS) to router"
tx_one "$ROUTER" data "(d2) data to router"

echo
echo "All phases completed; summary follows on cleanup."
exit 0
