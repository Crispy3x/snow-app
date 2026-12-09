#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// A plain page of text, such as the privacy policy.
struct LegalView: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HeroHeader(label: "Ridgeline Ops", title: title, compact: true)
                Card {
                    Text(text).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 110)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackdrop())
    }
}
#endif
