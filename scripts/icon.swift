// Draws the app icon: the Quick Chat panel, with its cursor and send button.
// `make icon` runs this and packs the pictures into Resources/AppIcon.icns.
import AppKit
import SwiftUI

func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(gray: white, alpha: alpha) }

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

/// Fills a shape from its top edge to its bottom edge.
func fill(_ path: CGPath, _ top: CGColor, _ bottom: CGColor, in context: CGContext) {
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [top, bottom] as CFArray, locations: nil)!
    let box = path.boundingBox
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
    context.restoreGState()
}

/// Laid out on Apple's 1024-point grid, where the icon's body is 824 points wide.
func draw(in context: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    fill(rounded(body, 185), gray(0.52), gray(0.30), in: context)
    fill(rounded(body.insetBy(dx: 6, dy: 6), 179), gray(0.31), gray(0.10), in: context)

    let panel = CGRect(x: 196, y: 388, width: 632, height: 248)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -16), blur: 44, color: gray(0, 0.5))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(rounded(panel, 124), gray(0.74), gray(0.50), in: context)
    fill(rounded(panel.insetBy(dx: 7, dy: 7), 117), gray(0.47), gray(0.36), in: context)
    context.endTransparencyLayer()
    context.restoreGState()

    context.setFillColor(gray(1))
    context.addPath(rounded(CGRect(x: 298, y: 446, width: 26, height: 132), 13))
    context.fillPath()

    let button = CGPoint(x: 704, y: 512)
    context.fillEllipse(in: CGRect(x: button.x - 82, y: button.y - 82, width: 164, height: 164))
    context.setStrokeColor(gray(0.13))
    context.setLineWidth(22)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: button.x, y: button.y - 40))
    context.addLine(to: CGPoint(x: button.x, y: button.y + 40))
    context.move(to: CGPoint(x: button.x - 36, y: button.y + 6))
    context.addLine(to: CGPoint(x: button.x, y: button.y + 42))
    context.addLine(to: CGPoint(x: button.x + 36, y: button.y + 6))
    context.strokePath()
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(in: context)
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent(name))
    }
}
