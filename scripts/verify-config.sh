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
if [ ! -f "${TARGET_MK}" ]; then
	echo "  [警告] 找不到 ${TARGET_MK}：DEFAULT_PACKAGES 检查被跳过（上游可能改了目录结构）"
fi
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

echo "-- 5. 运行时依赖（homeproxy / sing-box 实际需要的）"
on PACKAGE_kmod-tun
on PACKAGE_kmod-nft-tproxy
on PACKAGE_kmod-inet-diag
on PACKAGE_ucode-mod-digest
on PACKAGE_firewall4
# dnsmasq-full 才带 nftset 支持，homeproxy 的域名分流靠它；缺了会静默失效。
# 注意：homeproxy 的 LUCI_DEPENDS 只声明了 firewall4 / ucode-mod-digest，
# 并没有直接依赖 dnsmasq-full —— 它是被 default-settings 间接拉进来的。
# 所以 config 里显式写了 CONFIG_PACKAGE_dnsmasq-full=y 兜底，这里再校验一次。
on PACKAGE_dnsmasq-full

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

# ---- 7. sing-box 与 homeproxy 的版本兼容（**编译前就能判定**）------
# sing-box 1.13.0 起对 inbound 里的 sniff / sniff_override_destination
# 是硬报错（option/inbound.go），而本分支 homeproxy 26.328 的生成器
# 给每个 inbound 都写这些字段 → sing-box check 失败 → homeproxy 起不来。
# 放在这里查，是因为 feeds 已经装好了，而编译还要再等 40 分钟：
# 版本不合就该立刻停下，而不是编完刷机才发现。
echo "-- 7. sing-box / homeproxy 兼容性"
SB_MK="feeds/packages/net/sing-box/Makefile"
HP_GEN="feeds/luci/applications/luci-app-homeproxy/root/etc/homeproxy/scripts/generate_client.uc"
if [ ! -f "${SB_MK}" ]; then
	echo "  [警告] 未找到 ${SB_MK}（feed 结构变了？），跳过兼容性检查"
elif [ ! -f "${HP_GEN}" ]; then
	echo "  [警告] 未找到 ${HP_GEN}（homeproxy 换包名了？），跳过兼容性检查"
else
	SB_VER="$(sed -n 's/^PKG_VERSION:=//p' "${SB_MK}" | head -1)"
	LEGACY="$(grep -cE "^[[:space:]]*sniff:[[:space:]]*true|sniff_override_destination:" "${HP_GEN}" 2>/dev/null || true)"
	# 版本 >= 1.13 ?
	if awk -v v="${SB_VER}" 'BEGIN{split(v,p,"-"); split(p[1],q,"."); exit !(q[1]>1 || (q[1]==1 && q[2]>=13))}'; then
		if [ "${LEGACY}" -gt 0 ]; then
			echo "  [不兼容] sing-box ${SB_VER} 会拒绝 homeproxy 生成的旧 inbound 字段（生成器里 ${LEGACY} 处 sniff）"
			echo "           → sing-box check 失败，homeproxy 起不来。把 sing-box 钉回 1.12.x（见 scripts/pin-versions.sh）"
			FAIL=1
		else
			echo "  OK   sing-box ${SB_VER} + 新式 route action"
		fi
	else
		echo "  OK   sing-box ${SB_VER} 仍接受旧 inbound 字段（${LEGACY} 处，仅告警）"
	fi
fi

echo
if [ "${FAIL}" -ne 0 ]; then
	echo "==> 配置校验失败，按上面的提示修："
	echo "    - '仍在 DEFAULT_PACKAGES' → 往 scripts/diy.sh 的 DEFAULT_PKGS_DROP 里补包名"
	echo "    - '不兼容' → 改 scripts/pin-versions.sh 里的版本"
	echo "    - '缺失/未启用' → 上游改包名了，改 configs/ 或本脚本"
	exit 1
fi

echo "==> 配置校验通过"
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET|PROFILE)=' "${CONFIG_FILE}" || true
