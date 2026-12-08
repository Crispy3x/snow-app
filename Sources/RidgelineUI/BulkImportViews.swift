#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Spreadsheet import (RidgelineCore/BulkImport.swift): match the file's columns, set prices and services for rows that
/// have none, check what will be added (duplicates and problem rows are listed by row), then import. The whole import
/// can be undone afterwards from the Import clients page.
struct BulkImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let table: BulkImportTable
    let fileName: String
    @State private var step: Int
    @State private var mapping: BulkImportMapping
    @State private var plan: BulkImportPlan?
    @State private var servicesText = ""
    @State private var perPush = 0.0
    @State private var trigger = 0.0
    @State private var done: BulkImportBatch?
    @State private var undoNote: String?
    @State private var showAllColumns = false

    init(table: BulkImportTable, fileName: String, startStep: Int = 0) {
        self.table = table
        self.fileName = fileName
        _step = State(initialValue: startStep)
        _mapping = State(initialValue: BulkImport.suggestMapping(header: table.header))
    }

    /// The columns most files have, shown first; the rest open with "More columns".
    private static let mainFields: [BulkImportField] = [.clientName, .company, .address, .city, .state, .zip, .email, .phone,
                                                         .services, .perPush, .seasonal]

    private var options: BulkImportOptions {
        BulkImportOptions(defaultServices: BulkImport.services(servicesText).items,
                          defaultPerPush: perPush > 0 ? Money(dollars: Int(perPush)) : nil,
                          defaultTrigger: trigger > 0 ? trigger : nil)
    }

    private func currentPlan() -> BulkImportPlan {
        if let plan { return plan }
        let p = BulkImport.plan(table, mapping: mapping, existing: model.data)
        plan = p
        return p
    }

    var body: some View {
        if let done {
            doneView(done)
        } else {
            WizardScaffold(title: "Import clients", steps: ["Match columns", "Prices and services", "Check and import"], step: $step,
                           canAdvance: step == 0 ? mapping.isUsable : (step == 2 ? !(plan?.isEmpty ?? true) : true),
                           onClose: { dismiss() },
                           onFinish: { finish() }) {
                switch step {
                case 0: mapStep
                case 1: optionsStep
                default: checkStep
                }
            }
            .onChange(of: mapping) { plan = nil }
            .onChange(of: step) { if step == 2 { _ = currentPlan() } }
            .onAppear { if step == 2 { _ = currentPlan() } }
        }
    }

    private func finish() {
        let p = currentPlan()
        guard !p.isEmpty else { return }
        done = model.applyBulkImport(p, options: options, fileName: fileName)
    }

    // MARK: step 1: columns

    private var columnOptions: [(Int, String)] {
        [(-1, "Not in this file")] + table.header.enumerated().map { i, h in
            let sample = table.sample(column: i)
            let name = h.trimmingCharacters(in: .whitespaces).isEmpty ? "Column \(i + 1)" : h
            return (i, sample.isEmpty ? name : "\(name): \(sample)")
        }
    }

    private func binding(_ f: BulkImportField) -> Binding<Int> {
        Binding(get: { mapping[f] ?? -1 }, set: { mapping.columns[f] = $0 < 0 ? nil : $0 })
    }

    @ViewBuilder private var mapStep: some View {
        CardGroup {
            HStack(spacing: 12) {
                IconTile(icon: "tablecells", tint: .green, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileName).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text("\(table.rows.count) row\(table.rows.count == 1 ? "" : "s"), \(table.header.count) columns").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Text("Columns were matched by their names. Check each one and change any that are wrong. A client with several properties can have one row per property.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if let problem = mapping.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
        }
        CardGroup(title: "Client and property") {
            ForEach(Self.mainFields, id: \.self) { f in
                PillMenu(label: f.title, required: f == .address, options: columnOptions, selection: binding(f))
            }
        }
        let more = BulkImportField.allCases.filter { !Self.mainFields.contains($0) }
        let matchedMore = more.filter { mapping[$0] != nil }.count
        CardGroup(title: "More columns") {
            if showAllColumns {
                ForEach(more, id: \.self) { f in
                    PillMenu(label: f.title, options: columnOptions, selection: binding(f))
                }
            } else {
                Button { showAllColumns = true } label: {
                    CardLinkRow(icon: "list.bullet", tint: .blue, title: "Show \(more.count) more",
                                detail: matchedMore == 0 ? "Name parts, gate codes, notes, tags, trigger, priority" : "\(matchedMore) matched")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: step 2: prices and services

    @ViewBuilder private var optionsStep: some View {
        CardGroup(title: "For rows without a price", footer: "Prices in the file always win. A property with a price gets a per-push contract, or a seasonal one from a season price.") {
            PillStepper(label: "Price per push", value: $perPush, range: 0...2000, step: 5, format: { $0 == 0 ? "None" : "$\(Int($0))" })
        }
        CardGroup(title: "For rows without services", footer: "Separate services with commas. Add a price after a name to price it, like \"Salt walks 25\".") {
            PillField(label: "Services", optional: true, placeholder: "Plowing, Salt walks 25", text: $servicesText)
            let parsed = BulkImport.services(servicesText)
            if !parsed.items.isEmpty {
                Text(parsed.items.map { s in s.price.map { "\(s.name) \($0.formatted)" } ?? s.name }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        CardGroup(title: "Trigger depth", footer: "For rows without a trigger column. None keeps the app's usual trigger.") {
            PillStepper(label: "Trigger", value: $trigger, range: 0...12, step: 0.5, format: { $0 == 0 ? "None" : String(format: "%g in", $0) })
        }
    }

    // MARK: step 3: check

    @ViewBuilder private var checkStep: some View {
        if let p = plan {
            CardGroup {
                FactRow(label: "New clients", value: "\(p.newClients)")
                if p.existingClients > 0 { FactRow(label: "Already in the app (properties added)", value: "\(p.existingClients)") }
                FactRow(label: "Properties", value: "\(p.properties)")
                if p.skippedRows > 0 { FactRow(label: "Rows skipped", value: "\(p.skippedRows)", valueColor: .orange) }
                if !p.warnings.isEmpty { FactRow(label: "Rows to look at", value: "\(p.warnings.count)", valueColor: .orange) }
                let noPrice = perPush > 0 ? 0 : p.propertiesWithoutPrice
                if noPrice > 0 {
                    RowDivider()
                    Text("\(noPrice) propert\(noPrice == 1 ? "y has" : "ies have") no price, so no contract: they are not billed until you add one.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if p.isEmpty {
                EmptyCard(icon: "tray", title: "Nothing to import", message: "Every row was skipped. Go back and check the columns.")
            }
            issueGroup("Duplicates (skipped)", p.duplicates, tint: .orange, icon: "doc.on.doc.fill")
            issueGroup("Problem rows (skipped)", p.errors, tint: .red, icon: "xmark.octagon.fill")
            issueGroup("Imported, but check", p.warnings, tint: .yellow, icon: "exclamationmark.triangle.fill")
            if !p.clients.isEmpty {
                CardGroup(title: "First few") {
                    ForEach(Array(p.clients.prefix(5).enumerated()), id: \.offset) { index, c in
                        if index > 0 { RowDivider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(c.name).font(.title3.weight(.semibold)).lineLimit(1)
                                Spacer()
                                if c.existingID != nil { StatusPill(text: "Existing", color: .blue) }
                            }
                            ForEach(Array(c.properties.enumerated()), id: \.offset) { _, prop in
                                Text(propertyLine(prop)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            CardGroup {
                Text("Nobody is marked as having agreed to messages. You can undo the whole import from the Import clients page while the properties have no visits or invoices.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            PrimaryActionButton(title: "Import \(p.properties) propert\(p.properties == 1 ? "y" : "ies")", icon: "square.and.arrow.down") { finish() }
                .disabled(p.isEmpty).opacity(p.isEmpty ? 0.4 : 1)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }

    private func propertyLine(_ p: BulkImportProperty) -> String {
        var parts = [p.address]
        if let s = p.seasonal { parts.append("\(s.formatted) season") } else if let pp = p.perPush { parts.append("\(pp.formatted) a push") }
        if !p.services.isEmpty { parts.append(p.services.map(\.name).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func issueGroup(_ title: String, _ issues: [BulkImportIssue], tint: Color, icon: String) -> some View {
        if !issues.isEmpty {
            CardGroup(title: "\(title): \(issues.count)") {
                ForEach(Array(issues.prefix(30).enumerated()), id: \.offset) { index, issue in
                    if index > 0 { RowDivider() }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: icon).foregroundStyle(tint)
                        Text(issue.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if issues.count > 30 { Text("and \(issues.count - 30) more").font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: done

    private func doneView(_ batch: BulkImportBatch) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Import clients").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                Card {
                    VStack(spacing: 12) {
                        Image(systemName: undoNote == nil ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 52)).foregroundStyle(undoNote == nil ? .green : .orange)
                        Text(undoNote == nil ? "Imported" : "Import undone").font(.title2.bold())
                        Text(undoNote ?? "Added \(batch.summary).").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                PrimaryActionButton(title: "Done") { dismiss() }
                if undoNote == nil {
                    SecondaryActionButton(title: "Undo this import", icon: "arrow.uturn.backward") { undoNote = model.undoBulkImport(batch.id) }
                }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// Recent imports on the Import clients page, each with Undo.
struct BulkImportHistoryCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirming: BulkImportBatch?
    @State private var note: String?

    var body: some View {
        let recent = model.data.importBatches.suffix(5).reversed()
        if !recent.isEmpty {
            CardGroup(title: "Recent imports", footer: "Undo takes out the clients and properties an import added. Properties with visits or invoices since then stay.") {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, b in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.fileName).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                            Text("\(b.at.formatted(date: .abbreviated, time: .shortened)) · \(b.summary)").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if b.isUndone {
                            StatusPill(text: "Undone", color: .secondary)
                        } else {
                            Button("Undo") { confirming = b }
                                .font(.title3.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                                .background(Look.pill, in: Capsule()).buttonStyle(.plain)
                        }
                    }
                }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            .confirmationDialog("Undo this import?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
                if let b = confirming {
                    Button("Remove \(b.summary)", role: .destructive) { note = model.undoBulkImport(b.id); confirming = nil }
                }
                Button("Cancel", role: .cancel) { confirming = nil }
            }
        }
    }
}
#endif
