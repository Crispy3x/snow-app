#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// QuickBooks Online (RidgelineCore/QuickBooksSync.swift, server/qbo.mjs). The owner connects their company once in Safari;
/// clients, sent invoices and payments then go to QuickBooks, only what changed, every few hours or with Sync now.
/// Nothing is pulled back and nothing in QuickBooks is deleted.

/// The row in Settings that opens the QuickBooks page. Owner only.
struct QuickBooksSettingsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.data.isOwnerSession {
            let q = model.data.quickBooks
            CardGroup(title: "QuickBooks Online") {
                NavigationLink { QuickBooksView().circleBack() } label: {
                    CardLinkRow(icon: "arrow.triangle.2.circlepath", tint: q.connected ? .green : .blue,
                                title: q.connected ? "Connected" : "Connect QuickBooks",
                                detail: q.connected ? (q.companyName.isEmpty ? "Clients, invoices and payments sync" : q.companyName)
                                                    : "Send clients, invoices and payments to your books",
                                badge: q.conflicts.count)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct QuickBooksView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var working = false
    @State private var note: String?
    @State private var serverReady: Bool?
    @State private var confirmDisconnect = false

    private var q: QBOSyncState { model.data.quickBooks }

    var body: some View {
        AppPage(title: "QuickBooks", icon: "arrow.triangle.2.circlepath") {
            statusCard
            if q.connected {
                syncCard
                if !q.conflicts.isEmpty { conflictsCard }
                if !q.errors.isEmpty { errorsCard }
                settingsCard
            }
            CardGroup(title: "What is sent") {
                Text("Clients with invoices, invoices once they are sent, and the payments recorded on them. Each goes once and is updated when it changes here. Drafts are not sent; a voided invoice is voided in QuickBooks too.")
                    .font(.callout)
                Text("Nothing is pulled back from QuickBooks and nothing there is deleted. If someone changed a record in QuickBooks, you choose which version to keep.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if q.connected {
                SecondaryActionButton(title: "Disconnect QuickBooks", icon: "xmark.circle") { confirmDisconnect = true }
            }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
        }
        .confirmationDialog("Disconnect QuickBooks?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { working = true; note = await model.disconnectQuickBooks(); working = false } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nothing already in QuickBooks is removed. Syncing stops until you connect again.")
        }
        .task {
            guard ScreenshotMode.shot == nil, serverReady == nil else { return }
            if let s = await model.refreshQuickBooksStatus() { serverReady = s.configured }
        }
    }

    @ViewBuilder private var statusCard: some View {
        CardGroup {
            HStack(spacing: 12) {
                IconTile(icon: q.connected ? "checkmark.circle.fill" : "link", tint: q.connected ? .green : .blue, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.connected ? (q.companyName.isEmpty ? "Connected" : q.companyName) : "Not connected").font(.title3.weight(.semibold))
                    Text(q.connected ? "Connected to QuickBooks Online." : "Sign in to QuickBooks Online and pick your company. It opens in Safari.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !q.connected {
                if serverReady == false {
                    Label("QuickBooks is not set up on the server yet. The accounting spreadsheets under Expenses work without it.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    PrimaryActionButton(title: working ? "Opening QuickBooks..." : "Connect QuickBooks", icon: "arrow.up.right.square") { connect() }
                        .disabled(working)
                    SecondaryActionButton(title: "I connected, check again", icon: "arrow.clockwise") {
                        Task { if let s = await model.refreshQuickBooksStatus() { serverReady = s.configured; note = s.connected ? nil : "Not connected yet." } }
                    }
                }
            }
        }
    }

    @ViewBuilder private var syncCard: some View {
        let pending = model.data.quickBooksPendingCount()
        CardGroup(title: "Sync") {
            FactRow(label: "Waiting to send", value: "\(pending)")
            FactRow(label: "Last sync", value: q.lastSyncAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
            if !q.lastResult.isEmpty { Text(q.lastResult).font(.callout).foregroundStyle(.secondary) }
            PrimaryActionButton(title: working ? "Syncing..." : "Sync now", icon: "arrow.triangle.2.circlepath") {
                Task { working = true; note = await model.syncQuickBooks(); working = false }
            }
            .disabled(working).opacity(working ? 0.6 : 1)
        }
    }

    @ViewBuilder private var conflictsCard: some View {
        CardGroup(title: "Changed in QuickBooks", footer: "These were changed in QuickBooks after they were sent. Pick which version to keep.") {
            ForEach(Array(q.conflicts.enumerated()), id: \.element.id) { index, c in
                if index > 0 { RowDivider() }
                VStack(alignment: .leading, spacing: 10) {
                    Text(c.label).font(.title3.weight(.semibold))
                    Text(c.reason).font(.footnote).foregroundStyle(.secondary)
                    SecondaryActionButton(title: "Use Ridgeline's version", icon: "arrow.up.circle") { _ = model.edit { $0.useAppVersionInQuickBooks(c.key) } }
                    SecondaryActionButton(title: "Keep QuickBooks' version", icon: "checkmark.circle") { _ = model.edit { $0.keepQuickBooksVersion(c.key) } }
                }
            }
        }
    }

    @ViewBuilder private var errorsCard: some View {
        let rows = q.errors.sorted { $0.key < $1.key }.prefix(20)
        CardGroup(title: "Refused by QuickBooks", footer: "Fix these here and they go at the next sync.") {
            ForEach(Array(rows.enumerated()), id: \.element.key) { index, e in
                if index > 0 { RowDivider() }
                VStack(alignment: .leading, spacing: 4) {
                    Text(QBOSync.label(e.key, data: model.data)).font(.title3.weight(.semibold))
                    Text(e.value).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var settingsCard: some View {
        CardGroup(title: "Settings") {
            Toggle("Sync on its own every few hours", isOn: Binding(get: { q.autoSync }, set: { v in _ = model.edit { $0.quickBooks.autoSync = v } }))
                .font(.title3)
            RowDivider()
            DatePicker("Send invoices from", selection: Binding(get: { q.syncFrom ?? QBOSync.seasonStart(Date()) },
                                                               set: { v in _ = model.edit { $0.quickBooks.syncFrom = v } }),
                       displayedComponents: .date)
                .font(.title3)
            Text("Older invoices stay out of QuickBooks, so books you already keep are not doubled.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func connect() {
        working = true
        Task {
            let r = await model.quickBooksConnectURL()
            working = false
            if let url = r.url { openURL(url) } else { note = r.message; if r.message?.contains("not set up") == true { serverReady = false } }
        }
    }
}
#endif
