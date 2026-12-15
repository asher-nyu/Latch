import AppKit

// Draw in Finder points and export both representations for the multi-resolution TIFF.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 592, height = 308
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
let middle = NSPoint(x: width / 2, y: height - 159)

func ink(_ rgb: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func bloom(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ rgb: Int, _ alpha: CGFloat) {
    let center = NSPoint(x: x, y: y)
    NSGradient(starting: ink(rgb, alpha: alpha), ending: ink(rgb, alpha: 0))!
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
}

for scale in 1...2 {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
        pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = canvas.size
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    context.shouldAntialias = true

    ink(0xF8FAFF).setFill()
    canvas.fill()
    bloom(-12, 346, 352, 0xB1CAFF, 0.46)
    bloom(532, -80, 359, 0xC1BFFF, 0.50)
    bloom(602, 330, 207, 0xFFDA95, 0.22)
    bloom(middle.x, middle.y, 226, 0xFFFFFF, 0.90)
    let title = NSAttributedString(string: "Drag Latch to Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
        .foregroundColor: ink(0x202742),
        .kern: -0.32
    ])
    title.draw(at: NSPoint(x: round(middle.x - title.size().width / 2), y: 239))

    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 3.5
    let tip = NSPoint(x: middle.x + 32, y: middle.y)
    arrow.move(to: NSPoint(x: middle.x - 32, y: middle.y))
    arrow.line(to: tip)
    arrow.move(to: NSPoint(x: tip.x - 14, y: middle.y + 14))
    arrow.line(to: tip)
    arrow.line(to: NSPoint(x: tip.x - 14, y: middle.y - 14))
    ink(0x6B75BC).setStroke()
    arrow.stroke()

    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    let file = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(file))
}
