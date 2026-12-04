#!/usr/bin/env bash
# ============================================================
# 锁定插件版本（必须在 feeds update 之后执行）
#
# 为什么要锁：上游 feeds 一直在滚，新版本功能多但内存占用也涨。
# 这台机器只有 512MB 内存、跑的是家庭主路由，稳定 > 新。
#
#   sing-box / homeproxy : 1.13.13（HomeProxy 已验证的组合）
#   lucky                : 2.27.2（feed 由 diy.sh 钉在对应提交上）
#   zerotier             : 1.14.2（1.x 里最后一条长期稳定线，比 1.16 轻）
#
# 用法: bash scripts/pin-versions.sh openwrt
# ============================================================
set -uo pipefail

SRC_DIR="${1:-openwrt}"
BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAIL=0

SING_BOX_VER="1.13.13"
SING_BOX_HASH="38d6570738445c07497423dd05ac2a62276f00d9259f765bc843cac3365df324"

ZEROTIER_VER="1.14.2"
ZEROTIER_HASH="c2f64339fccf5148a7af089b896678d655fbfccac52ddce7714314a59d7bddbb"

LUCKY_VER="2.27.2"

# 改 PKG_VERSION 必须同时改 PKG_HASH，否则校验和不过，编译直接中断
pin_pkg() {
	local file="$1" ver="$2" hash="$3" name="$4"
	if [ ! -f "${file}" ]; then
		echo "  [缺失] ${name}: ${file} 不存在"
		return 1
	fi
	sed -i -E "s|^PKG_VERSION:=.*|PKG_VERSION:=${ver}|" "${file}"
	if [ -n "${hash}" ]; then
		sed -i -E "s|^PKG_HASH:=.*|PKG_HASH:=${hash}|" "${file}"
	fi
	if grep -qx "PKG_VERSION:=${ver}" "${file}" \
		&& { [ -z "${hash}" ] || grep -qx "PKG_HASH:=${hash}" "${file}"; }; then
		echo "  OK   ${name} -> ${ver}"
		return 0
	fi
	echo "  [失败] ${name} 版本未写入"
	return 1
}

echo "==> 锁定插件版本"

pin_pkg "${SRC_DIR}/feeds/packages/net/sing-box/Makefile" "${SING_BOX_VER}" "${SING_BOX_HASH}" sing-box || FAIL=1

# ------------------------------------------------------------
# zerotier：老版本要动两处补丁
#   0003 只针对 32 位 ARM(cortex-a7) 的 NEON 编译，aarch64 用不到，删掉；
#   0006 在 1.16 上写的，1.14.2 的 PortMapper.cpp 格式不同，换成适配版
#        （miniupnpc 2.2.8 的 UPNP_GetValidIGD 多两个参数，不加编不过）
# ------------------------------------------------------------
ZT_DIR="${SRC_DIR}/feeds/packages/net/zerotier"
if pin_pkg "${ZT_DIR}/Makefile" "${ZEROTIER_VER}" "${ZEROTIER_HASH}" zerotier; then
	rm -f "${ZT_DIR}/patches/0003-fix-compilation-for-arm_cortex-a7-neon.patch"
	if [ -f "${BOOT_DIR}/patches/zerotier/0006-add-support-for-miniupnpc-2.2.8.patch" ]; then
		cp -f "${BOOT_DIR}/patches/zerotier/0006-add-support-for-miniupnpc-2.2.8.patch" \
			"${ZT_DIR}/patches/0006-add-support-for-miniupnpc-2.2.8.patch"
		echo "  OK   zerotier 补丁已换成 1.14.2 适配版"
	else
		echo "  [缺失] patches/zerotier/0006-*.patch"
		FAIL=1
	fi
else
	FAIL=1
fi

# ------------------------------------------------------------
# lucky：版本由 diy.sh 里的 feed 提交固定，这里只做校验
# ------------------------------------------------------------
LUCKY_MK="${SRC_DIR}/feeds/lucky/lucky/Makefile"
if [ -f "${LUCKY_MK}" ] && grep -qx "PKG_VERSION:=${LUCKY_VER}" "${LUCKY_MK}"; then
	echo "  OK   lucky -> ${LUCKY_VER}（feed 已钉在对应提交）"
else
	echo "  [失败] lucky 不是 ${LUCKY_VER}，检查 diy.sh 里的 lucky feed 版本固定"
	FAIL=1
fi

echo "==> 当前插件版本"
for f in "${SRC_DIR}/feeds/packages/net/sing-box/Makefile" \
	"${SRC_DIR}/feeds/packages/net/zerotier/Makefile" \
	"${SRC_DIR}/feeds/lucky/lucky/Makefile" \
	"${SRC_DIR}/feeds/lucky/luci-app-lucky/Makefile"; do
	[ -f "$f" ] || continue
	printf "  %-22s %s\n" "$(dirname "$f" | xargs basename)" \
		"$(grep -m1 '^PKG_VERSION:=' "$f" | cut -d= -f2)"
done

if [ ${FAIL} -ne 0 ]; then
	echo "!! 版本锁定失败，终止构建（避免编出一个版本不对的固件）"
	exit 1
fi
echo "==> 版本锁定完成"
