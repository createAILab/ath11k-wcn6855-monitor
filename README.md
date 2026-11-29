# Monitor mode для Qualcomm WCN6855 / QCNFA765 (ath11k) в Linux

**Patch for the Linux `ath11k` driver: monitor mode on Qualcomm WCN6855 (QCNFA765) cards, plus
injection of management frames on 2.4 GHz (unicast is opt-in).** English summary below.

В обычном ядре Linux monitor mode для этого чипа выключен (`supports_monitor = false`).
Если просто включить флаг, режим появляется, но работает плохо: компьютер виснет, канал не
переключается, обычный Wi-Fi ломается. Этот патч исправляет код драйвера, прошивку не трогает.

Патч экспериментальный. Во время разработки ноутбук несколько раз зависал, а прошивка падала.
Найденные причины исправлены или обойдены, но гарантии нет.

Проверено на одной машине: Lenovo ThinkPad X13 Gen 3 (AMD), Kali Linux, ядро 6.16.8, прошивка
`WLAN.HSP.1.1-03125-QCAHSPSWPL_V1_V2_SILICONZ_LITE-3.6510.41`.

## Что проверено на текущей версии

`aireplay-ng` с адресными кадрами, смена получателя и широковещательная отправка на канале 1
проверены на опубликованном коде. Перебор частот и обычный Wi-Fi проверялись на сборке,
которая отличалась от него только комментариями и описанием параметра. Приём на 44 канале и цикл
`airmon-ng` проверялись на предыдущей ревизии (без временного peer) и не повторялись.

| Возможность | Результат |
|---|---|
| Приём в monitor, 2,4 ГГц, каналы 1, 6, 11 | ✅ |
| Приём, 5 ГГц, канал 44 | ✅ |
| Приём, каналы 36, 48, 149 | ❓ за 6 секунд beacon не поймано, причина не выяснена |
| Смена канала | ✅, если после загрузки драйвера не было подключения к сети (см. ниже) |
| `aireplay-ng --test`, каналы 1, 6, 11 | ✅ `Injection is working!`, точки отвечают |
| Unicast management-кадры (`monitor_tx_unicast=1`), канал 11, одна своя точка | ✅ `aireplay-ng --test -a`: 30/30 в 5 прогонах, серии 1/10/50 кадров, точка отвечает |
| Смена получателя и смена канала на ходу при включённом unicast | ✅ |
| Переключение по всем разрешённым частотам, 3 минуты, шаг 0,25 с | ✅ без ошибок ядра (приём на каждой частоте не проверялся) |
| `airmon-ng start`, `airodump-ng`, `aireplay-ng --test`, `airmon-ng stop`, канал 1 | ✅ |
| Обычный Wi-Fi после monitor и `airmon-ng` | ✅ подключение и ping |
| Отправка на 5 ГГц (канал 44) | ❌ см. ограничения |
| Unicast-кадры при `monitor_tx_unicast=0` (по умолчанию) | отбрасываются драйвером |
| Отправка кадров данных и управляющих (control) | ❌ отбрасываются драйвером |

## Проверялось только на ранней версии патча

С тех пор запуск monitor и значения по умолчанию изменились, повторно это **не проверялось**:

- приём на DFS-каналах (только пассивный);
- приём на 6 ГГц (PSC-каналы);
- переключение по 45 частотам в течение 10 минут (`soak.sh`).

## Ограничения

- **Инъекция неполная.** Отправляются только management-кадры. Кадры данных и control
  отбрасываются, поэтому всё, что на них построено, не работает.
  `Injection is working!` не означает, что работают все режимы `aireplay-ng`.
- **Unicast выключен по умолчанию.** Перед unicast-кадром драйвер создаёт на вспомогательном
  vdev временный peer получателя (так делает `ath10k` при передаче вне канала) и ждёт статус
  отправки. Если статус не пришёл за 1 с, unicast отключается до перезапуска monitor.
  Один ранний тест с адресными кадрами без peer закончился падением прошивки
  (`MHI_CB_EE_RDDM`). В нём шли и кадры данных, которые теперь отбрасываются, поэтому точная
  причина того падения не доказана. Проверено только на одной точке доступа и одном канале.
  Включить до перезагрузки:
  `echo 1 | sudo tee /sys/module/ath11k/parameters/monitor_tx_unicast`
- **Статус отправки ненадёжен.** В одном прогоне прошивка вернула status 0 (успех) для
  кадров на несуществующий адрес, в другом status 3. Поэтому отметке ACK для
  инжектированного кадра доверять нельзя. Доставку подтверждают только ответы получателя.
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
| `monitor_tx_unicast` | N | отправлять unicast management-кадры (экспериментально) |
| `monitor_tx_debug` | N | писать в `dmesg` статус каждого инжектированного management-кадра |
| `monitor_passive` | N | запускать monitor пассивным на всех каналах |
| `monitor_recreate` | N | пересоздавать monitor vdev при каждом запуске |
| `monitor_self_peer` | N | создавать self peer для monitor vdev |
| `monitor_dfs` | Y | разрешить пассивный monitor на DFS-каналах |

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

Verified with the current version:

- RX on channels 1, 6, 11 and 44 (44 on the previous revision; no beacons captured on
  36, 48, 149; cause unknown);
- `aireplay-ng --test` reports `Injection is working!` on channels 1, 6, 11;
- with `monitor_tx_unicast=1`, against one own AP on channel 11: `aireplay-ng --test -a`
  30/30 in 5 runs, bursts of 1/10/50 frames, receiver and channel switching on the fly;
- 3 minutes of hopping over all allowed frequencies at 0.25 s without kernel errors
  (reception on each frequency was not checked);
- the `airmon-ng` start / test / stop cycle on channel 1 (earlier build), station Wi-Fi
  after monitor mode.

Limits:

- only **management** frames are transmitted; data and control frames are dropped;
- unicast is off by default. The driver creates a temporary peer for the receiver on the
  helper vdev. An early unicast test without it ended in a firmware crash; data frames were
  also sent in that test, so the exact cause is not proven;
- the firmware tx status is unreliable: status 0 was once returned for a nonexistent
  receiver, so do not trust the ACK flag of injected frames;
- no TX on 5 GHz where the regulatory domain says `PASSIVE-SCAN` (seen with `FR`);
  DFS is receive-only;
- after a station association the monitor stays on that channel until the driver is reloaded
  (`tools/mon.sh` does this automatically);
- DFS RX, 6 GHz RX and the 10 minute hopping soak were verified only with an earlier version.

Install: `sudo ./install.sh` (DKMS, original module untouched). Details: [PORTING.md](PORTING.md).

## License
Driver code and patch: BSD-3-Clause-Clear (same as upstream `ath11k`).
Scripts in `tools/`, `install.sh`, `uninstall.sh`: MIT.
