import SwiftUI

/// The direct client has no boot observation channel. A failed connection alone
/// cannot establish whether the peer is rebooting.
struct ConnectionRecovery: View {
    let node: Node
    let started: Date
    let nextRetry: Date?
    let phase: String
    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            NodeIcon(node: node, side: 72)
            Text("Waiting for \(node.displayName)").font(.title2.weight(.semibold))
                .lineLimit(2).multilineTextAlignment(.center)
            Text("The connection was interrupted. If this computer is restarting, keep this window open while screen sharing returns.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 400)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                HStack {
                    ProgressView().controlSize(.small)
                    if let nextRetry, nextRetry > tick.date {
                        Text("Retrying in \(Int(ceil(nextRetry.timeIntervalSince(tick.date)))) seconds")
                    } else { Text(phase) }
                    Text("•")
                    Text(started, style: .timer)
                }.monospacedDigit().font(.callout)
            }
            HStack {
                Button("Stop Waiting", action: cancel)
                Button("Retry Now", action: retry).buttonStyle(.borderedProminent)
            }
            Spacer()
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SignInLayout: ViewModifier {
    func body(content: Content) -> some View {
        ScrollView {
            content.frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
    }
}
