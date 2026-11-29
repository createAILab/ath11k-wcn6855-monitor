# Monitor mode для Qualcomm WCN6855 / QCNFA765 (ath11k) в Linux

**Patch for the Linux `ath11k` driver that enables a working monitor mode on Qualcomm WCN6855
(QCNFA765, Wi-Fi 6E) cards: 2.4 GHz, 5 GHz including DFS, and 6 GHz.** English summary below.

В обычном ядре Linux monitor mode для этого чипа выключен (`supports_monitor = false`).
Если просто включить флаг, режим появляется, но работает плохо: компьютер виснет, канал не
переключается, обычный Wi-Fi ломается. Этот патч исправляет код драйвера, прошивку не трогает.

Проверено: Lenovo ThinkPad E16 Gen 2 (AMD), Kali Linux, ядро 6.16.8, прошивка
`WLAN.HSP.1.1-03125-QCAHSPSWPL_V1_V2_SILICONZ_LITE-3.6510.41`.

## Что работает
| Возможность | Статус |
|---|---|
| Monitor, приём кадров с radiotap | ✅ |
| 2,4 ГГц, каналы 1–13 | ✅ |
| 5 ГГц, каналы 36–48, 149–173 | ✅ |
| 5 ГГц DFS, каналы 52–64, 100–140 (только приём) | ✅ |
| 6 ГГц, PSC-каналы 5, 21, 37, 53, 69, 85 | ✅ |
| Смена канала на лету, airodump-ng с любой скоростью переключения (драйвер ограничивает до 0,5 с) | ✅ 10 мин при 0,25 с, 0 ошибок |
| Сила сигнала (PWR) в dBm | ✅ |
| Обычный Wi-Fi, когда monitor выключен | ✅ |
| Инъекция пакетов (aireplay-ng) | ❌ не работает: monitor vdev только принимает, передача из него не реализована (tx_packets не растёт) |

## Установка
```bash
sudo apt install dkms git linux-headers-$(uname -r)
git clone https://github.com/createAILab/ath11k-wcn6855-monitor
cd ath11k-wcn6855-monitor
sudo ./install.sh
sudo sh -c 'sync; modprobe -r ath11k_pci ath11k; modprobe ath11k_pci'   # или перезагрузка
iw list | grep -A8 'Supported interface modes'                         # должно быть: monitor
```
Удаление: `sudo ./uninstall.sh`, затем перезагрузка.

Патч ставится через DKMS в `/lib/modules/<ядро>/updates/dkms`, исходный модуль ядра не
меняется. После обновления ядра запусти `sudo ./install.sh` ещё раз. Если патч не
применяется к новой версии, смотри [PORTING.md](PORTING.md).

## Использование (`tools/`)
```bash
sudo tools/mon.sh 11        # monitor на канале 11 (NetworkManager отключается от карты)
sudo airodump-ng wlan0 -c 11
sudo tools/all.sh           # airodump по всем 45 разрешённым частотам (2,4 + 5 + DFS + 6 ГГц)
sudo tools/camscan.sh       # поиск скрытых Wi-Fi-камер и Bluetooth-трекеров (5 мин), отчёт в scans/
sudo tools/mon.sh stop      # вернуть обычный Wi-Fi
```

## Важно
- Пока включён monitor, интернета по Wi-Fi нет. Используй кабель или USB-модем.
- **Запускай один airodump за раз.** Два процесса, переключающих каналы одновременно, приводили
  к ошибкам DMA (`IO_PAGE_FAULT`).
- Драйвер сам не даёт переключать канал чаще раза в 0,5 с (`all.sh` использует `-f 2000`).
- Если в `dmesg` появилось `IO_PAGE_FAULT`, **не выгружай драйвер**, просто перезагрузись.
- DFS-каналы только для приёма. Передавать на них по закону ЕС можно только с обнаружением радаров.
- Используй только для своих сетей и с разрешения владельцев.

---

## English
Linux disables monitor mode for WCN6855 in `ath11k`. Just flipping `supports_monitor` exposes
the mode but it is broken (host hangs, IOMMU faults, no channel switching, station RX breaks
afterwards). This patch fixes the driver paths for chips without `rxdma1` (WCN6855/QCA6390):

1. enable `supports_monitor` for WCN6855 hw2.0/hw2.1;
2. do not let NAPI `rxdma_err` processing race the monitor reap timer on `rxdma_err_dst_ring`;
3. never `dma_unmap` an RX buffer twice (`rxcb->unmapped`), which caused `IO_PAGE_FAULT`;
4. restore the `rx_mac_buf_ring` filter and buffer size when leaving monitor;
5. recreate the monitor vdev on every start: the firmware ignores retuning a restarted vdev;
6. start monitor on DFS channels as passive receive without radar detection (radar/CAC hung the
   firmware and the host); module parameter `ath11k.monitor_dfs=0` disables DFS monitor;
7. report correct RSSI in radiotap (`rssi_comb` is already dBm when HW db2dbm is supported);
8. set `nss = 1` for VHT/HE frames that carry `nss = 0` (mac80211 WARN, dropped frames);
9. rate-limit monitor retunes to one per 500 ms (fast hopping hung the host);
10. map the RX buffer cookie mac id to the pdev (`ab->pdevs[1]` is NULL on WCN6855: kernel panic).

Install: `sudo ./install.sh` (DKMS, original module untouched). Details: [PORTING.md](PORTING.md).

## License
Driver code and patch: BSD-3-Clause-Clear (same as upstream `ath11k`).
Scripts in `tools/`, `install.sh`, `uninstall.sh`: MIT.
