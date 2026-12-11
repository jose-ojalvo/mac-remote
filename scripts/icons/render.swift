import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Usage: render <mode: icon|glyph|dark|tinted> <size> <output.png>
let args = CommandLine.arguments
let mode = args[1], size = Int(args[2])!, out = args[3]
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let s = CGFloat(size) / 1024
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: s, y: -s) // origin at top left, 1024-unit coordinates

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// On macOS the system doesn't mask the icon: draw a rounded square with margin and shadow.
var background = mode
if mode == "mac" {
    background = "icon"
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(color(0x1E63E9)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape); ctx.clip()
    ctx.translateBy(x: 100, y: 100); ctx.scaleBy(x: 824.0 / 1024, y: 824.0 / 1024)
}

// Background
switch background {
case "icon":
    let g = CGGradient(colorsSpace: space, colors: [color(0x4FA3FF), color(0x1E63E9), color(0x0A2C7A)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 1024, y: 1024), options: [])
    // Soft glow at the top
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 300, y: 180), startRadius: 0, endCenter: CGPoint(x: 300, y: 180), endRadius: 700, options: [])
case "dark":
    let g = CGGradient(colorsSpace: space, colors: [color(0x0F1F3D), color(0x050B1A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 1024), options: [])
default: break // glyph and tinted: transparent background
}

let ink: CGColor = switch mode {
case "dark": color(0x8FA8FF)
case "tinted": color(0xFFFFFF)
default: color(0xFFFFFF)
}
ctx.setFillColor(ink); ctx.setStrokeColor(ink)

// Laptop: screen (outline) and base.
let screen = CGRect(x: 236, y: 290, width: 552, height: 368)
ctx.setLineWidth(46)
ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 52, cornerHeight: 52, transform: nil))
ctx.strokePath()
ctx.addPath(CGPath(roundedRect: CGRect(x: 160, y: 694, width: 704, height: 54), cornerWidth: 27, cornerHeight: 27, transform: nil))
ctx.fillPath()

// Pointer inside the screen, with two signal waves coming off its tip.
let tip = CGPoint(x: 492, y: 436)
let arrow = CGMutablePath()
let k: CGFloat = 0.86
let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 178), (44, 138), (78, 212), (112, 197), (80, 125), (138, 122)]
arrow.move(to: CGPoint(x: tip.x + pts[0].0 * k, y: tip.y + pts[0].1 * k))
for p in pts.dropFirst() { arrow.addLine(to: CGPoint(x: tip.x + p.0 * k, y: tip.y + p.1 * k)) }
arrow.closeSubpath()
ctx.addPath(arrow)
ctx.setLineJoin(.round); ctx.setLineWidth(14)
ctx.drawPath(using: .fillStroke)

ctx.setLineCap(.round); ctx.setLineWidth(26)
for r: CGFloat in [50, 96] {
    ctx.addArc(center: CGPoint(x: tip.x - 6, y: tip.y - 6), radius: r, startAngle: .pi * 1.06, endAngle: .pi * 1.44, clockwise: false)
    ctx.strokePath()
}

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
