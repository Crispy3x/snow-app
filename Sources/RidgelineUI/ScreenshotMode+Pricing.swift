#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: the pictures of the pricing guide (PricingGuideViews.swift). `pricingGuide` is the guide home,
/// `pricingSnow` the snow prices, `pricingDetail` one price opened from a price field (with Use this price),
/// `pricingLesson` a lesson and `pricingCalculator` the Price a job calculator. The area is Minnesota.
extension ScreenshotMode {
    static let pricingShots: Set<String> = ["pricingGuide", "pricingSnow", "pricingDetail", "pricingLesson", "pricingCalculator"]

    @MainActor @ViewBuilder static func pricingView(_ model: AppModel) -> some View {
        switch shot {
        case "pricingGuide":
            NavigationStack { PricingGuideView().environment(\.embeddedInStack, true).circleBack().pageBackground() }
        case "pricingSnow":
            NavigationStack { PGSectionView(section: .snow).circleBack().pageBackground() }
        case "pricingDetail":
            NavigationStack { PGItemDetailView(itemID: "snow.drive.2car").circleBack().pageBackground() }
                .environment(\.pricingGuideUse, PGUseAction { _, _ in })
        case "pricingLesson":
            NavigationStack { PGLessonView(lessonID: "margin").circleBack().pageBackground() }
        case "pricingCalculator":
            NavigationStack { PGCalculatorView().circleBack().pageBackground() }
        default: EmptyView()
        }
    }
}
#endif
