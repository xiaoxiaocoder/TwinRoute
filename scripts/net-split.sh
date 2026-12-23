#!/bin/sh
# 公网 -> 手机 USB 共享：用 0.0.0.0/1 + 128.0.0.0/1 两条半默认路由，绕开系统对 default 的抢占
# 局域网 -> 仅当连接的 Wi-Fi 在 /usr/local/etc/net-split/lan_ssid 白名单内时，192.168/16、172.16/12 走 Wi-Fi
# 模式文件 /usr/local/etc/net-split/mode : usb | wifi
PATH=/usr/sbin:/sbin:/usr/bin:/bin:/usr/local/bin
LOG=/var/log/net-split.log
MODE_FILE=/usr/local/etc/net-split/mode
SSID_FILE=/usr/local/etc/net-split/lan_ssid
WIFI_DEV=en0
LAN_NETS="192.168.0.0/16 172.16.0.0/12"
MUTA=/usr/local/libexec/muta/muta
MUTA_LABEL=system/com.github.jost-s.muta
MUTA_PLIST=/Library/LaunchDaemons/com.github.jost-s.muta.plist

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

mode=$(cat "$MODE_FILE" 2>/dev/null | tr -d ' \n')
[ -z "$mode" ] && mode=usb
[ "$mode" = "auto" ] && mode=usb

wifi_ip=$(ipconfig getifaddr $WIFI_DEV 2>/dev/null)
wifi_gw=$(ipconfig getoption $WIFI_DEV router 2>/dev/null)
[ -z "$wifi_gw" ] && wifi_gw=$(netstat -rn -f inet | awk -v d=$WIFI_DEV '$1=="default" && $NF==d {print $2; exit}')
ssid=$(networksetup -getairportnetwork $WIFI_DEV 2>/dev/null | sed -n 's/^Current Wi-Fi Network: //p')

lan_ok=0
if [ -n "$wifi_ip" ] && [ -n "$ssid" ] && [ -f "$SSID_FILE" ]; then
  while IFS= read -r line; do
    line=$(printf '%s' "$line" | sed 's/[[:space:]]*$//')
    case "$line" in ''|'#'*) continue ;; esac
    [ "$line" = "$ssid" ] && lan_ok=1
  done < "$SSID_FILE"
fi

muta_loaded() { launchctl print "$MUTA_LABEL" >/dev/null 2>&1; }
cur_gw() { route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}'; }

set_default() { # $1=gw $2=tag
  [ -z "$1" ] && return
  [ "$(cur_gw)" = "$1" ] && return
  if route -n change default "$1" >/dev/null 2>&1; then log "default -> $1 ($2)"
  elif route -n add default "$1" >/dev/null 2>&1; then log "default 新增 -> $1 ($2)"; fi
}

del_halves() {
  route -n delete -net 0.0.0.0/1   >/dev/null 2>&1
  route -n delete -net 128.0.0.0/1 >/dev/null 2>&1
  return 0
}

halves_ok() { # $1=gw $2=iface
  [ -z "$1" ] && return 1
  for probe in 1.1.1.1 223.5.5.5; do
    g=$(route -n get "$probe" 2>/dev/null | awk '/gateway:/{print $2; exit}')
    i=$(route -n get "$probe" 2>/dev/null | awk '/interface:/{print $2; exit}')
    [ "$g" = "$1" ] && [ "$i" = "$2" ] || return 1
  done
  return 0
}

st=$("$MUTA" status 2>/dev/null)
mstate=$(echo "$st" | awk '/^state/{print $2; exit}')
mgw=$(echo "$st" | awk '/^gateway/{print $2; exit}')
mif=$(echo "$st" | awk '/^interface/{print $2; exit}')

if [ "$mode" = "usb" ]; then
  if ! muta_loaded; then
    launchctl bootstrap system "$MUTA_PLIST" >/dev/null 2>&1 && log "mode=usb：muta 已启动"
    sleep 1
    st=$("$MUTA" status 2>/dev/null)
    mstate=$(echo "$st" | awk '/^state/{print $2; exit}')
    mgw=$(echo "$st" | awk '/^gateway/{print $2; exit}')
    mif=$(echo "$st" | awk '/^interface/{print $2; exit}')
  fi
  if [ "$mstate" = "connected" ] && [ -n "$mgw" ]; then
    if ! halves_ok "$mgw" "$mif"; then
      del_halves
      route -n add -net 0.0.0.0/1   "$mgw" >/dev/null 2>&1
      route -n add -net 128.0.0.0/1 "$mgw" >/dev/null 2>&1
      log "公网 -> $mgw ($mif)"
    fi
  else
    del_halves
    set_default "$wifi_gw" "手机未连接，回退 Wi-Fi"
  fi
else
  del_halves
  if muta_loaded; then
    launchctl bootout "$MUTA_LABEL" >/dev/null 2>&1 && log "mode=wifi：muta 已停止"
  fi
  set_default "$wifi_gw" "wifi"
fi

# 局域网：仅白名单 Wi-Fi 生效
for net in ${LAN_NETS}; do
  case $net in
    192.168.0.0/16) probe=192.168.0.1 ;;
    172.16.0.0/12)  probe=172.16.0.1 ;;
  esac
  if [ "$lan_ok" = "1" ]; then
    curdev=$(route -n get "$probe" 2>/dev/null | awk '/interface:/{print $2; exit}')
    if [ "$curdev" != "$WIFI_DEV" ]; then
      route -n add -net "$net" -interface "$WIFI_DEV" >/dev/null 2>&1 && log "局域网 $net -> $WIFI_DEV (SSID=$ssid)"
    fi
  else
    route -n delete -net "$net" >/dev/null 2>&1
  fi
done
