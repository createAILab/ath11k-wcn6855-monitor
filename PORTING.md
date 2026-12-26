# Porting the patch to a new kernel

The patch lives in `patches/ath11k-wcn6855-monitor-<kernel>.patch` and touches only
`drivers/net/wireless/ath/ath11k/{core.c,core.h,dp.c,dp_rx.c,dp_tx.c,dp_tx.h,mac.c,mac.h,wmi.c}`.
`install.sh` downloads `ath11k` of the requested stable version from git.kernel.org and applies
the best matching patch: the exact-version patch if present, else the newest patch for the
same kernel series (`ath11k-wcn6855-monitor-<series>.*.patch`), else the newest patch overall.
If it fails, port each change below by hand (search anchors are given), build, then save the
result as `patches/ath11k-wcn6855-monitor-<new version>.patch`.

Make a new patch from a fixed tree:
```bash
git -C linux diff -- drivers/net/wireless/ath/ath11k > patches/ath11k-wcn6855-monitor-X.Y.Z.patch
```

Per-series patch naming is the path for a **major kernel jump**: save the ported patch as
`patches/ath11k-wcn6855-monitor-<new version>.patch` (one patch per series, e.g. a 6.17.x
patch next to the 6.16.x one). `install.sh` then picks it automatically for that series
without disturbing older series, and an exact-version name still wins when it matches. Keep
the existing patch format (plain unified diff, `a/`.../`b/` prefixes, no timestamps on the
`---`/`+++` lines) so diffs between revisions stay minimal.

Test build without installing:
```bash
make -C /lib/modules/$(uname -r)/build M=$PWD/linux/drivers/net/wireless/ath/ath11k \
     CONFIG_ATH11K=m CONFIG_ATH11K_PCI=m CONFIG_ATH11K_AHB= modules
```

## Kernel upgrades (DKMS autoinstall)
`install.sh` writes a `dkms.conf` with `AUTOINSTALL="yes"` and
`BUILD_EXCLUSIVE_KERNEL="^<series>\."` (e.g. `^6\.16\.`). As a result:

- **Point releases of the same series** (6.16.8 -> 6.16.9, 6.16.10, ...) rebuild
  automatically on upgrade, because the ath11k source is stable across a stable series.
  Without this the module was pinned to exactly one kernel and silently disappeared on
  any kernel bump, leaving stock `ath11k` and no monitor mode.
- **A new minor/major series** (6.16 -> 6.17, ...) is intentionally *not* auto-built:
  the patch hunks are cut against v6.16.8 ath11k source and may not apply or compile.
  `BUILD_EXCLUSIVE_KERNEL` keeps DKMS from building a stale tree against a kernel it was
  never tested on, which protects normal Wi-Fi. After such an upgrade, re-run
  `sudo ./install.sh` (it fetches the matching stable source and applies the newest
  patch); if the patch does not apply, port it by hand using the anchors below and save
  it as `patches/ath11k-wcn6855-monitor-<new version>.patch`.
- **Fallback is safe:** if the DKMS build is absent or fails, the kernel keeps its
  in-tree `ath11k`, so normal Wi-Fi works (only monitor mode is unavailable).

**Secure Boot / MOK.** On the test machine Secure Boot is off, so no module signing or
MOK enrollment is needed. If Secure Boot is ever enabled, the DKMS module must be signed
and its key enrolled (`mokutil --import /var/lib/dkms/mok.pub`, confirm at the next
reboot) or the kernel will refuse to load the unsigned module and Wi-Fi falls back to
the signed in-tree driver.

**Default TX parameters.** As of the data/control TX default-on change,
`monitor_tx_data` defaults to `1` (`ATH11K_MON_TX_DATA_VDEV_META`) and `monitor_tx_ctl`
to `1` (`ATH11K_MON_TX_CTL_WMI`) in `core.c`. Regulatory enforcement in
`ath11k_mac_mgmt_tx_vdev` (per-frame reject of `DISABLED`/`NO_IR`/`RADAR`) is unchanged,
so default-on still transmits only where the regdomain allows. This default is
experimental and needs an on-hardware test after a reboot before being relied on.

## Context-robust hunks
Three edits were originally single-line, in-place changes and broke on a cosmetic upstream
change to the exact line (6.17/6.18), so the patch failed to apply there. They were reworked
as insertions that leave the upstream line untouched, so they survive those changes. The
6.16.8 result is semantically identical to the earlier revision (verified: applying the patch
to a pristine v6.16.8 tree differs from the deployed `/usr/src` tree only in these three
spots), so no reinstall is needed on 6.16.8. The reworked patch applies with zero rejects to
v6.17.13 and v6.18.70, where the old patch failed on exactly these hunks.

1. **mac.c monitor vdev address** (`ath11k_mac_monitor_vdev_create`). Upstream declares
   `u8 tmp_addr[6] = {0};` (changed to `{}` in 6.17+). The patch no longer deletes that line;
   it keeps it (now identical to upstream) and inserts, above the unchanged
   `ath11k_wmi_vdev_create(ar, tmp_addr, &param)` call:
   `ath11k_mac_monitor_internal_addr(ar, tmp_addr);` then
   `ether_addr_copy(ar->monitor_vdev_addr, tmp_addr);`. `ar->monitor_vdev_addr` ends up with
   the internal address and the create call receives the same bytes as before.
2. & 3. **dp_rx.c nss clamp** (`ath11k_dp_rx_h_rate`, VHT and HE cases, see #8). An upstream
   line just above the assignment moved in 6.18, which broke the in-place rewrite. The
   assignment `rx_status->nss = nss;` is now left as upstream context and the clamp is inserted
   right after it: `if (!rx_status->nss) rx_status->nss = 1;`.

Prefer insertions over in-place single-line edits whenever porting, for the same reason.

## The changes, one by one

### 1. Enable monitor (`core.c`, `ath11k_hw_params[]`)
In the `"wcn6855 hw2.0"` and `"wcn6855 hw2.1"` entries: `.supports_monitor = false` → `true`.
Without it `mac.c` removes `NL80211_IFTYPE_MONITOR` from `interface_modes` (`-EOPNOTSUPP`).

### 2. NAPI must not consume the monitor destination ring (`dp.c`, `ath11k_dp_service_srng`)
On chips without rxdma1 the monitor path reads MPDU link descriptors from
`rxdma_err_dst_ring` (see `ath11k_dp_rx_mon_dest_process`, ring chosen by `rxdma1_enable`).
The interrupt path `ath11k_dp_process_rxdma_err` drains the same ring and frees the buffers.
Fix: skip `ath11k_dp_process_rxdma_err` for that mac while
`!hw_params.rxdma1_enable && test_bit(ATH11K_FLAG_MONITOR_STARTED, &ar->monitor_flags)`.

### 3. No double DMA unmap (`dp_rx.c`)
`ath11k_dp_rx_mon_mpdu_pop` unmaps a buffer, sets `rxcb->unmapped = 1` and may leave it in the
IDR. Other paths later unmapped it again; the second unmap can tear down an IOVA already
reused by a new buffer, so the card DMAs into an unmapped page (`AMD-Vi IO_PAGE_FAULT`, host hang).
Fix: wrap every `dma_unmap_single` of RX refill buffers in `if (!rxcb->unmapped)`:
`ath11k_dp_rxdma_buf_ring_free`, `ath11k_dp_process_rx` (REO), `ath11k_dp_rx_h_null_q_desc` area,
`ath11k_dp_rx_process_wbm_err`, `ath11k_dp_process_rxdma_err`.

### 4. Restore normal RX after monitor (`dp_tx.c`, `ath11k_dp_tx_htt_monitor_mode_ring_config`)
Monitor start programs `rx_mac_buf_ring` with buffer size 1024 and MO (promiscuous) filters,
but `reset == true` did nothing for `!rxdma1_enable`. Station RX then got split 1024-byte
buffers (`WARN` in `ath11k_dp_rx_msdu_coalesce` / `ath11k_dp_rx_h_undecap_raw`).
Fix: add an `else` branch: `rx_filter = HTT_RX_MON_FILTER_TLV_FLAGS_MON_BUF_RING`,
`pkt_filter_flags3 = HTT_RX_FP_DATA_FILTER_FLASG3`, size `DP_RX_BUFFER_SIZE`.

### 5. Optional monitor vdev recreate (`mac.c`, `ath11k_mac_monitor_vdev_start`, `core.h`)
Module parameter `monitor_recreate`, **off by default**. If it is set and
`monitor_vdev_started_once` is true: `ath11k_wmi_vdev_delete` + wait `vdev_delete_done` +
`ath11k_wmi_vdev_create` (type MONITOR, same `vdev_id`, `ar->mac_addr`, chains for 2G/5G) +
`WMI_VDEV_PARAM_NSS`, then normal start. Set the flag after a successful start; clear it
wherever `monitor_vdev_id = -1`.

An earlier version of the patch recreated the vdev on every start. It was later found that
channels 1/6/11 retune without recreate if the vdev is not forced passive (see 6) and the
interface has not been associated since the driver was loaded (see 14).

### 6. Passive only where required (`mac.c` + module parameters in `core.c`/`core.h`)
In `ath11k_mac_monitor_vdev_start`, for `!rxdma1_enable`: if the channel has
`IEEE80211_CHAN_RADAR` (or `monitor_passive=1`), set `arg.channel.chan_radar = false;
arg.channel.passive = true;`. Arming radar detection/CAC on a monitor vdev hung the firmware
and the whole laptop. All other channels follow their regulatory flags
(`passive = !!(flags & IEEE80211_CHAN_NO_IR)`). Do not force passive on every channel: it
rules out TX. Early tests also showed no retuning with forced passive, but they did not
separate that from the association problem (see 14).
`ath11k_mac_op_assign_vif_chanctx` refuses DFS for monitor with `-EOPNOTSUPP` only if
`monitor_dfs=0` (default Y).

Self peer: `monitor_self_peer=1` creates a peer before vdev start (off by default, made no
difference in tests). The upstream monitor peer deletion in `unassign_vif_chanctx` is replaced
by `ath11k_mac_monitor_peer_delete` called from `ath11k_mac_monitor_vdev_stop`.

### 7. RSSI (`dp_rx.c`, `ath11k_update_radiotap`)
With `WMI_TLV_SERVICE_HW_DB2DBM_CONVERSION_SUPPORT` `rssi_comb` is already signed dBm:
`rxs->signal = (s8)ppduinfo->rssi_comb;` else keep `+ ATH11K_DEFAULT_NOISE_FLOOR`.

### 8. nss for VHT/HE (`dp_rx.c`, `ath11k_update_radiotap` and `ath11k_dp_rx_h_rate`)
If `rxs->encoding` is VHT or HE and `rxs->nss == 0`, set `rxs->nss = 1` (mac80211 WARNs
"Rate marked as an HE rate but data is invalid" and drops the frame otherwise). `ath11k_dp_rx_h_rate` keeps the upstream `rx_status->nss = nss;` line and adds a
post-assignment fixup right after it (`if (!rx_status->nss) rx_status->nss = 1;`) in both
the VHT and HE cases, rather than rewriting the assignment in place -- see "Context-robust
hunks" below.

### 9. Rate-limit retunes (`mac.c`, `ath11k_mac_monitor_vdev_start`, `core.h`)
Back-to-back vdev delete/create from fast channel hopping (airodump default 250 ms, 45
frequencies) hung the host after ~2 minutes. Field `unsigned long monitor_last_retune` in
`struct ath11k`; for `!rxdma1_enable`, before every monitor vdev start `msleep` until 500 ms
(`ATH11K_MON_RETUNE_MIN_MS`) have passed since the previous one, with or without
`monitor_recreate`.

### 10. mac id in RX buffer cookies (`dp_rx.c`)
The RX buffer cookie stores the rxdma mac id (0 or 1 on WCN6855, which has two rxdma
rings but one pdev). `ath11k_dp_process_rx`, `ath11k_dp_process_rx_err` and
`ath11k_dp_rx_process_wbm_err` used it directly as `ab->pdevs[mac_id].ar`; for mac id 1
`ar` is NULL -> `BUG: kernel NULL pointer dereference, address 0x90` in `_raw_spin_lock_bh`
(kernel panic in interrupt). Buffers with mac id 1 become common after monitor mode.
Fix: right after each `FIELD_GET(DP_RXDMA_BUF_COOKIE_PDEV_ID, ...)` add
`mac_id = ath11k_hw_mac_id_to_pdev_id(&ab->hw_params, mac_id);`.

### 11. Monitor TX path (`mac.c`, `wmi.c`, `core.c`, `core.h`)
Management frames sent on the monitor vdev were completed by the firmware with status 1
(discard, by the qcacld `WMI_MGMT_TX_COMP_TYPE_*` numbering). They were completed with
status 0, and access points replied, only with both of:
- a helper vdev (`monitor_tx_helper=1`: STA vdev with a locally administered MAC, created on
  first TX, removed in `ath11k_mac_monitor_vdev_stop` and reset in recovery);
  `ath11k_mac_mgmt_tx_vdev` selects it. It is never created on `DISABLED`, `NO_IR` or `RADAR`
  channels;
- `cmd->chanfreq` = monitor frequency (`ath11k_wmi_mgmt_get_freq` now takes the skb;
  `monitor_tx_chanfreq=Y`).

`monitor_tx_helper` 2 and 3 return `-EOPNOTSUPP`; mode 4 (AP) is untested. A
`WMI_PEER_CREATE` for the own address of a `WMI_VDEV_TYPE_STA` vdev crashed the WCN6855
firmware, so the STA helper vdev is only created and gets no self peer.

### 12. Filter injected frames (`mac.c`, `ath11k_mac_op_tx`)
For a monitor vif without rxdma1, `ath11k_mac_monitor_tx_allowed` passes only management
frames of at least a 3-address header. A unicast `addr1` additionally needs
`monitor_tx_unicast=1` (see 15).

`monitor_tx_debug=1` logs the firmware tx status of every injected management frame
(`wmi_process_mgmt_tx_comp`).

### 13. Management TX queue (`mac.c`)
Found after that firmware crash:
- use-after-free of the vif (UBSAN) when queued frames outlived `remove_interface`:
  `ath11k_mgmt_over_wmi_tx_work` now dequeues under `conf_mutex`, and
  `ath11k_mac_vif_purge_mgmt_queue` drops the vif's frames in `remove_interface`;
- every queued frame blocked for seconds while the recovery work waited on the same single
  threaded workqueue: on `-EAGAIN` the work stops and purges the queue.

The firmware crash recovery path was not exercised again after these fixes.

### 14. Old channel after AP or station use (`mac80211`, fixed in `tools/mon.sh`)
Earlier thought to be the firmware staying on the channel. `ath11k` hands the frames of the
new channel to `ieee80211_rx_napi` with the right band and frequency, but
`ieee80211_rx_monitor` skips a monitor netdev whose `bss_conf.chanreq.oper` has another
frequency. With a virtual monitor `iw set freq` does not update it, and 6.16 does not clear
it on an interface type change. A new netdev (`iw dev wlan0 del`, `iw phy ... interface add`)
fixes it without a driver reload. Create it as `managed` and wait before
`nmcli dev set wlan0 managed no`, or NetworkManager does not track it or takes it over.

### 15. Temporary peer for unicast (`mac.c`, `wmi.c`, `core.c`, `core.h`)
An early test sent unicast (and data) frames through the helper vdev with no peer: no tx
status came back and the firmware crashed. `ath10k` creates a temporary peer for
off-channel tx because its firmware requires one; the same is done here:
- `ath11k_mac_monitor_tx_peer_set` (called from `ath11k_mac_mgmt_tx_wmi`, under
  `conf_mutex`) keeps exactly one peer, for the current `addr1`, on the helper vdev. It
  refuses an address that already has a peer on any vdev, because `ath11k_peer_create`
  would take it over;
- after `ath11k_wmi_mgmt_send` the work waits on `monitor_tx_done`, completed by
  `wmi_process_mgmt_tx_comp` for `monitor_tx_wait_buf_id`. The skb must not be touched
  after the send. On a 1 s timeout `monitor_tx_stuck` disables unicast until the monitor
  vdev is started again;
- the peer is deleted before the receiver changes and in `ath11k_mac_monitor_helper_stop`;
  the state is cleared in `ath11k_core_pre_reconfigure_recovery`.

The timeout path and recovery with an active temporary peer have not been exercised.

### 16. RX filter with other vdevs (`dp_tx.c`, `mac.c`)
Without `rxdma1` the monitor filter goes to the `HAL_RXDMA_BUF` rings, which also carry the
data RX of the other vdevs: with it, ping through a connected station lost 100%.
`ath11k_dp_tx_htt_monitor_rx_buf_ring_config` sets it only without a STA or AP vif
(`ath11k_mac_monitor_wants_full_rx`; the P2P device does not count). Adding or removing such
a vif switches the filter of a started monitor.
With the rings unchanged the monitor sees only what the STA or AP vif transmits. Tested with
one AP client: no ping loss with the default filter, and for an AP started after monitor-only
use. With the full filter forced on, the AP received nothing, and it did not recover after
the filter was removed, only after an AP restart. The restored ring filter itself is not the
cause (a STA, and an AP started later, work with it); which AP or peer state breaks is not
known.
`ath11k_mac_get_arvif` does not warn for the monitor helper and internal monitor vdevs.

### 17. Unicast data and control through the datapath (`mac.c`, `dp_tx.c`, `wmi.c`)
`ath11k_mac_monitor_tx_dp`, per frame on the STA helper vdev: peer create for `addr1`, vdev
start, peer assoc (wait for the confirmation), vdev up, authorize, WMI barrier, settle,
`ath11k_dp_tx_monitor` (raw encap), wait for the completion, vdev down, stop, peer delete.

`vdev_up` and `WMI_PEER_AUTHORIZE` have no response event and the TCL ring is served
independently of WMI. Without synchronisation 10-23% of data frames completed with HTT
status DROP. Measured: waiting for the response of a following WMI command
(`ath11k_wmi_send_pdev_temperature_cmd`) alone left about 5%; the barrier plus
500 us still dropped one of 300; the barrier plus 2000 us or more, and a plain 3000 us
sleep, dropped none of 300. The driver uses the barrier plus `ATH11K_MON_TX_SETTLE_US`
(3000): 860 of 860 and 637 of 637 data frames ACKed.

### 18. Retry limit of injected control frames (`wmi.c`, `core.c`)
RTS is answered by CTS, not ACK, so the hardware repeats it (about 16 transmissions with WMI
TX, about 12 through the datapath). `ath11k_wmi_mgmt_send` sets `tx_params_valid` and appends
`struct wmi_mgmt_send_params` (`WMI_TAG_TX_SEND_PARAMS`) with only
`WMI_TX_PARAMS_DWORD0_RETRY_LIMIT`, for control frames of a monitor vif. The frame TLV length
is then rounded up to 4. Measured: limit N gives N+1 transmissions (1, 2, 4, 8), 15 gives 16,
0 is the firmware default. Without effect with value 1: pdev `CTRL_RETRY_LIMIT` and
`MGMT_RETRY_LIMIT`, vdev `NON_AGG_SW_RETRY_TH` and `RC_NUM_RETRIES`.

## Debugging hangs
Make the kernel panic and store the log in EFI pstore instead of freezing:
```bash
sudo sysctl kernel.softlockup_panic=1 kernel.hardlockup_panic=1 kernel.panic_on_oops=1 kernel.panic=15
# after the automatic reboot:
sudo cat /var/lib/systemd/pstore/*/*/dmesg.txt
```

## How it was verified
Current version, ThinkPad X13 Gen 3, kernel 6.16.8.
- With `monitor_tx_unicast=1`, one own AP, channel 11: directed probe requests in bursts of
  1/10/50 (the AP replied); alternating between the AP and a nonexistent address; channel
  switch 11 -> 1 -> 11 on the fly; `aireplay-ng --test -a <own AP>` 30/30 in 5 runs.
- Channel 44 (`NO_IR`): injected frames never reached the driver (mac80211 drops them).
- 3 minutes of `airodump-ng` hopping over all allowed frequencies at 0.25 s.
The items below were verified on the previous revision (without 15, retune pause only with
`monitor_recreate=1`), except broadcast injection on channel 1 and managed mode, which were
repeated.
- Passive RX after a fresh driver load: beacons on channels 1, 6, 11, 44, and back to 1.
  No beacons captured in 6 s on 36, 48, 149.
- `aireplay-ng --test`: `Injection is working!` on 1, 6, 11 and again on 1.
- `airmon-ng start`, `airodump-ng`, `aireplay-ng --test`, `airmon-ng stop` on channel 1.
- Managed mode afterwards: association and ping.
- `tools/mon.sh` logic: started while associated, it reloaded the driver once; channels
  6, 11 and 1 were then received.
- No `WARNING`, `BUG`, `UBSAN`, `IO_PAGE_FAULT` or firmware crash during these runs.

Earlier version only (vdev recreate on every start; not repeated since):
- DFS 52/100/116 and 6 GHz channel 5 RX;
- `airodump-ng` hopping 45 frequencies for 10 min at 2 s and at 0.25 s.

## Known limits
- Two processes switching channels at once produced `IO_PAGE_FAULT` once (before fixes 3 and 9).
  Keep one channel controller.
- Only management frames can be injected; unicast is opt-in (see 12 and 15).
- Firmware tx status 0 does not prove an ACK.
- No TX on 5 GHz where the firmware regulatory domain marks the channel `PASSIVE-SCAN`.
