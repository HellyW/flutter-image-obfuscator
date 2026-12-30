// Generates the iOS app icon / launch image PNGs (pixel-grid motif).
// The repository is pushed as a text snapshot, so binary PNGs are not
// stored in git; CI runs this before building, and it can also be run
// locally on a Mac:  swift scripts/generate_ios_icons.swift
import AppKit
import Foundation

func drawIcon(size: Int) -> Data? {
    let side = CGFloat(size)
    let image = NSImage(size: NSSize(width: side, height: side))
    image.lockFocus()
    // Background
    NSColor(red: 0.055, green: 0.455, blue: 0.565, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: side, height: side).fill()
    // 3x3 shuffled pixel grid
    let colors: [NSColor] = [
        .white,
        NSColor(red: 0.404, green: 0.910, blue: 0.976, alpha: 1),
        NSColor(red: 0.086, green: 0.306, blue: 0.388, alpha: 1),
        NSColor(red: 0.086, green: 0.306, blue: 0.388, alpha: 1),
        .white,
        NSColor(red: 0.404, green: 0.910, blue: 0.976, alpha: 1),
        NSColor(red: 0.404, green: 0.910, blue: 0.976, alpha: 1),
        NSColor(red: 0.086, green: 0.306, blue: 0.388, alpha: 1),
        .white,
    ]
    let margin = side * 0.167
    let cell = (side - margin * 2) / 3
    let gap = cell * 0.12
    for row in 0..<3 {
        for col in 0..<3 {
            colors[row * 3 + col].setFill()
            // NSImage origin is bottom-left; flip rows to match design.
            let x = margin + CGFloat(col) * cell + gap / 2
            let y = margin + CGFloat(2 - row) * cell + gap / 2
            NSRect(x: x, y: y, width: cell - gap, height: cell - gap).fill()
        }
    }
    image.unlockFocus()
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
    return bitmap.representation(using: .png, properties: [:])
}

let root = FileManager.default.currentDirectoryPath
let iconDir = "\(root)/ios/Runner/Assets.xcassets/AppIcon.appiconset"
let launchDir = "\(root)/ios/Runner/Assets.xcassets/LaunchImage.imageset"

let icons: [(String, Int)] = [
    ("Icon-App-20x20@1x.png", 20),
    ("Icon-App-20x20@2x.png", 40),
    ("Icon-App-20x20@3x.png", 60),
    ("Icon-App-29x29@1x.png", 29),
    ("Icon-App-29x29@2x.png", 58),
    ("Icon-App-29x29@3x.png", 87),
    ("Icon-App-40x40@1x.png", 40),
    ("Icon-App-40x40@2x.png", 80),
    ("Icon-App-40x40@3x.png", 120),
    ("Icon-App-60x60@2x.png", 120),
    ("Icon-App-60x60@3x.png", 180),
    ("Icon-App-76x76@1x.png", 76),
    ("Icon-App-76x76@2x.png", 152),
    ("Icon-App-83.5x83.5@2x.png", 167),
    ("Icon-App-1024x1024@1x.png", 1024),
]
for (name, size) in icons {
    guard let data = drawIcon(size: size) else {
        FileHandle.standardError.write("failed to draw \(name)\n".data(using: .utf8)!)
        exit(1)
    }
    try data.write(to: URL(fileURLWithPath: "\(iconDir)/\(name)"))
}
for (name, size) in [("LaunchImage.png", 180), ("LaunchImage@2x.png", 360), ("LaunchImage@3x.png", 540)] {
    guard let data = drawIcon(size: size) else { exit(1) }
    try data.write(to: URL(fileURLWithPath: "\(launchDir)/\(name)"))
}
print("generated \(icons.count) app icons + 3 launch images")
