import Feed
import SwiftUI

enum Palette {
    static let ground = Color(red: 0x19 / 255, green: 0x1D / 255, blue: 0x23 / 255)
    static let ink = Color(red: 0xF0 / 255, green: 0xF4 / 255, blue: 0xFA / 255)
    static let quiet = Color(red: 0x9A / 255, green: 0xA5 / 255, blue: 0xB4 / 255)
    static let fill = Color(red: 0xB7 / 255, green: 0xC1 / 255, blue: 0xCE / 255)
    static let line = ink.opacity(0.12)
}

private enum Column {
    static let logo: CGFloat = 16
    static let name: CGFloat = 66
    static let used: CGFloat = 38
    static let reset: CGFloat = 72
    static let spacing: CGFloat = 10
}

struct UsageView: View {
    let store: UsageStore

    var body: some View {
        let snapshot = store.snapshot
        VStack(alignment: .leading, spacing: 18) {
            if let notice = snapshot.notice {
                NoticeView(notice: notice)
            }
            if !snapshot.subscriptions.isEmpty {
                CaptionView()
                    .padding(.bottom, -8)
            }
            ForEach(snapshot.subscriptions) { subscription in
                SubscriptionView(subscription: subscription, now: snapshot.now)
            }
            if snapshot.subscriptions.isEmpty, snapshot.notice == nil {
                Text("No provider reports a limit")
                    .foregroundStyle(Palette.quiet)
            }
            if let spend = snapshot.spend {
                SpendView(spend: spend)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(Palette.ink)
        .padding(16)
        .frame(width: 380, alignment: .leading)
        .background(Palette.ground, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line)
        }
        .fixedSize()
    }
}

private struct NoticeView: View {
    let notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(FeedPalette.hot)
                .frame(width: Column.logo)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.quiet)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CaptionView: View {
    var body: some View {
        HStack(spacing: Column.spacing) {
            Color.clear.frame(width: Column.name, height: 1)
            HStack(spacing: 5) {
                Rectangle().fill(Palette.ink).frame(width: 2, height: 9)
                Text("Time passed")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("Used").frame(width: Column.used, alignment: .trailing)
            Text("Resets").frame(width: Column.reset, alignment: .trailing)
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.quiet)
        .padding(.leading, Column.logo + 8)
        .accessibilityHidden(true)
    }
}

private struct SubscriptionView: View {
    let subscription: Subscription
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                LogoView(provider: subscription.provider)
                Text(subscription.title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(status.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(status.color)
            }
            .accessibilityElement(children: .combine)
            ForEach(subscription.limits) { limit in
                LimitView(limit: limit, now: now)
                    .opacity(subscription.isBlocked && !limit.isFull ? 0.6 : 1)
            }
        }
    }

    private var status: (text: String, color: Color) {
        switch subscription.availability {
        case .open(let left):
            ("\(left)% left", Palette.ink)
        case .runsOut(let date):
            ("Out in \(TimeText.span(from: now, to: date))", FeedPalette.hot)
        case .blocked(let until?):
            ("Back \(TimeText.moment(until, now: now))", FeedPalette.out)
        case .blocked(nil):
            ("Used up", FeedPalette.out)
        case .unknown:
            ("No reading yet", Palette.quiet)
        }
    }
}

private struct LimitView: View {
    let limit: Limit
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Column.spacing) {
                Text(limit.name)
                    .foregroundStyle(Palette.quiet)
                    .lineLimit(1)
                    .frame(width: Column.name, alignment: .leading)
                MeterView(used: limit.used, elapsed: limit.elapsed, color: color)
                Text(FeedFormat.percent(limit.used))
                    .foregroundStyle(limit.isFull || limit.runsOutAt != nil ? color : Palette.ink)
                    .frame(width: Column.used, alignment: .trailing)
                Text(limit.resetAt.map { TimeText.moment($0, now: now) } ?? "")
                    .foregroundStyle(Palette.quiet)
                    .frame(width: Column.reset, alignment: .trailing)
            }
            if let runsOutAt = limit.runsOutAt, let resetAt = limit.resetAt {
                Text("Out \(TimeText.moment(runsOutAt, now: now)), \(TimeText.span(from: runsOutAt, to: resetAt)) before reset")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.quiet)
                    .padding(.leading, Column.name + Column.spacing)
            }
        }
        .padding(.leading, Column.logo + 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var color: Color {
        if limit.isFull {
            return FeedPalette.out
        }
        return limit.runsOutAt == nil ? Palette.fill : FeedPalette.hot
    }

    private var spoken: String {
        let used = limit.used == nil ? "no reading yet" : "\(FeedFormat.percent(limit.used)) used"
        let elapsed = limit.elapsed.map { "\(FeedFormat.percent($0 * 100)) of the window has passed" }
        let runsOut = limit.runsOutAt.map { "runs out \(TimeText.moment($0, now: now))" }
        let resets = limit.resetAt.map { "resets \(TimeText.moment($0, now: now))" }
        return [limit.name, used, elapsed, runsOut, resets].compactMap(\.self).joined(separator: ", ")
    }
}

private struct MeterView: View {
    let used: Double?
    let elapsed: Double?
    let color: Color

    var body: some View {
        Canvas { context, size in
            let track = CGRect(x: 0, y: size.height / 2 - 3, width: size.width, height: 6)
            context.fill(Path(roundedRect: track, cornerRadius: 3), with: .color(Palette.ink.opacity(0.14)))
            let fraction = FeedFormat.fraction(used)
            if fraction > 0 {
                var filled = context
                filled.clip(to: Path(roundedRect: track, cornerRadius: 3))
                filled.fill(Path(CGRect(x: 0, y: track.minY, width: max(size.width * fraction, 2), height: 6)), with: .color(color))
            }
            if let elapsed {
                let x = (size.width - 2) * elapsed
                context.fill(Path(CGRect(x: x - 1.5, y: 0, width: 5, height: size.height)), with: .color(Palette.ground))
                context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(Palette.ink))
            }
        }
        .frame(height: 12)
    }
}

private struct LogoView: View {
    let provider: String

    private static let images: [String: NSImage] = ["openai", "anthropic", "google", "opencode", "zai", "openrouter"]
        .reduce(into: [:]) { images, name in
            images[name] = Bundle.main.image(forResource: name)
        }

    var body: some View {
        if let image = Self.images[file] {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: Column.logo, height: Column.logo)
                .accessibilityHidden(true)
        }
    }

    private var file: String {
        switch provider {
        case "openai-codex", "codex", "openai": "openai"
        case "google-antigravity", "antigravity-cli": "google"
        case "opencode-go": "opencode"
        default: provider
        }
    }
}

private struct SpendView: View {
    let spend: FeedUsageTotal

    var body: some View {
        VStack(spacing: 12) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 14) {
                Text("Last 24 hours")
                    .foregroundStyle(Palette.quiet)
                Spacer()
                Text("\(FeedFormat.tokens(spend.tokens)) tokens")
                Text(FeedFormat.dollars(spend.estimatedUsd))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
