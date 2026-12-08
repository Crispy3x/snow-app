#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
import RidgelineCore

/// A spreadsheet that was read and waits to be matched and imported.
struct BulkImportFile: Identifiable {
    let id = UUID()
    let table: BulkImportTable
    let name: String
}

struct CustomersView: View {
    @Environment(AppModel.self) private var model
    @State private var showingAdd = false
    @State private var showingImporter = false
    @State private var importFile: BulkImportFile?
    @State private var importProblem: String?

    var body: some View {
        ScreenStack {
            AppPage(title: "Import clients", icon: "person.2.fill") {
                Menu {
                    Button("Add one client") { showingAdd = true }
                    Button("Import from a spreadsheet (CSV)") { showingImporter = true }
                } label: {
                    Label("Add", systemImage: "plus").font(.title3.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Theme.accent(model.data.profile.accentColor), in: Capsule())
                }
                .buttonStyle(.plain)
                BulkImportHistoryCard()   // BulkImportViews.swift: recent imports with Undo
                if model.data.sites.isEmpty {
                    EmptyCard(icon: "person.2", title: "No clients with an address yet", message: "Add one, or import a spreadsheet saved as CSV with Name and Address columns. Exports from other snow and field service apps or QuickBooks work too.")
                    // Sample clients are the owner's call only, and only while the list is empty. They are removed on the Clients tab.
                    if model.data.customers.isEmpty && model.data.contracts.isEmpty && model.data.isOwnerSession {
                        SecondaryActionButton(title: "Load sample clients to try the app") { model.loadDemoData() }
                        Text("Sample clients are made up. Remove them all with one tap on the Clients tab.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                ForEach(model.data.sites) { site in
                    NavigationLink { ClientDetailView(customerID: site.customerID).circleBack().pageBackground() } label: {
                        Card(padding: 14) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(model.customerName(for: site)).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                                    Text(site.address).font(.subheadline).foregroundStyle(.primary)
                                    Text("Priority \(site.priority), trigger \(site.triggerInches, specifier: "%.1f") in")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .sheet(isPresented: $showingAdd) { AddCustomerSheet() }
            .sheet(item: $importFile) { f in BulkImportSheet(table: f.table, fileName: f.name) }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
                switch result {
                case .success(let url):
                    let read = model.readBulkImportFile(at: url)
                    if let table = read.table { importFile = BulkImportFile(table: table, name: url.lastPathComponent) } else { importProblem = read.problem }
                case .failure(let error):
                    importProblem = "Could not open the file: \(error.localizedDescription)"
                }
            }
            .alert("Could not import", isPresented: Binding(get: { importProblem != nil }, set: { _ in })) {
                Button("OK") { importProblem = nil }
            } message: {
                Text(importProblem ?? "")
            }
        }
    }
}

#endif
