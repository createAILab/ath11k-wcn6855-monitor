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
# NetworkManager не должен трогать карту (иначе он меняет MAC, ищет сети и роняет интерфейс)
for i in 1 2 3; do
  nmcli dev set wlan0 managed no 2>/dev/null
  sleep 1
  [ "$(nmcli -g GENERAL.NM-MANAGED dev show wlan0 2>/dev/null)" = "нет" ] || \
  [ "$(LC_ALL=C nmcli -g GENERAL.NM-MANAGED dev show wlan0 2>/dev/null)" = "no" ] && break
done
# mac80211 (ядро 6.16) отдаёт кадры monitor-интерфейсу только на частоте из
# chanreq его netdev. После подключения к сети или режима AP у wlan0 остаётся
# прежний канал, и на других частотах приём пуст. У нового netdev его нет.
if [ "$(iw dev wlan0 info | awk '/type/{print $2}')" != monitor ]; then
  PHY=phy$(cat /sys/class/net/wlan0/phy80211/index) || { echo "ОШИБКА: нет wlan0"; exit 1; }
  ip link set wlan0 down
  iw dev wlan0 del || { echo "ОШИБКА: не удалось удалить wlan0"; exit 1; }
  # новый netdev создаём как managed: интерфейс, созданный сразу в monitor,
  # NetworkManager не регистрирует, и после stop Wi-Fi не подключается
  iw phy "$PHY" interface add wlan0 type managed || { echo "ОШИБКА: не удалось создать wlan0"; exit 1; }
  # сразу после создания NetworkManager ещё держит объект старого netdev, а
  # новый берёт под управление позже: ждём и проверяем состояние дважды
  sleep 2
  for i in 1 2 3 4 5 6 7 8; do
    nmcli dev set wlan0 managed no >/dev/null 2>&1
    sleep 1
    case "$(nmcli -g GENERAL.STATE dev show wlan0 2>/dev/null)" in 10\ *) break;; esac
  done
  ip link set wlan0 down
  iw dev wlan0 set type monitor || { echo "ОШИБКА: не удалось включить monitor"; exit 1; }
fi
ip link set wlan0 up
iw dev wlan0 set channel "$CH" || { echo "ОШИБКА: канал $CH не поддерживается или запрещён (DFS при monitor_dfs=0)"; exit 1; }
sync
if ! iw dev wlan0 info | grep -q "channel $CH "; then echo "ОШИБКА: канал не выставился"; iw dev wlan0 info; exit 1; fi
iw dev wlan0 info | grep -E 'type|channel'
echo "Готово. Например: sudo airodump-ng wlan0 -c $CH"
