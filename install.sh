#!/bin/bash
# Установка патча monitor mode для Qualcomm WCN6855 (QCNFA765) через DKMS.
# Оригинальный модуль ядра не трогается: DKMS кладёт свой в /lib/modules/<ядро>/updates/dkms.
#   sudo ./install.sh            собрать под текущее ядро
#   sudo ./install.sh 6.16.8     взять исходники ath11k этой версии ядра (vanilla stable)
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
cd "$(dirname "$0")"; HERE=$PWD
KREL=$(uname -r)
VER=${1:-$(echo "$KREL" | grep -oE '^[0-9]+\.[0-9]+(\.[0-9]+)?')}
# Kernel series (e.g. 6.16) used to let DKMS auto-rebuild across point releases.
SERIES=$(echo "$VER" | grep -oE '^[0-9]+\.[0-9]+')
# Pick the patch: exact version, else newest in the same series (6.16.*),
# else newest overall. Per-series naming (patches/ath11k-...-<ver>.patch) lets
# a major kernel jump ship its own patch without disturbing older series.
PATCH=patches/ath11k-wcn6855-monitor-"$VER".patch
if [ ! -f "$PATCH" ]; then
  PATCH=$(ls -v patches/ath11k-wcn6855-monitor-"$SERIES".*.patch 2>/dev/null | tail -1)
  [ -n "$PATCH" ] || PATCH=$(ls -v patches/*.patch 2>/dev/null | tail -1)
fi
[ -n "$PATCH" ] && [ -f "$PATCH" ] || { echo "No patch found in patches/"; exit 1; }
echo "Kernel: $KREL  source: v$VER  patch: $PATCH"
for p in git make dkms; do command -v $p >/dev/null || { echo "Install $p first"; exit 1; }; done
[ -d /lib/modules/$KREL/build ] || { echo "Install kernel headers: apt install linux-headers-$KREL"; exit 1; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
git clone -q --depth 1 --filter=blob:none --sparse --branch "v$VER" \
  https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git "$WORK/linux"
(cd "$WORK/linux" && git sparse-checkout set --no-cone /drivers/net/wireless/ath/ath11k/ '/drivers/net/wireless/ath/*.h')
(cd "$WORK/linux" && patch -p1 --no-backup-if-mismatch < "$HERE/$PATCH") || {
  echo "Patch does not apply to v$VER. See PORTING.md"; exit 1; }

SRC=/usr/src/ath11k-wcn6855-monitor-$VER
rm -rf "$SRC"; mkdir -p "$SRC/ath"
cp "$WORK"/linux/drivers/net/wireless/ath/*.h "$SRC/ath/"
cp -r "$WORK/linux/drivers/net/wireless/ath/ath11k" "$SRC/ath/"
cat > "$SRC/dkms.conf" <<CONF
PACKAGE_NAME="ath11k-wcn6855-monitor"
PACKAGE_VERSION="$VER"
BUILD_EXCLUSIVE_KERNEL="^${SERIES//./\\.}\\."
MAKE[0]="make -C \${kernel_source_dir} M=\${dkms_tree}/\${PACKAGE_NAME}/\${PACKAGE_VERSION}/build/ath/ath11k CONFIG_ATH11K=m CONFIG_ATH11K_PCI=m CONFIG_ATH11K_AHB= modules"
CLEAN="make -C \${kernel_source_dir} M=\${dkms_tree}/\${PACKAGE_NAME}/\${PACKAGE_VERSION}/build/ath/ath11k clean"
BUILT_MODULE_NAME[0]="ath11k"
BUILT_MODULE_LOCATION[0]="ath/ath11k/"
DEST_MODULE_LOCATION[0]="/updates/dkms"
BUILT_MODULE_NAME[1]="ath11k_pci"
BUILT_MODULE_LOCATION[1]="ath/ath11k/"
DEST_MODULE_LOCATION[1]="/updates/dkms"
AUTOINSTALL="yes"
CONF
sync
dkms remove -m ath11k-wcn6855-monitor -v "$VER" --all >/dev/null 2>&1 || true
dkms add -m ath11k-wcn6855-monitor -v "$VER"
dkms build -m ath11k-wcn6855-monitor -v "$VER"
dkms install -m ath11k-wcn6855-monitor -v "$VER" --force
sync
for f in /lib/modules/$KREL/updates/dkms/ath11k*.ko*; do xz -t "$f" 2>/dev/null || [ "${f##*.}" != xz ] || { echo "BAD $f"; exit 1; }; done
echo
echo "Installed. Reload the driver (Wi-Fi drops for ~10 s) or reboot:"
echo "  sudo sh -c 'sync; modprobe -r ath11k_pci ath11k; modprobe ath11k_pci'"
echo "Check: iw list | grep -A8 'Supported interface modes'   (must show: monitor)"
echo
echo "AUTOINSTALL=yes: DKMS rebuilds this module automatically on $SERIES.x point"
echo "releases (e.g. $SERIES.9), so a routine kernel update keeps monitor mode."
echo "A new kernel SERIES (e.g. a $SERIES -> next minor jump) is NOT covered: the"
echo "~10 patch hunks are pinned to v$VER ath11k source and may not apply. After"
echo "such an upgrade re-run this script (sudo ./install.sh); if the patch fails to"
echo "apply, it needs porting -- see PORTING.md. A failed/absent build is safe: the"
echo "in-tree ath11k stays loaded, so normal Wi-Fi keeps working (just no monitor)."
