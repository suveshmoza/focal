import AppKit

// Finder renders icons and their labels. Only the instruction and arrow
// belong in the background, which is drawn at twice its logical resolution.
let width = 600, height = 364
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = NSSize(width: width, height: height)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let green = NSColor(srgbRed: 0.09, green: 0.36, blue: 0.26, alpha: 1)
let canvas = NSRect(origin: .zero, size: bitmap.size)
NSGradient(starting: NSColor(srgbRed: 0.86, green: 0.95, blue: 0.90, alpha: 1),
           ending: .white)!.draw(in: canvas, angle: 90)
func label(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    (text as NSString).draw(in: NSRect(x: 0, y: y, width: canvas.width, height: size * 1.5),
                            withAttributes: [.foregroundColor: green, .paragraphStyle: style,
                                             .font: NSFont.systemFont(ofSize: size, weight: weight)])
}
label("Install Focal", y: 275, size: 27, weight: .semibold)
label("Drag Focal to Applications, then eject this disk.", y: 257, size: 14, weight: .regular)
let arrow = NSBezierPath()
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 274, y: 163))
arrow.line(to: NSPoint(x: 326, y: 163))
arrow.move(to: NSPoint(x: 314, y: 175))
arrow.line(to: NSPoint(x: 326, y: 163))
arrow.line(to: NSPoint(x: 314, y: 151))
green.setStroke()
arrow.stroke()
NSGraphicsContext.current = nil
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
