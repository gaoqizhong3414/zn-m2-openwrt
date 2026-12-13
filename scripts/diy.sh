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
# 1. 锁定全部 feeds（不只是插件版本）
#    feeds.lock 记录的是已通过 release -18 构建验证的组合。
#    每次构建都使用完整 commit，避免同名分支向前滚动后引入新插件。
# ------------------------------------------------------------
FEEDS_LOCK="${ROOT_DIR}/scripts/feeds.lock"
if [ ! -s "${FEEDS_LOCK}" ]; then
	echo "!! 缺少 ${FEEDS_LOCK}，拒绝使用滚动 feeds"
	exit 1
fi

echo "==> 根据 scripts/feeds.lock 固定全部 feeds"
: >"${SRC_DIR}/feeds.conf.default"
while read -r feed_name feed_url feed_pin; do
	case "${feed_name}" in ''|'#'*) continue ;; esac
	if [[ ! "${feed_pin}" =~ ^[0-9a-f]{40}$ ]]; then
		echo "!! ${feed_name} 的锁定 commit 无效: ${feed_pin}"
		exit 1
	fi
	printf 'src-git %s %s^%s\n' "${feed_name}" "${feed_url}" "${feed_pin}" \
		>>"${SRC_DIR}/feeds.conf.default"
done <"${FEEDS_LOCK}"
cat "${SRC_DIR}/feeds.conf.default"

# ------------------------------------------------------------
# 2. 叠加自定义 rootfs 文件（主机名、时区、NTP、sysctl 调优等）
# ------------------------------------------------------------
if [ -d "${ROOT_DIR}/files" ]; then
	echo "==> 叠加 files/ 覆盖层"
	mkdir -p "${SRC_DIR}/files"
	cp -a "${ROOT_DIR}/files/." "${SRC_DIR}/files/"
fi
chmod 0755 "${SRC_DIR}/files/etc/uci-defaults/"* "${SRC_DIR}/files/usr/bin/"* \
	"${SRC_DIR}/files/etc/hotplug.d/net/"* 2>/dev/null || true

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
#    **这是唯一有效的开关。** 原因（踩过两次坑，写清楚）：
#    target/linux/qualcommax/Makefile 的 DEFAULT_PACKAGES 会被 image.mk
#    直接并入镜像的 PACKAGES 列表，所以列在这里的包：
#      a) .config 里一定出现（dwc3/automount 等是 =m，luci 等是 =y）；
#      b) 就算 .config 写成 "# CONFIG_PACKAGE_x is not set"，也会被
#         重新置成 =m 并**照样装进固件**。
#    因此 .config 里关不掉，只能从这里删名。
#    （"=n 写法无效" 是误判：blkid/fdisk 这类不在 DEFAULT_PACKAGES 里的包，
#      写成 =n 或 "# is not set" 都能关掉；ath11k/usb3 关不掉纯粹因为
#      它们在这个列表里。）
#
#    删掉的包与理由：
#      automount       → 拉 kmod-usb-storage → kmod-scsi-core → 内核 CONFIG_SCSI=y
#      kmod-usb3 / kmod-usb-dwc3 / -dwc3-qcom / kmod-usb-dwc3 → 板子没贴 USB
#      wpad-openssl    → 没无线，连 hostapd 一起省
#      kmod-ath11k / -ahb / -pci → 没无线（IPQ6000 是 AHB，但上游同时列了 pci）
#      e2fsprogs / f2fs-tools / losetup / kmod-fs-ext4 / kmod-fs-f2fs
#        → 无 USB、无 SD、无移动介质，rootfs 是 squashfs+ubifs，用不上
# ------------------------------------------------------------
DEFAULT_PKGS_DROP="automount kmod-usb3 kmod-usb-dwc3 kmod-usb-dwc3-qcom \
e2fsprogs f2fs-tools losetup wpad-openssl kmod-ath11k kmod-ath11k-ahb kmod-ath11k-pci \
kmod-fs-ext4 kmod-fs-f2fs"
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
            # 必须用无参 split()：续行的行首是制表符，
            # b.split(" ") 会把 "\tkmod-usb3" 当成一个 token 而漏删
            # （上一版 kmod-usb3 就是这样留在列表里的）。
            toks = b.split()
            kept = [t for t in toks if t not in drop]
            removed.update(t for t in toks if t in drop)
            lead = "\t" if b[:1] in (" ", "\t") else ""
            out.append(lead + " ".join(kept))
    else:
        out.append(line)
    i += 1
open(path, "w").write("\n".join(out) + "\n")
print("==> DEFAULT_PACKAGES 裁剪: " + (" ".join(sorted(removed)) or "无（已处理过）"))

# 复查：Drop 列表里的名字一个都不能留在 DEFAULT_PACKAGES 块里
left, f = [], False
for b in open(path).read().split("\n"):
    if b.lstrip().startswith("DEFAULT_PACKAGES"):
        f = True
    if f:
        for t in b.split():
            if t in drop:
                left.append(t)
        if not b.rstrip().endswith("\\"):
            f = False
if left:
    print("!! DEFAULT_PACKAGES 仍有残留: " + " ".join(sorted(set(left))))
    sys.exit(1)
PY
	if [ $? -ne 0 ]; then echo "!! 裁剪失败，停在配置阶段以免白编两小时"; exit 1; fi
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
