#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
import RidgelineCore

// Property details (PropertyDetails.swift): tags, the services done at a property in order, site notes (pile areas,
// drains, walkways) and stored documents. Shown in the property card on the client page; edited in one sheet.
// Prices and contracts are shown only to people who see revenue.

/// The details part of one property card (ClientDetailView).
struct PropertyDetailsSection: View {
    @Environment(AppModel.self) private var model
    let site: Site
    let canEdit: Bool
    let showMoney: Bool
    @State private var editing = false

    private var documents: [PropertyDocument] { site.documents.filter { showMoney || !$0.kind.isPrivate } }
    private var isEmpty: Bool { site.tags.isEmpty && site.services.isEmpty && site.siteNotes.isEmpty && documents.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RowDivider()
            Label("Services, site notes and files", systemImage: "list.bullet.rectangle").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if isEmpty {
                Text(canEdit ? "None yet. Add the services done here, where snow goes, and files like the contract or a site map."
                             : "None yet.").font(.footnote).foregroundStyle(.secondary)
            }
            if !site.tags.isEmpty { PropertyTagRow(tags: site.tags) }
            if !site.services.isEmpty {
                ForEach(Array(site.services.enumerated()), id: \.element.id) { index, service in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.name)
                            if !service.notes.isEmpty { Text(service.notes).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if showMoney, let price = service.price { Text(price.formatted).fontWeight(.semibold) }
                    }
                }
            }
            if !site.siteNotes.isEmpty { PropertySiteNotesView(notes: site.siteNotes) }
            ForEach(documents) { doc in PropertyDocumentRow(document: doc, url: fileURL(doc)) }
            if canEdit {
                SecondaryActionButton(title: isEmpty ? "Add services, notes and files" : "Edit services, notes and files", icon: "slider.horizontal.3") {
                    editing = true
                }
            }
        }
        .sheet(isPresented: $editing) { PropertyDetailsSheet(siteID: site.id, showMoney: showMoney) }
    }

    private func fileURL(_ doc: PropertyDocument) -> URL? {
        guard let url = model.documentStorage?.url(for: doc), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// Tags as small capsules, in one scrolling line.
struct PropertyTagRow: View {
    let tags: [String]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag).font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Look.pill, in: Capsule())
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tags: \(tags.joined(separator: ", "))")
    }
}

/// Site notes: the free text and each pinned item with its symbol.
struct PropertySiteNotesView: View {
    let notes: PropertySiteNotes
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !notes.text.isEmpty { Text(notes.text).textSelection(.enabled) }
            ForEach(notes.items) { item in
                Label(item.text, systemImage: item.kind.symbol).font(.callout)
            }
        }
    }
}

/// One stored document: its kind, name and date, and a share button when the file is on this phone.
struct PropertyDocumentRow: View {
    let document: PropertyDocument
    let url: URL?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: document.kind.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title).lineLimit(1)
                Text("\(document.kind.title), added \(document.addedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if let url {
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up").font(.title3) }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Share \(document.title)")
            }
            if let onRemove {
                Button(role: .destructive, action: onRemove) { Image(systemName: "trash").font(.title3) }
                    .buttonStyle(.plain).foregroundStyle(.red)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Remove \(document.title)")
            }
        }
    }
}

/// Edit a property's tags, services (in order, with this property's prices), site notes and documents.
struct PropertyDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let siteID: UUID
    let showMoney: Bool

    @State private var loaded = false
    @State private var tagsText = ""
    @State private var services: [PropertyServiceItem] = []
    @State private var priceTexts: [UUID: String] = [:]
    @State private var newService = ""
    @State private var notesText = ""
    @State private var noteItems: [PropertySiteNoteItem] = []
    @State private var newItemKind: PropertySiteNoteKind = .pileArea
    @State private var newItemLabel = ""
    @State private var documentKind: PropertyDocumentKind = .siteMap
    @State private var importing = false
    @State private var problem: String?

    private var site: Site? { model.data.sites.first { $0.id == siteID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Services, notes and files").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                if let site { Text(site.address).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                tagsCard
                servicesCard
                notesCard
                documentsCard
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                PrimaryActionButton(title: "Save", icon: "checkmark") { save() }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image]) { result in
            switch result {
            case .success(let url): addDocument(from: url)
            case .failure(let error): problem = "Could not open the file: \(error.localizedDescription)"
            }
        }
        .onAppear(perform: load)
    }

    // MARK: cards

    private var tagsCard: some View {
        CardGroup(title: "Tags", footer: "Separate tags with commas, for example Commercial, Priority.") {
            PillField(label: "Tags", optional: true, placeholder: "Commercial, Priority", text: $tagsText)
            let typed = Set(PropertyTags.parse(tagsText).map { $0.lowercased() })
            let suggestions = model.data.allSiteTags.filter { !typed.contains($0.lowercased()) }.prefix(8)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(suggestions), id: \.self) { tag in
                            Button {
                                tagsText = PropertyTags.text(PropertyTags.parse(tagsText) + [tag])
                            } label: {
                                Label(tag, systemImage: "plus").font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 12).padding(.vertical, 10)
                                    .background(Look.pill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var servicesCard: some View {
        CardGroup(title: "Services, in the order the crew does them",
                  footer: showMoney ? "Leave a price empty to use your price list. Prices are never shown to crew members." : nil) {
            if services.isEmpty {
                Text("No services yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                serviceRow(index: index, service: service)
                if index < services.count - 1 { RowDivider() }
            }
            let names = model.data.priceList.map(\.name).filter { name in !services.contains { $0.name == name } }
            if !names.isEmpty {
                Menu {
                    ForEach(names, id: \.self) { name in Button(name) { addService(name) } }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                        Text("Add from your price list").font(.title3.weight(.medium))
                    }
                    .foregroundStyle(.primary).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Look.pill, in: Capsule())
                }
            }
            PillField(label: "Another service", optional: true, placeholder: "Shovel front steps", text: $newService)
            SecondaryActionButton(title: "Add service", icon: "plus") { addService(newService) }
                .disabled(newService.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(newService.trimmingCharacters(in: .whitespaces).isEmpty ? 0.4 : 1)
        }
    }

    @ViewBuilder private func serviceRow(index: Int, service: PropertyServiceItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("\(index + 1). \(service.name)").font(.title3.weight(.medium))
                Spacer()
                iconButton("arrow.up", label: "Move \(service.name) up", disabled: index == 0) { move(index, by: -1) }
                iconButton("arrow.down", label: "Move \(service.name) down", disabled: index == services.count - 1) { move(index, by: 1) }
                iconButton("trash", label: "Remove \(service.name)", disabled: false, tint: .red) {
                    priceTexts[service.id] = nil
                    services.remove(at: index)
                }
            }
            if showMoney {
                TextField("Price (optional)", text: Binding(get: { priceTexts[service.id] ?? "" }, set: { priceTexts[service.id] = $0 }))
                    .font(.title3)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Look.field, in: Capsule())
                    .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
                    .accessibilityLabel("Price for \(service.name)")
                PGRecommendedLink(matchFor: service.name) { money, _ in   // PricingGuideViews.swift
                    priceTexts[service.id] = Currency.current.plainAmount(money.cents)
                }
            }
        }
    }

    private var notesCard: some View {
        CardGroup(title: "Site notes", footer: "The crew sees these with the gate code: where to pile snow, drains to keep clear, walkways.") {
            PillNotes(label: "Notes", placeholder: "Pile snow in the northeast corner. Keep the drain by the dock clear.", text: $notesText)
            ForEach(noteItems) { item in
                HStack {
                    Label(item.text, systemImage: item.kind.symbol)
                    Spacer()
                    iconButton("trash", label: "Remove \(item.text)", disabled: false, tint: .red) {
                        noteItems.removeAll { $0.id == item.id }
                    }
                }
            }
            PillMenu(label: "Add a marked spot", options: PropertySiteNoteKind.allCases.map { ($0, $0.title) }, selection: $newItemKind)
            PillField(label: "Where", optional: true, placeholder: "By the loading dock", text: $newItemLabel)
            SecondaryActionButton(title: "Add \(newItemKind.title.lowercased())", icon: "mappin.and.ellipse") {
                noteItems.append(PropertySiteNoteItem(kind: newItemKind, label: newItemLabel))
                newItemLabel = ""
            }
        }
    }

    private var documentsCard: some View {
        CardGroup(title: "Files", footer: "Kept on this phone. With team sync, they are also stored privately for your team; contracts only for people who see prices.") {
            let docs = (site?.documents ?? []).filter { showMoney || !$0.kind.isPrivate }
            if docs.isEmpty { Text("No files yet.").foregroundStyle(.secondary) }
            ForEach(docs) { doc in
                PropertyDocumentRow(document: doc, url: existingURL(doc)) { removeDocument(doc) }
            }
            let kinds = PropertyDocumentKind.allCases.filter { showMoney || !$0.isPrivate }
            PillMenu(label: "Kind of file", options: kinds.map { ($0, $0.title) }, selection: $documentKind)
            SecondaryActionButton(title: "Add a PDF or picture", icon: "doc.badge.plus") { importing = true }
                .disabled(model.documentStorage == nil)
        }
    }

    private func iconButton(_ symbol: String, label: String, disabled: Bool, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(disabled ? Color.secondary : tint)
                .frame(width: 44, height: 44)
                .background(Look.pill, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    // MARK: actions

    private func load() {
        guard !loaded, let site else { return }
        loaded = true
        tagsText = PropertyTags.text(site.tags)
        services = site.services
        for s in site.services { if let p = s.price { priceTexts[s.id] = Currency.current.plainAmount(p.cents) } }
        notesText = site.siteNotes.text
        noteItems = site.siteNotes.items
    }

    private func addService(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, services.count < PropertyDetailsLimits.maxServices else { return }
        services.append(PropertyServiceItem(name: clean))
        if clean == newService.trimmingCharacters(in: .whitespacesAndNewlines) { newService = "" }
    }

    private func move(_ index: Int, by step: Int) {
        let target = index + step
        guard services.indices.contains(index), services.indices.contains(target) else { return }
        services.swapAt(index, target)
    }

    private func save() {
        problem = nil
        var priced = services
        if showMoney {
            for i in priced.indices {
                let text = (priceTexts[priced[i].id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { priced[i].price = nil; continue }
                guard let cents = Currency.current.parseAmount(text) else {
                    problem = "The price for \(priced[i].name) does not look like an amount."
                    return
                }
                priced[i].price = Money(cents: cents)
            }
        }
        let tags = PropertyTags.parse(tagsText)
        let notes = PropertySiteNotes(text: notesText, items: noteItems)
        let id = siteID
        if let failure = model.edit({ d in
            try d.setSiteTags(siteID: id, tags: tags)
            try d.setSiteServices(siteID: id, services: priced)
            try d.setSiteNotes(siteID: id, notes: notes)
        }) {
            problem = failure
            return
        }
        dismiss()
    }

    private func existingURL(_ doc: PropertyDocument) -> URL? {
        guard let url = model.documentStorage?.url(for: doc), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func addDocument(from url: URL) {
        guard let storage = model.documentStorage else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let bytes = try Data(contentsOf: url)
            let doc = try storage.save(bytes, title: url.lastPathComponent, kind: documentKind, addedAt: Date())
            let id = siteID
            if let failure = model.edit({ try $0.addSiteDocument(siteID: id, document: doc) }) {
                storage.delete(doc)
                problem = failure
            }
        } catch PropertyDocumentError.tooLarge(let max) {
            problem = "That file is larger than \(max / (1024 * 1024)) MB."
        } catch PropertyDocumentError.empty {
            problem = "That file is empty."
        } catch PropertyDocumentError.tooMany(let max) {
            problem = "A property can keep up to \(max) files."
        } catch {
            problem = "Could not add the file: \(error.localizedDescription)"
        }
    }

    private func removeDocument(_ doc: PropertyDocument) {
        let id = siteID
        // The file stays on the phone until the next cleanup: the edit log and team storage still refer to it.
        if let failure = model.edit({ try $0.removeSiteDocument(siteID: id, documentID: doc.id) }) { problem = failure }
    }
}

/// Photo and document upload status, and a note while the server still needs migration 0004 (team sync settings).
struct TeamUploadStatusRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let link = model.data.teamSync {
            if link.serverLevel < TeamSync.proFoundationLevel {
                if link.isOwner {
                    Text("Invoices, quotes, storms, route history, property prices and photos start syncing once the team server has its latest update (supabase/migrations/0004).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if !model.data.uploadQueue.items.isEmpty {
                FactRow(label: "Photos and files", value: model.data.uploadQueue.statusText)
                if model.data.uploadQueue.failedCount > 0 {
                    SecondaryActionButton(title: "Try the uploads again", icon: "arrow.clockwise") { model.retryFailedUploads() }
                }
            }
        }
    }
}
#endif

#if canImport(SwiftUI)
extension ScreenshotMode {
    /// Tags, three services in order, site notes and two files on the first client's first property (made up; the files
    /// themselves are not on the phone, so no share button shows).
    static func addPropertyDetailsSample(_ d: inout AppData) {
        guard let c = d.customers.first, let site = d.sites.first(where: { $0.customerID == c.id }) else { return }
        let prices = d.priceList
        var services = prices.prefix(2).map { PropertyServiceItem(name: $0.name) }
        if !services.isEmpty { services[0].price = Money(cents: 8_500); services[0].notes = "Push to the back fence" }
        services.append(PropertyServiceItem(name: "Shovel front steps", notes: "Before 7 AM"))
        try? d.setSiteTags(siteID: site.id, tags: ["Commercial", "Priority", "Salt first"])
        try? d.setSiteServices(siteID: site.id, services: services)
        try? d.setSiteNotes(siteID: site.id, notes: PropertySiteNotes(
            text: "Pile snow in the northeast corner, away from the doors.",
            items: [PropertySiteNoteItem(kind: .drain, label: "By the loading dock"),
                    PropertySiteNoteItem(kind: .hydrant, label: "Front corner, keep 3 ft clear")]))
        let day = Date().addingTimeInterval(-40 * 86_400)
        try? d.addSiteDocument(siteID: site.id, document: PropertyDocument(kind: .contract, filename: "sample-contract.pdf",
                               title: "Winter contract 2026.pdf", addedAt: day, sha256: String(repeating: "a", count: 64), byteSize: 182_000))
        try? d.addSiteDocument(siteID: site.id, document: PropertyDocument(kind: .siteMap, filename: "sample-map.jpg",
                               title: "Site map.jpg", addedAt: day.addingTimeInterval(3_600), sha256: String(repeating: "b", count: 64), byteSize: 640_000))
    }
}
#endif
