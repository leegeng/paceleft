// Makes mac/Resources/AppIcon.icns from the brand art, in the macOS icon shape: an 824-point
// rounded square on a 1024-point canvas, with a soft shadow. Run it from the repository root,
// only when the art changes:
//
//   swift mac/PaceLeftCollector/scripts/make-icon.swift
import AppKit
import SwiftUI

let source = "docs/brand/PaceLeft_App_Icon.png"
let output = "mac/Resources/AppIcon.icns"

guard let art = NSImage(contentsOfFile: source)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("can't read \(source)")
}
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        // Without 16 and 32 pixel images macOS scales a larger one down. With them, macOS 27 doesn't
        // recognize the shape at those sizes and puts the icon on a gray plate.
        if pixels < 64 { continue }
        let unit = CGFloat(pixels) / 1024
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        let square = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        let shape = RoundedRectangle(cornerRadius: 185.4 * unit, style: .continuous).path(in: square).cgPath
        // The shadow follows the clipped art as one layer.
        context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 20 * unit,
                          color: CGColor(gray: 0, alpha: 0.3))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.addPath(shape)
        context.clip()
        context.draw(art, in: square)
        context.endTransparencyLayer()
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}

let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                               arguments: ["-c", "icns", iconset.path, "-o", output])
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(output)")
