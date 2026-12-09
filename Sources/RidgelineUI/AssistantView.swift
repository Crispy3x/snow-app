#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The sparkle button opens this: a text-message chat with Bob, the assistant, which can look things up, schedule jobs,
/// plan the route, add clients and prepare invoices. Anything that reaches a client waits for the person's tap.
/// The bubbles, the header and the message bar are in BobChatViews.swift.
struct AssistantView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var typing: Bool
    #if canImport(Speech) && os(iOS)
    @State private var speech = SpeechInput()
    #endif
    /// The last few microphone levels, newest last, for the bars in the message bar while listening.
    @State private var levels: [Double] = Array(repeating: 0, count: BobListeningBar.barCount)

    var body: some View {
        VStack(spacing: 0) {
            BobHeader(
                showsActions: model.data.assistantConsented,
                allowance: model.assistantUsedPercent.map { AssistantAllowance.leftText(usedPercent: $0) },
                canStartNew: !model.assistantBusy && !model.assistantLines.isEmpty,
                onClose: { dismiss() },
                onNewChat: { model.startNewAssistantChat() },
                onTurnOff: { model.turnOffAssistant() }
            )
            Group {
                if !model.data.assistantConsented { ConsentCard() }
                else if !model.assistantReady { SetupCard() }
                else { chat }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BobBubble.page.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .task { model.keepAssistantChatPrivate(); await model.refreshAssistantStatus() }
    }

    // MARK: the conversation

    private var suggestions: [String] {
        var s = ["What's on today?"]
        if model.data.can(.editClients) { s.append("Add a client") }
        if model.data.can(.editJobs) { s.append("Create a job") }
        if model.data.can(.viewRevenue) { s.append("Which invoices are overdue?") } else { s.append("Plan today's route") }
        return Array(s.prefix(4))
    }

    private struct Row: Identifiable {
        let line: AssistantLine
        let placement: BobChat.Placement
        var id: UUID { line.id }
    }

    private var rows: [Row] {
        let lines = model.assistantLines
        let placements = BobChat.placements(lines.map { (sender: $0.kind.sender, date: $0.date) })
        return zip(lines, placements).map { Row(line: $0.0, placement: $0.1) }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                GeometryReader { geo in
                    ScrollView {
                        VStack(spacing: 0) {
                            if model.assistantLines.isEmpty {
                                BobTimeLine(text: BobChat.timeLine(Date(), now: Date()))
                                BobMessageRow(kind: .assistant, text: BobChat.intro, placement: .init(showsTime: false, startsGroup: true, endsGroup: true))
                            }
                            ForEach(rows) { row in
                                if row.placement.showsTime { BobTimeLine(text: BobChat.timeLine(row.line.date, now: Date())) }
                                LineView(line: row.line, placement: row.placement).id(row.line.id)
                            }
                            if isBusy { BobTypingRow().padding(.top, 10).id("typing") }
                            Color.clear.frame(height: 8).id("bottom")
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: 700)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .bottom)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(.bottom)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: model.assistantLines.count) { _, _ in withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: isBusy) { _, _ in withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: typing) { _, focused in
                    guard focused else { return }
                    Task { try? await Task.sleep(nanoseconds: 350_000_000); withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
            }
            bottomArea
        }
        // On the whole chat, not only the empty first screen: the mic in the message bar must keep working after the first question.
        #if canImport(Speech) && os(iOS)
        .onChange(of: speech.transcript) { _, new in if speech.isListening { draft = new } }
        .onChange(of: speech.level) { _, new in levels = Array((levels + [new]).suffix(BobListeningBar.barCount)) }
        #endif
    }

    private var bottomArea: some View {
        VStack(spacing: 8) {
            if BobChat.showsAllowanceLine(usedPercent: model.assistantUsedPercent), let used = model.assistantUsedPercent {
                // The business's allowance, shared by the owner's devices and the crew's phones. In plain words, never dollars.
                Text(AssistantAllowance.leftText(usedPercent: used))
                    .font(.caption).foregroundStyle(used >= 100 ? Look.bad : Look.stormText)
                    .multilineTextAlignment(.center)
            }
            if let p = speechProblem {
                Text(p).font(.caption).foregroundStyle(Look.stormText).multilineTextAlignment(.center).padding(.horizontal, 20)
            }
            if model.assistantLines.isEmpty && !listening {
                BobSuggestionChips(items: suggestions) { send($0) }
            }
            if listening {
                BobListeningBar(transcript: transcript, levels: shownLevels) { toggleSpeech() }
                    .padding(.horizontal, 12)
            } else {
                BobMessageBar(draft: $draft, typing: $typing, micAvailable: micAvailable, sending: model.assistantBusy,
                              onMic: { toggleSpeech() }, onSend: { send(draft) })
                    .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6).padding(.bottom, 8)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(BobBubble.page.ignoresSafeArea(edges: .bottom))
    }

    // MARK: voice

    private var isBusy: Bool { model.assistantBusy || ScreenshotMode.bobVariant == "typing" }

    private var listening: Bool {
        if ScreenshotMode.bobVariant == "listening" { return true }
        #if canImport(Speech) && os(iOS)
        return speech.isListening
        #else
        return false
        #endif
    }

    private var transcript: String {
        if ScreenshotMode.bobVariant == "listening" { return "Move the Oak Ridge job to tomorrow at 7" }
        #if canImport(Speech) && os(iOS)
        return speech.transcript
        #else
        return ""
        #endif
    }

    private var shownLevels: [Double] {
        if ScreenshotMode.bobVariant == "listening" {
            return [0.15, 0.3, 0.55, 0.8, 0.6, 0.9, 0.7, 0.45, 0.65, 0.85, 0.5, 0.3, 0.55, 0.75, 0.4, 0.2, 0.35, 0.6, 0.3, 0.15]
        }
        return levels
    }

    private var speechProblem: String? {
        #if canImport(Speech) && os(iOS)
        return speech.problem
        #else
        return nil
        #endif
    }

    private var micAvailable: Bool {
        #if canImport(Speech) && os(iOS)
        return true
        #else
        return false
        #endif
    }

    private func toggleSpeech() {
        #if canImport(Speech) && os(iOS)
        typing = false
        Task { await speech.toggle() }
        #endif
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !model.assistantBusy else { return }
        #if canImport(Speech) && os(iOS)
        speech.stop()
        #endif
        draft = ""
        Task { await model.askAssistant(t) }
    }
}

extension AssistantLine.Kind {
    var sender: BobChat.Sender {
        switch self {
        case .user: return .me
        case .assistant: return .bob
        case .note, .problem: return .system
        }
    }
}

/// One line of the chat: a bubble (with Bob's cards under his), or a small centred note.
private struct LineView: View {
    let line: AssistantLine
    let placement: BobChat.Placement

    var body: some View {
        switch line.kind {
        case .user, .assistant:
            VStack(alignment: .leading, spacing: 6) {
                BobMessageRow(kind: line.kind, text: line.text, placement: placement)
                if line.kind == .assistant && (!line.actions.isEmpty || !line.pending.isEmpty) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(line.actions, id: \.self) { BobChangeCard(text: $0) }
                        ForEach(line.pending) { action in
                            if action.isRouteAction {
                                RoutePendingCard(action: action)   // SavedRoutesViews.swift
                                    .padding(14)
                                    .background(Look.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Look.stroke, lineWidth: 1))
                            } else {
                                PendingCard(action: action)
                            }
                        }
                    }
                    .padding(.leading, BobMessageRow.avatarColumn + BobBubbleShape.tailWidth)
                    .padding(.trailing, 24)
                    .padding(.top, 2)
                }
            }
        case .note:
            BobSystemNote(text: line.text, problem: false).padding(.top, 12)
        case .problem:
            BobSystemNote(text: line.text, problem: true).padding(.top, 12)
        }
    }
}

/// Something Bob prepared. It is only done when the person taps Send.
private struct PendingCard: View {
    @Environment(AppModel.self) private var model
    let action: PendingAction
    @State private var working = false

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "paperplane.fill").font(.footnote.weight(.semibold)).foregroundStyle(tint)
                Text("Waiting for you").font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            }
            .accessibilityHidden(true)
            Text(action.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(action.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { working = true; Task { await model.confirmPending(action) } } label: {
                    HStack(spacing: 6) {
                        if working { ProgressView().tint(.white) } else { Image(systemName: "paperplane.fill") }
                        Text(working ? "Sending..." : "Send").fontWeight(.semibold)
                    }
                    .foregroundStyle(.white).padding(.horizontal, 20).frame(minHeight: 44)
                    .background(tint, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(working)
                Button { model.cancelPending(action) } label: {
                    Text("Cancel").fontWeight(.medium).foregroundStyle(.primary).padding(.horizontal, 20).frame(minHeight: 44)
                        .background(Look.pill, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(working)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Look.stroke, lineWidth: 1))
    }
}

/// Asked once, in plain words, before any question leaves the phone.
private struct ConsentCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Spacer(); BobAvatar(size: 72); Spacer() }.padding(.top, 8)
                Text("Before you chat with Bob").font(.title2.bold()).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                Text("Bob is an AI assistant (Anthropic's Claude). To answer, two things need to leave your phone:")
                Label("What you type or say to him", systemImage: "text.bubble")
                Label("Details he looks up to help: job titles and times, client names and addresses, invoice numbers and amounts, team member names", systemImage: "list.bullet.rectangle")
                Text("These are sent to Anthropic, which writes the reply, through your server or the Ridgeline Ops assistant server, which pass them on and keep none of it. Client phone numbers and email addresses are never sent, and the app never sends anything to a client until you tap Send.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("You can turn Bob off at any time from the menu at the top of this screen.").font(.callout).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Agree and continue") { model.grantAssistantConsent() }
                Button { dismiss() } label: { Text("Not now").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct SetupCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                BobAvatar(size: 72)
                Text("Turn on Bob").font(.title3.bold())
                if model.data.can(.manageSettings) {
                    Text("Bob is not available in this version of the app. Update the app from the App Store. If you run your own Ridgeline server, check its address and token in Settings.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Text("Ask the business owner to turn on Bob in Settings.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(24)
            .padding(.top, 40)
        }
    }
}
#endif
