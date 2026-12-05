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
	# 这台机器没有贴片 USB / SD / SATA，但 qualcommax 的 config-6.12
	# 把 usbcore、ehci、sdhci_msm、mmc core、SCSI 全编成了 built-in。
	# 注意：这些不是 kmod 包，靠 .config 里的 CONFIG_PACKAGE_* 关不掉，
	# 只能在 target 的内核配置片段里关。关掉不影响 NSS / UBI / MTD。
	unset_kconf "${kc}" CONFIG_USB_SUPPORT
	unset_kconf "${kc}" CONFIG_MMC
	unset_kconf "${kc}" CONFIG_SCSI
	unset_kconf "${kc}" CONFIG_ATA
done

# ------------------------------------------------------------
# 4. 从 DEFAULT_PACKAGES 里摘掉未贴片硬件相关的包
#
#    qualcommax 的 DEFAULT_PACKAGES 里带了 automount / kmod-usb3 /
#    kmod-usb-dwc3(-qcom) / e2fsprogs / f2fs-tools / losetup。
#    其中 automount 会把 kmod-usb-storage → kmod-scsi-core 一起拉进来，
#    kconfig 于是把内核的 CONFIG_SCSI 重新选成 y —— 这就是上一版
#    "内核配置里关了 SCSI、成品里又回来" 的真正原因。
#    .config 里写 "# CONFIG_PACKAGE_x is not set" 顶不住 profile 的 select，
#    只能在 target 的 Makefile 里把包名删掉。
#    （注意：.config 里的 "CONFIG_X=n" 在 kconfig 里等于"未定义"，
#      会被默认值覆盖，所以那种写法本来就无效。）
# ------------------------------------------------------------
DEFAULT_PKGS_DROP="automount kmod-usb3 kmod-usb-dwc3 kmod-usb-dwc3-qcom e2fsprogs f2fs-tools losetup"
TARGET_MK="${SRC_DIR}/target/linux/qualcommax/Makefile"
if [ -f "${TARGET_MK}" ]; then
	python3 - "${TARGET_MK}" ${DEFAULT_PKGS_DROP} <<'PY'
import sys

path, drop = sys.argv[1], set(sys.argv[2:])
lines = open(path).read().split("\n")
out, i, removed = [], 0, set()
while i < len(lines):
    line = lines[i]
    if line.lstrip().startswith("DEFAULT_PACKAGES"):
        block = [line]
        while block[-1].rstrip().endswith("\\") and i + 1 < len(lines):
            i += 1
            block.append(lines[i])
        for b in block:
            toks = b.split(" ")
            kept = [t for t in toks if t not in drop]
            removed.update(t for t in toks if t in drop)
            out.append(" ".join(kept))
    else:
        out.append(line)
    i += 1
open(path, "w").write("\n".join(out) + "\n")
print("==> DEFAULT_PACKAGES 裁剪: " + (" ".join(sorted(removed)) or "无（已处理过）"))
PY
fi

# ------------------------------------------------------------
# 5. 硬件裁剪：把那 55MB 的 q6_region 还给 Linux，并关掉没贴片的 USB / SD
#
#    (1) q6_region 在 DT 里是 memory@4ab00000（0x4ab00000..0x4e1fffff，55MB），
#        reg 带 no-map，内核对它只做 memblock 摘除、连映射都不建，
#        启动之后任何手段都回收不了 —— 只能改 DT。
#        它是 WCSS/Q6（WiFi 固件）的专用 DDR：本固件 ath11k 驱动/固件全关，
#        Q6 remoteproc 也不会启动，这块内存一次都不会被读写。
#        删掉后 MemTotal 从 405MB 左右涨到 460MB 左右。
#        !! 将来若要启用 WiFi，必须删掉本段，否则 Q6 固件没有可用的 DDR。
#    (2) USB2/USB3 + qusb/ssphy、sdhc：板子上没贴片，现在只是白 probe。
#        上一组内核配置已经把驱动本身关掉，这里再把 DT 节点关掉，
#        避免出现"节点 okay 但没有驱动"的悬挂状态。
# ------------------------------------------------------------
DTS_M2="${SRC_DIR}/target/linux/qualcommax/files/arch/arm64/boot/dts/qcom/ipq6000-m2.dts"
if [ -f "${DTS_M2}" ] && ! grep -q "zn-m2 hw-slim" "${DTS_M2}"; then
	echo "==> DTS 裁剪: 删除 q6_region(55MB) + 关闭未贴片 USB/SD"
	cat >>"${DTS_M2}" <<'DTS_EOF'

/* zn-m2 hw-slim begin */
/*
 * 55MB q6_region（WCSS/Q6 WiFi 固件专用 DDR）在本固件里没有使用者：
 * ath11k 全套未编入，Q6 remoteproc 也不会启动。它是 no-map 预留，
 * 启动后无法回收，只能在这里删掉，把那 55MB 还给 Linux。
 * 若将来要启用 WiFi，必须删除本段。
 */
/ {
	reserved-memory {
		/delete-node/ memory@4ab00000;
	};
};

&q6v5_wcss {
	status = "disabled";
	/delete-property/ memory-region;
};

/* 未贴片的 USB2 / USB3 与 SD 控制器 */
&usb2 { status = "disabled"; };
&usb3 { status = "disabled"; };
&qusb_phy_0 { status = "disabled"; };
&qusb_phy_1 { status = "disabled"; };
&ssphy_0 { status = "disabled"; };
&sdhc { status = "disabled"; };
/* zn-m2 hw-slim end */
DTS_EOF
else
	echo "==> DTS 裁剪: 已应用（或未找到 ipq6000-m2.dts），跳过"
fi

# ------------------------------------------------------------
# 6. 版本号带上构建时间，方便回滚时区分固件
# ------------------------------------------------------------
BUILD_DATE="$(date +%Y%m%d)"
SRC_SHA="$(git -C "${SRC_DIR}" rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
if [ -f "${SRC_DIR}/include/version.mk" ]; then
	# version.mk 里 REVISION 默认是注释掉的，先取消注释再覆盖
	sed -i "s|^# REVISION:=.*|REVISION:=zn-m2-${BUILD_DATE}-${SRC_SHA}|" "${SRC_DIR}/include/version.mk" || true
	sed -i "s|^REVISION:=.*|REVISION:=zn-m2-${BUILD_DATE}-${SRC_SHA}|" "${SRC_DIR}/include/version.mk" || true
fi

echo "==> diy 步骤完成"
