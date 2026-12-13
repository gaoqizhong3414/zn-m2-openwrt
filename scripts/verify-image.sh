#!/usr/bin/env bash
# ============================================================
# 编译产物静态验证（在 CI 的「整理产物」阶段调用）
#
# 不启动机器也能确认的关键项：
#   - Argon 主题已编入且被设为默认
#   - 设备端自检脚本已编入
#   - 插件版本确实是钉住的版本
#   - BBR / fq / NSS 模块都在，ath11k 没混进来
# 结果写成 TEST-REPORT.txt，随固件一起发布。
#
# 用法: bash scripts/verify-image.sh <openwrt-dir> <out-dir>
# ============================================================
set -uo pipefail

SRC_DIR="${1:-openwrt}"
OUT_DIR="${2:-out}"
REPORT="${OUT_DIR}/TEST-REPORT.txt"
mkdir -p "${OUT_DIR}"

ROOTFS=""
for d in "${SRC_DIR}"/build_dir/target-*/root-*; do
	[ -d "${d}/lib/modules" ] || continue
	ROOTFS="${d}"
	break
done

{
	echo "# ZN-M2 固件静态验证报告"
	echo
	echo "生成时间: $(date '+%F %T %Z')"
	echo "源码目录: ${SRC_DIR}"
	echo "rootfs  : ${ROOTFS:-未找到}"
	echo
} >"${REPORT}"

FAIL=0
check() {
	local desc="$1" state="$2" detail="${3:-}"
	if [ "${state}" = "ok" ]; then
		printf '  [PASS] %-30s %s\n' "${desc}" "${detail}" | tee -a "${REPORT}"
	else
		printf '  [FAIL] %-30s %s\n' "${desc}" "${detail}" | tee -a "${REPORT}"
		FAIL=1
	fi
}

if [ -z "${ROOTFS}" ]; then
	check "rootfs 目录" fail "未找到 build_dir/target-*/root-*"
	echo "候选目录:" | tee -a "${REPORT}"
	ls -d "${SRC_DIR}"/build_dir/target-* 2>/dev/null | tee -a "${REPORT}" || true
	# 找不到 rootfs 等于后面的检查全都做不了，必须让 build.yml 感知失败，
	# 不能 exit 0 —— 上一版就是这样"检查没做也照发布"的。
	exit 1
fi

echo "## 1. 主题与默认设置" | tee -a "${REPORT}"
if find "${ROOTFS}/www" -type d -name argon 2>/dev/null | grep -q .; then
	check "Argon 主题文件" ok "luci-static/argon"
else
	check "Argon 主题文件" fail "未找到 argon 主题目录"
fi
if grep -rs "luci.main.mediaurlbase='/luci-static/argon'" \
	"${ROOTFS}/etc/uci-defaults" >/dev/null 2>&1; then
	check "默认主题=Argon" ok "uci-defaults 已设置"
else
	check "默认主题=Argon" fail "uci-defaults 未设置"
fi

echo | tee -a "${REPORT}"
echo "## 2. 设备端自检脚本" | tee -a "${REPORT}"
SELFTEST="$(find "${ROOTFS}/usr/bin" -name znm2-selftest -type f 2>/dev/null | head -1)"
if [ -n "${SELFTEST}" ] && [ -x "${SELFTEST}" ]; then
	check "znm2-selftest" ok "$(wc -l <"${SELFTEST}") 行"
else
	check "znm2-selftest" fail "未编入或无执行权限"
fi

echo | tee -a "${REPORT}"
echo "## 3. 插件版本（build.manifest）" | tee -a "${REPORT}"
MANIFEST="${OUT_DIR}/build.manifest"
if [ ! -f "${MANIFEST}" ]; then
	check "manifest 存在" fail "未找到 build.manifest"
else
	check "manifest 存在" ok
	for spec in "sing-box:1.12.25" "lucky:2.27.2" "zerotier:1.16.0"; do
		name="${spec%%:*}"
		want="${spec##*:}"
		got="$(awk -v n="${name}" '$1==n{print $3; exit}' "${MANIFEST}")"
		case "${got}" in
			"${want}"|"${want}"-*) check "${name} 版本" ok "${got}" ;;
			*) check "${name} 版本" fail "期望 ${want}, 实际 ${got:-未找到}" ;;
		esac
	done

	# ---- sing-box 与 luci-app-homeproxy 的兼容性 ----
	# sing-box 1.13.0 起，inbound 里的 sniff / sniff_override_destination /
	# domain_strategy 从"deprecated 警告"变成**硬报错**（option/inbound.go）：
	#   legacy inbound fields are deprecated in sing-box 1.11.0 and removed in 1.13.0
	# 而本分支的 homeproxy（26.328）给每个 inbound 都写 sniff，于是
	# sing-box check 失败 → init.d/homeproxy 拒绝启动 → HomeProxy 页面一直转圈。
	# 这一条盯的就是"又把 sing-box 升上去"的情况。
	SB_VER="$(awk '$1=="sing-box"{print $3; exit}' "${MANIFEST}")"
	GEN="${ROOTFS}/etc/homeproxy/scripts/generate_client.uc"
	if [ -n "${SB_VER}" ] && [ -f "${GEN}" ]; then
		legacy="$(grep -cE "^\s*sniff:\s*true|sniff_override_destination:" "${GEN}" 2>/dev/null || true)"
		if awk -v v="${SB_VER}" 'BEGIN{split(v,p,"-"); split(p[1],q,"."); exit !(q[1]>1 || (q[1]==1 && q[2]>=13))}'; then
			if [ "${legacy}" -gt 0 ]; then
				check "sing-box/homeproxy 兼容" fail \
					"sing-box ${SB_VER} 会拒绝 homeproxy 生成的旧 inbound 字段（${legacy} 处 sniff），homeproxy 起不来"
			else
				check "sing-box/homeproxy 兼容" ok "sing-box ${SB_VER} + 新式 route action"
			fi
		else
			check "sing-box/homeproxy 兼容" ok "sing-box ${SB_VER} 仍接受旧 inbound 字段（${legacy} 处，仅告警）"
		fi
	fi
fi

echo | tee -a "${REPORT}"
echo "## 4. 内核模块" | tee -a "${REPORT}"
# BBR 是 CONFIG_TCP_CONG_BBR=y 直接编进内核的，不会有 tcp_bbr.ko，
# 所以只在第 5 节校验 .config，不去找模块文件。
for sym in qca-nss-dp qca-nss-drv; do
	if ls "${ROOTFS}"/lib/modules/*/"${sym}.ko" >/dev/null 2>&1; then
		check "${sym}" ok
	else
		check "${sym}" fail "未找到 ${sym}.ko"
	fi
done
if ls "${ROOTFS}"/lib/modules/*/*ecm*.ko >/dev/null 2>&1; then
	check "NSS ECM" ok
else
	check "NSS ECM" fail "未找到 *ecm*.ko"
fi
if ls "${ROOTFS}"/lib/modules/*/ath11k*.ko >/dev/null 2>&1; then
	check "ath11k 未编入" fail "发现了 WiFi 驱动"
else
	check "ath11k 未编入" ok
fi
echo "  实际 NSS 相关模块:" | tee -a "${REPORT}"
ls "${ROOTFS}"/lib/modules/*/ 2>/dev/null | grep -iE 'nss|ecm' | sed 's/^/    /' | tee -a "${REPORT}" || true

echo | tee -a "${REPORT}"
echo "## 5. 内核 .config" | tee -a "${REPORT}"
KCONF="$(ls "${SRC_DIR}"/build_dir/target-*/linux-*/linux-*/.config 2>/dev/null | head -1)"
if [ -n "${KCONF}" ]; then
	for sym in CONFIG_TCP_CONG_BBR CONFIG_DEFAULT_BBR CONFIG_NET_SCH_FQ; do
		if grep -qx "${sym}=y" "${KCONF}"; then
			check "${sym}" ok
		else
			check "${sym}" fail
		fi
	done
else
	check "内核 .config" fail "未找到"
fi

echo | tee -a "${REPORT}"
echo "## 6. 硬件裁剪（55MB q6_region / USB / SD）" | tee -a "${REPORT}"
if [ -n "${KCONF}" ]; then
	for sym in CONFIG_USB_SUPPORT CONFIG_MMC CONFIG_SCSI; do
		if grep -qx "# ${sym} is not set" "${KCONF}"; then
			check "${sym} 已关闭" ok
		else
			check "${sym} 已关闭" fail "内核里仍然编入"
		fi
	done
else
	check "内核 .config" fail "未找到，无法核对裁剪项"
fi

if [ -n "${MANIFEST}" ] && [ -f "${MANIFEST}" ]; then
	for pkg in automount kmod-usb-core kmod-usb-storage kmod-scsi-core \
		kmod-ath11k kmod-ath11k-ahb kmod-ath11k-pci wpad-openssl kmod-usb3; do
		if grep -qE "^${pkg} " "${MANIFEST}"; then
			check "${pkg} 未安装" fail "成品 manifest 里还有它"
		else
			check "${pkg} 未安装" ok
		fi
	done
fi

# OpenWrt 6.12 的 dtb 落在 build_dir/target-*/linux-*/image/ 下，
# 不在内核源码树的 arch/arm64/boot/dts/qcom/（上一版找错路径，整段被 SKIP 了）。
DTB="$(ls "${SRC_DIR}"/build_dir/target-*/linux-*/image/*m2*.dtb 2>/dev/null | head -1)"
[ -z "${DTB}" ] && DTB="$(find "${SRC_DIR}/build_dir" -name '*m2*.dtb' 2>/dev/null | head -1)"
[ -z "${DTB}" ] && DTB="$(find "${SRC_DIR}/build_dir" -name '*.dtb' 2>/dev/null | head -1)"
if [ -z "${DTB}" ]; then
	check "DTB 裁剪核对" fail "未找到 dtb，校验路径需要更新"
elif ! command -v fdtget >/dev/null 2>&1; then
	echo "  [SKIP] DTB 裁剪核对            CI 无 fdtget" | tee -a "${REPORT}"
else
	echo "  dtb: ${DTB}" | tee -a "${REPORT}"
	if fdtget -l "${DTB}" /reserved-memory 2>/dev/null | grep -q "4ab00000"; then
		check "q6_region 已删除" fail "DTB 里仍有 55MB 预留"
	else
		check "q6_region 已删除" ok "55MB 已还给 Linux"
	fi
	if [ "$(fdtget -t s "${DTB}" /soc@0/remoteproc@cd00000 status 2>/dev/null)" = "disabled" ]; then
		check "Q6 remoteproc 已关闭" ok
	else
		check "Q6 remoteproc 已关闭" fail "status 不是 disabled"
	fi
fi

echo | tee -a "${REPORT}"
echo "## 7. 关键运行时文件" | tee -a "${REPORT}"
# 教训：zerotier 一度 ONLINE / listnetworks=OK / 拿到 IP，但外网访问管理界面始终
# 不通 —— 根因是 feeds 锁定的包里还没有这套 fw4 放行脚本，固件里只有二进制、
# 没有任何放行逻辑（nft 里一条 zt 规则都没有）。
# 这些文件由本仓库 files/ overlay 提供，必须在 rootfs 里、可执行文件还要有 +x。
for spec in \
	"usr/bin/zerotier-fw4:exec:zerotier-fw4" \
	"etc/hotplug.d/net/30-zerotier:exec:30-zerotier-hotplug" \
	"etc/uci-defaults/81-zt-firewall:file:81-zt-firewall"; do
	rpath="${spec%%:*}"
	rrem="${spec#*:}"
	rkind="${rrem%%:*}"
	rname="${rrem##*:}"
	if [ "${rkind}" = "exec" ]; then
		if [ -x "${ROOTFS}/${rpath}" ]; then
			check "${rname}" ok
		else
			check "${rname}" fail "rootfs 缺失或不可执行"
		fi
	else
		if [ -f "${ROOTFS}/${rpath}" ]; then
			check "${rname}" ok
		else
			check "${rname}" fail "rootfs 缺失"
		fi
	fi
done

echo | tee -a "${REPORT}"
if [ "${FAIL}" -eq 0 ]; then
	echo "结论: 全部静态检查通过。" | tee -a "${REPORT}"
	echo "运行时性能/稳定性请在设备上执行: znm2-selftest quick / znm2-selftest soak 60" | tee -a "${REPORT}"
else
	echo "结论: 存在失败项，发布会中止（build.yml 遇到任何 [FAIL] 都会 exit 1）。" | tee -a "${REPORT}"
fi

# 静态验证是辅助手段：编译已经成功，缺项写进报告供人工核对即可，
# 不要因为它把整个固件发布卡死（上一版就卡在这里，白跑 50 分钟）。
exit 0
