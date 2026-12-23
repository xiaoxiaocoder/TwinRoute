// make_menuicon.swift — 生成菜单栏小图标（蓝紫渐变 squircle + 白色手机 + 信号弧）
// 用法：swiftc -O make_menuicon.swift -o /tmp/mkicon && /tmp/mkicon <输出目录>
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func render(px: Int, path: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)
    ctx.scaleBy(x: s / 18.0, y: s / 18.0)
    ctx.setAllowsAntialiasing(true)

    // 背景
    let bg = NSBezierPath(roundedRect: NSRect(x: 0.6, y: 0.6, width: 16.8, height: 16.8),
                          xRadius: 4.4, yRadius: 4.4)
    let grad = NSGradient(colors: [
        NSColor(srgbRed: 0.26, green: 0.42, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.45, green: 0.30, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.68, green: 0.28, blue: 0.92, alpha: 1)
    ])!
    grad.draw(in: bg, angle: -60)

    // 手机
    let white = NSColor.white
    white.setFill()
    let phone = NSBezierPath(roundedRect: NSRect(x: 3.9, y: 3.4, width: 5.7, height: 11.2),
                             xRadius: 1.6, yRadius: 1.6)
    phone.fill()

    // 屏幕内凹（用背景色挖出，形成描边感）
    NSColor(srgbRed: 0.42, green: 0.33, blue: 0.95, alpha: 1).setFill()
    let screen = NSBezierPath(roundedRect: NSRect(x: 4.9, y: 5.1, width: 3.7, height: 7.8),
                              xRadius: 0.9, yRadius: 0.9)
    screen.fill()

    // 信号弧
    white.setStroke()
    for r in [CGFloat(1.75), CGFloat(3.15)] {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: 12.4, y: 12.6), radius: r,
                      startAngle: 3, endAngle: 62, clockwise: false)
        arc.lineWidth = 1.35
        arc.lineCapStyle = .round
        arc.stroke()
    }

    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try? png.write(to: URL(fileURLWithPath: path))
    print("wrote \(path) \(px)x\(px)")
}

render(px: 18, path: "\(outDir)/MenuBarIcon.png")
render(px: 36, path: "\(outDir)/MenuBarIcon@2x.png")
render(px: 144, path: "\(outDir)/MenuBarIcon_preview.png")
