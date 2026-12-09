#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// The pieces of the Bob chat (AssistantView.swift), drawn like a Messages conversation in Ridgeline's look:
// a centred avatar header, blue bubbles on the right, grey ones on the left with tails, and a rounded message bar.

/// Bob's face: a white "B" on a blue gradient circle with a soft highlight. Drawn, so it is sharp at every size.
struct BobAvatar: View {
    var size: CGFloat = 52

    static let top = Color(red: 0.40, green: 0.68, blue: 1.0)
    static let bottom = Color(red: 0.05, green: 0.36, blue: 0.86)

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Self.top, Self.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0)], center: .init(x: 0.3, y: 0.2),
                                         startRadius: 0, endRadius: size * 0.6))
            Text("B")
                .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.18), radius: size * 0.03, y: size * 0.02)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// The top of the chat, like a Messages conversation: close on the left, Bob's avatar and name in the middle, and the
/// new message button and the "…" menu on the right.
struct BobHeader: View {
    let showsActions: Bool
    /// "About 70% of this month's AI left", once the server has said.
    let allowance: String?
    let canStartNew: Bool
    let onClose: () -> Void
    let onNewChat: () -> Void
    let onTurnOff: () -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                RoundIconButton(icon: "xmark", label: "Close", action: onClose)
                Spacer()
                if showsActions {
                    Menu {
                        if let allowance {
                            Section("This month") { Label(allowance, systemImage: "gauge.with.dots.needle.67percent") }
                        }
                        Button("New message", systemImage: "square.and.pencil", action: onNewChat).disabled(!canStartNew)
                        Button("Turn off Bob", systemImage: "power", role: .destructive, action: onTurnOff)
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
                            .frame(width: Look.roundButton, height: Look.roundButton)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .tint(Color.primary)
                    .accessibilityLabel("More")
                    RoundIconButton(icon: "square.and.pencil", label: "New message", action: onNewChat)
                        .disabled(!canStartNew).opacity(canStartNew ? 1 : 0.4)
                }
            }
            VStack(spacing: 4) {
                BobAvatar(size: 50)
                VStack(spacing: 1) {
                    Text(BobChat.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(BobChat.subtitle).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bob, \(BobChat.subtitle)")
            .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
        .background(BobBubble.page)
        .overlay(alignment: .bottom) { Rectangle().fill(Look.stroke).frame(height: 1) }
    }
}

/// "Today 9:38 PM" between groups of messages.
struct BobTimeLine: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.top, 16).padding(.bottom, 4)
    }
}

/// Bob's grey bubble, a shade lighter than the cards so it reads as a message, not a panel.
enum BobBubble {
    static let bob = Color(light: Color(red: 0.914, green: 0.918, blue: 0.929), dark: Color(red: 0.165, green: 0.176, blue: 0.196))
    /// The chat's page: the app's near-black at night, plain white by day, like Messages.
    static let page = Color(light: .white, dark: Color(red: 0.067, green: 0.075, blue: 0.086))
}

/// One bubble with its tail, from the person (right, accent) or from Bob (left, grey, his small avatar beside the
/// last bubble of a run).
struct BobMessageRow: View {
    @Environment(AppModel.self) private var model
    let kind: AssistantLine.Kind
    let text: String
    let placement: BobChat.Placement

    static let avatarSize: CGFloat = 28
    static let avatarColumn: CGFloat = avatarSize + 6

    var body: some View {
        let mine = kind == .user
        HStack(alignment: .bottom, spacing: 6) {
            if mine {
                Spacer(minLength: 56)
            } else {
                Group {
                    if placement.endsGroup { BobAvatar(size: Self.avatarSize) } else { Color.clear }
                }
                .frame(width: Self.avatarSize, height: Self.avatarSize)
            }
            Text(text)
                .font(.body)
                .foregroundStyle(mine ? Color.white : Color.primary)
                .tint(mine ? Color.white : Theme.accentText(model.data.profile.accentColor))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .padding(.leading, mine ? 13 : 13 + BobBubbleShape.tailWidth)
                .padding(.trailing, mine ? 13 + BobBubbleShape.tailWidth : 13)
                .background(
                    BobBubbleShape(tail: placement.endsGroup, mine: mine)
                        .fill(mine ? Theme.accent(model.data.profile.accentColor) : BobBubble.bob)
                )
            if !mine { Spacer(minLength: 40) }
        }
        .padding(.top, placement.startsGroup ? 10 : 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mine ? "You said: \(text)" : "Message from Bob: \(text)")
    }
}

/// A Messages bubble: a rounded body with a small swept tail at the bottom corner when it ends a run. The tail's room is
/// kept on every bubble so a run lines up.
struct BobBubbleShape: Shape {
    var tail: Bool
    var mine: Bool
    static let tailWidth: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let t = Self.tailWidth
        let bx = w - t                              // the body's right edge (drawn for "mine", mirrored for Bob)
        let r = min(18, h / 2)
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: bx - r, y: 0))
        p.addArc(tangent1End: CGPoint(x: bx, y: 0), tangent2End: CGPoint(x: bx, y: h), radius: r)
        if tail {
            let tailTop = max(r, h - 14)
            p.addLine(to: CGPoint(x: bx, y: tailTop))
            p.addCurve(to: CGPoint(x: w, y: h), control1: CGPoint(x: bx, y: h - 4), control2: CGPoint(x: w - 2, y: h))
            p.addCurve(to: CGPoint(x: bx - 8, y: h - 3), control1: CGPoint(x: w - 4, y: h + 0.5), control2: CGPoint(x: bx - 4, y: h - 1))
            p.addCurve(to: CGPoint(x: max(r, bx - 20), y: h), control1: CGPoint(x: bx - 12, y: h - 0.5), control2: CGPoint(x: bx - 16, y: h))
        } else {
            p.addArc(tangent1End: CGPoint(x: bx, y: h), tangent2End: CGPoint(x: 0, y: h), radius: r)
        }
        p.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: 0), radius: r)
        p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: w, y: 0), radius: r)
        p.closeSubpath()
        let place = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        if mine { return p.applying(place) }
        let flip = CGAffineTransform(translationX: w, y: 0).scaledBy(x: -1, y: 1)
        return p.applying(flip.concatenating(place))
    }
}

/// "Bob is typing…": three dots breathing in a grey bubble while the answer is on its way.
struct BobTypingRow: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            BobAvatar(size: BobMessageRow.avatarSize)
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { i in
                        let phase = (sin(time * 5 - Double(i) * 0.9) + 1) / 2
                        Circle().fill(Color.secondary)
                            .frame(width: 8, height: 8)
                            .opacity(0.35 + 0.65 * phase)
                            .scaleEffect(0.85 + 0.2 * phase)
                    }
                }
            }
            .padding(.vertical, 13)
            .padding(.leading, 14 + BobBubbleShape.tailWidth).padding(.trailing, 14)
            .background(BobBubbleShape(tail: true, mine: false).fill(BobBubble.bob))
            Spacer(minLength: 40)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bob is typing")
    }
}

/// A short centred line from the app: something was sent or cancelled, or a problem.
struct BobSystemNote: View {
    let text: String
    let problem: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: problem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(problem ? Look.stormText : Look.good)
            Text(text).foregroundStyle(problem ? Look.stormText : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Look.chipFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: 330)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A change Bob made (a job, a client, an invoice, a payment), as a small card under his bubble.
struct BobChangeCard: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        let kind = BobChat.changeKind(text)
        let tint = Theme.accent(model.data.profile.accentColor)
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: kind.icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Look.good)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Look.stroke, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.title) done: \(text)")
    }
}

/// A short row of things to ask, above the message bar on a new chat. Scrolls sideways when they do not fit.
struct BobSuggestionChips: View {
    @Environment(AppModel.self) private var model
    let items: [String]
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Button { pick(item) } label: {
                        Text(item).font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.accentText(model.data.profile.accentColor))
                            .lineLimit(1)
                            .padding(.horizontal, 14).frame(minHeight: 36)
                            .background(Look.card, in: Capsule())
                            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Asks Bob")
                }
            }
            .padding(.horizontal, 12)
        }
    }
}

/// The message bar: a rounded field ("Message Bob") with the mic inside on the right, which turns into a round blue
/// send arrow once something is typed.
struct BobMessageBar: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: String
    var typing: FocusState<Bool>.Binding
    let micAvailable: Bool
    let sending: Bool
    let onMic: () -> Void
    let onSend: () -> Void

    private var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Message Bob", text: $draft, axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
                .focused(typing)
                .submitLabel(.send)
                .onSubmit(onSend)
                .padding(.vertical, 11)
                .padding(.leading, 16)
                .accessibilityLabel("Message Bob")
            if hasText {
                Button(action: onSend) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Theme.accent(model.data.profile.accentColor).opacity(sending ? 0.45 : 1), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(sending)
                .accessibilityLabel("Send")
                .transition(.scale.combined(with: .opacity))
            } else if micAvailable {
                Button(action: onMic) {
                    Image(systemName: "mic.fill").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Talk to Bob")
                .accessibilityHint("Speak and your words appear in the message box")
            } else {
                Color.clear.frame(width: 12, height: 44)
            }
        }
        .padding(.trailing, 2)
        .background(Look.field, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).stroke(Look.fieldStroke, lineWidth: 1))
        .animation(.spring(duration: 0.25), value: hasText)
    }
}

/// The message bar while listening: a red dot, what has been heard so far, live level bars and a Stop button.
struct BobListeningBar: View {
    let transcript: String
    let levels: [Double]
    let onStop: () -> Void

    static let barCount = 20

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 9, height: 9)
                    Text("Listening").font(.caption.weight(.semibold)).foregroundStyle(Color.red)
                    HStack(alignment: .center, spacing: 2.5) {
                        ForEach(Array(levels.suffix(Self.barCount).enumerated()), id: \.offset) { _, level in
                            Capsule().fill(Color.red.opacity(0.85))
                                .frame(width: 3, height: 4 + 18 * CGFloat(min(max(level, 0), 1)))
                        }
                    }
                    .frame(height: 22)
                    .animation(.easeOut(duration: 0.12), value: levels)
                    .accessibilityHidden(true)
                }
                Text(transcript.isEmpty ? "Say what you need..." : transcript)
                    .font(.body)
                    .foregroundStyle(transcript.isEmpty ? Color.secondary : Color.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onStop) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(.white).frame(width: 14, height: 14)
                    .frame(width: 44, height: 44)
                    .background(Color.red, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop listening")
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
        .background(Look.field, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).stroke(Color.red.opacity(0.55), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(transcript.isEmpty ? "Listening" : "Listening. Heard: \(transcript)")
    }
}
#endif
