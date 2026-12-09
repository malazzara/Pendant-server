import SwiftUI

/// Background jobs that are still running, each with a soft moving shimmer.
struct WorkingOnCard: View {
    let jobs: [String]

    var body: some View {
        Card(title: "Working on") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(jobs.enumerated()), id: \.offset) { _, title in
                    HStack(spacing: 10) {
                        ProgressView().tint(Color.pAmber)
                        Text(title).font(.body.weight(.medium)).foregroundStyle(Color.pText)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(Shimmer().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
                }
            }
        }
    }
}

#Preview {
    WorkingOnCard(jobs: ["Research POS systems", "Compare cheese suppliers"])
        .padding().pendantBackground().preferredColorScheme(.dark)
}
