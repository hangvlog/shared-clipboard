import AppKit
import Foundation

// Vector source for Windows multi-resolution app.ico (matches macOS AppIcon design).
let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("Usage: swift render-windows-icon.swift <output.ico> [--preview <dir>]\n", stderr)
    exit(2)
}
let outputURL = URL(fileURLWithPath: arguments[1])
var previewDir: URL? = nil
if arguments.count >= 4 && arguments[2] == "--preview" {
    previewDir = URL(fileURLWithPath: arguments[3], isDirectory: true)
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func line(_ points: [NSPoint], width: CGFloat, color: NSColor) {
    let path = NSBezierPath()
    path.move(to: points[0])
    for point in points.dropFirst() { path.line(to: point) }
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    color.setStroke()
    path.stroke()
}

func renderBitmap(pixels: Int) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bitmapFormat: [],
        bytesPerRow: pixels * 4,
        bitsPerPixel: 32
    )!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024.0, y: CGFloat(pixels) / 1024.0)

    let compact = pixels <= 48
    let pad: CGFloat = compact ? 24 : 44
    let tileSize: CGFloat = 1024 - pad * 2
    let tileRadius: CGFloat = compact ? 220 : 204
    let tile = rounded(NSRect(x: pad, y: pad, width: tileSize, height: tileSize), tileRadius)

    if !compact {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color(0.02, 0.1, 0.3, 0.24)
        shadow.shadowBlurRadius = 22
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.set()
        color(0.12, 0.4, 0.88).setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGradient(colors: [
        color(0.16, 0.38, 0.90),
        color(0.05, 0.62, 0.91),
        color(0.32, 0.85, 0.94),
    ])!.draw(in: tile, angle: 65)

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let light = NSBezierPath(ovalIn: NSRect(x: -180, y: 520, width: 1320, height: 660))
    NSGradient(starting: color(1, 1, 1, 0.02), ending: color(1, 1, 1, 0.24))!
        .draw(in: light, angle: 90)
    NSGraphicsContext.restoreGraphicsState()

    if !compact {
        color(1, 1, 1, 0.35).setStroke()
        tile.lineWidth = 4
        tile.stroke()
    }

    // Scale clipboard glyph slightly bolder at small tray/titlebar sizes.
    let white = color(1, 1, 1, 0.99)
    let stroke: CGFloat = pixels <= 20 ? 52 : (compact ? 44 : 36)
    let boardRect = compact
        ? NSRect(x: 242, y: 190, width: 540, height: 604)
        : NSRect(x: 268, y: 222, width: 488, height: 564)
    let board = rounded(boardRect, compact ? 76 : 70)
    if !compact {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color(0.02, 0.1, 0.4, 0.28)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.set()
        color(0.9, 0.98, 1, 0.16).setFill()
        board.fill()
        NSGraphicsContext.restoreGraphicsState()
    } else {
        color(0.9, 0.98, 1, 0.18).setFill()
        board.fill()
    }
    white.setStroke()
    board.lineWidth = stroke
    board.stroke()

    let clipRect = compact
        ? NSRect(x: 382, y: 744, width: 260, height: 100)
        : NSRect(x: 404, y: 742, width: 216, height: 86)
    let clip = rounded(clipRect, compact ? 42 : 36)
    white.setFill()
    clip.fill()

    // Two opposing sync arrows matching the macOS icon.
    if compact {
        line([NSPoint(x: 356, y: 556), NSPoint(x: 668, y: 556)], width: stroke, color: white)
        line([NSPoint(x: 594, y: 626), NSPoint(x: 668, y: 556), NSPoint(x: 594, y: 486)], width: stroke, color: white)
        line([NSPoint(x: 668, y: 392), NSPoint(x: 356, y: 392)], width: stroke, color: white)
        line([NSPoint(x: 430, y: 462), NSPoint(x: 356, y: 392), NSPoint(x: 430, y: 322)], width: stroke, color: white)
    } else {
        line([NSPoint(x: 372, y: 566), NSPoint(x: 652, y: 566)], width: stroke, color: white)
        line([NSPoint(x: 592, y: 626), NSPoint(x: 652, y: 566), NSPoint(x: 592, y: 506)], width: stroke, color: white)
        line([NSPoint(x: 652, y: 422), NSPoint(x: 372, y: 422)], width: stroke, color: white)
        line([NSPoint(x: 432, y: 482), NSPoint(x: 372, y: 422), NSPoint(x: 432, y: 362)], width: stroke, color: white)
    }

    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

func appendUInt16(_ data: inout Data, _ value: UInt16) {
    var le = value.littleEndian
    data.append(Data(bytes: &le, count: 2))
}

func appendUInt32(_ data: inout Data, _ value: UInt32) {
    var le = value.littleEndian
    data.append(Data(bytes: &le, count: 4))
}

func appendInt32(_ data: inout Data, _ value: Int32) {
    var le = value.littleEndian
    data.append(Data(bytes: &le, count: 4))
}

func encodeDib(bitmap: NSBitmapImageRep) -> Data {
    let size = bitmap.pixelsWide
    let rowBytes = bitmap.bytesPerRow
    let src = bitmap.bitmapData!
    let xorCount = size * size * 4
    let andStride = ((size + 31) / 32) * 4
    let andCount = andStride * size

    var dib = Data(capacity: 40 + xorCount + andCount)
    appendUInt32(&dib, 40) // BITMAPINFOHEADER.biSize
    appendInt32(&dib, Int32(size)) // biWidth
    appendInt32(&dib, Int32(size * 2)) // biHeight (XOR + AND)
    appendUInt16(&dib, 1) // biPlanes
    appendUInt16(&dib, 32) // biBitCount
    appendUInt32(&dib, 0) // biCompression (BI_RGB)
    appendUInt32(&dib, UInt32(xorCount + andCount)) // biSizeImage
    appendInt32(&dib, 0) // biXPelsPerMeter
    appendInt32(&dib, 0) // biYPelsPerMeter
    appendUInt32(&dib, 0) // biClrUsed
    appendUInt32(&dib, 0) // biClrImportant

    var andMask = [UInt8](repeating: 0, count: andCount)
    for y in stride(from: size - 1, through: 0, by: -1) {
        let maskRow = (size - 1 - y) * andStride
        for x in 0..<size {
            let offset = y * rowBytes + x * 4
            let pr = Int(src[offset])
            let pg = Int(src[offset + 1])
            let pb = Int(src[offset + 2])
            let a = Int(src[offset + 3])
            // NSBitmapImageRep uses premultiplied alpha; Win32 ICO expects straight BGRA.
            let r: UInt8
            let g: UInt8
            let b: UInt8
            if a == 0 {
                r = 0; g = 0; b = 0
                andMask[maskRow + (x >> 3)] |= UInt8(1 << (7 - (x & 7)))
            } else if a == 255 {
                r = UInt8(pr); g = UInt8(pg); b = UInt8(pb)
            } else {
                r = UInt8(min(255, (pr * 255 + a / 2) / a))
                g = UInt8(min(255, (pg * 255 + a / 2) / a))
                b = UInt8(min(255, (pb * 255 + a / 2) / a))
            }
            dib.append(contentsOf: [b, g, r, UInt8(a)])
        }
    }
    dib.append(contentsOf: andMask)
    return dib
}

let sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
var entries: [(size: Int, payload: Data)] = []

if let dir = previewDir {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
}

for size in sizes {
    let bitmap = renderBitmap(pixels: size)
    let png = bitmap.representation(using: .png, properties: [:])!
    if let dir = previewDir, [16, 32, 48, 256].contains(size) {
        try png.write(to: dir.appendingPathComponent("icon-\(size).png"))
    }
    // Use standard 32-bit BGRA DIB for <= 64px (full NSIS & Win32 compatibility) and PNG for 128/256px.
    let payload = size >= 128 ? png : encodeDib(bitmap: bitmap)
    entries.append((size: size, payload: payload))
}

var ico = Data()
appendUInt16(&ico, 0) // idReserved
appendUInt16(&ico, 1) // idType = ICO
appendUInt16(&ico, UInt16(entries.count)) // idCount

var offset = UInt32(6 + entries.count * 16)
for entry in entries {
    ico.append(entry.size >= 256 ? 0 : UInt8(entry.size))
    ico.append(entry.size >= 256 ? 0 : UInt8(entry.size))
    ico.append(0) // bColorCount
    ico.append(0) // bReserved
    appendUInt16(&ico, 1) // wPlanes
    appendUInt16(&ico, 32) // wBitCount
    appendUInt32(&ico, UInt32(entry.payload.count))
    appendUInt32(&ico, offset)
    offset += UInt32(entry.payload.count)
}
for entry in entries {
    ico.append(entry.payload)
}

try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try ico.write(to: outputURL)
print("Generated \(outputURL.path) (\(ico.count) bytes, \(entries.count) sizes: \(sizes))")
