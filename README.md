# TwinRoute

> macOS 菜单栏工具：**公网走安卓手机 USB 共享网络，局域网走指定 Wi‑Fi**。

把手机的 USB 共享网络变成 Mac 的“主出口”，同时保留 Wi‑Fi 对内网（NAS、路由器、打印机、内网服务）的访问；而且**只有你勾选过的 Wi‑Fi 才会被用来连局域网**，连到手机热点、咖啡馆 Wi‑Fi 时不会把私网地址错误地绑上去。

配套一个菜单栏 App：一键切换公网出口、显示真实出口与流量、维护局域网 Wi‑Fi 白名单、手动清理久未连接的 Wi‑Fi 记录，插上手机时自动询问是否开启 USB 共享。

---

## 为什么需要它

安卓的「USB 共享网络」在 macOS 上走的是 **RNDIS**，而 macOS 原生只支持 CDC‑ECM/NCM，所以插上手机后系统里根本不会出现新网卡——不是设置问题，是驱动缺失。

TwinRoute 的做法：

1. 用用户态驱动 [muta](https://github.com/jost-s/muta) 把手机的 RNDIS 变成一条 `utun` 通道（不需要 kext，不需要关 SIP，Apple Silicon / Intel 都可用）；
2. 用 root 守护服务把公网流量锁到这条通道上：加 `0.0.0.0/1` + `128.0.0.0/1` 两条**半默认路由**——它们比 `default` 更长前缀，系统怎么抢 `default` 都覆盖不掉，因此不会再出现“选手机网络却走 Wi‑Fi”的来回抖动；
3. 局域网段（`192.168.0.0/16`、`172.16.0.0/12`）比半默认路由更精确，保持走 Wi‑Fi；
4. **SSID 白名单**：只有当当前 Wi‑Fi 命中白名单时，才给私网段加 `-interface en0` 的路由，否则删除。

```
                  ┌──────────── Mac ────────────┐
  手机 (RNDIS) ───┤ utun3  0.0.0.0/1,128/1 → 公网 │
                  │ en0    192.168/16,172.16/12 │─── 局域网（仅白名单 Wi‑Fi）
                  └─────────────────────────────┘
```

## 环境要求

- macOS 12 及以上（Intel / Apple Silicon 均可），**无需关闭 SIP**
- 一台支持 USB 共享网络的安卓手机
- Xcode Command Line Tools（`swiftc`）

## 安装

> 懒得编译？到 [Releases](https://github.com/xiaoxiaocoder/TwinRoute/releases) 下载 `TwinRoute-x.y.z-macos.zip`（通用二进制，Intel / Apple Silicon 都能跑），解压后把「TwinRoute.app」拖进「应用程序」。仍然需要完成下面第 1、2 步的驱动与守护服务安装。

### 1. 安装 muta（用户态 RNDIS 驱动）

```bash
# 从 https://github.com/jost-s/muta/releases 下载 muta，然后：
sudo ./muta install          # 装 LaunchDaemon：com.github.jost-s.muta，开机自启
muta probe                   # 插上手机并开启「USB 共享网络」后，应能看到 RNDIS 接口
muta status                  # state=connected 说明通道已建立
```

手机端如果没弹出「USB 共享网络」开关，可用 adb 打开：

```bash
adb shell svc usb setFunctions rndis,adb
```

### 2. 安装分流守护服务（root）

```bash
sudo ./scripts/install.sh
```

它会安装 `/usr/local/libexec/net-split/net-split.sh` 与 `com.local.net-split`（`RunAtLoad` + 每 3 秒巡检），并初始化：

- `/usr/local/etc/net-split/mode` — `usb`（公网走手机）或 `wifi`
- `/usr/local/etc/net-split/lan_ssid` — 局域网 Wi‑Fi 白名单，一行一个 SSID，`#` 注释

### 3. 编译安装菜单栏 App

```bash
./build.sh          # 编译到 ~/Applications/TwinRoute.app，并注册登录自启
```

## 用法

菜单栏图标（蓝紫渐变小图标）后面跟着当前手机的实时流量。

| 菜单项 | 作用 |
| --- | --- |
| 公网走手机 USB / 公网走 Wi‑Fi | 一键切换公网出口（写 `mode` 文件，守护服务 3 秒内生效） |
| 本次连接 / 今日累计 | muta 通道的上下行字节数，跨天自动清零 |
| **局域网 Wi‑Fi（已勾选 N 个）** | 子菜单列出系统记住的所有 Wi‑Fi，勾选/取消即维护白名单；还有「手动添加 SSID…」「打开白名单文件」 |
| **清理久未连接的 Wi‑Fi…** | 手动触发：选年限（1/2/3/5 年）→ 扫描系统网络档案 → 确认后批量删除这些 Wi‑Fi 偏好记录 |
| 开启手机 USB 共享网络 | 仅当手机已插上、共享未开启时出现。先试 `svc usb setFunctions`，被系统拒绝时自动打开手机「个人热点」页并点开关（需手机已解锁） |
| 插入手机时提示开启 USB 共享 | 开关。关闭后插上手机不再弹窗，只显示状态 |
| 菜单栏显示流量数字 | 开关。关掉后菜单栏只剩图标（更窄，配合 Hidden Bar 之类工具时有用） |
| 打开分流日志 / muta 日志 | `/var/log/net-split.log`、`/var/log/muta.log` |

### 关于「插上手机自动询问开启共享」

安卓手机拔掉 USB 后系统会把 `persist.sys.usb.config` 复位成 `adb`，所以再次插入只暴露 adb，不会自动恢复 RNDIS 共享。非 root 手机无法让 App 在手机端弹系统授权框，等价做法是在 Mac 端确认后由 App 动手：

1. App 每 3 秒通过 `adb devices` 看手机在不在、`adb shell svc usb getFunctions` 看共享开没开（共享关闭时该命令返回空串，App 以“连续两次采样一致”判稳，避免 adb 抖动误弹）；
2. 手机在、共享关着 → 弹窗「检测到手机已通过 USB 连接」，默认按钮为**开启**；
3. 点「开启」后按顺序尝试两条路：
   - 先 `adb shell svc usb setFunctions rndis,adb`（保留 adb）。Android 13+ / HyperOS 多数会拒绝，返回 `setCurrentFunctions opId:1`；
   - 失败则走 **UI 自动化**：唤醒屏幕 → 检查锁屏 → 打开「设置 → 个人热点」→ `uiautomator dump` 解析出「USB网络共享」那一行右侧的开关坐标 → `input tap` 点击 → 复查 `getFunctions` 出现 `rndis` 即成功，并连按两次返回退出设置页。成功后会自动把公网出口切到手机 USB；
4. 手机**锁屏或有密码锁**时无法自动点击（系统不允许 shell 跨锁屏操作界面），此时会提示「请先解锁手机」，弹窗留一个「重试」按钮，解锁后点一下即可；
5. 点「不用了」本次插入不再打扰，拔掉重插会重新询问；每次状态变化写入 `~/Library/Logs/TwinRoute.log`（含 `enableTethering ... ok= msg=svc|ui`），排障先看它。

前提：手机的**开发者选项 + USB 调试**已开启，且这台 Mac 已被授权（手机弹窗点过「允许」）。若想完全免确认，可看手机开发者选项里是否有「默认 USB 配置 → USB 网络共享」（部分 ROM 提供），设成它就不用每次确认。

### 关于「清理久未连接的 Wi‑Fi」

macOS 的连接历史在 `/Library/Preferences/com.apple.wifi.known-networks.plist`（root 只读），每条记录带 `JoinedByUserAt` / `JoinedBySystemAt` 等时间戳。

- **扫描**需要一次管理员授权（只为把该文件复制成可读副本）；
- **删除**走 `networksetup -removepreferredwirelessnetwork`，不需要密码；
- 当前正连着的 Wi‑Fi 会被跳过；命中的 SSID 若在局域网红名单里，会一并从白名单移除。

### 命令行等价操作

```bash
cat /usr/local/etc/net-split/mode                    # usb | wifi
echo wifi > /usr/local/etc/net-split/mode            # 切到 Wi-Fi 出口
echo "YDBG_5G" >> /usr/local/etc/net-split/lan_ssid  # 加入白名单
tail -f /var/log/net-split.log                       # 看路由变更
```

## 目录结构

```
TwinRoute/
├── build.sh                  # 编译 + 打包 + 注册 LaunchAgent
├── src/
│   ├── NetSwitch.swift       # 菜单栏 App 全部逻辑
│   ├── make_menuicon.swift   # 代码生成菜单栏图标（18/36/144 px）
│   ├── Info.plist
│   ├── AppIcon.icns          # App 图标（由 AppIcon_1024.png 生成）
│   ├── AppIcon_1024.png
│   └── MenuBarIcon*.png
└── scripts/
    ├── net-split.sh          # 分流守护脚本（半默认路由 + SSID 白名单）
    ├── com.local.net-split.plist
    └── install.sh            # 安装 root 侧组件
```

## 排障

| 现象 | 排查 |
| --- | --- |
| 菜单显示“当前出口：无” | `muta status` 是否 `connected`；手机上「USB 共享网络」是否仍勾选（部分机型重插后要重新勾） |
| 选了手机 USB 但网页打不开 | `route -n get 1.1.1.1` 看 interface 是否为 `utun*`；`tail /var/log/net-split.log` 看半默认路由是否添加成功 |
| 局域网连不上 | 当前 SSID 是否在白名单：`networksetup -getairportnetwork en0` 对照 `lan_ssid` |
| 菜单栏图标不显示 | 重跑 `./build.sh`，确认 `Contents/Resources/MenuBarIcon.png` 存在 |

## 已知限制

- 只处理 IPv4 私网段，IPv6 未做分流；
- `10.0.0.0/8` 默认**不**纳入局域网分流（手机共享自身就在 `10.x`，会冲突）；需要时自行在 `net-split.sh` 的 `LAN_NETS` 里加；
- 公网出口依赖 muta 的 `utun` 通道，muta 版本升级后需重新 `sudo muta install`；
- 清理功能依赖 `com.apple.wifi.known-networks.plist` 的字段结构，跨大版本系统可能变化（目前已适配 macOS 12）。

## License

MIT
