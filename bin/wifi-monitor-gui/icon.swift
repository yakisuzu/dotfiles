import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let artworkSize: CGFloat = 1024

func color(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: alpha
    )
}

func renderIcon(size: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(size) / artworkSize
    context.scaleBy(x: scale, y: scale)

    let tile = CGRect(x: 88, y: 104, width: 848, height: 848)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -22 * scale), blur: 36 * scale, color: color(0x030B19, alpha: 0.45))
    context.setFillColor(color(0x132B49))
    context.addPath(tilePath)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let background = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(0x24648B), color(0x142F50), color(0x101C36)] as CFArray,
        locations: [0, 0.49, 1]
    )!
    context.drawLinearGradient(background, start: CGPoint(x: 170, y: 970), end: CGPoint(x: 810, y: 80), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()

    let outline = CGPath(roundedRect: tile.insetBy(dx: 4, dy: 4), cornerWidth: 181, cornerHeight: 181, transform: nil)
    context.addPath(outline)
    context.setStrokeColor(color(0xACDFF3, alpha: 0.26))
    context.setLineWidth(8)
    context.strokePath()

    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(60)
    context.setStrokeColor(color(0xEAFFF9))
    let center = CGPoint(x: 512, y: 451)
    for radius: CGFloat in [310, 197] {
        context.addArc(center: center, radius: radius, startAngle: .pi / 4, endAngle: 3 * .pi / 4, clockwise: false)
        context.strokePath()
    }

    // A live-signal trace forms the bottom stroke of the Wi-Fi mark.
    context.setStrokeColor(color(0x64F2CE))
    context.setLineWidth(57)
    context.move(to: CGPoint(x: 316, y: 351))
    context.addLines(between: [
        CGPoint(x: 316, y: 351), CGPoint(x: 414, y: 351), CGPoint(x: 463, y: 420),
        CGPoint(x: 527, y: 286), CGPoint(x: 579, y: 351), CGPoint(x: 708, y: 351)
    ])
    context.strokePath()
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
