#!/bin/bash
# Перезагрузить драйвер без сборки и не дать wlan0 подключиться к сети.
#   sudo ./reload.sh
# Wi-Fi пропадёт. Если в журнале этой загрузки есть ошибки ядра, скрипт драйвер не выгружает.
[ "$(id -u)" = 0 ] || { echo "Запусти через sudo"; exit 1; }
errs() { journalctl -k -b --no-pager | grep -E 'PAGE_FAULT|WARNING:|BUG:|UBSAN|Oops|firmware crashed'; }
[ -z "$(errs)" ] || { echo "СТОП: в журнале есть ошибки ядра, драйвер не выгружаю"; errs | head; exit 2; }
nmcli dev disconnect wlan0 >/dev/null 2>&1; sleep 2; sync
modprobe -r ath11k_pci ath11k || { echo "не выгрузился"; exit 1; }
sync; sleep 3
modprobe ath11k_pci || { echo "не загрузился"; exit 1; }
# отключаем от NetworkManager сразу, как только появится интерфейс
for i in $(seq 1 150); do
  nmcli dev set wlan0 managed no >/dev/null 2>&1 && break
  sleep 0.2
done
sleep 4; sync
ip link show wlan0 >/dev/null 2>&1 || { echo "wlan0 не появился"; exit 1; }
[ -z "$(errs)" ] || { echo "после загрузки есть ошибки ядра"; errs | head; exit 3; }
echo "драйвер перезагружен, ошибок нет"
nmcli -t -f DEVICE,STATE dev | grep '^wlan0'
