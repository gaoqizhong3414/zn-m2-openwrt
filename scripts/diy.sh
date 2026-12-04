#!/usr/bin/env bash
# ============================================================
# 构建前的自定义步骤（在 feeds update 之前执行）
# 用法: bash scripts/diy.sh openwrt
# ============================================================
set -euo pipefail

SRC_DIR="${1:-openwrt}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> 源码目录: ${SRC_DIR}"

# ------------------------------------------------------------
# 1. 追加 lucky 软件源（固定到 lucky 2.27.2 对应的提交）
#    immortalwrt 的官方 feeds 里没有 lucky，
#    gdy666（lucky 作者）的仓库根目录同时含 lucky 与 luci-app-lucky。
#    上游已经到 3.x，内核体积/内存都比 2.x 大一截，这台机器只用 2.27.2。
# ------------------------------------------------------------
LUCKY_PIN="c1730565c6df4ab30d345cf73584f03f5cc7bc8f" # = lucky 2.27.2
LUCKY_FEED="src-git lucky https://github.com/gdy666/luci-app-lucky.git^${LUCKY_PIN}"
if grep -q "gdy666/luci-app-lucky" "${SRC_DIR}/feeds.conf.default"; then
	echo "==> 重置 lucky feed 到 2.27.2"
	sed -i -E "s|^src-git lucky .*|${LUCKY_FEED}|" "${SRC_DIR}/feeds.conf.default"
else
	echo "==> 追加 lucky feed（2.27.2）"
	echo "${LUCKY_FEED}" >>"${SRC_DIR}/feeds.conf.default"
fi

# ------------------------------------------------------------
# 2. 叠加自定义 rootfs 文件（主机名、时区、NTP、sysctl 调优等）
# ------------------------------------------------------------
if [ -d "${ROOT_DIR}/files" ]; then
	echo "==> 叠加 files/ 覆盖层"
	mkdir -p "${SRC_DIR}/files"
	cp -a "${ROOT_DIR}/files/." "${SRC_DIR}/files/"
fi
chmod 0755 "${SRC_DIR}/files/etc/uci-defaults/"* "${SRC_DIR}/files/usr/bin/"* 2>/dev/null || true

# ------------------------------------------------------------
# 3. 打开内核 BBR 拥塞控制 + fq 队列
#    走内核配置而不是找第三方 kmod 包，上游怎么改包名都不影响。
# ------------------------------------------------------------
patch_kconf() {
	local file="$1" sym="$2" val="$3"
	if grep -qs "^${sym}=" "${file}"; then
		sed -i "s|^${sym}=.*|${sym}=${val}|" "${file}"
	elif grep -qs "^# ${sym} is not set" "${file}"; then
		sed -i "s|^# ${sym} is not set|${sym}=${val}|" "${file}"
	else
		echo "${sym}=${val}" >>"${file}"
	fi
}

unset_kconf() {
	local file="$1" sym="$2"
	if grep -qs "^${sym}=" "${file}"; then
		sed -i "s|^${sym}=.*|# ${sym} is not set|" "${file}"
	else
		echo "# ${sym} is not set" >>"${file}"
	fi
}

for kc in "${SRC_DIR}"/target/linux/qualcommax/config-*; do
	[ -f "${kc}" ] || continue
	echo "==> 内核调优: $(basename "${kc}")"
	patch_kconf "${kc}" CONFIG_TCP_CONG_BBR y
	patch_kconf "${kc}" CONFIG_NET_SCH_FQ y
	# 6.12 把「默认拥塞控制算法」做成了 choice（DEFAULT_CUBIC/DEFAULT_BBR/DEFAULT_RENO）。
	# 只加 TCP_CONG_BBR=y 会让 DEFAULT_BBR 变成一个"新的可见选项"，而 choice 又没有
	# 显式取值时，kconfig 在 CI（没有 tty）会尝试交互询问并因 EOF 直接失败：
	#   scripts/kconfig/Makefile:85: syncconfig  Error 1
	# 所以这里必须把 choice 明确指定成 BBR，并显式取消 generic 配置里的 cubic。
	unset_kconf "${kc}" CONFIG_DEFAULT_CUBIC
	patch_kconf "${kc}" CONFIG_DEFAULT_BBR y
done

# ------------------------------------------------------------
# 4. 版本号带上构建时间，方便回滚时区分固件
# ------------------------------------------------------------
BUILD_DATE="$(date +%Y%m%d)"
SRC_SHA="$(git -C "${SRC_DIR}" rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
if [ -f "${SRC_DIR}/include/version.mk" ]; then
	# version.mk 里 REVISION 默认是注释掉的，先取消注释再覆盖
	sed -i "s|^# REVISION:=.*|REVISION:=zn-m2-${BUILD_DATE}-${SRC_SHA}|" "${SRC_DIR}/include/version.mk" || true
	sed -i "s|^REVISION:=.*|REVISION:=zn-m2-${BUILD_DATE}-${SRC_SHA}|" "${SRC_DIR}/include/version.mk" || true
fi

echo "==> diy 步骤完成"
