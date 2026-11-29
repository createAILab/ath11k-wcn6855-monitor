#!/bin/bash
# Все каналы: 2,4 ГГц + 5 ГГц (включая DFS) + 6 ГГц. Выход: Ctrl+C. Потом: sudo ./mon.sh stop
[ "$(id -u)" = 0 ] || { echo "Запусти через sudo"; exit 1; }
DIR=$(cd "$(dirname "$0")" && pwd)
pgrep -x airodump-ng >/dev/null && { echo "airodump уже запущен в другом окне: закрой его (Ctrl+C)"; exit 1; }
"$DIR/mon.sh" 1 || exit 1
exec airodump-ng wlan0 --manufacturer -f 2000 -C "$("$DIR/freqs.sh")" "$@"
