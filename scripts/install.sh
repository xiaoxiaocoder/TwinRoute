#!/bin/sh
# 安装 root 侧组件：分流守护服务（com.local.net-split）
# 依赖：已安装 muta（用户态 RNDIS 驱动，见 README「前置条件」）
# 用法：sudo ./scripts/install.sh
set -e

[ "$(id -u)" = "0" ] || { echo "请用 sudo 运行：sudo $0"; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

MUTA=/usr/local/libexec/muta/muta
if [ ! -x "$MUTA" ]; then
  echo "警告：未找到 $MUTA"
  echo "      请先安装 muta（用户态 RNDIS 驱动）：https://github.com/jost-s/muta"
  echo "      安装后执行  sudo $MUTA install  再运行本脚本。"
fi

echo "==> 安装分流脚本"
install -d -m 755 /usr/local/libexec/net-split
install -m 755 "$ROOT/scripts/net-split.sh" /usr/local/libexec/net-split/net-split.sh

echo "==> 安装 LaunchDaemon"
install -m 644 -o root -g wheel "$ROOT/scripts/com.local.net-split.plist" /Library/LaunchDaemons/com.local.net-split.plist
chown root:wheel /Library/LaunchDaemons/com.local.net-split.plist

echo "==> 初始化配置（保留已有值）"
install -d -m 775 -o root -g admin /usr/local/etc/net-split
[ -f /usr/local/etc/net-split/mode ] || echo usb > /usr/local/etc/net-split/mode
[ -f /usr/local/etc/net-split/lan_ssid ] || : > /usr/local/etc/net-split/lan_ssid
chown root:admin /usr/local/etc/net-split/mode /usr/local/etc/net-split/lan_ssid 2>/dev/null || true
chmod 664 /usr/local/etc/net-split/mode /usr/local/etc/net-split/lan_ssid 2>/dev/null || true

echo "==> 启动服务"
launchctl bootout system/com.local.net-split 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/com.local.net-split.plist
sleep 2
launchctl print system/com.local.net-split >/dev/null && echo "服务已运行"

echo
echo "完成。接下来请："
echo "  ./build.sh           # 编译并安装菜单栏 App"
echo "  在菜单栏「局域网 Wi-Fi」里勾选需要走局域网的 Wi-Fi"
echo "日志：/var/log/net-split.log"
