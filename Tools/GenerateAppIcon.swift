#!/usr/bin/env swift
//
// GenerateAppIcon.swift
//
// Renders the Mise app icon as a 1024×1024 PNG using SwiftUI's ImageRenderer.
// No external dependencies. Run once:
//
//     swift Tools/GenerateAppIcon.swift
//
// Writes to: Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
// Design: warm orange linear gradient, soft top-left highlight, bold white
// serif "M" centered, and a small olive sprig beneath it — the visual
// language of restaurant emblems and fine-dining menus. The serif matches
// the "Recipes" headline typeface used throughout the app.
//

import SwiftUI
import AppKit

// MARK: - Brand colors

extension Color {
    static let miseOrangeTop    = Color(red: 1.00, green: 0.58, blue: 0.28)
    static let miseOrangeBottom = Color(red: 0.82, green: 0.38, blue: 0.09)
}

// MARK: - Leaf shape (almond / eye)

struct Leaf: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let left  = CGPoint(x: rect.minX, y: rect.midY)
        let right = CGPoint(x: rect.maxX, y: rect.midY)
        let topCtl    = CGPoint(x: rect.midX, y: rect.minY)
        let bottomCtl = CGPoint(x: rect.midX, y: rect.maxY)
        path.move(to: left)
        path.addQuadCurve(to: right, control: topCtl)
        path.addQuadCurve(to: left,  control: bottomCtl)
        return path
    }
}

// MARK: - Curved stem (low arc)

struct StemArc: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY),
            control: CGPoint(x: rect.midX, y: rect.minY)
        )
        return path
    }
}

// MARK: - Olive sprig — five leaves fanning up from a curved stem

struct OliveSprig: View {
    /// Each leaf's offset from sprig center, rotation, and size scale.
    private struct LeafConfig {
        let x: CGFloat
        let y: CGFloat
        let angle: Double
        let scale: CGFloat
    }

    private let leaves: [LeafConfig] = [
        // Left outer
        LeafConfig(x: -130, y: -22, angle: -130, scale: 0.90),
        // Left inner
        LeafConfig(x:  -65, y: -34, angle: -108, scale: 1.00),
        // Top center
        LeafConfig(x:    0, y: -42, angle:  -90, scale: 1.10),
        // Right inner
        LeafConfig(x:   65, y: -34, angle:  -72, scale: 1.00),
        // Right outer
        LeafConfig(x:  130, y: -22, angle:  -50, scale: 0.90),
    ]

    private let leafBaseLength: CGFloat = 78
    private let leafBaseWidth:  CGFloat = 26

    var body: some View {
        ZStack {
            // Curved stem under the leaves
            StemArc()
                .stroke(
                    Color.white.opacity(0.78),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )
                .frame(width: 300, height: 28)

            // Leaves, each rotated to fan outward from the stem
            ForEach(0..<leaves.count, id: \.self) { i in
                let cfg = leaves[i]
                Leaf()
                    .fill(Color.white.opacity(0.92))
                    .frame(
                        width:  leafBaseLength * cfg.scale,
                        height: leafBaseWidth  * cfg.scale
                    )
                    .rotationEffect(.degrees(cfg.angle))
                    .offset(x: cfg.x, y: cfg.y)
            }
        }
        .frame(width: 320, height: 110)
    }
}

// MARK: - Icon view

struct AppIconView: View {
    var body: some View {
        ZStack {
            // 1. Warm orange vertical gradient background
            LinearGradient(
                colors: [.miseOrangeTop, .miseOrangeBottom],
                startPoint: .top,
                endPoint: .bottom
            )

            // 2. Soft top-left highlight for depth
            RadialGradient(
                colors: [.white.opacity(0.22), .clear],
                center: UnitPoint(x: 0.28, y: 0.05),
                startRadius: 0,
                endRadius: 720
            )

            // 3. Centered serif "M"
            Text("M")
                .font(.system(size: 680, weight: .bold, design: .serif))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
                .offset(y: -70)  // shift up to make room for the sprig below

            // 4. Olive sprig — emblematic flourish beneath the M
            OliveSprig()
                .offset(y: 340)
        }
        .frame(width: 1024, height: 1024)
    }
}

// MARK: - Render

@MainActor
func renderIcon() {
    let renderer = ImageRenderer(content: AppIconView())
    renderer.scale = 1

    guard let cgImage = renderer.cgImage else {
        FileHandle.standardError.write(Data("✗ ImageRenderer produced no cgImage\n".utf8))
        exit(1)
    }

    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    bitmap.size = NSSize(width: 1024, height: 1024)

    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write(Data("✗ Failed to encode PNG\n".utf8))
        exit(1)
    }

    // Resolve output path relative to this script's location:
    //   Tools/GenerateAppIcon.swift  →  Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png
    let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent()
        .standardizedFileURL
    let outputURL = scriptDir
        .deletingLastPathComponent()
        .appendingPathComponent("Mise/Assets.xcassets/AppIcon.appiconset/AppIcon.png")

    do {
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outputURL)
        print("✓ Wrote \(outputURL.path) (\(pngData.count / 1024) KB)")
    } catch {
        FileHandle.standardError.write(Data("✗ \(error)\n".utf8))
        exit(1)
    }
}

// Entry point — Task wrapper keeps everything on @MainActor and exits cleanly.
Task { @MainActor in
    renderIcon()
    exit(0)
}

RunLoop.main.run()
