#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

struct QuotesView: View {
    @Environment(AppModel.self) private var model
    @State private var showingNew = false
    @State private var editing: QuoteEditTarget?
    @State private var message: String?
    @State private var sendingID: UUID?
    @State private var links: [UUID: String] = [:]

    var body: some View {
        ScreenStack {
            AppPage {
                if model.data.quotes.isEmpty {
                    EmptyCard(icon: "doc.text", title: "No quotes yet", message: "Add one to send a price to a customer.")
                }
                ForEach(model.data.quotes) { quote in
                    quoteCard(quote)
                }
                if let message {
                    Card { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            // "See quotes" alone only looks: making, accepting (which creates a contract) and declining need "Create quotes".
            .pinnedBottomBar(isPresented: model.data.can(.editQuotes), clearTabBar: true) {
                PrimaryActionButton(title: "New quote", icon: "plus") { showingNew = true }
            }
            .sheet(isPresented: $showingNew) { AgreementQuoteEditor() }             // AgreementViews.swift: multi-line quotes
            .sheet(item: $editing) { AgreementQuoteEditor(quoteID: $0.id) }
        }
    }

    @ViewBuilder private func quoteCard(_ quote: Quote) -> some View {
        let status = quote.status(now: Date())
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(quote.number).font(.title3.weight(.semibold))
                    Spacer()
                    StatusPill(text: status.rawValue.capitalized)
                }
                Text(model.data.customers.first { $0.id == quote.customerID }?.name ?? "Unknown customer").font(.headline)
                Text(quote.address).font(.subheadline)
                Text(quote.summary).font(.footnote).foregroundStyle(.secondary)
                if let a = quote.agreement, a.committedTotal.cents > 0 {
                    Text("Season total \(a.committedTotal.formatted)" + (a.depositAmount.cents > 0 ? ", deposit \(a.depositAmount.formatted)" : "")).font(.footnote)
                }
                signatureStatus(quote)
                if [.draft, .sent].contains(status) && model.data.can(.editQuotes) {
                    RowDivider()
                    PrimaryActionButton(title: sendingID == quote.id ? "Sending..." : (quote.publicToken == nil ? "Send link to sign" : "Send the link again"), icon: "signature") {
                        send(quote)
                    }
                    .disabled(sendingID != nil)
                    if let link = links[quote.id] ?? model.data.quoteLink(quote) {
                        ShareLink(item: link) {
                            Label("Share the link another way", systemImage: "square.and.arrow.up").font(.title3.weight(.medium))
                                .foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: Look.secondaryHeight).background(Look.pill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    // One accent action per card (sending the link); the rest are dark pills.
                    HStack(spacing: 10) {
                        SecondaryActionButton(title: "Edit", icon: "pencil") { editing = QuoteEditTarget(id: quote.id) }
                        SecondaryActionButton(title: "Accept", icon: "checkmark") {
                            message = model.edit { data in _ = try data.acceptQuote(id: quote.id, now: Date()) }
                                ?? "Accepted. A site and a contract were created for this customer."
                        }
                    }
                    HStack(spacing: 10) {
                        if status == .draft {
                            SecondaryActionButton(title: "Mark sent") {
                                message = model.edit { data in
                                    guard let i = data.quotes.firstIndex(where: { $0.id == quote.id }) else { throw OperationError.notFound }
                                    data.quotes[i].markSent(at: Date())
                                }
                            }
                        }
                        SecondaryActionButton(title: "Decline") {
                            message = model.edit { data in
                                guard let i = data.quotes.firstIndex(where: { $0.id == quote.id }) else { throw OperationError.notFound }
                                try data.quotes[i].decline(at: Date())
                            } ?? "Quote declined."
                        }
                    }
                }
                if quote.signature != nil, let pdf = model.data.signedAgreementPDF(quoteID: quote.id) {
                    ShareLink(item: InvoiceFile(name: pdf.filename, data: pdf.data), preview: SharePreview(pdf.filename)) {
                        Label("Signed agreement (PDF)", systemImage: "doc.richtext").font(.title3.weight(.medium))
                            .foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: Look.secondaryHeight).background(Look.pill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func signatureStatus(_ quote: Quote) -> some View {
        if let sig = quote.signature {
            Label("Signed by \(sig.signerName), \(sig.signedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark.seal.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(Look.good)
            Text("Document fingerprint \(String(sig.documentHash.prefix(16)))...").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        } else if let reason = quote.declinedReason, quote.status(now: Date()) == .declined {
            Label(reason.isEmpty ? "Declined from the link" : "Declined: \(reason)", systemImage: "xmark.circle").font(.callout).foregroundStyle(.secondary)
        } else if let at = quote.publishedAt, quote.publicToken != nil {
            Label("Link sent \(at.formatted(date: .abbreviated, time: .omitted)). Waiting for the customer to sign.", systemImage: "hourglass").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func send(_ quote: Quote) {
        sendingID = quote.id
        Task {
            let r = await model.sendQuoteLink(quoteID: quote.id)
            message = r.message
            if let link = r.link { links[quote.id] = link }
            sendingID = nil
        }
    }
}

struct QuoteEditTarget: Identifiable { let id: UUID }

#endif
