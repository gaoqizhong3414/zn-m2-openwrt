#!/usr/bin/env bash
# ============================================================
# 配置自检：defconfig 之后跑一遍，确保
#   - 目标机型挑对了
#   - 该有的插件都在（防止包名写错被 kconfig 悄悄丢弃）
#   - 该关的（WiFi / USB）真的关掉了
# 任何一项不满足就 FAIL，避免白编译两小时。
# 用法: bash scripts/verify-config.sh openwrt/.config
# ============================================================
set -uo pipefail

CONFIG_FILE="${1:-openwrt/.config}"
FAIL=0

on()  { grep -qx "CONFIG_$1=y" "${CONFIG_FILE}" || { echo "  [缺失] 未启用: $1"; FAIL=1; }; }
# 注意：kconfig 里模块是 =m 也算"启用"，只查 =y 会把 =m 漏掉
# （上一版 kmod-usb-* / kmod-scsi-core 就是以 =m 溜过去的）。
off() { grep -qxE "CONFIG_$1=(y|m)" "${CONFIG_FILE}" && { echo "  [多余] 不该启用: $1"; FAIL=1; }; }

echo "==> 校验配置文件: ${CONFIG_FILE}"

echo "-- 1. 目标平台 / 机型"
on TARGET_qualcommax_ipq60xx
on TARGET_DEVICE_qualcommax_ipq60xx_DEVICE_zn_m2

echo "-- 2. 必备功能包"
on PACKAGE_luci
on PACKAGE_luci-theme-argon
on PACKAGE_luci-app-firewall
on PACKAGE_luci-proto-ppp
on PACKAGE_ppp
on PACKAGE_ppp-mod-pppoe

echo "-- 3. 指定插件"
on PACKAGE_luci-app-homeproxy
on PACKAGE_sing-box
on PACKAGE_luci-app-zerotier
on PACKAGE_zerotier
on PACKAGE_luci-app-lucky
on PACKAGE_lucky
on PACKAGE_luci-app-upnp
on PACKAGE_luci-app-cpufreq

echo "-- 4. NSS 硬件加速内核模块"
on PACKAGE_kmod-qca-nss-dp
on PACKAGE_kmod-qca-nss-drv
on PACKAGE_kmod-qca-nss-ecm
on PACKAGE_kmod-qca-nss-drv-pppoe
on PACKAGE_nss-firmware-ipq60xx

echo "-- 5. 运行时依赖"
on PACKAGE_kmod-tun
on PACKAGE_kmod-nft-tproxy

echo "-- 6. 必须关闭的项目"
off PACKAGE_kmod-ath11k
off PACKAGE_kmod-ath11k-pci
off PACKAGE_ath11k-firmware-ipq6018
off PACKAGE_wpad-openssl
off PACKAGE_wpad-basic-mbedtls
off PACKAGE_kmod-usb-core
off PACKAGE_kmod-usb3
off PACKAGE_kmod-usb-storage
off PACKAGE_kmod-usb-storage-uas
off PACKAGE_kmod-scsi-core
off PACKAGE_automount

echo
if [ "${FAIL}" -ne 0 ]; then
	echo "==> 配置校验失败，请检查上面的条目（大概率是上游改包名了）"
	exit 1
fi

echo "==> 配置校验通过"
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET|PROFILE)=' "${CONFIG_FILE}" || true
