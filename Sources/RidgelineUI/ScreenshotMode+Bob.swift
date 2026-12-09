#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The Bob chat's pictures (AssistantView.swift). `-uiShot assistant` shows a conversation with a job and an invoice
/// card; `-uiBob empty` a new chat, `-uiBob typing` Bob typing his answer, `-uiBob listening` the message bar listening.
extension ScreenshotMode {
    static var bobVariant: String? {
        #if DEBUG
        guard shot == "assistant" else { return nil }
        let v = UserDefaults.standard.string(forKey: "uiBob")
        return (v?.isEmpty ?? true) ? nil : v
        #else
        return nil
        #endif
    }

    @MainActor static func addBobSamples(_ model: AppModel) {
        model.screenshotAssistantReady = true
        model.assistantUsedPercent = 0
        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        switch bobVariant {
        case "empty":
            model.assistantLines = []
        case "typing", "listening":
            model.assistantLines = [
                AssistantLine(kind: .user, text: "What's on for today?", date: ago(3)),
                AssistantLine(kind: .assistant, text: "You have 4 jobs today. Lakeside Clinic is done. Next is Oak Ridge HOA at 8:15 AM, then Pat Miller at 9:00 and Sam's Auto at 10:30.", date: ago(2.8)),
                AssistantLine(kind: .user, text: "Is it going to snow tonight?", date: ago(0.2)),
            ]
            if bobVariant == "listening" { model.assistantLines.append(AssistantLine(kind: .assistant, text: "Yes, 3 to 5 inches after midnight. 9 of your 12 sites will be over their trigger by morning.", date: ago(0.1))) }
        default:
            model.assistantLines = [
                AssistantLine(kind: .user, text: "What's on for today?", date: ago(52)),
                AssistantLine(kind: .assistant, text: "You have 4 jobs today. Lakeside Clinic is done.", date: ago(51.8)),
                AssistantLine(kind: .assistant, text: "Next is Oak Ridge HOA at 8:15 AM, then Pat Miller at 9:00 and Sam's Auto at 10:30.", date: ago(51.7)),
                AssistantLine(kind: .user, text: "Add a plow job for Pat Miller tomorrow at 6", date: ago(4)),
                AssistantLine(kind: .user, text: "And invoice her for today's driveway push", date: ago(3.8)),
                AssistantLine(kind: .assistant, text: "Done. The job is on tomorrow's schedule and the invoice is a draft. Want me to email it?",
                              actions: ["Created job \"Plow driveway\" for Pat Miller, tomorrow at 6:00 AM",
                                        "Created invoice INV-0004 for Pat Miller, $45.00"], date: ago(3.6)),
            ]
        }
    }
}
#endif
