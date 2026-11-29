# Monitor mode для Qualcomm WCN6855 / QCNFA765 (ath11k) в Linux

**Patch for the Linux `ath11k` driver: monitor mode on Qualcomm WCN6855 (QCNFA765) cards, plus
limited injection of broadcast management frames on 2.4 GHz.** English summary below.

В обычном ядре Linux monitor mode для этого чипа выключен (`supports_monitor = false`).
Если просто включить флаг, режим появляется, но работает плохо: компьютер виснет, канал не
переключается, обычный Wi-Fi ломается. Этот патч исправляет код драйвера, прошивку не трогает.

Патч экспериментальный. Во время разработки ноутбук несколько раз зависал, а прошивка падала.
Найденные причины исправлены или обойдены, но гарантии нет.

Проверено на одной машине: Lenovo ThinkPad X13 Gen 3 (AMD), Kali Linux, ядро 6.16.8, прошивка
`WLAN.HSP.1.1-03125-QCAHSPSWPL_V1_V2_SILICONZ_LITE-3.6510.41`.

## Что проверено на текущей версии

Проверялась сборка с двумя дополнительными диагностическими логами отправки. В опубликованном
патче они убраны, часть сообщений стала отладочными, поправлены комментарии. Опубликованный код
собирается без предупреждений, но в ядро отдельно не загружался.

| Возможность | Результат |
|---|---|
| Приём в monitor, 2,4 ГГц, каналы 1, 6, 11 | ✅ |
| Приём, 5 ГГц, канал 44 | ✅ |
| Приём, каналы 36, 48, 149 | ❓ за 6 секунд beacon не поймано, причина не выяснена |
| Смена канала | ✅, если после загрузки драйвера не было подключения к сети (см. ниже) |
| `aireplay-ng --test`, каналы 1, 6, 11 | ✅ `Injection is working!`, точки отвечают |
| `airmon-ng start`, `airodump-ng`, `aireplay-ng --test`, `airmon-ng stop`, канал 1 | ✅ |
| Обычный Wi-Fi после monitor и `airmon-ng` | ✅ подключение и ping |
| Отправка на 5 ГГц (канал 44) | ❌ см. ограничения |
| Отправка unicast-кадров | ❌ отбрасываются драйвером |
| Отправка кадров данных и управляющих (control) | ❌ отбрасываются драйвером |

## Проверялось только на ранней версии патча

С тех пор запуск monitor и значения по умолчанию изменились, повторно это **не проверялось**:

- приём на DFS-каналах (только пассивный);
- приём на 6 ГГц (PSC-каналы);
- долгое переключение по 45 частотам (`soak.sh`, 10 минут).

## Ограничения

- **Инъекция неполная.** Отправляются только management-кадры с broadcast или multicast
  адресом получателя. `Injection is working!` не означает, что работают все режимы
  `aireplay-ng`: всё, что требует unicast-кадров или кадров данных, не отправится.
- **Unicast.** Во время теста с адресными кадрами прошивка упала (`MHI_CB_EE_RDDM`).
  Вероятная причина: у вспомогательного vdev нет peer для получателя (не доказано).
  Параметр `monitor_tx_unicast=1` снимает фильтр. Он не проверен и может уронить прошивку.
- **5 ГГц, отправка.** Регуляторный домен прошивки (проверено с `FR`) помечает 5170-5250 МГц
  как `PASSIVE-SCAN`: передавать первым нельзя. Драйвер соблюдает этот флаг.
- **DFS.** Только приём. Передача и вспомогательный vdev на таких каналах не запускаются.
- **Подключение к сети и смена канала.** Если после загрузки драйвера интерфейс был
  подключён к точке доступа, monitor остаётся на её канале. Помогает перезагрузка драйвера.
  `tools/mon.sh` по журналу ядра определяет это и делает перезагрузку сам.
  В самом драйвере это не исправлено.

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
Скрипты рассчитаны на интерфейс `wlan0` и NetworkManager.
```bash
sudo tools/mon.sh 11        # monitor на канале 11 (NetworkManager отключается от карты)
sudo airodump-ng wlan0 -c 11
sudo tools/mon.sh stop      # вернуть обычный Wi-Fi
sudo tools/reload.sh        # перезагрузить драйвер и не подключаться к сети (нужно перед airmon-ng)
sudo tools/all.sh           # airodump по всем разрешённым частотам (с DFS и 6 ГГц: см. выше)
sudo tools/camscan.sh       # поиск скрытых Wi-Fi-камер и Bluetooth-трекеров, отчёт в scans/
```

## Параметры модуля `ath11k`
Лежат в `/sys/module/ath11k/parameters/`, применяются при следующем запуске monitor.
Проверены значения по умолчанию.

| Параметр | По умолчанию | Что делает |
|---|---|---|
| `monitor_tx_helper` | 1 | вспомогательный vdev для отправки: 0 выкл, 1 STA. Значения 2-4 экспериментальные |
| `monitor_tx_chanfreq` | Y | передавать частоту канала вместе с кадром (без этого отправка не работала) |
| `monitor_tx_unicast` | N | пропускать unicast (может уронить прошивку) |
| `monitor_passive` | N | запускать monitor пассивным на всех каналах |
| `monitor_recreate` | N | пересоздавать monitor vdev при каждом запуске, не чаще раза в 0,5 с |
| `monitor_self_peer` | N | создавать self peer для monitor vdev |
| `monitor_dfs` | Y | разрешить пассивный monitor на DFS-каналах |

## Важно
- Пока включён monitor, интернета по Wi-Fi нет. Используй кабель или USB-модем.
- **Тесты могут повесить компьютер.** Сначала сохрани всё важное.
- Запускай один процесс, переключающий каналы. Два одновременно приводили к ошибкам DMA
  (`IO_PAGE_FAULT`).
- По умолчанию драйвер **не ограничивает** скорость переключения каналов. Не уменьшай паузу
  в `all.sh` (`-f 2000`).
- Если в `dmesg` появилось `IO_PAGE_FAULT` или `firmware crashed`, **не выгружай драйвер**,
  просто перезагрузись.
- Используй только для своих сетей или с разрешения владельцев. Соблюдай местные правила
  использования радиочастот.

---

## English
Linux disables monitor mode for WCN6855 in `ath11k`. Just flipping `supports_monitor` exposes
the mode but it is broken (host hangs, IOMMU faults, station RX breaks afterwards).
This experimental patch fixes the driver paths for chips without `rxdma1` and adds a limited
monitor TX path. Tested on one machine only (ThinkPad X13 Gen 3, kernel 6.16.8).

Verified with the current version (the tested build had two extra TX debug logs; the published
code differs in logging and comments, it compiles cleanly but was not loaded separately):

- RX on channels 1, 6, 11 and 44 (no beacons captured on 36, 48, 149; cause unknown);
- `aireplay-ng --test` reports `Injection is working!` on channels 1, 6, 11;
- the `airmon-ng` start / test / stop cycle on channel 1, and station Wi-Fi afterwards.

Limits:

- only broadcast/multicast **management** frames are transmitted; unicast, data and control
  frames are dropped, so many injection modes do not work;
- `monitor_tx_unicast=1` is untested and may crash the firmware;
- no TX on 5 GHz where the firmware regulatory domain says `PASSIVE-SCAN` (seen with `FR`);
  DFS is receive-only;
- after a station association the monitor stays on that channel until the driver is reloaded
  (`tools/mon.sh` does this automatically);
- DFS RX, 6 GHz RX and the long channel-hopping soak were tested only with an earlier version.

Install: `sudo ./install.sh` (DKMS, original module untouched). Details: [PORTING.md](PORTING.md).

## License
Driver code and patch: BSD-3-Clause-Clear (same as upstream `ath11k`).
Scripts in `tools/`, `install.sh`, `uninstall.sh`: MIT.
