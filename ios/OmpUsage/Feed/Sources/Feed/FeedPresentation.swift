import SwiftUI

public enum FeedPalette {
    public static let out = Color(hex: 0xFF453A)
    public static let hot = Color(hex: 0xFF9F0A)
    public static let opportunity = Color(hex: 0x30D158)
}

public enum FeedProvider {
    public static func name(for provider: String) -> String {
        switch provider {
        case "openai-codex", "codex": "Codex"
        case "openai": "OpenAI"
        case "anthropic": "Claude"
        case "google-antigravity", "antigravity-cli": "Antigravity"
        case "opencode-go": "OpenCode"
        case "zai": "ZAI"
        case "openrouter": "OpenRouter"
        default: words(in: provider)
        }
    }

    public static func tint(for provider: String) -> Color {
        switch provider {
        case "openai-codex", "codex", "openai": .primary
        case "anthropic": Color(hex: 0xD97757)
        case "google-antigravity", "antigravity-cli": Color(hex: 0x3186FF)
        case "opencode-go": Color(hex: 0xAEAEB2)
        case "zai": Color(hex: 0x8E93B8)
        default: Color(hex: 0x8E8E93)
        }
    }

    private static func words(in provider: String) -> String {
        provider
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

public enum FeedFormat {
    public static func percent(_ used: Double?) -> String {
        guard let used else {
            return "—"
        }
        return "\(Int(used.rounded()))%"
    }

    public static func fraction(_ used: Double?) -> Double {
        min(max((used ?? 0) / 100, 0), 1)
    }

    public static func tokens(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName))
    }

    public static func dollars(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}

extension FeedWindowState {
    public var title: String {
        switch self {
        case .exhausted: "Exhausted"
        case .runOut: "Runs out"
        case .gated: "Gated"
        case .hot: "Hot"
        case .near: "Near limit"
        case .onPace: "On pace"
        case .spare: "Spare"
        case .unknown: "Unknown"
        }
    }

    public var symbol: String {
        switch self {
        case .exhausted: "lock.fill"
        case .runOut: "exclamationmark.triangle.fill"
        case .gated: "lock"
        case .hot, .near: "bolt.fill"
        case .onPace: "checkmark"
        case .spare: "leaf.fill"
        case .unknown: "clock"
        }
    }

    public func isOut(used: Double?) -> Bool {
        self == .exhausted || (used ?? 0) >= 99.95
    }
}

extension FeedWindow {
    public var accent: Color {
        if state.isOut(used: used) {
            return FeedPalette.out
        }
        switch signal {
        case .hot: return FeedPalette.hot
        case .opportunity: return FeedPalette.opportunity
        case .normal: return FeedProvider.tint(for: provider)
        }
    }

    public var dryAt: Date? {
        guard let cutoffMs else {
            return nil
        }
        if let resetMs, cutoffMs >= resetMs {
            return nil
        }
        return Date(feedMs: cutoffMs)
    }
}

extension FeedLockEntry {
    public var accent: Color {
        state.isOut(used: used) ? FeedPalette.out : .primary
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
