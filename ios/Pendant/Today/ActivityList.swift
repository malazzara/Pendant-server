import SwiftUI

/// Under the ring: jobs still running, results you haven't read, and a way to the full list
/// when the day has more in it than the ring can show clearly.
struct ActivityList: View {
    let model: TodayModel
    let inNext12Hours: Int
    let refresh: () async -> Void
    @Environment(AppModel.self) private var app

    /// About as many beads as the ring holds before they crowd.
    private static let ringHolds = 8

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let error = model.error {
                    ErrorBanner(message: error) { Task { await refresh() } }.padding(.bottom, 8)
                }
                if inNext12Hours > Self.ringHolds {
                    row("\(inNext12Hours) things in the next 12 hours", dot: .pLink, action: "List") { app.sheet = .dayList }
                }
                ForEach(Array(model.jobs.enumerated()), id: \.offset) { _, title in
                    ActivityRow(title: title, dot: .pAmber, trailing: "Working", isLink: false)
                }
                ForEach(model.unread) { item in
                    row(item.shortTitle, dot: item.isBriefing ? .pTeal : .pGreen, action: "Read") { app.sheet = .result(item) }
                }
                if !model.earlier.isEmpty {
                    row("Earlier results", dot: .pTick, action: "\(model.earlier.count)") { app.sheet = .earlierResults }
                }
            }
            .padding(.horizontal, 24)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.always)
        .refreshable { await refresh() }
    }

    private func row(_ title: String, dot: Color, action: String, open: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            open()
        } label: {
            ActivityRow(title: title, dot: dot, trailing: action, isLink: true)
        }
        .buttonStyle(.plain)
    }
}

private struct ActivityRow: View {
    let title: String
    let dot: Color
    let trailing: String
    let isLink: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(dot).frame(width: 10, height: 10)
            Text(title).foregroundStyle(Color.pText).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            Spacer(minLength: 8)
            Text(trailing).font(.subheadline).foregroundStyle(isLink ? Color.pLink : Color.pTertiary).fixedSize()
        }
        .frame(minHeight: 50)
        .overlay(alignment: .top) { Color.pHairline.frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension InboxItem {
    /// The server writes "Done: Compare suppliers"; the dot already says it's done.
    var shortTitle: String {
        title.hasPrefix("Done: ") ? String(title.dropFirst(6)) : title
    }
}
