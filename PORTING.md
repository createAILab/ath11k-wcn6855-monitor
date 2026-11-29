# Porting the patch to a new kernel

The patch lives in `patches/ath11k-wcn6855-monitor-<kernel>.patch` and touches only
`drivers/net/wireless/ath/ath11k/{core.c,core.h,dp.c,dp_rx.c,dp_tx.c,mac.c}`.
`install.sh` downloads `ath11k` of the requested stable version from git.kernel.org and applies
the newest patch. If it fails, port each change below by hand (search anchors are given),
build, then save the result as `patches/ath11k-wcn6855-monitor-<new version>.patch`.

Make a new patch from a fixed tree:
```bash
git -C linux diff -- drivers/net/wireless/ath/ath11k > patches/ath11k-wcn6855-monitor-X.Y.Z.patch
```

Test build without installing:
```bash
make -C /lib/modules/$(uname -r)/build M=$PWD/linux/drivers/net/wireless/ath/ath11k \
     CONFIG_ATH11K=m CONFIG_ATH11K_PCI=m CONFIG_ATH11K_AHB= modules
```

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

### 5. Retune = recreate the monitor vdev (`mac.c`, `ath11k_mac_monitor_vdev_start`, `core.h`)
WCN6855 firmware stays on the first channel a monitor vdev was started on; vdev stop + start
(or start with `restart = true`) on another channel is ignored (0 frames). Fix: field
`bool monitor_vdev_started_once` in `struct ath11k` (next to `monitor_vdev_id`); if set,
`ath11k_wmi_vdev_delete` + wait `vdev_delete_done` + `ath11k_wmi_vdev_create`
(type MONITOR, same `vdev_id`, zero MAC, chains for 2G/5G) + `WMI_VDEV_PARAM_NSS`, then normal
start. Set the flag after a successful start; clear it wherever `monitor_vdev_id = -1`.

### 6. DFS as passive receive (`mac.c` + module parameter in `core.c`/`core.h`)
In `ath11k_mac_monitor_vdev_start`, for `!rxdma1_enable`: `arg.channel.chan_radar = false;
arg.channel.passive = true;`. Arming radar detection/CAC on a monitor vdev hung the firmware
and the whole laptop. `ath11k_mac_op_assign_vif_chanctx` refuses DFS for monitor with
`-EOPNOTSUPP` only if `ath11k_monitor_dfs == false` (module parameter `monitor_dfs`, default Y).

### 7. RSSI (`dp_rx.c`, `ath11k_update_radiotap`)
With `WMI_TLV_SERVICE_HW_DB2DBM_CONVERSION_SUPPORT` `rssi_comb` is already signed dBm:
`rxs->signal = (s8)ppduinfo->rssi_comb;` else keep `+ ATH11K_DEFAULT_NOISE_FLOOR`.

### 8. nss for VHT/HE (`dp_rx.c`, `ath11k_update_radiotap` and `ath11k_dp_rx_h_rate`)
If `rxs->encoding` is VHT or HE and `rxs->nss == 0`, set `rxs->nss = 1` (mac80211 WARNs
"Rate marked as an HE rate but data is invalid" and drops the frame otherwise). In
`ath11k_dp_rx_h_rate` both `rx_status->nss = nss;` lines become `nss ? nss : 1`.

### 9. Rate-limit retunes (`mac.c`, `ath11k_mac_monitor_vdev_start`, `core.h`)
Back-to-back vdev delete/create from fast channel hopping (airodump default 250 ms, 45
frequencies) hung the host after ~2 minutes. Field `unsigned long monitor_last_retune` in
`struct ath11k`; before recreating, `msleep` until 500 ms (`ATH11K_MON_RETUNE_MIN_MS`) have
passed since the previous retune. Tools still work at any hop rate, they just get throttled.

### 10. mac id in RX buffer cookies (`dp_rx.c`)
The RX buffer cookie stores the rxdma mac id (0 or 1 on WCN6855, which has two rxdma
rings but one pdev). `ath11k_dp_process_rx`, `ath11k_dp_process_rx_err` and
`ath11k_dp_rx_process_wbm_err` used it directly as `ab->pdevs[mac_id].ar`; for mac id 1
`ar` is NULL -> `BUG: kernel NULL pointer dereference, address 0x90` in `_raw_spin_lock_bh`
(kernel panic in interrupt). Buffers with mac id 1 become common after monitor mode.
Fix: right after each `FIELD_GET(DP_RXDMA_BUF_COOKIE_PDEV_ID, ...)` add
`mac_id = ath11k_hw_mac_id_to_pdev_id(&ab->hw_params, mac_id);`.

## Debugging hangs
Make the kernel panic and store the log in EFI pstore instead of freezing:
```bash
sudo sysctl kernel.softlockup_panic=1 kernel.hardlockup_panic=1 kernel.panic_on_oops=1 kernel.panic=15
# after the automatic reboot:
sudo cat /var/lib/systemd/pstore/*/*/dmesg.txt
```

## How it was verified
- `iw list` shows `monitor`; `iw dev wlan0 set type monitor` works.
- Fixed channel: beacons from several APs with radiotap (`tcpdump -i wlan0 -e`).
- Channel sequence 11 → 6 → 1 → 44 → 36 → DFS 52/100/116 → 6 GHz 5: correct frequency per frame.
- airodump-ng hopping 45 frequencies for 10 min at 2 s (212 APs) and at 0.25 s (113 APs): 0 errors, no hang.
- Monitor with fast hopping, then managed + 90 MB download: no WARN, no panic.

## Known limits
- Two processes switching channels at once produced `IO_PAGE_FAULT` once (before fixes 3 and 9).
  Keep one channel controller.
- Frame injection does not work: the monitor vdev is receive-only, there is no TX path for it.
  `aireplay-ng --test` and a raw AF_PACKET send both leave `tx_packets` at 0 (the raw send
  returns ENETDOWN). Adding a monitor TX path would be a separate, much larger change.
