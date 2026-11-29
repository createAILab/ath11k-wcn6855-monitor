#!/bin/bash
# Долгий тест переключения каналов (как all.sh). Состояние пишется на диск каждые 15 с.
DIR=$(cd "$(dirname "$0")" && pwd); SEC=${1:-600}; HOP=${2:-2000}; LOG=$DIR/soak.log; : > $LOG; echo "hop $HOP ms" >> $LOG
pgrep -x airodump-ng >/dev/null && { echo "airodump уже запущен"; exit 1; }
dmesg -C
"$DIR/mon.sh" 1 >/dev/null || { echo "mon.sh failed" >> $LOG; exit 1; }
timeout $SEC airodump-ng wlan0 -f $HOP -C "$("$DIR/freqs.sh")" --output-format csv -w $DIR/scans/soak --write-interval 10 >/dev/null 2>&1 &
AP=$!
T0=$(date +%s)
while kill -0 $AP 2>/dev/null; do
  echo "$(date +%T) +$(( $(date +%s)-T0 ))s $(iw dev wlan0 info | grep -oE 'channel [0-9]+ \([0-9]+ MHz\)') ошибок=$(dmesg | grep -cE 'PAGE_FAULT|WARNING|timeout|fail') load=$(cut -d' ' -f1 /proc/loadavg)" >> $LOG
  dmesg | grep -E 'PAGE_FAULT|WARNING|timeout|fail' | tail -3 >> $LOG
  sync; sleep 15
done
echo "ГОТОВО $(date +%T)" >> $LOG
"$DIR/mon.sh" stop >/dev/null; sync
