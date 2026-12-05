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

# ---- 关闭项的两类判据（别混用，混用会误报/漏报）----------------
# 内核符号：**在这里只提示，不判失败**。
# openwrt/.config 里的 CONFIG_USB_SUPPORT 之类是"包的依赖镜像"，
# 和真正编进内核的 build_dir/*/linux-*/.config 不是同一个东西：
# Release -12 的原件就是顶层=y、内核=n（报告里 PASS）。
# 拿它当判据只会误报，真正的判据在 verify-image.sh（读内核 .config）。
note_kernel() {
	grep -qxE "CONFIG_$1=(y|m)" "${CONFIG_FILE}" \
		&& echo "  [提示] 顶层 .config 仍是 y（最终以编译后内核 .config 为准）: $1"
	return 0
}

# 包符号：**不能只看 .config**。
# qualcommax 的 DEFAULT_PACKAGES 会被 image.mk 直接并入镜像 PACKAGES，
# 那里的包在 .config 里是 =m，却照样装进固件（ipq-wifi-zn_m2 / kmod-fs-ext4
# 都是这样）。所以判据是"两条都不成立"：
#   a) 没被显式选成 =y（=y 必进镜像）
#   b) 不在 target 的 DEFAULT_PACKAGES 里（在那里面 =m 也进镜像）
TARGET_MK="${TARGET_MK:-target/linux/qualcommax/Makefile}"
default_pkgs_block() {
	awk '/^[[:space:]]*DEFAULT_PACKAGES/ {f=1} f {print; if ($0 !~ /\\[[:space:]]*$/) f=0}' \
		"${TARGET_MK}" 2>/dev/null
}
off_pkg() {
	local pkg="${1#PACKAGE_}" bad=0
	grep -qx "CONFIG_$1=y" "${CONFIG_FILE}" && { echo "  [多余] 被选为 =y（必进镜像）: ${pkg}"; bad=1; }
	if [ -f "${TARGET_MK}" ] && default_pkgs_block | grep -qE "(^|[^A-Za-z0-9_-])${pkg}([^A-Za-z0-9_-]|$)"; then
		echo "  [多余] 仍在 DEFAULT_PACKAGES（=m 也会进镜像）: ${pkg}"; bad=1
	fi
	[ "${bad}" -ne 0 ] && FAIL=1
	return 0
}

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
echo "   [内核]（仅提示，编译结束后由 verify-image 判定）"
note_kernel SCSI
note_kernel USB_SUPPORT
note_kernel MMC
note_kernel ATA
echo "   [包]"
off_pkg PACKAGE_kmod-ath11k
off_pkg PACKAGE_kmod-ath11k-ahb
off_pkg PACKAGE_kmod-ath11k-pci
off_pkg PACKAGE_ath11k-firmware-ipq6018
off_pkg PACKAGE_wpad-openssl
off_pkg PACKAGE_wpad-basic-mbedtls
off_pkg PACKAGE_kmod-usb-core
off_pkg PACKAGE_kmod-usb3
off_pkg PACKAGE_kmod-usb-storage
off_pkg PACKAGE_kmod-usb-storage-uas
off_pkg PACKAGE_kmod-scsi-core
off_pkg PACKAGE_automount

echo
if [ "${FAIL}" -ne 0 ]; then
	echo "==> 配置校验失败：上面 '仍在 DEFAULT_PACKAGES' 的条目要去 scripts/diy.sh 的 DEFAULT_PKGS_DROP 里补名字；"
	echo "    其余条目说明上游改了包名或依赖关系，按提示修 scripts/verify-config.sh。"
	exit 1
fi

echo "==> 配置校验通过"
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET|PROFILE)=' "${CONFIG_FILE}" || true
