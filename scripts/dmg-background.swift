import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let width = 620
let height = 328
let scale = Int(CommandLine.arguments[2])!
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

let gradient = CGGradient(colorsSpace: space, colors: [color(0xfffafc), color(0xf6d8e8)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 310, y: 328), end: CGPoint(x: 310, y: 0), options: [])

let line = CGPath(roundedRect: CGRect(x: 21, y: 21, width: 578, height: 286), cornerWidth: 17, cornerHeight: 17, transform: nil)
context.addPath(line)
context.setStrokeColor(color(0xeac4d8))
context.setLineWidth(1)
context.strokePath()

let arrow = CGMutablePath()
arrow.move(to: CGPoint(x: 275, y: 164))
arrow.addLine(to: CGPoint(x: 345, y: 164))
arrow.move(to: CGPoint(x: 330, y: 179))
arrow.addLine(to: CGPoint(x: 345, y: 164))
arrow.addLine(to: CGPoint(x: 330, y: 149))
context.addPath(arrow)
context.setLineWidth(3.5)
context.setLineCap(.round)
context.setLineJoin(.round)
context.setStrokeColor(color(0xb72a68))
context.strokePath()

let font = CTFontCreateUIFontForLanguage(.system, 16, nil)!
let caption = NSAttributedString(string: "Drag RAVP to Applications", attributes: [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(0x5f314e),
])
let text = CTLineCreateWithAttributedString(caption)
let textWidth = CTLineGetTypographicBounds(text, nil, nil, nil)
context.textPosition = CGPoint(x: (Double(width) - textWidth) / 2, y: 59)
CTLineDraw(text, context)

let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
let dpi = 72 * scale
CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
guard CGImageDestinationFinalize(destination) else { exit(1) }
