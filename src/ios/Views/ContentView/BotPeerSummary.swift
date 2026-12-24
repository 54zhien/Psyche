import SwiftUI

/// A transcript is presented as a single, non-editable conversation between
/// the two participants, from either Bot's chat or the originating room.
struct BotPeerSummary: View {
    let exchange: BotPeerExchange
    let perspectiveBotID: String
    @ObservedObject private var bots = BotStore.shared
    @State private var showingTranscript = false

    var body: some View {
        let peers = perspectiveBotID == exchange.requesterBotId ? exchange.recipients : [exchange.requesterBotId]
        Button { showingTranscript = true } label: {
            HStack(spacing: 5) {
                Text("\(exchange.messages.count) messages with")
                HStack(spacing: -5) {
                    ForEach(peers.prefix(3), id: \.self) { id in
                        peerPortrait(bots.bot(id: id), size: 23, stacked: peers.count > 1)
                    }
                }
                if peers.count == 1, let peerID = peers.first {
                    Text(verbatim: bots.bot(id: peerID)?.name ?? peerID)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("\(peers.count) bots")
                }
            }
            .font(.footnote)
            .foregroundStyle(PsycheColors.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("peer.summary." + exchange.id)
        .sheet(isPresented: $showingTranscript) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let messages = exchange.messages
                        let groups = BubbleGroups(items: Array(messages.indices)) { messages[$0].senderBotId }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let neighbors = groups.neighbors[index] ?? BubbleNeighbors()
                            bubble(message, neighbors: neighbors)
                                .padding(.top, neighbors.above ? BotBubbleMetrics.joinedSpacing : 14)
                        }
                    }
                    .padding(.horizontal, BotBubbleMetrics.rowMargin)
                    .padding(.bottom, 16)
                }
                .background(PsycheColors.bgCanvas.ignoresSafeArea())
                .navigationTitle("Communication")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showingTranscript = false } label: {
                            PsycheIconView(systemName: "xmark", size: PsycheIconMetrics.action)
                        }
                        .accessibilityLabel(Text("Close"))
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    HStack(spacing: 6) {
                        PsycheIconView(.lock, size: 14)
                        Text("Read only").font(.footnote)
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private func bubble(_ message: BotPeerMessage, neighbors: BubbleNeighbors) -> some View {
        let sender = bots.bot(id: message.senderBotId)
        return VStack(alignment: .leading, spacing: 5) {
            if !neighbors.above {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: sender?.name ?? message.senderBotId).font(.footnote.weight(.semibold))
                    Text(verbatim: HomeMessageFormatting.listTimestamp(message.createdAt))
                        .font(.caption)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            BubbleTextLayout {
                Text(verbatim: message.text)
                    .textSelection(.enabled)
                    .font(.body)
            }
            .padding(.horizontal, BotBubbleMetrics.horizontal)
            .padding(.vertical, BotBubbleMetrics.vertical)
            .frame(minHeight: BotBubbleMetrics.avatarSize)
            .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
        }
        .modifier(BotBubbleColumn(neighbors: neighbors) {
            peerPortrait(sender, size: BotBubbleMetrics.avatarSize)
        })
    }

    private func peerPortrait(_ bot: BotProfile?, size: CGFloat, stacked: Bool = false) -> some View {
        BloubAvatar(name: bot?.name ?? "", size: size, ringWidth: stacked ? 2 : 0, live: false,
                    shape: bot?.flatShape, expression: bot?.flatExpression, hex: bot?.flatColor)
    }
}
