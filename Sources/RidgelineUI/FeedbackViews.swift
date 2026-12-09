#if canImport(SwiftUI)
import SwiftUI
import PhotosUI
import RidgelineCore

// Feedback screens: the form (write, review exactly what will be sent, thank you), the "How's it going?" card and the
// "Having trouble?" banner on the main screen, the Settings card, and the small hooks that notice trouble. Rules and
// wording are in RidgelineCore/Feedback.swift; storage and sending in FeedbackCenter.swift.

// MARK: - The form

struct FeedbackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: FeedbackSheetRequest

    private enum Step { case write, review, done }
    @State private var step: Step = .write
    @State private var kind: FeedbackKind = .idea
    @State private var message = ""
    @State private var contactOK = false
    @State private var email = ""
    @State private var screenshot: Data?
    @State private var pickerItem: PhotosPickerItem?
    @State private var problem: String?
    @State private var pending: FeedbackSubmission?
    @State private var sending = false
    @State private var outcome: FeedbackSendOutcome?
    @State private var loaded = false
    #if canImport(Speech) && os(iOS)
    @State private var speech = SpeechInput()
    #endif

    private var context: FeedbackContext { FeedbackCenter.context(model: model, screen: request.screen, source: request.source) }

    var body: some View {
        VStack(spacing: 0) {
            // On the review step the left button goes back a step and Close moves to the right.
            SheetHeader(title: title, closeIcon: step == .review ? "chevron.left" : "xmark", closeLabel: step == .review ? "Back" : "Close",
                        onClose: { if step == .review { step = .write } else { dismiss() } }) {
                if step == .review { RoundIconButton(icon: "xmark", label: "Close") { dismiss() } }
            }
            AppPage(clearTabBar: false) {
                switch step {
                case .write: writeStep
                case .review: reviewStep
                case .done: doneStep
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PageBackdrop())
        .onAppear {
            guard !loaded else { return }
            loaded = true
            kind = request.kind
            email = FeedbackCenter.accountEmail(model.data)
            if ScreenshotMode.shot == "feedback" {
                message = "A dark map for night plowing would be great. The bright map is hard to look at at 4 AM."
            }
        }
        .onChange(of: pickerItem) {
            guard let item = pickerItem else { return }
            Task {
                if let raw = try? await item.loadTransferable(type: Data.self), let jpeg = feedbackScreenshotJPEG(from: raw) {
                    screenshot = jpeg
                    problem = nil
                } else {
                    problem = "That picture could not be used. Try a different one."
                }
                pickerItem = nil
            }
        }
        #if canImport(Speech) && os(iOS)
        .onChange(of: speech.transcript) { _, new in if speech.isListening { message = new } }
        .onDisappear { speech.stop() }
        #endif
    }

    private var title: String {
        switch step {
        case .write: return request.kind == .problem && request.source != .usagePrompt ? "Report a problem" : "Send feedback"
        case .review: return "Check before sending"
        case .done: return "Thank you"
        }
    }

    // MARK: write

    @ViewBuilder private var writeStep: some View {
        if request.source == .troublePrompt {
            Text("Sorry about that. Tell us what you were trying to do and what happened, and we will look into it.")
                .font(.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
        }
        CardGroup(title: "What is it about?") {
            let tint = Theme.accent(model.data.profile.accentColor)
            ForEach(FeedbackKind.allCases, id: \.self) { k in
                let on = k == kind
                Button { kind = k } label: {
                    HStack(spacing: 12) {
                        Image(systemName: kindIcon(k)).font(.system(size: 18, weight: .semibold)).foregroundStyle(on ? tint : .secondary)
                            .frame(width: 28).accessibilityHidden(true)
                        Text(k.title).font(.title3.weight(.medium)).foregroundStyle(on ? tint : Color.primary)
                        Spacer(minLength: 0)
                        if on { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(tint).accessibilityHidden(true) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(on ? tint.opacity(0.16) : Look.field, in: Capsule())
                    .overlay(Capsule().stroke(on ? tint : Look.fieldStroke, lineWidth: on ? 2 : 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        CardGroup(title: "Your message") {
            TextField(kind.placeholder, text: $message, axis: .vertical)
                .font(.title3).lineLimit(4...10)
                .padding(.horizontal, 18).padding(.vertical, 14)
                .background(Look.field, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Look.fieldStroke, lineWidth: 1))
                .accessibilityLabel("Your message")
            HStack {
                #if canImport(Speech) && os(iOS)
                Button { Task { await speech.toggle() } } label: {
                    Label(speech.isListening ? "Stop" : "Speak", systemImage: speech.isListening ? "stop.fill" : "mic.fill")
                        .font(.callout.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10).background(Look.pill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speech.isListening ? "Stop listening" : "Speak your message")
                #endif
                Spacer()
                Text("\(message.count)/\(FeedbackSubmission.maxMessageLength)").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityLabel("\(message.count) of \(FeedbackSubmission.maxMessageLength) characters")
            }
            #if canImport(Speech) && os(iOS)
            if let p = speech.problem { ProblemText(message: p, tone: .storm) }
            #endif
        }
        CardGroup(title: "Screenshot", footer: "Optional. Only a picture you choose here is attached; the app never takes one by itself.") {
            if let screenshot, let image = feedbackImage(screenshot) {
                HStack(spacing: 14) {
                    image.resizable().scaledToFit().frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Attached screenshot")
                    Spacer()
                    Button(role: .destructive) { self.screenshot = nil } label: { Label("Remove", systemImage: "trash") }
                        .buttonStyle(.bordered)
                }
            } else {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Attach a screenshot", systemImage: "photo.on.rectangle").font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity).padding(.vertical, 12).background(Look.pill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        CardGroup(footer: contactOK ? "We will only use this address to reply about this message." : "Leave this off to send without any way to reach you.") {
            Toggle("OK to contact me", isOn: $contactOK).font(.title3)
            if contactOK {
                TextField("Email address", text: $email)
                    .font(.title3).autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).textContentType(.emailAddress)
                    #endif
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .background(Look.field, in: Capsule())
                    .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
                    .accessibilityLabel("Your email address")
            }
        }
        if let problem { ProblemText(message: problem).padding(.horizontal, 6) }
        PrimaryActionButton(title: "Review", icon: "eye") { review() }
            .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
    }

    private func kindIcon(_ k: FeedbackKind) -> String {
        switch k {
        case .idea: return "lightbulb"
        case .problem: return "exclamationmark.triangle"
        case .confusing: return "questionmark.circle"
        }
    }

    private func review() {
        #if canImport(Speech) && os(iOS)
        speech.stop()
        #endif
        switch FeedbackSubmission.make(kind: kind, message: message, contactOK: contactOK, email: email, context: context,
                                       screenshotJPEG: screenshot, now: Date()) {
        case .success(let s): pending = s; problem = nil; step = .review
        case .failure(let p): problem = FeedbackSubmission.describe(p)
        }
    }

    // MARK: review

    @ViewBuilder private var reviewStep: some View {
        if let pending {
            Text("This is everything that will be sent to the Ridgeline Ops support team by email. Nothing else from your device is included.")
                .font(.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            CardGroup(title: "What will be sent") {
                ForEach(Array(pending.reviewLines.enumerated()), id: \.offset) { i, line in
                    if i > 0 { RowDivider() }
                    if line.label == "Message" {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.label).foregroundStyle(.secondary)
                            Text(line.value).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        FactRow(label: line.label, value: line.value).accessibilityElement(children: .combine)
                    }
                }
                if let shot = pending.screenshotJPEG, let image = feedbackImage(shot) {
                    image.resizable().scaledToFit().frame(maxHeight: 180).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("The screenshot that will be attached")
                }
            }
            PrimaryActionButton(title: sending ? "Sending..." : "Send", icon: "paperplane") { send(pending) }
                .disabled(sending).opacity(sending ? 0.5 : 1)
            SecondaryActionButton(title: "Edit", icon: "pencil") { step = .write }
        }
    }

    private func send(_ s: FeedbackSubmission) {
        sending = true
        Task {
            outcome = await FeedbackCenter.shared.submit(s)
            sending = false
            step = .done
        }
    }

    // MARK: done

    @ViewBuilder private var doneStep: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 64)).foregroundStyle(Theme.accent(model.data.profile.accentColor))
                .accessibilityHidden(true)
            Text("Thanks for helping make Ridgeline Ops better.").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            Text(doneText).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
        PrimaryActionButton(title: "Done") { dismiss() }
    }

    private var doneText: String {
        switch outcome {
        case .rejected: return "Something about this message could not be sent. Try a shorter message or no screenshot."
        case .retryLater: return "You seem to be offline right now, so it is saved on this device and will be sent automatically when you are back online."
        default: return contactOK ? "Your message is on its way. If we need more details, we will email you." : "Your message is on its way."
        }
    }
}

private func feedbackImage(_ data: Data) -> Image? {
    #if canImport(UIKit)
    return UIImage(data: data).map { Image(uiImage: $0) }
    #elseif canImport(AppKit)
    return NSImage(data: data).map { Image(nsImage: $0) }
    #else
    return nil
    #endif
}

// MARK: - Entry points

/// "Suggest a feature" and "Report a problem" rows. Each opens the form with its own sheet. `toolStyle` draws them like
/// the other Tools rows (round gradient icon, headline and subheadline; ToolsView.swift).
struct FeedbackEntryRows: View {
    let source: FeedbackSource
    let screen: String
    var toolStyle = false
    @State private var request: FeedbackSheetRequest?

    private static let suggest = (icon: "lightbulb.fill", tint: Color.yellow, title: "Suggest a feature", detail: "Tell us what would help your business")
    private static let report = (icon: "exclamationmark.bubble.fill", tint: Color.orange, title: "Report a problem", detail: "Something not working? Let us know")

    var body: some View {
        Button { request = FeedbackSheetRequest(kind: .idea, source: source, screen: screen) } label: { label(Self.suggest) }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Self.suggest.title). \(Self.suggest.detail)")
            .accessibilityAddTraits(.isButton)
        if toolStyle { Divider().overlay(Look.stroke).padding(.leading, 82) } else { RowDivider() }
        Button { request = FeedbackSheetRequest(kind: .problem, source: source, screen: screen) } label: { label(Self.report) }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Self.report.title). \(Self.report.detail)")
            .accessibilityAddTraits(.isButton)
            .sheet(item: $request) { FeedbackSheet(request: $0) }
    }

    @ViewBuilder private func label(_ r: (icon: String, tint: Color, title: String, detail: String)) -> some View {
        if toolStyle {
            HStack(spacing: 14) {
                ToolIcon(icon: r.icon, tint: r.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.title).font(.headline).foregroundStyle(.primary)
                    Text(r.detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .contentShape(Rectangle())
        } else {
            CardLinkRow(icon: r.icon, tint: r.tint, title: r.title, detail: r.detail)
        }
    }
}

/// Settings, Help: the two rows and the switch for automatic prompts.
struct FeedbackSettingsCard: View {
    @State private var center = FeedbackCenter.shared

    var body: some View {
        CardGroup(title: "Help and feedback",
                  footer: "With Feedback prompts on, the app may ask what you think now and then: at most once a week, never while you are on the clock, driving or in a storm. How you use the app stays on this phone; only a message you send leaves it.") {
            FeedbackEntryRows(source: .settings, screen: "Settings")
            RowDivider()
            Toggle("Feedback prompts", isOn: Binding(get: { center.promptsOn }, set: { center.setPromptsOn($0) })).font(.title3)
        }
    }
}

// MARK: - The card and the banner on the main screen

struct FeedbackPromptCard: View {
    @Environment(AppModel.self) private var model
    @State private var center = FeedbackCenter.shared

    var body: some View {
        if let kind = center.card {
            let tint = Theme.accent(model.data.profile.accentColor)
            Group {
                switch kind {
                case .usage: usageCard(tint)
                case .trouble: troubleBanner(tint)
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func usageCard(_ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: "bubble.left.and.text.bubble.right", tint: tint, size: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("How's Ridgeline working for you?").font(.headline)
                    Text("Got an idea for a feature? We read every message.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button { center.acceptCard() } label: {
                    Text("Suggest").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 12).background(tint, in: Capsule())
                }
                .buttonStyle(.plain)
                Button { center.dismissCard() } label: {
                    Text("Not now").font(.headline).foregroundStyle(.primary).frame(maxWidth: .infinity).padding(.vertical, 12).background(Look.pill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Button("Don't ask again") { center.dontAskAgain() }.font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .padding(16)
        .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
        .shadow(color: Look.cardShadow, radius: 8, x: 0, y: 3)
        .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(tint.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
    }

    private func troubleBanner(_ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { center.acceptCard() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "lifepreserver").font(.system(size: 18, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
                        Text("Having trouble? Tell us what happened").font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                Button { center.dismissCard() } label: { Image(systemName: "xmark").foregroundStyle(.secondary).padding(6) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
            Button("Don't ask again") { center.dontAskAgain() }.font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Look.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Look.cardShadow, radius: 8, x: 0, y: 3)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
    }
}

extension View {
    /// On the main screen: counts time in the app, watches for trouble, and shows the feedback card or banner when the
    /// rules allow (FeedbackPromptState). `covered` is true while the main screen has a menu, tour, sheet or cover up.
    func feedbackPrompts(screen: String, covered: Bool) -> some View {
        modifier(FeedbackPromptsModifier(screen: screen, covered: covered))
    }

    /// On a creation sheet: notes when it is closed without anything being added (the count did not go up).
    func feedbackCreationFlow(_ flow: FeedbackCreationFlow, count: Int) -> some View {
        modifier(FeedbackCreationFlowModifier(flow: flow, count: count))
    }
}

private struct FeedbackPromptsModifier: ViewModifier {
    let screen: String
    let covered: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var center = FeedbackCenter.shared
    @State private var seenLines = 0

    private var blockers: FeedbackPromptBlockers {
        FeedbackPromptBlockers(clockedIn: model.data.feedbackPersonIsClockedIn, driveMode: false,
                               stormMode: model.data.activeStormRun != nil,
                               onboarding: model.data.profile.onboardingCompletedAt == nil && model.data.customers.isEmpty,
                               paywall: false, sheetOpen: covered || FeedbackCenter.somethingPresented)
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                FeedbackPromptCard()
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 92)                       // above the floating tab bar
            }
            .sheet(item: $center.sheet) { FeedbackSheet(request: $0) }
            .onAppear {
                seenLines = model.assistantLines.count
                center.screenShown(screen)
                if scenePhase == .active { center.becameActive() }
                if let shot = ScreenshotMode.shot, shot == "feedbackPrompt" { center.showForScreenshot(.usage, screen: screen) }
                if ScreenshotMode.shot == "feedback" { center.sheet = FeedbackSheetRequest(kind: .idea, source: .settings, screen: "Settings") }
            }
            .onChange(of: screen) { _, new in center.screenShown(new) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    center.becameActive()
                    Task { await center.flush() }
                } else {
                    center.becameInactive()
                }
            }
            .onChange(of: covered) { _, isCovered in if isCovered && center.card == .trouble { center.dismissCard() } }
            // The assistant: the same question asked again in other words, or an answer that failed.
            .onChange(of: model.assistantLines.count) { _, count in
                if count < seenLines { seenLines = 0 }                   // a new chat
                for line in model.assistantLines.dropFirst(seenLines) {
                    switch line.kind {
                    case .user: center.record(.assistantQuestion(line.text))
                    case .problem: center.record(.actionFailed(action: "assistant"))
                    default: break
                    }
                }
                seenLines = count
            }
            .onChange(of: model.data.teamSync?.lastError) { _, problem in if problem != nil { center.record(.actionFailed(action: "team sync")) } }
            .onChange(of: model.saveError) { _, problem in if problem != nil { center.record(.actionFailed(action: "save")) } }
            .task(id: scenePhase) {
                guard scenePhase == .active, ScreenshotMode.shot == nil else { return }
                await center.flush()
                while !Task.isCancelled {
                    center.evaluate(blockers: blockers)
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
    }
}

private struct FeedbackCreationFlowModifier: ViewModifier {
    let flow: FeedbackCreationFlow
    let count: Int
    @State private var startCount: Int?

    func body(content: Content) -> some View {
        content
            .onAppear { if startCount == nil { startCount = count } }
            .onDisappear {
                if let start = startCount, count <= start { FeedbackCenter.shared.record(.creationAbandoned(flow)) }
                startCount = nil
            }
    }
}
#endif
