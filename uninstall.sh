#!/bin/bash
# Удалить патч и вернуть оригинальный драйвер ядра.
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
for v in $(dkms status ath11k-wcn6855-monitor 2>/dev/null | sed -E 's#^[^/]+/([^,]+),.*#\1#' | sort -u); do
  dkms remove -m ath11k-wcn6855-monitor -v "$v" --all; rm -rf /usr/src/ath11k-wcn6855-monitor-$v
done
depmod -a; sync
echo "Removed. Reboot (or: sudo sh -c 'sync; modprobe -r ath11k_pci ath11k; modprobe ath11k_pci')"
