// Renders the Vitals app icon to Resources/AppIcon.icns.
//
//   swift Scripts/make-icon.swift
//
// The icon is drawn in code so it can be tweaked and regenerated without a design tool.

import AppKit
import SwiftUI

/// A heartbeat trace across a dark tile, coloured with the module tints.
struct IconView: View {
    var body: some View {
        // macOS icons sit on a 1024 canvas with the tile inset to 824.
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.27),
                                              Color(red: 0.05, green: 0.06, blue: 0.10)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay {
                    // Soft light from above.
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .fill(RadialGradient(colors: [.white.opacity(0.16), .clear],
                                             center: .init(x: 0.5, y: 0), startRadius: 0, endRadius: 600))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 4)
                }
                .frame(width: 824, height: 824)

            grid.frame(width: 824, height: 824)
                .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))

            trace
                .stroke(Color(red: 0.2, green: 0.8, blue: 1).opacity(0.45),
                        style: StrokeStyle(lineWidth: 70, lineCap: .round, lineJoin: .round))
                .blur(radius: 40)
                .mask { RoundedRectangle(cornerRadius: 185, style: .continuous).frame(width: 824, height: 824) }
            trace
                .stroke(LinearGradient(colors: [.cyan, .blue, .purple, .pink, .orange],
                                       startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 46, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 1024, height: 1024)
    }

    private var grid: some View {
        Canvas { context, size in
            for step in stride(from: 103.0, to: size.width, by: 103) {
                var path = Path()
                path.move(to: CGPoint(x: step, y: 0)); path.addLine(to: CGPoint(x: step, y: size.height))
                path.move(to: CGPoint(x: 0, y: step)); path.addLine(to: CGPoint(x: size.width, y: step))
                context.stroke(path, with: .color(.white.opacity(0.05)), lineWidth: 3)
            }
        }
    }

    private var trace: Path {
        Path { path in
            let points: [CGPoint] = [
                (205, 560), (360, 560), (410, 500), (455, 560), (500, 560),
                (545, 330), (600, 720), (650, 470), (690, 560), (819, 560),
            ].map { CGPoint(x: $0.0, y: $0.1) }
            path.addLines(points)
        }
    }
}

@MainActor
func render() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let renderer = ImageRenderer(content: IconView().scaleEffect(CGFloat(pixels) / 1024)
                .frame(width: CGFloat(pixels), height: CGFloat(pixels)))
            renderer.scale = 1
            guard let image = renderer.cgImage else { fatalError("Couldn't render the icon") }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
            try data.write(to: iconset.appendingPathComponent(name))
        }
    }

    let resources = root.appendingPathComponent("Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
    try process.run()
    process.waitUntilExit()
    print(process.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
}

try MainActor.assumeIsolated { try render() }
