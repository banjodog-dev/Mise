#!/usr/bin/env swift
//
// ImportAppIcon.swift
//
// Takes a source image (PNG, JPG, HEIC, anything NSImage can read), normalises
// it for Xcode's App Icon requirements, and writes the result to:
//
//     Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
// Normalisation:
//   • Resized to exactly 1024×1024 (aspect-fill crop — assumes a square-ish source)
//   • Alpha channel stripped (Apple rejects transparent app icons)
//   • Re-encoded as PNG
//
// Usage:
//     swift Tools/ImportAppIcon.swift ~/Desktop/my-icon.png
//

import AppKit
import CoreGraphics
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("Usage: swift Tools/ImportAppIcon.swift <source-image>\n".utf8))
    exit(2)
}

let sourcePath = (args[1] as NSString).expandingTildeInPath
let sourceURL  = URL(fileURLWithPath: sourcePath)

guard let nsImage = NSImage(contentsOf: sourceURL),
      let sourceCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    FileHandle.standardError.write(Data("✗ Could not read image at \(sourcePath)\n".utf8))
    exit(1)
}

let target: CGFloat = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
// No alpha — premultipliedFirst with .noneSkipFirst gives an opaque RGB buffer.
let bitmapInfo: UInt32 =
    CGImageAlphaInfo.noneSkipLast.rawValue |
    CGBitmapInfo.byteOrder32Big.rawValue

guard let ctx = CGContext(
    data: nil,
    width: Int(target),
    height: Int(target),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: bitmapInfo
) else {
    FileHandle.standardError.write(Data("✗ Failed to create CGContext\n".utf8))
    exit(1)
}

// Aspect-fill: scale the source so the shorter side reaches 1024, crop the rest.
let srcW = CGFloat(sourceCG.width)
let srcH = CGFloat(sourceCG.height)
let scale = max(target / srcW, target / srcH)
let drawW = srcW * scale
let drawH = srcH * scale
let drawRect = CGRect(
    x: (target - drawW) / 2,
    y: (target - drawH) / 2,
    width: drawW,
    height: drawH
)

ctx.interpolationQuality = .high
ctx.draw(sourceCG, in: drawRect)

guard let outputCG = ctx.makeImage() else {
    FileHandle.standardError.write(Data("✗ Failed to materialise output image\n".utf8))
    exit(1)
}

// Resolve output path relative to this script:
//   Tools/ImportAppIcon.swift → Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png
let scriptDir = URL(fileURLWithPath: args[0])
    .deletingLastPathComponent()
    .standardizedFileURL
let outputURL = scriptDir
    .deletingLastPathComponent()
    .appendingPathComponent("Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png")

try? FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

guard let dest = CGImageDestinationCreateWithURL(
    outputURL as CFURL,
    UTType.png.identifier as CFString,
    1,
    nil
) else {
    FileHandle.standardError.write(Data("✗ Failed to create PNG destination\n".utf8))
    exit(1)
}
CGImageDestinationAddImage(dest, outputCG, nil)

guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write(Data("✗ Failed to write PNG\n".utf8))
    exit(1)
}

let bytes = (try? Data(contentsOf: outputURL).count) ?? 0
print("✓ Wrote \(outputURL.path) (\(bytes / 1024) KB, 1024×1024, no alpha)")
