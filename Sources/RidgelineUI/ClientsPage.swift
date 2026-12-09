#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// MARK: - Clients

/// The Clients tab: the numbers at the top, search, filters and sorting, a card per client with quick actions, and a
/// select mode for emailing a hand-picked list. The list itself is worked out in RidgelineCore (ClientDirectory.swift).
struct ClientsTabView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var segment: ClientSegment = .all
    @State private var sort: ClientSort = .name
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var showNewClient = false
    /// A locked plan feature that was tapped (phase 9): its upsell card.
    @State private var planUpsell: Feature?
    @State private var showSeasonLinks = false
    @State private var blast: BlastRequest?
    @State private var showUpgrade = false
    @State private var sampleNote: String?

    private var leads: [Customer] { model.data.customers.filter { $0.isLead } }
    private var tint: Color { Theme.accent(model.data.profile.accentColor) }
    private var canBlast: Bool { model.data.can(.editClients) }

    var body: some View {
        let rows = ClientDirectory.rows(data: model.data, now: Date())
        let shown = ClientDirectory.sort(ClientDirectory.filter(rows, segment: segment, query: query), by: sort)
        let stats = ClientDirectory.stats(rows)
        let sampleCount = model.data.isOwnerSession ? model.data.sampleCustomerIDs.count : 0
        let sitesByCustomer = Dictionary(grouping: model.data.sites, by: \.customerID)
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 14) {
                        ScreenHeader(icon: "person.2.fill", title: "Clients",
                                     trailing: selecting ? "\(selected.count) selected" : "\(shown.count) shown")
                        if !rows.isEmpty { statTiles(stats) }
                        SearchField(prompt: "Search name, address, phone, email", text: $query)
                        if !rows.isEmpty { filterBar(rows) }
                        if !selecting {
                            NavigationLink { LeadsView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                                Card(padding: 12) {
                                    HStack(spacing: 14) {
                                        IconTile(icon: "leaf.fill", tint: .teal, size: 44)
                                        Text("Leads").font(.title3.weight(.semibold)).foregroundStyle(.primary)
                                        if !leads.isEmpty {
                                            Text("\(leads.count)").font(.callout.bold()).foregroundStyle(.teal)
                                                .padding(.horizontal, 10).padding(.vertical, 3).background(Color.teal.opacity(0.18), in: Capsule())
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            if canBlast && !rows.isEmpty { blastCard(shown) }
                        }
                        if sampleCount > 0 && !selecting {
                            // Sample clients must never stay mixed in with a real business, so there is one tap to take them out.
                            Card(padding: 12) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("\(sampleCount) sample client\(sampleCount == 1 ? " is" : "s are") in your list. They are made up, for trying the app.", systemImage: "info.circle")
                                        .font(.callout)
                                    SecondaryActionButton(title: "Remove the sample clients", icon: "trash") {
                                        var kept = 0
                                        model.edit { kept = $0.removeSampleClients().kept }
                                        sampleNote = kept > 0 ? "\(kept) sample client\(kept == 1 ? " has" : "s have") invoices, which are records, so \(kept == 1 ? "it stays" : "they stay"). Void the invoices or keep them." : nil
                                    }
                                }
                            }
                        }
                        if let sampleNote {
                            Text(sampleNote).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if rows.isEmpty {
                            EmptyCard(icon: "person.2", title: "No clients yet", message: "Add your first client to get started.")
                            if model.data.customers.isEmpty && model.data.contracts.isEmpty && model.data.isOwnerSession {
                                SecondaryActionButton(title: "Load sample clients to try the app", icon: "sparkles") { model.loadDemoData() }
                                Text("Sample clients are made up. Remove them all with one tap here before you add real ones.")
                                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                        } else if shown.isEmpty {
                            EmptyCard(icon: "magnifyingglass", title: "No matches", message: "Try a different search or filter.")
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(shown) { row in clientCard(row, site: sitesByCustomer[row.id]?.first) }
                            }
                        }
                        if model.data.can(.editClients) && !selecting {
                            Button { if model.canUse(.clientPages) { showSeasonLinks = true } else { planUpsell = .clientPages } } label: {
                                Card(padding: 12) {
                                    CardLinkRow(icon: "paperplane.fill", tint: .purple, title: "Send winter page links",
                                                detail: model.canUse(.clientPages) ? "Each client's private page for the whole season"
                                                                                   : "Client pages come with \(Entitlements.requiredTier(for: .clientPages).displayName)")
                                }
                            }
                            .buttonStyle(.plain)
                            if model.canUse(.importClients) {
                                ContactsImportButton()      // iPhone and iPad only (ContactsImportView.swift)
                                NavigationLink { CustomersView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                                    Label("Import clients from a spreadsheet (CSV)", systemImage: "square.and.arrow.down").font(.callout)
                                }
                                .padding(.top, 6)
                            } else {
                                Button { planUpsell = .importClients } label: {
                                    HStack(spacing: 8) {
                                        Label("Import clients from a spreadsheet or contacts", systemImage: "square.and.arrow.down").font(.callout)
                                        PlanLockPill(tier: Entitlements.requiredTier(for: .importClients))
                                    }
                                    .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 6)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 20)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(ScreenshotMode.anchor)
                .scrollDismissesKeyboard(.interactively)
                bottomBar
            }
            .background(PageBackdrop())
            .hideNavBar()
            .sheet(isPresented: $showNewClient) { AddCustomerSheet() }
            .sheet(isPresented: $showSeasonLinks) { SeasonLinksSheet() }
            .sheet(item: $planUpsell) { PlanUpsellSheet(feature: $0) }
            .sheet(item: $blast) { request in ClientBlastSheet(customerIDs: request.customerIDs, audienceName: request.name) }
            .sheet(isPresented: $showUpgrade) { BlastUpgradeSheet() }
            .task { _ = await model.syncBlastOptOuts() }
        }
    }

    // MARK: header numbers and filters

    private func statTiles(_ s: ClientDirectoryStats) -> some View {
        HStack(spacing: 10) {
            StatTile(title: "Clients", value: "\(s.total)", detail: "in your list", icon: "person.2.fill", tint: tint) { segment = .all }
            StatTile(title: "Active", value: "\(s.activeContracts)", detail: "contracts", icon: "doc.text.fill", tint: .teal) { segment = .activeContract }
            if model.data.can(.viewRevenue) {
                StatTile(title: "Owing", value: s.owed.cents == 0 ? "$0" : s.owed.formatted,
                         detail: s.owingCount == 0 ? "all paid" : "\(s.owingCount) client\(s.owingCount == 1 ? "" : "s")",
                         icon: "dollarsign.circle.fill", tint: s.owingCount == 0 ? .gray : .orange) { segment = .hasBalance }
            }
        }
        .fixedSize(horizontal: false, vertical: true)   // equal heights, so a long amount drawn smaller does not sit lower
    }

    private func filterBar(_ rows: [ClientRow]) -> some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ClientSegment.allCases.filter { $0 != .hasBalance || model.data.can(.viewRevenue) }, id: \.self) { s in
                        let count = ClientDirectory.filter(rows, segment: s).count
                        Button { segment = s } label: {
                            HStack(spacing: 6) {
                                Text(s.title)
                                Text("\(count)").foregroundStyle(segment == s ? Color.white.opacity(0.85) : Color.secondary)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(segment == s ? Color.white : Color.primary)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(segment == s ? tint : Look.pill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(segment == s ? .isSelected : [])
                    }
                }
            }
            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(ClientSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                Button(selecting ? "Done selecting" : "Select clients") { toggleSelecting() }
            } label: {
                Image(systemName: "arrow.up.arrow.down").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .frame(width: 38, height: 38).background(Look.pill, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .accessibilityLabel("Sort, now by \(sort.title.lowercased())")
        }
    }

    private func blastCard(_ shown: [ClientRow]) -> some View {
        let locked = !model.canUse(.clientBroadcasts)
        return HStack(spacing: 10) {
            Button { openBlast(ids: shown.map(\.id), name: segment == .all && query.isEmpty ? "All clients" : "\(segment.title) clients") } label: {
                Card(padding: 12) {
                    HStack(spacing: 14) {
                        IconTile(icon: "envelope.badge.fill", tint: .indigo, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("Email clients").font(.title3.weight(.semibold)).foregroundStyle(.primary)
                                if locked { PlanLockPill(tier: Entitlements.requiredTier(for: .clientBroadcasts)) }
                            }
                            Text("\(shown.filter(\.canEmail).count) of \(shown.count) shown can get email").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            Button { toggleSelecting() } label: {
                VStack(spacing: 4) {
                    Image(systemName: "checklist").font(.system(size: 20, weight: .semibold))
                    Text("Select").font(.caption.weight(.semibold))
                }
                .foregroundStyle(.primary).frame(width: 72).frame(maxHeight: .infinity)
                .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
                .shadow(color: Look.cardShadow, radius: 8, x: 0, y: 3)
                .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select clients to email")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var bottomBar: some View {
        if selecting {
            PinnedBottomBar(clearTabBar: true) {
                HStack(spacing: 10) {
                    Button("Cancel") { toggleSelecting() }
                        .font(.headline).foregroundStyle(.primary)
                        .padding(.horizontal, 22).frame(minHeight: Look.primaryHeight).background(Look.pill, in: Capsule())
                        .buttonStyle(.plain)
                    PrimaryBar(title: selected.isEmpty ? "Pick clients to email" : "Email \(selected.count) selected") {
                        openBlast(ids: Array(selected), name: "\(selected.count) selected client\(selected.count == 1 ? "" : "s")")
                    }
                    .disabled(selected.isEmpty).opacity(selected.isEmpty ? 0.5 : 1)
                }
            }
        } else if model.data.can(.editClients) {
            PinnedBottomBar(clearTabBar: true) {
                PrimaryBar(title: "Create Client") { showNewClient = true }
            }
        } else {
            Color.clear.frame(height: Look.tabBarClearance)
        }
    }

    private func toggleSelecting() {
        selecting.toggle()
        if !selecting { selected = [] }
    }

    private func openBlast(ids: [UUID], name: String) {
        guard model.canUse(.clientBroadcasts) else { showUpgrade = true; return }
        guard !ids.isEmpty else { return }
        let ordered = ClientBlast.audience(data: model.data, selected: Set(ids), now: Date())
        blast = BlastRequest(customerIDs: ordered, name: name)
    }

    // MARK: a client's card

    @ViewBuilder private func clientCard(_ row: ClientRow, site: Site?) -> some View {
        let isOn = selected.contains(row.id)
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                if selecting {
                    Button { if isOn { selected.remove(row.id) } else { selected.insert(row.id) } } label: { cardTop(row, check: isOn) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                } else {
                    NavigationLink { ClientDetailView(customerID: row.id).circleBack().pageBackground() } label: { cardTop(row, check: nil) }
                        .buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    consentIcons(row)
                    Spacer(minLength: 4)
                    if !selecting { quickActions(row, site: site) }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(isOn ? tint : .clear, lineWidth: 2))
    }

    private func cardTop(_ row: ClientRow, check: Bool?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if let check {
                Image(systemName: check ? "checkmark.circle.fill" : "circle").font(.title2)
                    .foregroundStyle(check ? tint : Color.secondary).padding(.top, 10)
            }
            AvatarView(name: row.name, size: 46)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 6)
                    if row.hasBalance {
                        Text(row.balance.formatted).font(.subheadline.weight(.bold)).foregroundStyle(row.isOverdue ? Color.orange : Color.primary)
                            .accessibilityLabel("Owes \(row.balance.formatted)\(row.isOverdue ? ", overdue" : "")")
                    }
                }
                Text(row.address.isEmpty ? "No address yet" : row.address + (row.siteCount > 1 ? "  +\(row.siteCount - 1) more" : ""))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    StatusPill(text: row.contractLabel ?? "No contract", color: row.hasContract ? .blue : .gray)
                    if let kind = row.serviceKind { StatusPill(text: kind.title, tone: .accent) }
                    if let last = row.lastService {
                        Text("Last \(last.formatted(.dateTime.month(.abbreviated).day()))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if check == nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4) }
        }
        .contentShape(Rectangle())
    }

    /// Email and text consent at a glance: filled and green when agreed, struck through when they asked to stop.
    private func consentIcons(_ row: ClientRow) -> some View {
        HStack(spacing: 10) {
            if row.optedOut {
                Label("Asked to stop", systemImage: "nosign").font(.caption.weight(.semibold)).foregroundStyle(Look.bad)
            } else {
                Image(systemName: row.emailConsent ? "envelope.fill" : "envelope")
                    .foregroundStyle(row.canEmail ? Color.green : .secondary)
                    .accessibilityLabel(row.emailConsent ? (row.canEmail ? "Agreed to email" : "Agreed to email, no valid address") : "No email consent")
                Image(systemName: row.smsConsent ? "message.fill" : "message")
                    .foregroundStyle(row.smsConsent ? Color.green : .secondary)
                    .accessibilityLabel(row.smsConsent ? "Agreed to texts" : "No text consent")
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder private func quickActions(_ row: ClientRow, site: Site?) -> some View {
        let digits = row.phone.filter { $0.isNumber || $0 == "+" }
        HStack(spacing: 0) {   // each circle's 44pt tap area leaves the same 8pt gap the circles had
            if row.hasDialablePhone, let url = URL(string: "tel:\(digits)") { action("phone.fill", "Call \(row.name)", url) }
            if row.hasDialablePhone, let url = URL(string: "sms:\(digits)") { action("message.fill", "Text \(row.name)", url) }
            if row.hasValidEmail, let url = URL(string: "mailto:\(row.email)") { action("envelope.fill", "Email \(row.name)", url) }
            if let site, let url = Self.directions(to: site, from: model.data.depot) { action("location.fill", "Directions to \(row.address)", url) }
        }
    }

    private func action(_ icon: String, _ label: String, _ url: URL) -> some View {
        Link(destination: url) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 36, height: 36).background(tint.opacity(0.15), in: Circle())
                .frame(width: 44, height: 44).contentShape(Circle())   // 44pt tap area, same 36pt circle
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// To the property's map location when it has one, otherwise to its address (as on the client's page), in the
    /// app picked under Navigate with (NavigationHandoff.swift).
    @MainActor static func directions(to site: Site, from depot: Coordinate?) -> URL? {
        let point = site.latitude.flatMap { lat in site.longitude.map { Coordinate(latitude: lat, longitude: $0) } }
        return NavigationHandoff.url(coordinate: point, address: site.address, from: depot)
    }
}

/// Which clients the email sheet opens for.
struct BlastRequest: Identifiable {
    let id = UUID()
    let customerIDs: [UUID]
    let name: String
}
#endif
