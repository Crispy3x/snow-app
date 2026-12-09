#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
import RidgelineCore

/// The invoice as a PDF file that can be shared from the share sheet, built only when someone shares it.
struct InvoiceFile: Transferable {
    let name: String
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { $0.data }
            .suggestedFileName { $0.name }
    }
}

/// One invoice: what it says, who it is for, and the steps that take it from created to paid.
/// Emailing sends the invoice as a PDF with the owner's pay links, and only after a tap on Send.
struct InvoiceDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let number: String
    @State private var message: String?
    @State private var confirming = false
    @State private var working = false
    @State private var confirmingVoid = false
    @State private var showingPart = false
    @State private var partAmount = ""

    private var invoice: Invoice? { model.data.invoices.first { $0.number == number } }

    var body: some View {
        VStack(spacing: 0) {
            // Close, the invoice number and Share, like the paywall's top bar.
            HStack {
                RoundIconButton(icon: "xmark", label: "Close") { dismiss() }
                Spacer()
                Text("Invoice \(number)").font(.headline).foregroundStyle(Look.sectionText).lineLimit(1)
                Spacer()
                if let inv = invoice, !inv.isVoid, let pdf = model.data.invoicePDF(number: inv.number) {
                    ShareLink(item: InvoiceFile(name: pdf.filename, data: pdf.data), preview: SharePreview(pdf.filename)) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
                            .frame(width: Look.roundButton, height: Look.roundButton)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share the PDF")
                } else {
                    Color.clear.frame(width: Look.roundButton, height: Look.roundButton)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
            if let inv = invoice { content(inv) } else { Text("This invoice no longer exists.").foregroundStyle(.secondary).padding(.top, 40); Spacer() }
        }
        .pinnedBottomBar(isPresented: invoice.map { !$0.isVoid && $0.balance.cents > 0 } ?? false) {
            if let inv = invoice { emailBar(inv) }
        }
        .background(PageBackdrop())
    }

    /// The main action pinned at the bottom: email the PDF with the pay links, or why it cannot be emailed yet.
    @ViewBuilder private func emailBar(_ inv: Invoice) -> some View {
        switch model.data.invoiceEmail(number: inv.number) {
        case .ready(let m):
            PrimaryActionButton(title: working ? "Sending..." : "Email invoice as PDF", icon: "paperplane.fill") { confirming = true }
                .disabled(working)
                .alert("Email invoice \(inv.number)?", isPresented: $confirming) {
                    Button("Send") { send(inv.number) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("It goes to \(m.to) as a PDF with your pay links.") }
            Text(model.data.profile.payLink == nil ? "Add your payment link in Settings so it carries Pay online." : "The PDF and message include your pay link.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        case .problem(let why):
            Label(why, systemImage: "info.circle").font(.callout).foregroundStyle(Look.stormText).multilineTextAlignment(.center)
        }
    }

    private func statusTone(_ status: InvoiceStatus) -> ChipTone {
        switch status {
        case .paid: return .good
        case .overdue: return .storm
        case .draft, .sent, .partiallyPaid, .void: return .neutral
        }
    }

    /// Where the invoice stands: made, sent, each payment, then due or paid in full.
    private func steps(_ inv: Invoice, status: InvoiceStatus) -> [TimelineStep] {
        func day(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day()) }
        var out: [TimelineStep] = [TimelineStep(label: day(inv.issueDate), title: "Invoice made", detail: "\(inv.lines.count) line\(inv.lines.count == 1 ? "" : "s")",
                                                icon: "doc.text.fill", emphasis: .tinted)]
        if let sent = inv.sentAt {
            out.append(TimelineStep(label: day(sent), title: "Sent to the client", icon: "paperplane.fill", emphasis: .tinted))
        } else if !inv.isVoid {
            out.append(TimelineStep(label: "Not yet", title: "Send it to the client", detail: "Email the PDF or mark it sent", icon: "paperplane", emphasis: .muted))
        }
        for p in inv.payments.sorted(by: { $0.date < $1.date }) {
            out.append(TimelineStep(label: day(p.date), title: "Paid \(p.amount.formatted)", icon: "dollarsign", emphasis: .tinted))
        }
        if inv.isVoid {
            out.append(TimelineStep(label: "Void", title: "Voided", detail: "Kept on record, no longer owed", icon: "xmark", emphasis: .muted))
        } else if inv.balance.cents <= 0 {
            out.append(TimelineStep(label: "Done", title: "Paid in full", icon: "checkmark", emphasis: .filled, labelColor: Look.good))
        } else {
            let late = status == .overdue
            out.append(TimelineStep(label: day(inv.dueDate), title: late ? "Past due" : "Due", detail: "\(inv.balance.formatted) to pay",
                                    icon: late ? "exclamationmark" : "calendar", emphasis: late ? .ring : .muted,
                                    labelColor: late ? Look.stormText : nil))
        }
        if let i = out.indices.last(where: { out[$0].emphasis == .tinted }), !inv.isVoid, inv.balance.cents > 0 {
            out[i].emphasis = .filled   // the latest thing that happened
        }
        return out
    }

    @ViewBuilder private func content(_ inv: Invoice) -> some View {
        let client = model.data.customers.first { $0.id == inv.customerID }
        let place = model.data.sites.first { $0.id == inv.siteID }?.address ?? ""
        let status = inv.status(now: Date())
        let name = client?.name ?? "Client"
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroHeader(label: name, title: (inv.balance.cents > 0 ? inv.balance : inv.total).formatted,
                           chip: "\(status.title) · Due \(inv.dueDate.formatted(date: .abbreviated, time: .omitted))",
                           chipTone: statusTone(status)) {
                    Text(InitialsBadge.initials(name)).font(.title2.weight(.heavy)).foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(LinearGradient(colors: [Theme.accent(model.data.profile.accentColor), Theme.accent(model.data.profile.accentColor).opacity(0.45)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityHidden(true)
                }
                if !place.isEmpty { Text(place).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center) }
                Card(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(inv.lines) { l in HStack(alignment: .top) { Text(l.description).font(.body); Spacer(); Text(l.amount.formatted).font(.body.weight(.semibold).monospacedDigit()) } }
                        RowDivider()
                        TaxSummaryRows(totals: inv.totals)   // subtotal, discount, tax (TaxCurrencySettingsView.swift)
                        HStack { Text("Total").font(.headline); Spacer(); Text(inv.total.formatted).font(.headline) }
                        if inv.paid.cents > 0 { HStack { Text("Paid").foregroundStyle(.secondary); Spacer(); Text("-" + inv.paid.formatted).foregroundStyle(Look.good) } }
                        HStack { Text("Balance due").font(.headline); Spacer(); Text(inv.balance.formatted).font(.headline) }
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    SectionLabel(text: "Where it stands")
                    StepTimeline(steps: steps(inv, status: status), dot: 40)
                }
                InvoiceTaxCard(invoiceID: inv.id)   // discount, tax and per-line tax switches while editable (TaxCurrencySettingsView.swift)
                if !inv.isVoid && inv.balance.cents > 0 {
                    HStack(spacing: 12) {
                        if inv.sentAt == nil {
                            smallButton("Mark sent") { message = model.updateInvoice(id: inv.id) { try $0.markSent(at: Date()) } }
                        }
                        smallButton("Record payment in full") {
                            message = model.updateInvoice(id: inv.id) { try $0.record(ManualPayment(amount: $0.balance, date: Date(), method: .other)) }
                        }
                    }
                    // A client who pays part now and the rest later.
                    if showingPart {
                        HStack(spacing: 10) {
                            TextField("Amount received", text: $partAmount)
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .font(.title3).padding(.horizontal, 18).padding(.vertical, 12)
                                .background(Look.field, in: Capsule()).overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
                            smallButton("Save") {
                                let typed = partAmount.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
                                guard let dollars = Double(typed), dollars > 0, dollars < 1_000_000 else { message = "Enter the amount you received, for example 40."; return }
                                let amount = Money(cents: Int((dollars * 100).rounded()))
                                message = model.updateInvoice(id: inv.id) { try $0.record(ManualPayment(amount: amount, date: Date(), method: .other)) }
                                    ?? "Recorded \(amount.formatted)."
                                partAmount = ""; showingPart = false
                            }
                        }
                    } else {
                        // Centred with a full-height tap area, like Void this invoice below it.
                        Button { showingPart = true } label: {
                            Text("Record a part payment").font(.callout.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.accentText(model.data.profile.accentColor))
                    }
                }
                if status == .paid { ReviewAskButton(customerID: inv.customerID, happyNow: true) }
                // The only way to take back an invoice made by mistake (or made twice). It stays on record, marked void.
                if !inv.isVoid {
                    Button { confirmingVoid = true } label: {
                        Text("Void this invoice").font(.callout.weight(.semibold)).foregroundStyle(Look.bad).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog("Void invoice \(inv.number)?", isPresented: $confirmingVoid, titleVisibility: .visible) {
                        Button("Void invoice", role: .destructive) { message = model.updateInvoice(id: inv.id) { $0.void() } }
                        Button("Keep it", role: .cancel) {}
                    } message: {
                        Text("It stays in your records marked void and no longer counts as owed or as income. The jobs or storms on it can be invoiced again.")
                    }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        SecondaryActionButton(title: title, action: action)
    }

    private func send(_ number: String) {
        working = true
        Task { message = await model.emailInvoice(number: number); working = false }
    }
}
#endif
