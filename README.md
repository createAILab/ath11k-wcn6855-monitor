# Monitor mode для Qualcomm WCN6855 / QCNFA765 (ath11k) в Linux

**Patch for the Linux `ath11k` driver: monitor mode on Qualcomm WCN6855 (QCNFA765) cards, plus
monitor injection (unicast, control and data frames are opt-in).** English summary below.

В обычном ядре Linux monitor mode для этого чипа выключен (`supports_monitor = false`).
Если просто включить флаг, режим появляется, но работает плохо: компьютер виснет, канал не
переключается, обычный Wi-Fi ломается. Этот патч исправляет код драйвера, прошивку не трогает.

Патч экспериментальный. Во время разработки ноутбук несколько раз зависал, а прошивка падала.
Найденные причины исправлены или обойдены, но гарантии нет.

Проверено на одной машине: Lenovo ThinkPad X13 Gen 3 (AMD), Kali Linux, ядро 6.16.8, прошивка
`WLAN.HSP.1.1-03125-QCAHSPSWPL_V1_V2_SILICONZ_LITE-3.6510.41`.

## Что проверено на текущей версии

Проверки отправки на 2,4 ГГц выполнены на канале 11 против одной своей точки доступа.
Отправка кадров делалась утилитой `tools/tx_probe.rs`.

| Возможность | Результат |
|---|---|
| Приём в monitor без `STA`/`AP`, 2,4 ГГц | ✅ чужие management, control и data кадры |
| Приём, 5 ГГц, каналы 36-48 | ✅ кадры на всех четырёх (beacon пойманы на 44) |
| Приём, DFS-канал 100 (только пассивный) | ✅ |
| Смена канала и диапазона, в том числе после AP или подключения к сети | ✅ с `tools/mon.sh` (см. ниже) |
| Смешанный поток MGMT + RTS + DATA, 300 с | ✅ 1859 из 1859 со статусом отправки, `dmesg` без сообщений |
| Unicast management (`monitor_tx_unicast=1`) | ✅ 637/637 подтверждены ACK |
| DATA через datapath (`monitor_tx_data=1`) | ✅ 860/860 и 637/637 подтверждены ACK |
| Control, RTS (`monitor_tx_ctl=1` или `2`) | ✅ точка отвечает CTS. Через `WMI TX` (`1`) не больше 2 передач на RTS; см. «повторы» |
| Отправка на 5 ГГц | ❌ `No IR`, отклоняет `mac80211` |
| 6 ГГц, 5975 МГц, домен `FR`: отправка MGMT/RTS/DATA | ⚠️ статус отправки есть, ACK нет: приёмника не было |
| 6 ГГц, приём | ❓ 0 кадров на 24 каналах; ни одна соседняя точка не объявляет 6 ГГц BSS |
| `STA` + monitor | `STA` работает (0% потерь ping). Monitor видит только копии кадров, которые передаёт `STA`; принятых нет |
| `AP` + monitor, один клиент | ✅ 0% потерь ping (56 и 1400 байт) без monitor и с ним. Monitor видит только переданные `AP` кадры |
| `AP`, поднятый после одиночного monitor | ✅ 0% потерь ping у клиента |

Проверялось на более ранней ревизии и не повторялось: `aireplay-ng --test`,
цикл `airmon-ng`, перебор частот `soak.sh`.

## Ограничения

- **Кадры monitor по параметрам.** Без `monitor_tx_unicast`, `monitor_tx_data` и
  `monitor_tx_ctl` отправляются только broadcast management-кадры. Защищённые data-кадры
  отбрасываются.
- **Повторы.** Одноадресный кадр без ACK оборудование повторяет. На RTS точка отвечает CTS,
  а не ACK, поэтому без ограничения один RTS уходит в эфир около 16 раз. Для control через
  `WMI TX` лимит задаётся параметрами TX самого кадра (`monitor_tx_ctl_retry`, по умолчанию 1):
  кадр передаётся N+1 раз. Медиана CTS на RTS: 2 вместо 14. Обратная сторона: при плохом
  приёме ответ приходит реже (в серии из 100 RTS CTS получен на 93). Для datapath
  (`monitor_tx_ctl=2`, около 12 передач) такой настройки не найдено: параметры
  `WMI_PDEV_PARAM_CTRL_RETRY_LIMIT`, `MGMT_RETRY_LIMIT`,
  `WMI_VDEV_PARAM_NON_AGG_SW_RETRY_TH` и `RC_NUM_RETRIES` со значением 1 не действовали ни на
  один из путей.
- **Статус отправки `WMI`.** 0 получали на подтверждённые ACK кадры, 3 на кадры без ACK,
  1 изредка (RTS, и с CTS, и без). В исходниках ядра названий кодов нет. По нумерации
  `WMI_MGMT_TX_COMP_TYPE_*` драйвера Qualcomm `qcacld` это OK, DISCARD (1) и NO_ACK (3).
  В одном раннем прогоне status 0 вернулся для несуществующего адреса.
- **Скорость.** Каждый unicast-кадр создаёт и удаляет временный peer, для DATA ещё
  запускается и останавливается вспомогательный vdev: около 50 мс на кадр.
- **5 ГГц, отправка.** Регуляторный домен прошивки (`FR` и `BR`) помечает все каналы
  5 ГГц как `PASSIVE-SCAN`/`No IR` (в `FR` часть ещё и `Radar`). `mac80211` отклоняет
  инжектированный кадр до драйвера (`cfg80211_reg_check_beaconing`), хотя запись в сокет
  проходит без ошибки. `STA` на тот же канал этого не меняет.
- **DFS.** Только приём. Передача и вспомогательный vdev на таких каналах не запускаются.
- **`STA` или `AP` вместе с monitor.** Полный фильтр monitor ставится на те же кольца
  `HAL_RXDMA_BUF`, по которым принимаются данные `STA` и `AP`: с ним ping теряет 100% (проверено
  и для `STA`, и для клиента `AP`). Поэтому при `STA` или `AP` кольца не меняются, а monitor
  видит только переданные ими кадры.
  `monitor_conc_rx_filter=1` принудительно включает полный фильтр. **`AP` с подключённым
  клиентом после этого не восстанавливается** и после удаления monitor: помогает перезапуск
  `AP`, драйвер перезагружать не нужно. `STA` в той же проверке восстановился сразу. Какое
  состояние `AP` нарушается, не выяснено.
- **Смена канала после `AP` или подключения к сети.** `mac80211` (6.16) передаёт кадр
  monitor-интерфейсу, только если частота совпадает с `chanreq` его netdev, а у бывшего
  `AP`/`STA` netdev он остаётся от прежнего канала. Это не ошибка `ath11k`.
  `tools/mon.sh` пересоздаёт `wlan0`, перезагрузка драйвера не нужна.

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
меняется.

**Обновление ядра.** DKMS настроен с `AUTOINSTALL="yes"` и
`BUILD_EXCLUSIVE_KERNEL="^6\.16\."`, поэтому модуль **пересобирается сам** при выходе
нового точечного релиза серии 6.16 (например 6.16.9) — обычное обновление ядра больше
не оставляет вас со стоковым `ath11k` без monitor mode. Переход на новую минорную серию
(6.17 и т.д.) под автосборку не попадает: ~10 хунков патча привязаны к исходникам
ath11k v6.16.8 и могут не примениться. После такого обновления запусти
`sudo ./install.sh` ещё раз; если патч не применяется, его нужно портировать —
смотри [PORTING.md](PORTING.md). Неудачная или отсутствующая сборка безопасна: остаётся
загруженным штатный `ath11k`, обычный Wi-Fi работает (только без monitor mode).

**Secure Boot.** На этой машине Secure Boot выключен, поэтому MOK-подпись не требуется.
Если Secure Boot когда-нибудь включат, DKMS-модуль нужно будет подписать и
зарегистрировать ключ (`mokutil --import /var/lib/dkms/mok.pub`), иначе ядро откажется
его грузить.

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
`tools/tx_probe.rs` отправляет через monitor один кадр (probe request, RTS или data):
```bash
rustc -O tools/tx_probe.rs
sudo ./tx_probe wlan0 <addr1> mgmt|ctl|data
```

## Параметры модуля `ath11k`
Лежат в `/sys/module/ath11k/parameters/`, применяются при следующем запуске monitor.
Проверены значения по умолчанию.

| Параметр | По умолчанию | Что делает |
|---|---|---|
| `monitor_tx_helper` | 1 | вспомогательный vdev для отправки: 0 выкл, 1 STA, 4 AP (не проверялся). 2 и 3 не поддерживаются |
| `monitor_tx_chanfreq` | Y | передавать частоту канала вместе с кадром (без этого отправка не работала) |
| `monitor_tx_unicast` | N | отправлять unicast management-кадры (экспериментально) |
| `monitor_tx_data` | 1 | unicast data через datapath: 0 выкл, 1 `tcl_metadata` vdev, 2 `tcl_metadata` peer |
| `monitor_tx_ctl` | 1 | unicast control: 0 выкл, 1 через `WMI TX`, 2 через datapath |
| `monitor_tx_ctl_retry` | 1 | лимит повторов control через `WMI TX`: 1-15, 0 — по умолчанию прошивки |
| `monitor_conc_rx_filter` | N | отладка: полный фильтр monitor даже при `STA`/`AP` (останавливает приём их данных) |
| `monitor_tx_debug` | N | писать в `dmesg` статус отправки; при остановке monitor ещё счётчики TX и ресурсов |
| `monitor_passive` | N | запускать monitor пассивным на всех каналах |
| `monitor_recreate` | N | пересоздавать monitor vdev при каждом запуске |
| `monitor_self_peer` | N | создавать self peer для monitor vdev |
| `monitor_dfs` | Y | разрешить пассивный monitor на DFS-каналах |

`monitor_tx_data=1` и `monitor_tx_ctl=1` теперь включены по умолчанию (раньше были
`0`). Это экспериментально и **требует проверки на железе после перезагрузки** перед
тем, как на это полагаться. Регуляторные ограничения остаются: `ath11k_mac_mgmt_tx_vdev`
по-прежнему отклоняет каждый кадр на каналах `DISABLED`/`NO_IR`/`RADAR`, поэтому
включение по умолчанию всё равно передаёт только там, где разрешает regdomain
(2.4 ГГц; на 5/6 ГГц `No IR` остаётся приёмным). `monitor_self_peer` остаётся `N` и
включать его нельзя: `WMI_PEER_CREATE` на собственный адрес vdev вешает прошивку
(MHI_CB_EE_RDDM); драйвер дополнительно отклоняет такой self-peer в
`ath11k_mac_monitor_tx_peer_set`.

## Важно
- Пока включён monitor, интернета по Wi-Fi нет. Используй кабель или USB-модем.
- **Тесты могут повесить компьютер.** Сначала сохрани всё важное.
- Запускай один процесс, переключающий каналы. Два одновременно приводили к ошибкам DMA
  (`IO_PAGE_FAULT`).
- Драйвер выдерживает не меньше 0,5 с между перенастройками monitor.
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

Verified with the current version (TX on channel 11 against one own AP):

- monitor-only RX of other networks on 2.4 GHz, 5 GHz channels 36-48 and DFS channel 100
  (passive);
- 300 s mixed unicast stream: 1859 of 1859 frames completed, no kernel messages;
  management and data frames were all ACKed;
- RTS is answered with CTS;
- on 6 GHz (5975 MHz, `FR`) TX completes without ACK (no receiver); no 6 GHz RX was seen
  and no nearby AP announces a 6 GHz BSS;
- with a `STA` or `AP` vif the station and an AP with one client keep working (0% ping loss);
  the monitor then sees only the frames which that vif transmits. The full monitor filter
  stops their data RX (`monitor_conc_rx_filter=1`, debugging only), and an AP with a client
  needs a restart afterwards;
- an AP started after monitor-only use works.

Limits:

- unicast control and data frames are now on by default (`monitor_tx_ctl=1`,
  `monitor_tx_data=1`); this default is experimental and must be re-verified on
  hardware after a reboot. Unicast management frames stay opt-in
  (`monitor_tx_unicast`). Regulatory enforcement is unchanged: `ath11k_mac_mgmt_tx_vdev`
  still rejects every frame on `DISABLED`/`NO IR`/`RADAR` channels, so default-on only
  transmits where the regdomain allows;
- unicast frames without ACK are retried by the hardware. For control frames sent with
  WMI TX the driver limits this (`monitor_tx_ctl_retry`, default 1: two transmissions
  instead of about 16); no working limit was found for the datapath (about 12);
- about 50 ms per unicast frame (temporary peer per frame);
- no TX on 5 GHz while the channels are `No IR`; `mac80211` rejects the frame; DFS is
  receive-only;
- after AP or station use `mac80211` 6.16 filters monitor frames by the old channel of the
  netdev; `tools/mon.sh` recreates `wlan0`;
- `aireplay-ng`, `airmon-ng` and the hopping soak were verified only with earlier
  revisions.

Install: `sudo ./install.sh` (DKMS, original module untouched). Details: [PORTING.md](PORTING.md).

## License
Driver code and patch: BSD-3-Clause-Clear (same as upstream `ath11k`).
Scripts in `tools/`, `install.sh`, `uninstall.sh`: MIT.
