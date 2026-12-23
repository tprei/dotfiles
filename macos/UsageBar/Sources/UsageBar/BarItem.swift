import AppKit

@MainActor
final class BarItem {
    private static let name = "usage"
    private var shown: BarLabel?
    private(set) var frames: [CGRect] = []

    func show(_ label: BarLabel) async {
        if label != shown {
            let arguments = [
                "--set", Self.name,
                "icon=\(label.tone.glyph)", "icon.color=\(label.tone.color)", "label=\(label.text)",
            ]
            guard await SketchyBar.run(arguments) != nil else {
                shown = nil
                return
            }
            shown = label
        }
        await locate()
    }

    func forget() {
        shown = nil
    }

    private func locate() async {
        guard let output = await SketchyBar.run(["--query", Self.name]),
              let item = try? JSONDecoder().decode(QueriedItem.self, from: output),
              let primary = NSScreen.screens.first
        else {
            return
        }
        frames = item.boundingRects.values.map { rect in
            CGRect(
                x: rect.origin[0],
                y: primary.frame.height - rect.origin[1] - rect.size[1],
                width: rect.size[0],
                height: rect.size[1]
            )
        }
    }
}

private struct QueriedItem: Decodable {
    struct Rect: Decodable {
        let origin: [CGFloat]
        let size: [CGFloat]
    }

    let boundingRects: [String: Rect]

    enum CodingKeys: String, CodingKey {
        case boundingRects = "bounding_rects"
    }
}

private enum SketchyBar {
    static func run(_ arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(filePath: "/opt/homebrew/bin/sketchybar")
                process.arguments = arguments
                process.standardOutput = output
                do {
                    try process.run()
                } catch {
                    NSLog("sketchybar did not start: %@", error.localizedDescription)
                    continuation.resume(returning: nil)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? data : nil)
            }
        }
    }
}

private extension BarLabel.Tone {
    var glyph: String {
        self == .problem ? "\u{F0026}" : "\u{F029A}"
    }

    var color: String {
        switch self {
        case .normal: "0xfff0f4fa"
        case .runningOut, .problem: "0xffff9f0a"
        case .blocked: "0xffff453a"
        }
    }
}
