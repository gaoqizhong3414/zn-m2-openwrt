# ZN-M2 OpenWrt 固件（兆能 M2 / IPQ6000 / 512MB）

给**兆能 M2（ZN-M2，与和目 CMIOT AX18 同硬件）**定制的 OpenWrt 固件编译仓库：
GitHub Actions 一键出固件，**满血 NSS 硬件加速、无 WiFi、无 USB、只带 5 个必需插件**。
源码、全部 feeds 和插件版本均锁定，只在手动确认后才变更，追求长期稳定可复现。

---

## 一、这台硬件

| 项目 | 参数 | 说明 |
| --- | --- | --- |
| SoC | Qualcomm **IPQ6000** | 4×Cortex-A53 @1.2GHz + 2×1.5GHz NSS 网络加速引擎 |
| 内存 | **512MB** DDR3L | 原机 256MB，已改颗粒，需刷对应 CDT |
| 闪存 | 128MB NAND | UBI 分区，双系统备份够用 |
| 网口 | 1×WAN + 3×LAN 千兆 | QCA8075 PHY |
| 无线 | WiFi6 2.4G/5G（ath11k） | **本固件不编译**，天线已拆，正好 |
| USB | 3.0（PCB 预留，未补件） | **本固件不编译** |

IPQ6000 的价值全在 **NSS**：拨号/转发/NAT 由专用协处理器处理，CPU 基本闲着的。
所以固件的第一优先级是把 NSS 跑起来，而不是往里塞插件。

---

## 二、为什么这么选（设计取舍）

### 源码：`LiBwrt/LibWrt` 分支 `25.12-nss`

官方 OpenWrt 主干和 ImmortalWrt 主干**都没有 zn_m2 这个机型**（原厂机型适配一直在社区分支里）。
这个树是目前唯一同时满足三个条件的：

1. 有 `zn_m2` 机型支持（DTS + 校准数据 + NSS PPPoE offload）；
2. 合入了 qosmio / JiaY-shi 的 **NSS 满血支持**，PPPoE、VLAN、桥接都能卸载到 NSS；
3. 插件层直接用 **ImmortalWrt 的 luci / packages**，所以 homeproxy 这类插件是原生的。

> 当前默认固定到已通过完整构建和真机验证的 **`5bf208336d6031b376f0353e1c137b9201f59a7d`**，
> 不会跟随 `25.12-nss` 分支自动前进。只有手动修改 `source_commit` 才会更换源码；
> 更换后应先作为测试版验证，不要直接替换家里正在稳定运行的主路由固件。

### 关掉的东西（都是有意为之）

| 关掉的 | 原因 |
| --- | --- |
| ath11k 驱动 + 固件 + hostapd/wpad | 天线已拆，无线无意义。省约 3MB flash、几十 MB 内存，**温度低 8~10℃** |
| kmod-usb* / 存储相关 | 硬件没补件，编了也用不上 |
| 内核里的 usbcore / ehci / sdhci_msm / MMC / SCSI | 同上，这些是 built-in，靠 `CONFIG_PACKAGE_*` 关不掉，只能在 `target/linux/qualcommax/config-6.12` 里关 |
| DT 里的 `q6_region`（55MB） | WiFi 固件（Q6）专用 DDR，本固件没有使用者；`no-map` 预留启动后无法回收，只能在设备树里删。**开 WiFi 必须回滚这一条** |
| attendedsysupgrade / wol / automount / e2fsprogs / f2fs-tools | 自编译固件用不上，纯占空间 |

> **关包的坑（踩过两次）**：`configs/*.config` 只能关掉"别的地方没列它"的包。
> qualcommax 的 `DEFAULT_PACKAGES`（`target/linux/qualcommax/Makefile`）里的包会被 `image.mk`
> 直接并入镜像——它们在 `.config` 里通常显示成 `=m`，看着像"没装"，其实**照样进固件**。
> 所以 ath11k / wpad-openssl / kmod-usb3 / automount 这些名字必须从 `DEFAULT_PACKAGES` 删掉，
> 这件事由 `scripts/diy.sh` 的 `DEFAULT_PKGS_DROP` 做；`scripts/verify-config.sh`
> 也会同时检查 `.config` 与 `DEFAULT_PACKAGES`，漏一个就在配置阶段报错（不再白编两小时）。

### 保留的 5 个插件

| 插件 | 用途 |
| --- | --- |
| **homeproxy** | 透明代理，sing-box 内核，ImmortalWrt 官方维护，比 OpenClash 轻得多 |
| **Zerotier** | 异地组网 / 外网回家里，不依赖公网 IP |
| **Lucky** | DDNS + 端口转发 + 反代 + 证书，家庭宽带的刚需 |
| **UPnP** | 游戏机 / BT / PT 自动开端口（miniupnpd-nftables） |
| **CPU 频率调节** | 看温度、调 governor（默认 `schedutil` 就够，追求极限可设 `performance`） |

> 25.12 起 OpenWrt 用 **apk** 而不是 opkg：命令行装包是 `apk add xxx`，LuCI 里是"软件包"页面。

### 插件版本：钉在稳定线，不追新

上游 feeds 一直在滚，新版功能多但内存也涨。512MB 的机器当主路由，稳定比新重要。
这里采用两层锁定：`scripts/feeds.lock` 固定全部 feeds 的完整 commit，
`scripts/pin-versions.sh` 再固定需要停留在旧稳定线的软件版本，并在编译前逐项硬校验。
任一项不一致都会直接停止，不会悄悄编出“最新插件版”。

| 插件/组件 | 锁定版本或提交 | 说明 |
| --- | --- | --- |
| homeproxy | **26.328.11195~289da3f** | LuCI feed 固定到 `4b4ebd8`，沿用真机验证过的组合 |
| sing-box（homeproxy 内核） | **1.12.25** | **不能升 1.13**：该 homeproxy 仍生成旧 `sniff` 字段，1.13 会拒绝配置并导致服务无法启动 |
| lucky | **2.27.2** | 3.x 内核更大更吃内存；lucky feed 固定到 `c173056`，LuCI 也一起回退 |
| zerotier | **1.16.0** | 1.14.2 实测 zt 网络 OK 但外网访问不通，换 1.16.0；feeds 原生补丁直接适用 |
| UPnP / miniupnpd | **2.3.9-r2** | 随 packages feed `edfb777` 固定，不自动升级 |
| cpufreq | 随源码 `5bf2083` 固定 | 默认 `schedutil`，不超频 |

全部 feeds 的提交见 [`scripts/feeds.lock`](scripts/feeds.lock)，Release 也会附带该文件和
`feeds.buildinfo`，便于准确复现。

两个坑已经在脚本里处理掉：

- 改 `PKG_VERSION` 必须同时改 `PKG_HASH`，否则源码包校验失败直接中断；
- zerotier 换回 1.16.0 后，feed 自带的 `0001~0006` 补丁全部适用：`0003` 把 `__ARM_NEON`
  判断改成 `__aarch64__`（**专修 aarch64 的 NEON 识别**，必须保留）、`0006` 适配 miniupnpc 2.2.8。
  不再需要像 1.14.2 那样删 0003 / 重写 0006。

编译完成后，`整理产物` 会打印成品 manifest 里这几个包的真实版本，并随 Release 一起上传
`build.manifest`——装到机器上再 `apk list` 也能对上，不存在"以为降了其实没降"。

想换版本：同时审查并修改 `scripts/feeds.lock`、`scripts/pin-versions.sh` 的版本号和 hash
（hash 用 `sha256sum` 算源码包即可），重新跑一次 Actions；不建议只改其中一处。

---

## 三、固件里都有什么

- 内核 **6.12**，`squashfs + ubifs`（后台升级可保留配置，且能一键恢复出厂）
- **NSS 加速**：`kmod-qca-nss-dp / drv / ecm / drv-pppoe` + `nss-firmware-ipq60xx`
- 网络：firewall4(nftables)、dnsmasq、odhcpd/odhcp6c、**ppp + ppp-mod-pppoe**（拨号必备）
- 调优：**BBR + fq**（编译期打开内核选项，不依赖第三方 kmod 包）、`nf_conntrack_max=65536`、`tcp_fastopen=3`
- 界面：LuCI **Argon 主题**（默认）+ **简体中文**，时区自动 `Asia/Shanghai`，NTP 走阿里/国内源
- 默认管理地址 `192.168.1.1`，用户名 `root`，**无密码**

---

## 四、编译

### 方式 A：GitHub Actions（推荐）

1. 把本仓库推到你的 GitHub（公开仓库 Actions 免费，私有仓库也会消耗额度）；
2. `Actions` → `Build ZN-M2 Firmware` → `Run workflow`；
3. 等 1.5~2.5 小时（首次无缓存最慢），产物在 **Releases** 里，Artifact 里也留 15 天。

触发方式有两种：手动，以及改动 `configs/ scripts/ files/ patches/ .github/workflows/` 后 push。
**没有定时构建，也不会自动更新插件**。push 只是复建 `scripts/feeds.lock` 中的同一套版本。

**默认可复现**：`source_commit` 已填好真机验证过的 `5bf2083`，通常不需要修改。
只有明确准备测试新源码时才改它；插件/feeds 版本则在前述两个锁定文件中维护。

### 方式 B：本地编译（Linux）

```bash
git clone -b 25.12-nss --depth 1 https://github.com/LiBwrt/LibWrt.git openwrt
git -C openwrt fetch --depth 1 origin 5bf208336d6031b376f0353e1c137b9201f59a7d
git -C openwrt checkout --detach FETCH_HEAD
cd openwrt
bash /path/to/this/repo/scripts/diy.sh .          # 锁定 feeds + 覆盖层 + 内核调优
./scripts/feeds update -a && ./scripts/feeds install -a
bash /path/to/this/repo/scripts/pin-versions.sh . # 校验 feeds 并锁定旧稳定线插件
cp /path/to/this/repo/configs/zn-m2-512m.config .config
make defconfig
bash /path/to/this/repo/scripts/verify-config.sh .config
make download -j$(nproc)
make -j$(nproc)
```

依赖包装不全的话参照 Ubuntu 官方文档；建议 ≥4 核 / ≥8GB 内存 / ≥30GB 空闲磁盘。

---

## 五、刷机（**先看完再动手**）

### 前置条件

1. 已刷入社区 **U-Boot**（`uboot-cmiot-ax18.bin`，写 `mtd13`），能进 192.168.1.1 的网页恢复界面；
2. 512MB 内存**必须**已刷对应 CDT，否则系统只认 256MB：

```sh
mtd write cdt-AX18_AX18_512M.bin /dev/mtd10
mtd write cdt-AX18_AX18_512M.bin /dev/mtd11
```

> 没刷 CDT 就刷 512M 的固件不会变砖（内存大小由 bootloader 决定，不由固件决定），
> 但你会一直看到 256MB。

### 刷固件

| 场景 | 用哪个文件 | 怎么刷 |
| --- | --- | --- |
| 首次刷入 / 变砖恢复 | `*zn_m2*squashfs-factory.ubi` | 断电，按住 reset 上电进 U-Boot 网页（192.168.1.1），上传后刷写 |
| 日常升级 | `*zn_m2*squashfs-sysupgrade.bin` | 后台「系统 → 备份/升级」，**勾选保留配置** |

刷完默认 `192.168.1.1`，root 无密码。**升级前务必在后台导出一份配置备份。**

---

## 六、首次设置（照着点一遍）

1. **改密码**：系统 → 管理权；
2. **拨号**：网络 → 接口 → `WAN` → 协议选 `PPPoE`，填宽带账号密码（MTU 保持默认 1492）；
3. **IPv6**：`WAN6` 保持 DHCPv6 客户端；`LAN` → DHCP 服务器 → IPv6 设置里 RA 选「服务器模式」；
4. **homeproxy**：导入订阅 → 选节点 → 启动；DNS 模式建议 `sing-box` 自带（不劫持 dnsmasq）；
5. **Zerotier**：填入 Network ID，等状态变 `ONLINE`；
6. **Lucky**：默认监听 `16601`，进去配 DDNS / 反代 / 证书；
7. **UPnP**：服务 → UPnP → 启用，下行/上行接口选 `WAN`；
8. **CPU 频率**：系统 → CPU 频率调节，governor 选 `schedutil`（省电凉快）或 `performance`（满血）。

---

## 七、性能与稳定性

### 一键自检（刷机后建议跑一次）

固件内置了 `znm2-selftest`，纯 shell、不装任何包：

```sh
znm2-selftest quick      # 约 40 秒：系统信息、CPU/内存基准、NSS/BBR/插件版本、ping 延迟
znm2-selftest soak 60    # 60 分钟稳定性采样：内存变化 / 温度 / 连接数 / 内核错误
znm2-selftest report     # 查看最近一次报告（/tmp/znm2-selftest/）
```

- `quick` 会打印 CPU 单核/多核运算耗时、tmpfs 写入速度、网关与公网延迟、DNS 耗时，
  并核对 Argon 主题、BBR/fq、NSS 模块和钉住的三个插件版本；
- `soak` 默认 30 分钟，每 10 秒采样一次，结束后给出内存是否持续增长、有无 OOM/内核异常；
- 报告在 `/tmp/znm2-selftest/`，重启即清空，想长期留存请拷出来。

具体操作（SSH 默认 `192.168.1.1`，用户 `root`）：

```sh
ssh root@192.168.1.1

znm2-selftest quick                                   # 基线，40 秒左右，结果直接打屏
setsid znm2-selftest soak 120 >/tmp/soak.log 2>&1 < /dev/null &   # 长测挂后台
tail -f /tmp/soak.log                                 # 看实时采样，Ctrl+C 只停 tail
znm2-selftest report                                  # 结束后打印最新报告
```

> 本机 busybox **没有 `nohup`**，别照抄网上教程；`setsid` 和 `start-stop-daemon` 都有，
> 上面这条 `setsid` 就是断开 SSH 也不中断的写法。

退出 SSH 后在电脑上取报告：

```sh
scp 'root@192.168.1.1:/tmp/znm2-selftest/*.txt' ./
```

判读标准（无 WiFi 的 512MB 机器）：

| 指标 | 正常 | 需要排查 |
| --- | --- | --- |
| 单核 80 万次循环 | 3 秒上下（A53 @1.2GHz，busybox awk） | 明显超过 6 秒 |
| 4 核并行 | 与单核耗时接近（差 <10%） | 明显比单核长，说明没并行 |
| tmpfs 写入 32MB | 数百 MB/s | 只有个位数 MB/s |
| 公网 ping 10 包 | 0% 丢包，延迟接近运营商基线 | 有丢包或延迟翻倍 |
| soak 内存变化 | 前后基本一致（±10MB 内） | 一路单调上涨，典型泄漏 |
| soak 内核错误增量 | 0 | 出现 OOM / call trace |
| 满载温度 | 50~60℃ | 长时间高于 75℃ 就该加风扇 |

注意 **4 核并行不是「单核 ÷ 4」**：同样一份负载同时压到 4 个核上，理想结果就是和单核差不多快。
比单核还慢一截，才说明只有一个核在干活。

### 真机实测（2026-12-05，LibWrt 25.12 / 内核 6.12.118，-15 硬件裁剪版）

| 项目 | 实测值 |
| --- | --- |
| CPU 单核 / 4 核并行 | 3.310 s / 3.350 s（4 核并行的耗时与单核相等，说明多核确实在跑） |
| tmpfs 写 32MB | 400 MB/s |
| 内存 | **总 461 MB**（471676 kB）/ 已用 126 MB / 可用 293 MB，Swap 0 |
| 待机温度 | 46℃（load 0.02） |
| 网关（PPPoE 对端）ping | 3.06 ms，0% 丢包 |
| 公网 223.5.5.5 ping | 20.37 ms，0% 丢包 |
| 路由本地 DNS 解析 | 0.010 s |
| WAN 持续下载（中科大源） | **222.4 Mbps**（25 秒 695 MB），CPU 平均 14.4%，温度不变 |
| 单源峰值 | 中科大 231.8 Mbps / 清华 170.0 Mbps（阿里云单连接被限速，只有 1.5 Mbps） |
| NSS 模块数 / ECM 加速连接 | 26 / 297 条（229 个 host） |
| 1 小时 soak（359 次采样，间隔 10.0 s） | 内存 118~136 MB、均值 126.5 MB，首 128 → 尾 126 MB，斜率 +0.26 MB/h；负载峰值 0.52（下载测试）；温度恒 46℃；连接数 213~2004；内核错误 0 |

> 上一版（-11，未裁剪）实测：总内存 405 MB、43 Mbps 下载 CPU 0~2%、2 小时 soak 719 次采样
> 内存 125~127 MB。两版 CPU 单核成绩差 30 ms，在噪声范围内；**唯一实质变化是内存多了 55.5 MB**，
> 来自删掉 DT 里的 `q6_region`。

`quick` 只说明「这台机器跑得动」，`soak` 才回答「连续跑一周会不会挂」。
判断 NSS 有没有真在卸载，不看这个脚本，看满速下载时的 `top`：CPU 个位数就对了。

编译侧还有一道静态验证：`scripts/verify-image.sh` 会在每次编译完成后检查 rootfs 里的主题、
插件版本、BBR/NSS 模块和「无 WiFi」，报告 `TEST-REPORT.txt` 随固件一起发布到 Release。
这能挡住「编译成功但实际缺东西」的情况；真正的吞吐和长时间稳定性仍需在真机上跑上面的脚本。

### 流量卸载怎么选（网络 → 防火墙 → 路由/NAT 卸载）

**结论：保持默认的「无」。** 这台机器的硬件加速由 **NSS ECM** 完成，和 LuCI 这个下拉框不是同一条通路，
乱开只会互相打架。

| 选项 | LuCI 里实际做的事 | 本机建议 |
| --- | --- | --- |
| 无 | 首包走 CPU 的 netfilter，之后由 NSS ECM 建加速表项，后续包交给 NSS 协处理器转发 | **就用这个**，CPU 仍然是个位数 |
| 软件流量卸载 | 内核 nftables flowtable，第二包起绕过 netfilter 直奔出口 | 没 NSS 的机器才需要；本机会和 ECM 重叠，且 SQM、流量统计、连接日志失效 |
| 硬件流量卸载 | 走网卡驱动的 netdev hw offload | IPQ6000 的硬件卸载走 NSS，不经过这条通路，勾了基本没效果 |

判断加速到底有没有生效，不要看这个下拉框，看负载：跑 iperf3 或满速下载时 `top` 里 CPU 只占个位数、
`lsmod | grep qca_nss` 能看到 `qca_nss_dp / qca_nss_drv / ecm`，就是生效了。

两个注意点：

- **启用 SQM / QoS 时必须确认这里是「无」**，任何形式的卸载都会让限速器看不到包，限速直接失效；
- 想把这套默认值固定下来（出问题时好回滚），执行：

```sh
uci set firewall.@defaults[0].flow_offloading='0'
uci set firewall.@defaults[0].flow_offloading_hw='0'
uci commit firewall && /etc/init.d/firewall restart
```

### 人工检查项

- **确认 NSS 生效**：`lsmod | grep qca_nss`，能看到 `qca_nss_dp / qca_nss_drv / ecm` 即正常；
  跑满千兆时 `top` 里 CPU 占用应该很低（个位数），高了说明没卸载成功。
- **温度**：无 WiFi 版本满载一般 50~60℃；夏天弱电箱里超过 75℃ 建议加个小风扇。
- **不要装**：docker、adguardhome、mwan3、多拨插件 —— 512MB 内存 + 128MB flash 玩这些只会变卡变不稳。
- **备份**：每周或每次改配置后「系统 → 备份/升级 → 生成备份」，出问题 3 分钟回滚。
- **升级策略**：仓库不设定时构建、不自动追新，只在你手动修改锁定版本并确认后才出新 Release；
  升级前看一眼 Release 里的 commit 与 `feeds.lock` 说明，稳定版不必频繁更换。

---

## 八、常见问题

**Q：系统信息里内存只有 256MB？**
CDT 没刷或刷错容量。重新写 `cdt-AX18_AX18_512M.bin` 到 `mtd10`/`mtd11` 后重启。

**Q：WAN 拨号一直失败？**
`系统日志` 里看 `pppd` 报错：账号密码错、光猫桥接没做、或者 VLAN 需要（部分地区 PPPoE 带 VLAN ID，
在网络 → 接口 → WAN → 物理设置里设 802.1q）。

**Q：homeproxy 起不来？**
99% 是系统时间不对导致证书/订阅校验失败。看「状态 → 概览」时间，不对就 `ntpd -q -p ntp.aliyun.com` 手动同步。

**Q：想装别的插件？**
先试 `apk add xxx`（官方源）。要长期内置的，改 `configs/zn-m2-512m.config` 加 `CONFIG_PACKAGE_xxx=y` 重新编译，
`scripts/verify-config.sh` 会告诉你包名写错没有。

**Q：能恢复 WiFi 吗？**
技术上可以（删掉 config 里关 ath11k/wpad 的那几行），但天线已经拆了，没意义。

---

## 九、目录结构

```
.github/workflows/build.yml      # 编译流水线（克隆源码 → feeds → 校验 → 编译 → 发布）
configs/zn-m2-512m.config        # 配置种子（改这里就是改固件）
scripts/diy.sh                   # 构建前处理：追加 lucky 源、叠加文件、内核开 BBR
scripts/verify-config.sh         # 编译前自检，防止包名写错白等两小时
scripts/verify-image.sh          # 编译后静态验证，生成 TEST-REPORT.txt
files/usr/bin/znm2-selftest      # 固件内置的性能/稳定性自检脚本
files/                           # 直接叠加进固件的文件（主机名/时区/NTP/sysctl/主题）
```

## 十、已验证的构建

最新一版（走完整流水线，非本地手工编译）：

| 项目 | 值 |
| --- | --- |
| Release | [`zn-m2-2026.12.09-5bf2083-18`](https://github.com/gaoqizhong3414/zn-m2-openwrt/releases/tag/zn-m2-2026.12.09-5bf2083-18) |
| 源码 commit | `5bf2083`（LibWrt `25.12-nss`，比上一版的 `7c3dc56` 前进了 4 天） |
| 内核 | 6.12.120，`CONFIG_TCP_CONG_BBR=y` / `CONFIG_DEFAULT_BBR=y` / `CONFIG_NET_SCH_FQ=y` |
| 默认主题 | **Argon 3.1.4**（`luci-theme-argon`） |
| factory.ubi | **34.75 MB** |
| sysupgrade.bin | **33.39 MB** |
| 静态验证 | `TEST-REPORT.txt`：**27 项全部 PASS**，含 55MB `q6_region` 已删、Q6 remoteproc 已关、`CONFIG_SCSI/USB_SUPPORT/MMC` 均关闭、ath11k/wpad/usb3 未安装、**sing-box 1.12.25 与 homeproxy 兼容** |
| 构建耗时 | **50 分钟**（上游源码前进到 `5bf2083`，全量重编；不含上游更新的轮次约 43 分钟） |

成品 `build.manifest` 里的实际版本（`apk list` 可核对；下列为 -18 的记录，
zerotier 已在后续版换为 1.16.0）：

```
sing-box           1.12.25-r1
lucky              2.27.2-r1
luci-app-lucky     2.2.2-r1
zerotier           1.14.2-r1
luci-theme-argon   3.1.4-r20261113
luci-app-homeproxy 26.341.31759~4b4ebd8
```

这一版比 -7 大约 0.3 MB，主要是 Argon 主题和内置的 `znm2-selftest`；
相比最初未降版本的 39.9 MB 仍然小了 4 MB。静态验证报告随 Release 上传，
刷机后跑 `znm2-selftest quick` 就能拿到这台机器自己的实测数据。

> -11 相对 -10 只修了自检脚本（内存单位、4 核判读）和验证脚本的模块命名，
> 镜像大小与功能完全一致。报告里的 NSS 模块清单可直接核对：`qca-nss-dp.ko`、
> `qca-nss-drv.ko`、`ecm.ko`、`qca-nss-pppoe.ko` 共 25 个。
>
> -18 修的是**代理**：上一版把 sing-box 钉到 1.13.13，而 homeproxy 26.328 生成的配置
> 还在用 `sniff` / `sniff_override_destination` 这些 1.13 已**硬删除**的 inbound 字段，
> `sing-box check` 直接失败 → homeproxy 起不来、状态页一直转圈。现已回退到 1.12.25。
>
> -15 相对 -11 是硬件裁剪版：DT 删掉 55MB `q6_region`（刷入后 `MemTotal`
> 应从 414824 kB 涨到 47 万 kB 左右）、Q6 remoteproc 置 disabled、
> usb2/usb3/qusb/ssphy/sdhc 全 disabled、内核关掉 USB_SUPPORT / MMC / SCSI / ATA，
> 并从 `DEFAULT_PACKAGES` 摘掉 12 个用不上的包。镜像只小 0.12 MB —— 因为这些包
> 本来就没进镜像（`=m` 只是编出 .ipk），真正的收益是内核精简和编译时间减半。

复现同一版：Actions → Build ZN-M2 Firmware → Run workflow → `source_commit` 保持默认的
`5bf208336d6031b376f0353e1c137b9201f59a7d` 即可；插件与 feeds 版本由
`scripts/feeds.lock` / `scripts/pin-versions.sh` 固定，无需填写。

## 十一、免责

自编译固件、刷机均有变砖风险，请自行承担。作者不对任何数据丢失或硬件损坏负责。
刷机前请确保有能力通过 U-Boot / TTL 救砖。
