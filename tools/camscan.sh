#!/bin/bash
# Поиск скрытых камер, жучков и трекеров: Wi-Fi (все рабочие каналы 2,4 и 5 ГГц) + Bluetooth.
#   sudo ./camscan.sh          5 минут Wi-Fi (45 частот) + 30 сек Bluetooth
#   sudo ./camscan.sh 600      10 минут Wi-Fi (точнее: камеры стримят постоянно)
# Во время скана интернета по Wi-Fi нет (держи телефон на кабеле). Не запускай параллельно airodump.
[ "$(id -u)" = 0 ] || { echo "Запусти через sudo"; exit 1; }
DIR=$(cd "$(dirname "$0")" && pwd)
pgrep -x airodump-ng >/dev/null && { echo "Сначала закрой airodump-ng (Ctrl+C)"; exit 1; }
exec python3 -I "$DIR/camscan.py" "${1:-300}" "$DIR/../scans"
