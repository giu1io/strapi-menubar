// Generates a 1024x1024 placeholder app icon PNG.
//
//   swift packaging/make-icon.swift packaging/icon-1024.png
//
// Draws a rounded-rect tile with a server-cylinder motif — echoing the menu bar
// glyph (cylinder.fill / cylinder), which is what the app reports: a running dev
// server. This is a deliberately simple placeholder; swap in real artwork later
// and re-run the icon step of scripts/release.sh.
import AppKit

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let size = 1024.0

let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

guard let ctx = NSGraphicsContext.current?.cgContext else {
    fatalError("no graphics context")
}

// Background: rounded tile with a vertical gradient in Strapi's purple range.
let inset = 64.0
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let corner = (size - inset * 2) * 0.2237  // macOS Big Sur icon corner ratio
let bgPath = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

let top = NSColor(calibratedRed: 0.29, green: 0.22, blue: 0.85, alpha: 1.0)
let bottom = NSColor(calibratedRed: 0.47, green: 0.30, blue: 0.93, alpha: 1.0)
let gradient = NSGradient(starting: top, ending: bottom)!
bgPath.addClip()
gradient.draw(in: rect, angle: -90)

ctx.resetClip()

// A stack of three cylinders (a "server"), drawn as an ellipse cap plus a body.
let white = NSColor.white
let shade = NSColor(white: 1.0, alpha: 0.72)

/// One cylinder: an elliptical top cap and a straight-sided body below it.
func cylinder(centerX: Double, topY: Double, width: Double, bodyHeight: Double, capHeight: Double) {
    let left = centerX - width / 2

    // Bottom: a full ellipse whose lower half rounds off the body. Drawn first so
    // the body rectangle covers its top half.
    let bottomHalf = NSBezierPath(ovalIn: CGRect(
        x: left,
        y: topY - bodyHeight - capHeight,
        width: width,
        height: capHeight * 2
    ))
    shade.setFill()
    bottomHalf.fill()
    NSBezierPath(rect: CGRect(x: left, y: topY - bodyHeight, width: width, height: bodyHeight)).fill()

    // Top cap, brighter so the stack has a light source.
    white.setFill()
    NSBezierPath(ovalIn: CGRect(
        x: left,
        y: topY - capHeight,
        width: width,
        height: capHeight * 2
    )).fill()
}

let cylWidth = size * 0.46
let capHeight = size * 0.072
let bodyHeight = size * 0.108
let gap = size * 0.028
let centerX = size * 0.5

// Three stacked units, top-down.
var y = size * 0.74
for _ in 0..<3 {
    cylinder(centerX: centerX, topY: y, width: cylWidth, bodyHeight: bodyHeight, capHeight: capHeight)
    y -= bodyHeight + capHeight + gap
}

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("failed to encode PNG")
}

do {
    try png.write(to: URL(fileURLWithPath: outPath))
    print("wrote \(outPath)")
} catch {
    fatalError("write failed: \(error)")
}
