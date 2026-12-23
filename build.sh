#!/bin/sh
# 编译并安装 TwinRoute 菜单栏 App 到 ~/Applications，并注册为登录自启
# 用法：./build.sh          编译 + 安装 + 重启
#       ./build.sh --no-install  只编译到 build/手机网络.app
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/src"
APP="$HOME/Applications/TwinRoute.app"
LA="$HOME/Library/LaunchAgents/com.twinroute.app.plist"

# 1) 菜单栏图标：源码生成（避免仓库里塞二进制）
if [ ! -f "$SRC/MenuBarIcon.png" ] || [ ! -f "$SRC/MenuBarIcon@2x.png" ]; then
  echo "生成菜单栏图标…"
  swiftc -O "$SRC/make_menuicon.swift" -o /tmp/twinroute_mkicon
  /tmp/twinroute_mkicon "$SRC"
fi

# 2) App 图标：有 1024 png 就整套重建 icns
if [ ! -f "$SRC/AppIcon.icns" ] && [ -f "$SRC/AppIcon_1024.png" ]; then
  echo "生成 AppIcon.icns…"
  ICONSET=/tmp/TwinRoute.iconset
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz "$SRC/AppIcon_1024.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    d=$((sz * 2))
    sips -z $d $d "$SRC/AppIcon_1024.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$SRC/AppIcon.icns"
fi

if [ "$1" = "--no-install" ]; then
  APP="$ROOT/build/TwinRoute.app"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
[ -f "$SRC/AppIcon.icns" ] && cp "$SRC/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
[ -f "$SRC/MenuBarIcon.png" ] && cp "$SRC/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
[ -f "$SRC/MenuBarIcon@2x.png" ] && cp "$SRC/MenuBarIcon@2x.png" "$APP/Contents/Resources/MenuBarIcon@2x.png"

# 3) 编译：优先打通用二进制（Intel + Apple Silicon），失败则退回单架构
BIN=/tmp/twinroute_build
rm -rf "$BIN" && mkdir -p "$BIN"
slices=""
for arch in x86_64 arm64; do
  if swiftc -O -target "$arch-apple-macos12.0" "$SRC/NetSwitch.swift" \
            -o "$BIN/NetSwitch_$arch" -framework Cocoa 2>/dev/null; then
    slices="$slices $BIN/NetSwitch_$arch"
  else
    echo "跳过 $arch 架构（当前 SDK 不支持）"
  fi
done
[ -z "$slices" ] && { echo "编译失败：没有任何架构编译成功"; exit 1; }
lipo -create $slices -output "$APP/Contents/MacOS/NetSwitch"
codesign --force --sign - --identifier com.twinroute.app "$APP"
echo "built: $APP"

[ "$1" = "--no-install" ] && exit 0

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$LA" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.twinroute.app</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/NetSwitch</string></array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST

# 迁移：清掉改名前的旧 App 与旧 LaunchAgent（com.local.netswitch / 手机网络.app）
launchctl bootout "gui/$(id -u)/com.local.netswitch" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.local.netswitch.plist"
pkill -f "手机网络.app/Contents/MacOS/NetSwitch" 2>/dev/null || true
rm -rf "$HOME/Applications/手机网络.app"

launchctl bootout "gui/$(id -u)/com.twinroute.app" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$LA"
echo "installed & launched: $APP"
