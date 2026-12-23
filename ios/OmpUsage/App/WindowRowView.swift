import Feed
import SwiftUI

struct WindowRowView: View {
    let window: FeedWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label)
                    .font(.body.weight(.medium))
                Spacer()
                if window.used != nil {
                    Text(FeedFormat.percent(window.used))
                        .font(.body.weight(.semibold).monospacedDigit())
                        .foregroundStyle(window.accent)
                }
            }
            if window.used != nil {
                ProgressView(value: FeedFormat.fraction(window.used))
                    .tint(window.accent)
                Label(window.state.title, systemImage: window.state.symbol)
                    .font(.footnote)
                    .foregroundStyle(window.accent)
            } else {
                Text("No limit reported")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let dry = window.dryAt {
                Text("Runs dry \(dry, style: .relative)")
                    .font(.footnote)
                    .foregroundStyle(FeedPalette.out)
            } else if let reset = window.resetMs {
                Text("Resets \(Date(feedMs: reset), style: .relative)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
