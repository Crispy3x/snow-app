#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Write and send an email blast to a list of clients (Pro and Max). Who can get it, the message with merge fields, a
/// live preview, a test to yourself, then a confirm step. Nothing is sent until you confirm.
struct ClientBlastSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let customerIDs: [UUID]
    let audienceName: String

    @State private var subject: String
    @State private var message: String
    @State private var urgent = false
    @State private var confirming = false
    @State private var sending = false
    @State private var testing = false
    @State private var result: String?
    @FocusState private var bodyFocused: Bool

    init(customerIDs: [UUID], audienceName: String, subject: String = "News from {company}",
         message: String = "Hi {first_name},\n\n\n\nThank you,\n{company}") {
        self.customerIDs = customerIDs
        self.audienceName = audienceName
        _subject = State(initialValue: subject)
        _message = State(initialValue: message)
    }

    private var tint: Color { Theme.accent(model.data.profile.accentColor) }
    private var plan: BlastPlan {
        ClientBlast.plan(data: model.data, customerIDs: customerIDs, subject: subject, body: message, urgent: urgent, now: Date())
    }
    private var problem: String? { ClientBlast.problem(subject: subject, body: message) }

    var body: some View {
        let plan = plan
        let blocked = sending || problem != nil || plan.emails.isEmpty || plan.heldUntil != nil
        VStack(spacing: 0) {
            HStack {
                Text("Email clients").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                audienceCard(plan)
                CardGroup(title: "Message") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Subject").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Subject", text: $subject)
                            .font(.title3)
                            .padding(.horizontal, 18).padding(.vertical, 14)
                            .background(Look.field, in: Capsule())
                            .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Message").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Write your message", text: $message, axis: .vertical)
                            .font(.body).lineLimit(6...14)
                            .focused($bodyFocused)
                            .padding(.horizontal, 18).padding(.vertical, 14)
                            .background(Look.field, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Look.fieldStroke, lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tap to add to the message").font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            ForEach(ClientBlast.mergeFields, id: \.self) { field in
                                Button { message += (message.hasSuffix(" ") || message.hasSuffix("\n") || message.isEmpty ? "" : " ") + field } label: {
                                    Text(field).font(.footnote.weight(.semibold).monospaced()).foregroundStyle(tint)
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .frame(maxWidth: .infinity)
                                        .background(tint.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add \(field.trimmingCharacters(in: CharacterSet(charactersIn: "{}")).replacingOccurrences(of: "_", with: " "))")
                            }
                        }
                    }
                }
                previewCard(plan)
                CardGroup(footer: "Quiet hours are \(hourText(model.data.broadcastSettings.quietHours.startHour)) to \(hourText(model.data.broadcastSettings.quietHours.endHour)), the same as storm messages.") {
                    Toggle("Urgent: send now, even in quiet hours", isOn: $urgent)
                    if let held = plan.heldUntil {
                        Text("It is quiet hours now. Send after \(held.formatted(date: .omitted, time: .shortened)), or turn on urgent.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                SecondaryActionButton(title: testing ? "Sending test..." : "Send me a test", icon: "envelope.open") { sendTest() }
                    .disabled(testing || problem != nil).opacity(testing || problem != nil ? 0.5 : 1)
                PrimaryActionButton(title: sending ? "Sending..." : (plan.emails.isEmpty ? "Nobody can get this email" : "Send to \(plan.emails.count) client\(plan.emails.count == 1 ? "" : "s")"),
                                    icon: "paperplane") { confirming = true }
                    .disabled(blocked).opacity(blocked ? 0.4 : 1)
                if let problem, !sending { Text(problem).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6) }
                if let result { Text(result).font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6) }
                BlastHistoryCard(limit: 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Look.sheet.ignoresSafeArea())
        .confirmationDialog("Send this email to \(plan.emails.count) client\(plan.emails.count == 1 ? "" : "s")?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Send \(plan.emails.count) email\(plan.emails.count == 1 ? "" : "s")") { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each client gets their own email with a one-click unsubscribe link. \(plan.skipped.isEmpty ? "" : "\(plan.skipped.count) will not get it.")")
        }
    }

    private func audienceCard(_ plan: BlastPlan) -> some View {
        CardGroup(title: "Who gets it", footer: "Only clients who agreed to email and have not asked to stop. Each email goes to one client, never a group, and ends with a one-click unsubscribe link.") {
            HStack(spacing: 12) {
                IconTile(icon: "person.2.fill", tint: tint, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(audienceName).font(.headline)
                    Text(plan.summary).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                countTile("\(plan.emails.count)", "will get it", .green)
                countTile("\(plan.skipped.count)", "skipped", plan.skipped.isEmpty ? .gray : .orange)
            }
            ForEach(BlastSkipReason.allCases.filter { plan.skippedCount($0) > 0 }, id: \.self) { reason in
                let names = plan.skipped.filter { $0.reason == reason }.map(\.name)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(names.count) \(reason.text)").font(.subheadline.weight(.semibold))
                    Text(names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " and \(names.count - 4) more" : ""))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func countTile(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(color)
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func previewCard(_ plan: BlastPlan) -> some View {
        let p = ClientBlast.preview(data: model.data, customerIDs: plan.emails.map(\.customerID) + customerIDs, subject: subject, body: message)
        let to = model.data.customers.first { $0.id == plan.emails.first?.customerID }?.name
        return CardGroup(title: "Preview", footer: to.map { "As \($0) will see it." }) {
            VStack(alignment: .leading, spacing: 10) {
                Text(p.subject.isEmpty ? "No subject" : p.subject).font(.headline)
                RowDivider()
                Text(p.body.isEmpty ? " " : p.body).font(.callout)
                Text("--\nYou get these emails because you agreed to hear from \(ClientBlast.companyName(model.data)).\nUnsubscribe with one click")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func hourText(_ h: Int) -> String {
        var c = DateComponents(); c.hour = h
        return (Calendar.current.date(from: c) ?? Date()).formatted(.dateTime.hour())
    }

    private func sendTest() {
        testing = true
        Task {
            result = await model.sendBlastTest(customerIDs: customerIDs, subject: subject, body: message)
            testing = false
        }
    }

    private func send() {
        sending = true
        Task {
            result = await model.sendClientBlast(customerIDs: customerIDs, subject: subject, body: message, urgent: urgent)
            sending = false
        }
    }
}

/// Blasts sent before, newest first: when, how many clients, and what it said.
struct BlastHistoryCard: View {
    @Environment(AppModel.self) private var model
    var limit = 5
    var body: some View {
        let history = Array(model.data.clientBlasts.history.prefix(limit))
        if !history.isEmpty {
            CardGroup(title: "Sent before") {
                ForEach(Array(history.enumerated()), id: \.element.id) { i, record in
                    if i > 0 { RowDivider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Email", systemImage: "envelope.fill").font(.caption.weight(.semibold)).foregroundStyle(.indigo)
                            Spacer()
                            Text(record.sentAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(record.subject).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(record.message).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        Text("Sent to \(record.sentCount) of \(record.audienceCount) client\(record.audienceCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Shown on Solo instead of the email sheet: what blasts are and the plans that have them.
struct BlastUpgradeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Email clients").font(.title3.weight(.medium))
                    Spacer()
                    CircleButton(icon: "xmark", label: "Close") { dismiss() }
                }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
                AppPage(clearTabBar: false) {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            IconTile(icon: "envelope.badge.fill", tint: .indigo, size: 54)
                            Text("Email blasts are part of Pro and Max").font(.title2.bold())
                            Text("Email every client, a filtered list or the ones you pick, with their name and address filled in. Only clients who agreed to email get it, and each one can unsubscribe with one tap.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if model.data.isOwnerSession {
                        NavigationLink { SubscriptionView().environment(\.embeddedInStack, true).circleBack() } label: {
                            Text("See plans").font(.title3.weight(.semibold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 16)
                                .background(Theme.accent(model.data.profile.accentColor), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Ask the business owner to move to Pro or Max.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .background(Look.sheet.ignoresSafeArea())
            .hideNavBar()
        }
    }
}
extension ScreenshotMode {
    /// Emails and consent on the sample clients, the way a real list looks: most agreed to email, one only to texts,
    /// one asked to stop, one has no email yet. And one blast already sent.
    static func addBlastSamples(_ d: inout AppData) {
        let now = Date()
        // A new client with no contract yet, so the No contract filter has someone in it.
        let newClient = Customer(name: "Jordan Blake")
        d.customers.append(newClient)
        d.sites.append(Site(customerID: newClient.id, address: "31 Cedar Ln", latitude: AppData.sampleYard.latitude + 0.02,
                            longitude: AppData.sampleYard.longitude - 0.01, priority: 3, triggerInches: 2))
        for (i, idx) in d.customers.indices.filter({ !d.customers[$0].isLead }).enumerated() {
            let first = d.customers[idx].name.split(separator: " ").first.map { $0.lowercased().filter(\.isLetter) } ?? "client"
            d.customers[idx].phone = "612-555-01\(String(format: "%02d", 10 + i))"
            switch i % 6 {
            case 4: d.customers[idx].smsConsent = true; d.customers[idx].email = "\(first)@example.com"
            case 5: d.customers[idx].emailConsent = true; d.customers[idx].email = "\(first)@example.com"; d.customers[idx].optedOutAt = now.addingTimeInterval(-20 * 86_400)
            case 3: d.customers[idx].emailConsent = true; d.customers[idx].smsConsent = true
            default:
                d.customers[idx].emailConsent = true; d.customers[idx].smsConsent = i % 2 == 0
                d.customers[idx].email = "\(first)@example.com"
            }
            if d.customers[idx].emailConsent || d.customers[idx].smsConsent {
                d.customers[idx].consentRecordedAt = now.addingTimeInterval(-60 * 86_400)
                d.customers[idx].consentSource = "Ticked when the quote was accepted"
            }
        }
        d.recordBlast(BlastRecord(sentAt: now.addingTimeInterval(-9 * 86_400), audienceCount: d.customers.count, sentCount: max(1, d.customers.count - 2),
                                  subject: "Winter is coming: book your plow route",
                                  message: "Hi {first_name}, our winter route is filling up. Reply to keep your spot for {address}."))
    }

    @MainActor @ViewBuilder static func blastSheet(_ model: AppModel) -> some View {
        ClientBlastSheet(customerIDs: ClientBlast.audience(data: model.data, now: Date()), audienceName: "All clients",
                         subject: "Spring cleanup spots are open",
                         message: "Hi {first_name},\n\nWe are booking spring cleanups now. Reply to this email to save a spot for {address} in April.\n\nThank you,\n{company}")
    }
}
#endif
