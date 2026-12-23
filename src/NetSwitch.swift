// NetSwitch — 菜单栏网络出口切换器
// 公网：手机 USB 共享 / Wi-Fi 一键切换（由 root 服务 com.local.net-split 落实）
// 局域网：只有「白名单里的 Wi-Fi」才把 192.168/16、172.16/12 走 Wi-Fi
// 附加：清理久未连接的 Wi-Fi 偏好记录（手动触发）

import Cocoa

let MODE_FILE = "/usr/local/etc/net-split/mode"
let SSID_FILE = "/usr/local/etc/net-split/lan_ssid"
let MUTA_BIN = "/usr/local/libexec/muta/muta"
let SPLIT_LOG = "/var/log/net-split.log"
let MUTA_LOG = "/var/log/muta.log"
let KNOWN_PLIST = "/Library/Preferences/com.apple.wifi.known-networks.plist"
let KNOWN_TMP = "/tmp/.netswitch_known.plist"

func sh(_ cmd: String) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", cmd]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

func preferredSSIDs() -> [String] {
    sh("networksetup -listpreferredwirelessnetworks en0 2>/dev/null")
        .split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("Preferred networks") }
}

struct MutaState {
    var state = ""
    var device = ""
    var iface = ""
    var address = ""
    var gateway = ""
    var inBytes: UInt64 = 0
    var outBytes: UInt64 = 0
}

func readMuta() -> MutaState {
    var s = MutaState()
    for raw in sh("\(MUTA_BIN) status 2>/dev/null").split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard let sp = line.firstIndex(where: { $0 == " " }) else { continue }
        let key = String(line[line.startIndex..<sp])
        let val = String(line[sp...]).trimmingCharacters(in: .whitespaces)
        switch key {
        case "state": s.state = val
        case "device": s.device = val
        case "interface": s.iface = val
        case "address": s.address = val
        case "gateway": s.gateway = val
        case "in": s.inBytes = UInt64(val) ?? 0
        case "out": s.outBytes = UInt64(val) ?? 0
        default: break
        }
    }
    return s
}

func fmtBytes(_ b: UInt64) -> String {
    if b < 1024 { return "\(b) B" }
    let kb = Double(b) / 1024.0
    if kb < 1024 { return String(format: "%.0f KB", kb) }
    let mb = kb / 1024.0
    if mb < 1024 { return String(format: "%.1f MB", mb) }
    return String(format: "%.2f GB", mb / 1024.0)
}

func fmtShort(_ b: UInt64) -> String {
    if b < 1024 { return "\(b)B" }
    let kb = Double(b) / 1024.0
    if kb < 1000 { return String(format: "%.0fK", kb) }
    let mb = kb / 1024.0
    if mb < 1000 { return String(format: "%.1fM", mb) }
    return String(format: "%.1fG", mb / 1024.0)
}

func todayKey() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date())
}

func dayString(_ d: Date?) -> String {
    guard let d = d else { return "—" }
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}

func readSSIDList() -> [String] {
    guard let txt = try? String(contentsOfFile: SSID_FILE, encoding: .utf8) else { return [] }
    return txt.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}

// 系统网络档案里的一条记录
struct KnownNet {
    let ssid: String
    let lastJoin: Date?
    let added: Date?
}

// 以管理员权限把 root 只读的网络档案复制成可读副本
func dumpKnownSnapshot() -> (Bool, String) {
    try? FileManager.default.removeItem(atPath: KNOWN_TMP)
    let cmd = "/bin/cp '\(KNOWN_PLIST)' '\(KNOWN_TMP)' && /bin/chmod 644 '\(KNOWN_TMP)'"
    let script = "do shell script \"\(cmd)\" with administrator privileges"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (false, "无法启动 osascript") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let out = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if p.terminationStatus != 0 { return (false, out.isEmpty ? "已取消或授权失败" : out) }
    return (FileManager.default.fileExists(atPath: KNOWN_TMP), out)
}

func parseKnownNets() -> [KnownNet] {
    guard let data = FileManager.default.contents(atPath: KNOWN_TMP),
          let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let dict = obj as? [String: Any] else { return [] }
    var out: [KnownNet] = []
    for (_, v) in dict {
        guard let d = v as? [String: Any] else { continue }
        var name: String?
        if let sd = d["SSID"] as? Data { name = String(data: sd, encoding: .utf8) }
        if name == nil, let sd = d["SSID"] as? String { name = sd }
        guard let nm = name, !nm.isEmpty else { continue }
        let ju = d["JoinedByUserAt"] as? Date
        let js = d["JoinedBySystemAt"] as? Date
        let add = d["AddedAt"] as? Date
        var last: Date?
        for x in [ju, js] { if let x = x { last = max(last ?? x, x) } }
        out.append(KnownNet(ssid: nm, lastJoin: last, added: add))
    }
    return out
}

func removePreferred(_ ssid: String) -> (Bool, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
    p.arguments = ["-removepreferredwirelessnetwork", "en0", ssid]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (false, "无法执行 networksetup") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let out = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let ok = p.terminationStatus == 0 && !out.lowercased().contains("not found")
    return (ok, out)
}

// MARK: - 手机 USB 共享（RNDIS）自动开启

func adbPath() -> String? {
    let cands = [
        "/Users/zhaoyan/workspace/env/android-sdk/platform-tools/adb",
        "/usr/local/bin/adb",
        "/opt/homebrew/bin/adb"
    ]
    for c in cands where FileManager.default.isExecutableFile(atPath: c) { return c }
    let w = sh("command -v adb 2>/dev/null")
    return w.isEmpty ? nil : w
}

/// 返回 (序列号, 当前 USB 功能串)；未连接时序列号为空
func readPhoneUSB() -> (serial: String, funcs: String) {
    guard let adb = adbPath() else { return ("", "") }
    var serial = ""
    for line in sh("\(adb) devices 2>/dev/null").split(separator: "\n") {
        let parts = line.split(separator: "\t")
        guard parts.count >= 2 else { continue }
        if parts[1].trimmingCharacters(in: .whitespaces) == "device" {
            serial = String(parts[0])
            break
        }
    }
    if serial.isEmpty { return ("", "") }
    let f = sh("\(adb) -s \(serial) shell svc usb getFunctions 2>&1").lowercased()
    return (serial, f)
}

/// 打开 USB 共享（保留 adb，避免之后无法再控制手机）
/// 直接改 USB 功能串（部分机型/系统版本允许，Android 13+ 多数会被拒绝）
func setTetheringBySvc(_ adb: String, _ serial: String) -> Bool {
    _ = sh("\(adb) -s \(serial) shell svc usb setFunctions rndis,adb 2>&1")
    let f = sh("\(adb) -s \(serial) shell svc usb getFunctions 2>&1").lowercased()
    return f.contains("rndis")
}

func phoneAwake(_ adb: String, _ serial: String) -> Bool {
    sh("\(adb) -s \(serial) shell dumpsys power 2>&1 | grep -m1 'mWakefulness='").contains("Awake")
}

func phoneLocked(_ adb: String, _ serial: String) -> Bool {
    let n = sh("\(adb) -s \(serial) shell dumpsys window 2>&1 | grep -c 'isKeyguardShowing=true'")
    return (Int(n) ?? 0) > 0
}

func adbDumpUI(_ adb: String, _ serial: String) -> String {
    _ = sh("\(adb) -s \(serial) shell uiautomator dump /sdcard/twinroute_ui.xml 2>&1")
    return sh("\(adb) -s \(serial) shell cat /sdcard/twinroute_ui.xml 2>&1")
}

func attr(_ tag: String, _ name: String) -> String {
    guard let r = try? NSRegularExpression(pattern: "\\b\(name)=\"([^\"]*)\"") else { return "" }
    let ns = tag as NSString
    guard let m = r.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return "" }
    return ns.substring(with: m.range(at: 1))
}

struct UINode {
    let text: String
    let rid: String
    let cls: String
    let x1: Double, y1: Double, x2: Double, y2: Double
    let checked: Bool
    let clickable: Bool
    var cy: Double { (y1 + y2) / 2 }
}

/// 解析 uiautomator dump，找「USB 共享网络」这一行的开关
/// 返回 (点击点, 当前是否已勾选)
func findTetherSwitch(_ xml: String) -> (CGPoint, Bool)? {
    guard !xml.isEmpty, let re = try? NSRegularExpression(pattern: "<node[^>]*>") else { return nil }
    let ns = xml as NSString
    var nodes: [UINode] = []
    for m in re.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
        let tag = ns.substring(with: m.range)
        let b = attr(tag, "bounds")
        let nums = b.split(whereSeparator: { "[].,".contains($0) }).compactMap { Double($0) }
        guard nums.count == 4 else { continue }
        nodes.append(UINode(text: attr(tag, "text") + "|" + attr(tag, "content-desc"),
                            rid: attr(tag, "resource-id"),
                            cls: attr(tag, "class"),
                            x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3],
                            checked: attr(tag, "checked") == "true",
                            clickable: attr(tag, "clickable") == "true"))
    }
    let keys = ["USB网络共享", "USB 共享网络", "USB共享网络", "USB 网络共享", "USB tethering"]
    guard let row = nodes.first(where: { n in keys.contains(where: { n.text.contains($0) }) }) else { return nil }
    // 同一行、文字右侧的开关（HyperOS 每行有「整行 Switch + 右侧 checkbox」两个节点，取最右的）
    let cands = nodes.filter {
        ($0.cls.contains("Switch") || $0.rid.contains("switch") || $0.rid.contains("checkbox"))
            && abs($0.cy - row.cy) < 90 && $0.x1 > row.x1
    }
    if let sw = cands.max(by: { $0.x1 < $1.x1 }) {
        // 整行包裹时点右端开关区，窄开关就点正中
        let x = (sw.x2 - sw.x1) > 500 ? sw.x2 - 120 : (sw.x1 + sw.x2) / 2
        return (CGPoint(x: x, y: sw.cy), sw.checked)
    }
    // 退回：整行可点击时点行右侧
    return (CGPoint(x: row.x2 - 110, y: row.cy), row.checked)
}

/// 通过 UI 自动化打开「个人热点 → USB 共享网络」开关（要求手机已解锁且亮屏）
func setTetheringByUI(_ adb: String, _ serial: String) -> (Bool, String) {
    if !phoneAwake(adb, serial) {
        _ = sh("\(adb) -s \(serial) shell input keyevent KEYCODE_WAKEUP 2>&1")
        usleep(800_000)
    }
    if phoneLocked(adb, serial) {
        return (false, "手机当前已锁屏（或有密码锁），无法自动点系统开关。\n请解锁手机并保持亮屏，然后点「重试」。")
    }
    _ = sh("\(adb) -s \(serial) shell am start -a android.settings.TETHER_SETTINGS 2>&1")
    usleep(1_800_000)
    for i in 0..<4 {
        let xml = adbDumpUI(adb, serial)
        if let (pt, checked) = findTetherSwitch(xml) {
            if checked {
                let f = sh("\(adb) -s \(serial) shell svc usb getFunctions 2>&1").lowercased()
                if f.contains("rndis") { return (true, f) }
            }
            _ = sh("\(adb) -s \(serial) shell input tap \(Int(pt.x)) \(Int(pt.y)) 2>&1")
            usleep(1_500_000)
            let f = sh("\(adb) -s \(serial) shell svc usb getFunctions 2>&1").lowercased()
            if f.contains("rndis") {
                _ = sh("\(adb) -s \(serial) shell input keyevent KEYCODE_BACK 2>&1")
                _ = sh("\(adb) -s \(serial) shell input keyevent KEYCODE_BACK 2>&1")
                return (true, f)
            }
        }
        if i < 3 { _ = sh("\(adb) -s \(serial) shell input swipe 618 1900 618 1100 300 2>&1"); usleep(800_000) }
    }
    return (false, "没能在「个人热点」页面自动点到「USB 共享网络」开关。\n页面已帮你打开，请手动点一下开关，或在手机上确认后点「重试」。")
}

/// 打开 USB 共享：先试 svc，再退回 UI 自动化
func setTethering(_ serial: String) -> (Bool, String) {
    guard let adb = adbPath() else { return (false, "未找到 adb（请安装 android platform-tools）") }
    if setTetheringBySvc(adb, serial) { return (true, "svc") }
    let (ok, msg) = setTetheringByUI(adb, serial)
    return (ok, ok ? "ui" : msg)
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var timer: Timer?
    var pendingUntil = Date.distantPast
    var menuOpen = false
    var muta = MutaState()
    var pubIf = ""
    var wifiIP = ""
    var ssid = ""
    var mode = "usb"
    var lanSSIDs: [String] = []
    var knownSSIDs: [String] = []
    var sessionIn: UInt64 = 0
    var sessionOut: UInt64 = 0
    var todayIn: UInt64 = 0
    var todayOut: UInt64 = 0
    var phoneSerial = ""
    var phoneFuncs = ""
    var declinedSerial = ""
    var lastPromptAt = Date.distantPast
    var prompting = false
    var lastPhoneSig = ""
    var phoneSigCount = 0
    var showTraffic: Bool {
        if d.object(forKey: "showTraffic") == nil { return true }
        return d.bool(forKey: "showTraffic")
    }

    let d = UserDefaults.standard

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "…"
        // 菜单栏图标：与 App 同款的蓝紫渐变图标（非模板，保留颜色）
        if let img = Bundle.main.image(forResource: "MenuBarIcon") {
            img.isTemplate = false
            img.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = img
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.imageHugsTitle = true
        }
        let m = NSMenu()
        m.delegate = self
        statusItem.menu = m
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in self.refresh() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false; refresh() }

    func currentMode() -> String {
        let m = (try? String(contentsOfFile: MODE_FILE, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "usb"
        return m.isEmpty ? "usb" : m
    }

    func writeMode(_ m: String) {
        let url = URL(fileURLWithPath: MODE_FILE)
        do { try "\(m)\n".write(to: url, atomically: true, encoding: .utf8) }
        catch { try? "\(m)\n".data(using: .utf8)?.write(to: url) }
    }

    func writeSSIDList(_ list: [String]) {
        let body = list.map { "\($0)\n" }.joined()
        let url = URL(fileURLWithPath: SSID_FILE)
        do { try body.write(to: url, atomically: true, encoding: .utf8) }
        catch { try? body.data(using: .utf8)?.write(to: url) }
        lanSSIDs = list
    }

    func refresh() {
        DispatchQueue.global().async {
            let m = readMuta()
            let pubIf = sh("route -n get 1.1.1.1 2>/dev/null | awk '/interface:/{print $2; exit}'")
            let ip = sh("ipconfig getifaddr en0 2>/dev/null")
            let ssid = sh("networksetup -getairportnetwork en0 2>/dev/null | sed -n 's/^Current Wi-Fi Network: //p'")
            let known = preferredSSIDs()
            let mode = self.currentMode()
            let list = readSSIDList()
            let phone = readPhoneUSB()

            let day = todayKey()
            if self.d.string(forKey: "day") != day {
                self.d.set(day, forKey: "day")
                self.d.set(0, forKey: "todayIn")
                self.d.set(0, forKey: "todayOut")
                self.d.set(0, forKey: "lastIn")
                self.d.set(0, forKey: "lastOut")
            }
            var tIn = UInt64(max(0, self.d.integer(forKey: "todayIn")))
            var tOut = UInt64(max(0, self.d.integer(forKey: "todayOut")))
            if m.state == "connected" {
                let lastIn = UInt64(max(0, self.d.integer(forKey: "lastIn")))
                let lastOut = UInt64(max(0, self.d.integer(forKey: "lastOut")))
                tIn &+= (m.inBytes >= lastIn ? m.inBytes - lastIn : m.inBytes)
                tOut &+= (m.outBytes >= lastOut ? m.outBytes - lastOut : m.outBytes)
                self.d.set(Int(clamping: m.inBytes), forKey: "lastIn")
                self.d.set(Int(clamping: m.outBytes), forKey: "lastOut")
            } else {
                self.d.set(0, forKey: "lastIn")
                self.d.set(0, forKey: "lastOut")
            }
            self.d.set(Int(clamping: tIn), forKey: "todayIn")
            self.d.set(Int(clamping: tOut), forKey: "todayOut")

            DispatchQueue.main.async {
                self.muta = m
                self.pubIf = pubIf
                self.wifiIP = ip
                self.ssid = ssid
                self.mode = mode
                self.lanSSIDs = list
                self.knownSSIDs = known
                self.sessionIn = m.inBytes
                self.sessionOut = m.outBytes
                self.todayIn = tIn
                self.todayOut = tOut
                let prevSerial = self.phoneSerial
                self.phoneSerial = phone.serial
                self.phoneFuncs = phone.funcs
                if phone.serial.isEmpty { self.declinedSerial = "" }
                let sig = "\(phone.serial)|\(phone.funcs)"
                if sig != self.lastPhoneSig {
                    self.lastPhoneSig = sig
                    self.phoneSigCount = 1
                    self.logPhone("serial=\(phone.serial.isEmpty ? "-" : phone.serial) funcs=\(phone.funcs.isEmpty ? "-" : phone.funcs) autoPrompt=\(self.autoPromptEnabled)")
                } else {
                    self.phoneSigCount += 1
                }
                self.render()
                self.maybePromptTethering(previousSerial: prevSerial)
            }
        }
    }

    func render() {
        let switching = Date() < pendingUntil
        let onTether = (muta.state == "connected" && !muta.iface.isEmpty && pubIf == muta.iface)
        let onWifi = (pubIf == "en0" && !wifiIP.isEmpty)
        let lanActive = !ssid.isEmpty && lanSSIDs.contains(ssid)
        let hasIcon = (statusItem.button?.image != nil)

        var title: String
        if hasIcon {
            if switching { title = "…" }
            else if onTether { title = showTraffic ? " " + fmtShort(sessionIn + sessionOut) : "" }
            else if onWifi { title = showTraffic ? "WiFi" : "" }
            else { title = showTraffic ? "离线" : "" }
        } else {
            if switching { title = "⏳" }
            else if onTether { title = "📱 " + fmtBytes(sessionIn + sessionOut) }
            else if onWifi { title = "🏠" }
            else { title = "⚠️" }
        }
        statusItem.button?.title = title
        statusItem.button?.toolTip = onTether
            ? "公网：手机 USB（\(muta.address)）"
            : (onWifi ? "公网：Wi-Fi（\(wifiIP)）" : "公网：未连接")

        guard !menuOpen, let menu = statusItem.menu else { return }
        menu.removeAllItems()
        func info(_ text: String) {
            let it = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            it.isEnabled = false
            menu.addItem(it)
        }

        if switching { info("切换中…（约 3~6 秒）") }
        info("当前出口：" + (onTether ? "手机 USB · \(muta.address)" : (onWifi ? "Wi-Fi · \(wifiIP)" : "无")))
        let tetherOn = phoneFuncs.contains("rndis")
        if phoneSerial.isEmpty {
            info("手机：未连接")
        } else {
            var line = "手机：已连接 · USB 共享" + (tetherOn ? "已开" : "未开")
            if muta.state == "connected" { line += " · \(muta.address)" }
            info(line)
        }
        info("Wi-Fi：\(ssid.isEmpty ? "未连接" : "\(ssid) · \(wifiIP)")")
        menu.addItem(.separator())

        if !phoneSerial.isEmpty && !tetherOn {
            let on = NSMenuItem(title: "开启手机 USB 共享网络", action: #selector(enableTetherNow), keyEquivalent: "")
            on.target = self
            menu.addItem(on)
            menu.addItem(.separator())
        }

        let usbItem = NSMenuItem(title: "公网走手机 USB", action: #selector(useTether), keyEquivalent: "")
        usbItem.target = self
        usbItem.state = (mode == "usb") ? .on : .off
        menu.addItem(usbItem)

        let wifiItem = NSMenuItem(title: "公网走 Wi-Fi", action: #selector(useWiFi), keyEquivalent: "")
        wifiItem.target = self
        wifiItem.state = (mode == "wifi") ? .on : .off
        menu.addItem(wifiItem)

        menu.addItem(.separator())
        info(muta.state == "connected"
             ? "本次连接  ↓ \(fmtBytes(sessionIn))   ↑ \(fmtBytes(sessionOut))"
             : "本次连接  —")
        info("今日累计  ↓ \(fmtBytes(todayIn))   ↑ \(fmtBytes(todayOut))")
        menu.addItem(.separator())

        // 局域网 Wi-Fi 选择（多选子菜单）
        let lanParent = NSMenuItem(title: "局域网 Wi-Fi（已勾选 \(lanSSIDs.count) 个）", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        var candidates = knownSSIDs
        if !ssid.isEmpty && !candidates.contains(ssid) { candidates.insert(ssid, at: 0) }
        if candidates.isEmpty {
            let none = NSMenuItem(title: "（未找到已知 Wi-Fi）", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for s in candidates {
            let it = NSMenuItem(title: s, action: #selector(toggleSSID(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = s
            it.state = lanSSIDs.contains(s) ? .on : .off
            sub.addItem(it)
        }
        if !lanActive && !ssid.isEmpty {
            sub.addItem(.separator())
            let cur = NSMenuItem(title: "改用「\(ssid)」连局域网", action: #selector(toggleCurrent), keyEquivalent: "")
            cur.target = self
            sub.addItem(cur)
        }
        sub.addItem(.separator())
        let manual = NSMenuItem(title: "手动添加 SSID…", action: #selector(addManualSSID), keyEquivalent: "")
        manual.target = self
        sub.addItem(manual)
        let openCfg = NSMenuItem(title: "打开白名单文件", action: #selector(openSSIDFile), keyEquivalent: "")
        openCfg.target = self
        sub.addItem(openCfg)
        lanParent.submenu = sub
        menu.addItem(lanParent)

        let clean = NSMenuItem(title: "清理久未连接的 Wi-Fi…", action: #selector(cleanupOldWiFi), keyEquivalent: "")
        clean.target = self
        menu.addItem(clean)

        let traffic = NSMenuItem(title: "菜单栏显示流量数字", action: #selector(toggleTraffic), keyEquivalent: "")
        traffic.target = self
        traffic.state = showTraffic ? .on : .off
        menu.addItem(traffic)

        let auto = NSMenuItem(title: "插入手机时提示开启 USB 共享", action: #selector(toggleAutoPrompt), keyEquivalent: "")
        auto.target = self
        auto.state = autoPromptEnabled ? .on : .off
        menu.addItem(auto)

        menu.addItem(.separator())
        let log1 = NSMenuItem(title: "打开分流日志", action: #selector(openSplitLog), keyEquivalent: "")
        log1.target = self
        menu.addItem(log1)
        let log2 = NSMenuItem(title: "打开 muta 日志", action: #selector(openMutaLog), keyEquivalent: "")
        log2.target = self
        menu.addItem(log2)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    func scheduleRefresh() {
        for delay in [0.8, 2.5, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() }
        }
    }

    func switchTo(_ m: String) {
        writeMode(m)
        pendingUntil = Date().addingTimeInterval(6)
        render()
        for delay in [1.0, 2.5, 4.5, 6.5, 9.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() }
        }
    }

    @objc func useTether() { switchTo("usb") }
    @objc func useWiFi() { switchTo("wifi") }

    // MARK: - 手机 USB 共享的自动提示

    var autoPromptEnabled: Bool {
        if d.object(forKey: "autoPromptUSB") == nil { return true }
        return d.bool(forKey: "autoPromptUSB")
    }

    func logPhone(_ text: String) {
        let path = NSString(string: "~/Library/Logs/TwinRoute.log").expandingTildeInPath
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(text)\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            h.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8), attributes: nil)
        }
    }

    @objc func toggleTraffic() {
        d.set(!showTraffic, forKey: "showTraffic")
        render()
    }

    @objc func toggleAutoPrompt() {
        d.set(!autoPromptEnabled, forKey: "autoPromptUSB")
        render()
    }

    /// 手机刚插上（或共享被系统关掉）且当前未开共享 → 弹窗询问
    func maybePromptTethering(previousSerial: String) {
        guard autoPromptEnabled, !phoneSerial.isEmpty else { return }
        // 共享关闭时 svc 输出为空串，这里不能用 isEmpty 当“没读到”的信号
        guard !phoneFuncs.contains("rndis") else { return }
        guard phoneSigCount >= 2 else { return }   // 连续两次采样一致才动作，避免 adb 抖动误弹
        guard declinedSerial != phoneSerial else { return }
        guard !prompting, Date().timeIntervalSince(lastPromptAt) > 20 else { return }
        prompting = true
        lastPromptAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.askEnableTethering() }
    }

    func askEnableTethering() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "检测到手机已通过 USB 连接"
        a.informativeText = "是否开启「USB 共享网络」，让 Mac 用手机流量上网？\n\n先尝试 adb 直接设置；若不生效会唤醒手机并自动点「个人热点 → USB 共享网络」开关。手机锁屏时需要先解锁才能点。\n只改 USB 网络共享，不动 Wi-Fi 与局域网分流。点「不用了」本次插入不再询问。"
        a.addButton(withTitle: "开启")
        a.addButton(withTitle: "不用了")
        let resp = a.runModal()
        prompting = false
        if resp == .alertFirstButtonReturn {
            applyTethering()
        } else {
            declinedSerial = phoneSerial
        }
    }

    @objc func enableTetherNow() { applyTethering() }

    func applyTethering() {
        let serial = phoneSerial
        guard !serial.isEmpty else { return }
        DispatchQueue.global().async {
            let (ok, msg) = setTethering(serial)
            DispatchQueue.main.async {
                self.lastPromptAt = Date()
                self.logPhone("enableTethering serial=\(serial) ok=\(ok) msg=\(msg.replacingOccurrences(of: "\n", with: " "))")
                if ok {
                    // 共享开了就顺手把公网出口切到手机，省一次手动点
                    if self.currentMode() != "usb" { self.switchTo("usb") }
                } else {
                    let e = NSAlert()
                    e.messageText = "开启 USB 共享失败"
                    e.informativeText = msg.isEmpty
                        ? "adb 无输出。请确认手机已授权这台电脑的 USB 调试（手机弹窗点「允许」）。"
                        : msg
                    let retryable = msg.contains("锁屏") || msg.contains("没能在")
                    if retryable {
                        e.addButton(withTitle: "重试")
                        e.addButton(withTitle: "好")
                        if e.runModal() == .alertFirstButtonReturn {
                            self.applyTethering()
                            return
                        }
                    } else {
                        e.addButton(withTitle: "好")
                        e.runModal()
                    }
                }
                self.scheduleRefresh()
            }
        }
    }

    @objc func toggleSSID(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        var list = readSSIDList()
        if let i = list.firstIndex(of: s) { list.remove(at: i) } else { list.append(s) }
        writeSSIDList(list)
        scheduleRefresh()
    }

    @objc func toggleCurrent() {
        guard !ssid.isEmpty else { return }
        var list = readSSIDList()
        if let i = list.firstIndex(of: ssid) { list.remove(at: i) } else { list.append(ssid) }
        writeSSIDList(list)
        scheduleRefresh()
    }

    @objc func addManualSSID() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "添加局域网 Wi-Fi"
        alert.informativeText = "输入 SSID（区分大小写），添加后连上这个 Wi-Fi 时局域网才走 Wi-Fi。"
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        tf.placeholderString = "例如 YDBG_5G"
        alert.accessoryView = tf
        alert.addButton(withTitle: "添加")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let s = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty {
                var list = readSSIDList()
                if !list.contains(s) { list.append(s); writeSSIDList(list) }
            }
        }
        scheduleRefresh()
    }

    // MARK: - 清理久未连接的 Wi-Fi

    @objc func cleanupOldWiFi() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "清理久未连接的 Wi-Fi"
        alert.informativeText = "先扫描系统网络档案（会请求一次管理员密码），列出最后连接时间早于设定年限的网络，确认后再批量从「偏好网络」里删除。"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 36, width: 270, height: 25), pullsDown: false)
        popup.addItems(withTitles: ["超过 1 年未连接", "超过 2 年未连接", "超过 3 年未连接", "超过 5 年未连接"])
        popup.selectItem(at: 2)
        let chk = NSButton(checkboxWithTitle: "同时包含从无连接记录的网络", target: nil, action: nil)
        chk.state = .on
        chk.frame = NSRect(x: 0, y: 8, width: 270, height: 20)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 66))
        box.addSubview(popup)
        box.addSubview(chk)
        alert.accessoryView = box
        alert.addButton(withTitle: "扫描")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let years = [1, 2, 3, 5][max(0, popup.indexOfSelectedItem)]
        scanOldWiFi(years: years, includeNever: chk.state == .on)
    }

    func scanOldWiFi(years: Int, includeNever: Bool) {
        let (ok, err) = dumpKnownSnapshot()
        guard ok else {
            let a = NSAlert()
            a.messageText = "读取网络档案失败"
            a.informativeText = err.isEmpty ? "未能取得系统网络档案。" : err
            a.addButton(withTitle: "好")
            a.runModal()
            return
        }
        let all = parseKnownNets()
        let pref = preferredSSIDs()
        let cut = Calendar.current.date(byAdding: .year, value: -years, to: Date()) ?? Date()
        var picked: [(ssid: String, note: String, date: Date)] = []
        for k in all {
            guard pref.contains(k.ssid) else { continue }
            if !ssid.isEmpty && k.ssid == ssid { continue }   // 当前连着的网不删
            if let last = k.lastJoin {
                if last < cut { picked.append((k.ssid, "最后连接 \(dayString(last))", last)) }
            } else if includeNever {
                picked.append((k.ssid, "无连接记录（添加于 \(dayString(k.added))）", k.added ?? Date.distantPast))
            }
        }
        picked.sort { $0.date > $1.date }

        guard !picked.isEmpty else {
            let a = NSAlert()
            a.messageText = "没有符合条件的网络"
            a.informativeText = "在偏好网络的 \(all.count) 条记录里，没有「超过 \(years) 年未连接」\(includeNever ? "" : "且不是无记录") 的网络。"
            a.addButton(withTitle: "好")
            a.runModal()
            return
        }

        let lanHit = picked.map { $0.ssid }.filter { lanSSIDs.contains($0) }
        var lines = picked.prefix(25).map { "· \($0.ssid)  —  \($0.note)" }.joined(separator: "\n")
        if picked.count > 25 { lines += "\n… 其余 \(picked.count - 25) 个" }
        var note = "共 \(picked.count) 个，从「偏好网络」删除（不影响当前连接）。"
        if !lanHit.isEmpty {
            note += "\n其中 \(lanHit.count) 个在局域网红名单里（\(lanHit.joined(separator: "、"))），删除后会一并从白名单移除。"
        }
        let confirm = NSAlert()
        confirm.messageText = "确认删除这 \(picked.count) 个 Wi-Fi 记录？"
        confirm.informativeText = note + "\n\n" + lines
        confirm.addButton(withTitle: "删除")
        confirm.addButton(withTitle: "取消")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        let toDelete = picked.map { $0.ssid }
        DispatchQueue.global().async {
            var removed: [String] = []
            var failed: [String] = []
            for name in toDelete {
                let (r, _) = removePreferred(name)
                if r { removed.append(name) } else { failed.append(name) }
            }
            if !removed.isEmpty {
                var list = readSSIDList()
                let before = list.count
                list.removeAll { removed.contains($0) }
                if list.count != before { self.writeSSIDList(list) }
            }
            DispatchQueue.main.async {
                let a = NSAlert()
                a.messageText = "已删除 \(removed.count) 个 Wi-Fi 记录"
                var txt = removed.isEmpty ? "" : removed.joined(separator: "、")
                if !failed.isEmpty { txt += "\n\n失败 \(failed.count) 个：\(failed.joined(separator: "、"))" }
                a.informativeText = txt.isEmpty ? "未做任何改动。" : txt
                a.addButton(withTitle: "好")
                a.runModal()
                self.scheduleRefresh()
            }
        }
    }

    @objc func openSSIDFile() { NSWorkspace.shared.open(URL(fileURLWithPath: SSID_FILE)) }
    @objc func openSplitLog() { NSWorkspace.shared.open(URL(fileURLWithPath: SPLIT_LOG)) }
    @objc func openMutaLog() { NSWorkspace.shared.open(URL(fileURLWithPath: MUTA_LOG)) }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
