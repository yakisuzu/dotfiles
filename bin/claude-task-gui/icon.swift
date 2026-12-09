import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: alpha
    )
}

func renderIcon(size: Int) -> CGImage {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    let tile = CGPath(roundedRect: CGRect(x: 88, y: 104, width: 848, height: 848),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -20 * scale), blur: 36 * scale, color: color(0x22102A, alpha: 0.4))
    context.setFillColor(color(0x5B3047))
    context.addPath(tile)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [color(0xF5A15E), color(0xBC5A59), color(0x71364E)] as CFArray,
                              locations: [0, 0.52, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 160, y: 940), end: CGPoint(x: 830, y: 130),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()

    let terminal = CGPath(roundedRect: CGRect(x: 202, y: 260, width: 620, height: 536),
                          cornerWidth: 104, cornerHeight: 104, transform: nil)
    context.setFillColor(color(0x251E30))
    context.addPath(terminal)
    context.fillPath()
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(54)

    func stroke(_ points: [CGPoint], color: CGColor) {
        context.setStrokeColor(color)
        context.addLines(between: points)
        context.strokePath()
    }
    // The prompt and check form a terminal task marker.
    stroke([CGPoint(x: 328, y: 632), CGPoint(x: 409, y: 557), CGPoint(x: 328, y: 482)], color: color(0xFFF5E4))
    stroke([CGPoint(x: 468, y: 464), CGPoint(x: 527, y: 464)], color: color(0xFFF5E4))
    stroke([CGPoint(x: 556, y: 553), CGPoint(x: 608, y: 502), CGPoint(x: 706, y: 615)], color: color(0xF8AE71))
    return context.makeImage()!
}

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let file = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, renderIcon(size: points * scale), nil)
        precondition(CGImageDestinationFinalize(destination), "Could not write \(file.path)")
    }
}
