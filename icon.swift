// Draws the app icon: a smiling face in a ring. Usage: swift icon.swift out.png
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.20, green: 0.78, blue: 0.62, alpha: 1), ending: NSColor(red: 0.04, green: 0.45, blue: 0.47, alpha: 1))!.draw(in: tile, angle: -90)
NSColor.white.set()
let ring = NSBezierPath(); ring.lineWidth = 46; ring.lineCapStyle = .round
ring.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 262, startAngle: 62, endAngle: 28, clockwise: false); ring.stroke()
for x in [428.0, 596.0] { NSBezierPath(ovalIn: NSRect(x: x - 29, y: 530, width: 58, height: 84)).fill() }
let smile = NSBezierPath(); smile.lineWidth = 42; smile.lineCapStyle = .round
smile.move(to: NSPoint(x: 408, y: 446)); smile.curve(to: NSPoint(x: 616, y: 446), controlPoint1: NSPoint(x: 460, y: 368), controlPoint2: NSPoint(x: 564, y: 368)); smile.stroke()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
