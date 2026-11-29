import sys, os, re, subprocess, time, collections, signal
SEC = int(sys.argv[1]); OUTDIR = sys.argv[2]; os.makedirs(OUTDIR, exist_ok=True)
T = time.strftime('%Y%m%d-%H%M%S'); PCAP = f'{OUTDIR}/wifi-{T}.pcap'; REPORT = f'{OUTDIR}/report-{T}.txt'
CH = [int(x) for x in subprocess.run([os.path.join(os.path.dirname(os.path.abspath(__file__)),'freqs.sh')], capture_output=True, text=True).stdout.strip().split(',')]
DWELL = 2.0  # секунд на канал: медленнее airodump, драйверу так спокойнее
MON = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mon.sh')

oui = {}
for line in open('/usr/share/ieee-data/oui.txt', encoding='utf-8', errors='ignore'):
    m = re.match(r'^([0-9A-F]{2})-([0-9A-F]{2})-([0-9A-F]{2})\s+\(hex\)\s+(.+)$', line.strip())
    if m: oui[''.join(m.group(1,2,3))] = m.group(4).strip()
CAM = ['hikvision','dahua','ezviz','imou','uniview','reolink','wyze','arlo','ring llc','blink','eufy','anker',
       'foscam','axis comm','hanwha','vivotek','amcrest','lorex','swann','annke','yi technology','imilab',
       'nest labs','netatmo','d-link','tp-link systems','hangzhou','zhejiang','shenzhen bilian','vstarcam']
IOT = ['espressif','beken','altobeam','tuya','hisilicon','ingenic','anyka','fn-link','bouffalo','winner micro',
       'realtek','mediatek','amlogic','shenzhen','guangzhou','fullhan','sigmastar','ambarella','novatek',
       'silicon labs','nordic semi','texas instruments','microchip','murata','azurewave','ampak']
SSIDPAT = re.compile(r'(ipc|cam|hdwifi|v380|lookcam|yi[-_ ]|tuya|smartlife|esp_|esp-|hik|ezviz|imou|mv\d|icam|cloudcam|'
                     r'xm[-_]|camera|spy|dvr|nvr|hidvcam|wificam|p2p|bk7|ap-[0-9a-f]{4,})', re.I)
def vendor(mac):
    mac = (mac or '').upper()
    if len(mac) < 8: return '?', False
    if int(mac[0:2], 16) & 2: return 'случайный MAC', True
    return oui.get(mac.replace(':','')[:6], 'неизвестный производитель'), False
def chname(f):
    f = int(f)
    if f < 3000: return f'{(f-2407)//5} (2,4)'
    if f < 5950: return f'{(f-5000)//5} (5{"/DFS" if 5250 < f < 5730 else ""})'
    return f'{(f-5950)//5} (6 ГГц)'
def dist(dbm):
    if dbm is None: return '?'
    if dbm >= -45: return 'ОЧЕНЬ БЛИЗКО (эта комната, 1-3 м)'
    if dbm >= -60: return 'рядом (эта квартира / за стеной)'
    if dbm >= -75: return 'соседи'
    return 'далеко'

# ---------- Wi-Fi ----------
print(f'Wi-Fi: сканирую {len(CH)} каналов, {SEC} сек...', flush=True)
subprocess.run([MON, '1'], stdout=subprocess.DEVNULL, check=True)
cap = subprocess.Popen(['tcpdump','-i','wlan0','-w',PCAP,'-U','-s','256'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
end = time.time() + SEC; i = 0
try:
    while time.time() < end:
        subprocess.run(['iw','dev','wlan0','set','freq',str(CH[i % len(CH)])], stderr=subprocess.DEVNULL)
        i += 1; time.sleep(DWELL)
        if i % len(CH) == 0: print(f'  круг {i//len(CH)} готов, осталось {int(end-time.time())} сек', flush=True)
finally:
    cap.send_signal(signal.SIGINT); cap.wait(); os.sync()

fields = ['wlan.ta','wlan.sa','wlan.bssid','wlan.fc.type','wlan.fc.type_subtype','wlan_radio.signal_dbm',
          'wlan_radio.frequency','frame.len','wlan.ssid','wlan.fc.ds']
r = subprocess.run(['tshark','-r',PCAP,'-T','fields','-E','separator=\t','-E','occurrence=f'] +
                   sum([['-e',f] for f in fields], []), capture_output=True, text=True)
dev = collections.defaultdict(lambda: dict(frames=0, up=0, sig=[], ch=set(), bssid=set(), ssid='', ap=False, probes=set()))
for line in r.stdout.splitlines():
    p = (line.split('\t') + ['']*10)[:10]
    ta = p[0] or p[1]
    if not ta or ta.startswith('ff:ff'): continue
    d = dev[ta]; d['frames'] += 1
    try: d['sig'].append(int(p[5]))
    except: pass
    if p[6]: d['ch'].add(p[6])
    st = p[4]
    if st == '0x0008' or st == '8':  # beacon
        d['ap'] = True
        try: d['ssid'] = bytes.fromhex(p[8]).decode('utf-8','replace') if re.fullmatch(r'[0-9a-f]+', p[8] or '') else p[8]
        except: d['ssid'] = p[8]
    elif st in ('0x0004','4') and p[8] and p[8] != '<MISSING>':
        d['probes'].add(p[8][:20])
    try: ds = int(p[9], 16) if p[9] else -1
    except ValueError: ds = -1
    if p[3] in ('2','0x2') and ds == 1:  # данные К точке доступа = отправка в интернет
        try: d['up'] += int(p[7])
        except: pass
        if p[2]: d['bssid'].add(p[2])
ssid_of = {m: d['ssid'] for m, d in dev.items() if d['ap']}

rows = []
for mac, d in dev.items():
    if d['frames'] < 3: continue
    v, rnd = vendor(mac); s = 0; why = []
    lv = v.lower()
    sig = round(sum(d['sig'])/len(d['sig'])) if d['sig'] else None
    # слушаем канал устройства только часть времени: пересчитываем на реальную скорость
    listen = max(SEC / len(CH) * max(len(d['ch']), 1), 1)
    upm = d['up'] / listen * 60 / 1024  # КБ/мин
    if any(k in lv for k in CAM): s += 4; why.append('производитель камер')
    elif any(k in lv for k in IOT): s += 2; why.append('IoT-чип (ставят в дешёвые камеры и жучки)')
    if d['ap'] and d['ssid'] and SSIDPAT.search(d['ssid']): s += 3; why.append(f'имя сети как у камеры: {d["ssid"]}')
    if not d['ap'] and upm > 100:
        s += 2 if not rnd else 1; why.append(f'постоянно отправляет данные: {int(upm)} КБ/мин (так стримит видео/звук)')
    if sig is not None and sig >= -50 and s >= 2: s += 2; why.append('и находится очень близко')
    if d['ap']:
        name = d['ssid'] if d['ssid'] and d['ssid'] != '<MISSING>' else '<скрытая сеть>'; kind = 'ТОЧКА'
        if rnd: v = 'доп. сеть роутера'
    else:
        kind = 'УСТРОЙСТВО'
        con = [ssid_of.get(b) or b for b in d['bssid'] if b != mac]
        name = ('→ ' + ', '.join(con)) if con else 'не подключён'
    rows.append(dict(s=s, kind=kind, mac=mac, name=name, v=v, sig=sig, ch=', '.join(chname(c) for c in sorted(d['ch'], key=lambda x: int(x) if x.isdigit() else 0) if c.isdigit()),
                     upm=upm, why=why, probes=d['probes']))
rows.sort(key=lambda x: (-x['s'], -(x['sig'] or -200)))

# ---------- Bluetooth ----------
print('Bluetooth: сканирую 30 сек...', flush=True)
def run(cmd, t):
    try: return subprocess.run(cmd, capture_output=True, text=True, timeout=t).stdout
    except Exception: return ''
bt_was = run(['systemctl','is-active','bluetooth'], 5).strip() == 'active'
run(['systemctl','start','bluetooth'], 15); time.sleep(2)
run(['bluetoothctl','--timeout','5','power','on'], 10)
scanout = re.sub(r'\x1b\[[0-9;]*m', '', run(['bluetoothctl','--timeout','30','scan','on'], 40))
bt_rssi, bt_name = {}, {}
for mm in re.finditer(r'Device ([0-9A-F:]{17}) RSSI: (?:0x[0-9a-f]+ )?\(?(-?\d+)\)?', scanout):
    bt_rssi[mm.group(1)] = max(bt_rssi.get(mm.group(1), -999), int(mm.group(2)))
for mm in re.finditer(r'\[NEW\] Device ([0-9A-F:]{17}) (.*)', scanout):
    bt_name[mm.group(1)] = mm.group(2).strip()
bt = []
devs = run(['bluetoothctl','--timeout','5','devices'], 10)
for m in re.finditer(r'Device ([0-9A-F:]{17}) (.*)', devs):
    mac, nm = m.group(1), m.group(2)
    info = run(['bluetoothctl','--timeout','3','info',mac], 6)
    rssi = bt_rssi.get(mac)
    if rssi is None and mac not in bt_name: continue  # старая запись, сейчас не в эфире
    if rssi is None: rssi = -999
    uu = info.lower(); s = 0; why = []
    if re.search(r'0000feed|0000feec|tile', uu): s += 4; why.append('трекер Tile')
    if re.search(r'0000fd5a|0000fd59|smarttag', uu): s += 4; why.append('трекер Samsung SmartTag')
    if '0x004c' in uu and re.search(r'value:\s*\n?\s*12 ', uu): s += 4; why.append('трекер Apple Find My (AirTag или похожее)')
    if re.search(r'cam|spy|ipc|v380|tuya|smart ?life|esp32|bk7', nm, re.I): s += 3; why.append('имя как у камеры/IoT')
    if rssi >= -55 and (nm == mac.replace(':','-') or not nm.strip()): s += 1; why.append('без имени и очень близко')
    bt.append(dict(s=s, mac=mac, name=nm, rssi=rssi, why=why))
bt.sort(key=lambda x: (-x['s'], -x['rssi']))
if not bt_was: run(['systemctl','stop','bluetooth'], 15)

# ---------- отчёт ----------
out = []
P = out.append
P(f'===== ОТЧЁТ {T}: Wi-Fi {SEC} сек ({len(CH)} каналов), Bluetooth 30 сек =====')
P('Расстояние по сигналу: >-45 dBm эта комната | -45..-60 рядом | -60..-75 соседи | <-75 далеко')
hi = [x for x in rows if x['s'] >= 4]; mid = [x for x in rows if 2 <= x['s'] < 4]
def wifi_line(x):
    t = f"  [{x['kind']}] {x['mac']}  {x['name']}  | {x['v'][:38]} | {x['sig']} dBm = {dist(x['sig'])} | канал {x['ch']}"
    if x['kind'] == 'УСТРОЙСТВО' and x['upm'] >= 1: t += f" | отправляет {int(x['upm'])} КБ/мин"
    return t
P(f'\n!!! WI-FI ВЫСОКИЙ РИСК ({len(hi)}): найди это устройство физически'); [P(wifi_line(x)+'\n       почему: '+'; '.join(x['why'])) for x in hi]
P(f'\n?? WI-FI ПРОВЕРЬ ({len(mid)}): IoT/подозрительное поведение'); [P(wifi_line(x)+'\n       почему: '+'; '.join(x['why'])) for x in mid]
bhi = [x for x in bt if x['s'] >= 3]
P(f'\n!!! BLUETOOTH ТРЕКЕРЫ/ЖУЧКИ ({len(bhi)}):'); [P(f"  {x['mac']}  {x['name']}  {x['rssi']} dBm = {dist(x['rssi'])}\n       почему: {'; '.join(x['why'])}") for x in bhi]
P('\n--- Все точки Wi-Fi (от ближних к дальним):')
[P(wifi_line(x)) for x in sorted([x for x in rows if x['kind']=='ТОЧКА' and x['s']<2], key=lambda x: -(x['sig'] or -200))]
P('\n--- Все устройства Wi-Fi (телефоны, ноутбуки и пр.):')
[P(wifi_line(x)) for x in sorted([x for x in rows if x['kind']=='УСТРОЙСТВО' and x['s']<2], key=lambda x: -(x['sig'] or -200))]
P('\n--- Все Bluetooth-устройства:')
[P(f"  {x['mac']}  {x['name'][:30]}  " + (f"{x['rssi']} dBm = {dist(x['rssi'])}" if x['rssi'] > -999 else 'сигнал не пойман') + (('  ('+'; '.join(x['why'])+')') if x['why'] else '')) for x in bt if x['s'] < 3]
P('\nЧего этот скан НЕ видит: жучки на SIM-карте (GSM/4G), аналоговые радиожучки, камеры с записью только на карту'
  '\nпамяти или по кабелю. Для них: осмотр с фонариком (блик объектива), RF-детектор.')
txt = '\n'.join(out); print('\n' + txt)
open(REPORT, 'w').write(txt + '\n'); os.sync()
subprocess.run([MON, 'stop'], stdout=subprocess.DEVNULL)
print(f'\nОтчёт: {REPORT}\nWi-Fi возвращён в обычный режим.')
