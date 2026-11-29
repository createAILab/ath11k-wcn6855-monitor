#!/bin/bash
# Monitor на встроенном Wi-Fi (патченный ath11k).
#   sudo ./mon.sh 11     включить monitor на канале 11 (2,4 ГГц: 1-13; 5 ГГц: 36-48, 149-165)
#   sudo ./mon.sh 6      сменить канал
#   sudo ./mon.sh stop   вернуть обычный Wi-Fi
# Пока включён monitor, интернета по Wi-Fi нет: держи телефон на кабеле.
[ "$(id -u)" = 0 ] || { echo "Запусти через sudo"; exit 1; }
if [ "$1" = "stop" ]; then
  pkill -x airodump-ng 2>/dev/null
  ip link set wlan0 down; iw dev wlan0 set type managed; ip link set wlan0 up
  nmcli dev set wlan0 managed yes; sync; echo "Wi-Fi в обычном режиме"; exit 0
fi
CH=${1:?Укажи канал, например: sudo ./mon.sh 11}
# После подключения к сети прошивка остаётся на её канале, и monitor не переключается.
# Помогает перезагрузка драйвера. Подключения ищем в журнале после последней загрузки драйвера.
if journalctl -k -b --no-pager | awk '/ath11k_pci .*: wcn6855 hw/{a=0} /wlan0: associated/{a=1} END{exit !a}'; then
  echo "wlan0 подключался к сети: перезагружаю драйвер (около 15 секунд)..."
  "$(dirname "$(readlink -f "$0")")/reload.sh" || { echo "ОШИБКА: драйвер не перезагружен, monitor не включаю"; exit 1; }
fi
# NetworkManager не должен трогать карту (иначе он меняет MAC, ищет сети и роняет интерфейс)
for i in 1 2 3; do
  nmcli dev set wlan0 managed no 2>/dev/null
  sleep 1
  [ "$(nmcli -g GENERAL.NM-MANAGED dev show wlan0 2>/dev/null)" = "нет" ] || \
  [ "$(LC_ALL=C nmcli -g GENERAL.NM-MANAGED dev show wlan0 2>/dev/null)" = "no" ] && break
done
if [ "$(iw dev wlan0 info | awk '/type/{print $2}')" != monitor ]; then
  ip link set wlan0 down
  iw dev wlan0 set type monitor || { echo "ОШИБКА: не удалось включить monitor"; exit 1; }
fi
ip link set wlan0 up
iw dev wlan0 set channel "$CH" || { echo "ОШИБКА: канал $CH не поддерживается или запрещён (DFS при monitor_dfs=0)"; exit 1; }
sync
if ! iw dev wlan0 info | grep -q "channel $CH "; then echo "ОШИБКА: канал не выставился"; iw dev wlan0 info; exit 1; fi
iw dev wlan0 info | grep -E 'type|channel'
echo "Готово. Например: sudo airodump-ng wlan0 -c $CH"
