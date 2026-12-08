#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Ridgeline Ops Pro, phase 7: subcontractors.
// - SubHomeView: a sub's home. The routes sent to them (storm routes and saved routes) with each stop's address, gate
//   code and instructions, and Drive. No prices, clients or money anywhere (FeatureAccess.swift caps the rest).
// - SubMemberCard: on a sub's team page, company name, client phone switch, pay terms and statement.
// - SubPayTermsSheet: how a sub is paid (per push, per property, hourly, per storm, depth tiers, materials).
// - SubPayListView / SubPayStatementView: the office's statements, Mark as paid, CSV and PDF.
// - MySubPayView: the sub's own statement (what is owed to them, never what the customer is billed).

// MARK: - The sub's home

struct SubHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var drive: DriveRequest?
    @State private var problem: String?
    @State private var open: Set<UUID> = []

    private var cards: [SubRouteCard] { model.data.mySubRoutes }
    private var me: TeamMember? { model.data.currentMember }

    var body: some View {
        NavigationStack {
            AppPage(title: "My routes", icon: "map.fill", trailing: me?.company ?? me?.name ?? "") {
                if cards.isEmpty {
                    EmptyCard(icon: "map", title: "No routes yet",
                              message: "When the office sends you a route, it shows here with each stop's address and gate code.")
                }
                ForEach(cards) { card in routeCard(card) }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }
                CardGroup {
                    NavigationLink { MySubPayView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                        CardLinkRow(icon: "dollarsign.circle.fill", tint: .green, title: "My pay", detail: payLine)
                    }
                    .buttonStyle(.plain)
                    if model.data.allows(.timeClock) {
                        RowDivider()
                        NavigationLink { TimeClockView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                            CardLinkRow(icon: "clock.fill", tint: .orange, title: "Time clock", detail: "Clock in and out, and send in your week")
                        }
                        .buttonStyle(.plain)
                    }
                    RowDivider()
                    NavigationLink { ProofView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                        CardLinkRow(icon: "checkmark.seal.fill", tint: .teal, title: "Proof of service", detail: "Your visits and photos")
                    }
                    .buttonStyle(.plain)
                }
                Text("You see only the stops sent to you. Prices, invoices and other clients stay with the office.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
            .hideNavBar()
        }
        .driveModeCover(item: $drive)
    }

    private var payLine: String {
        guard let s = model.data.subOwnStatement else { return "Shows after the office's next sync" }
        return s.balanceAllTime.cents > 0 ? "\(s.balanceAllTime.formatted) owed to you" : "All paid up"
    }

    private func status(_ c: SubRouteCard) -> (String, Color) {
        switch c.kind {
        case .savedRoute: return ("Route", .blue)
        case .storm: return c.stormFinishedAt == nil ? ("Storm now", .orange) : ("Finished", .gray)
        }
    }

    @ViewBuilder private func routeCard(_ c: SubRouteCard) -> some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let state = status(c)
        let done = Set(model.data.visitLog.entries.map(\.record).filter { v in
            c.kind == .storm ? v.stormID == (c.stormName ?? "") : Calendar.current.isDateInToday(v.arrival)
        }.map(\.siteID))
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.name).font(.title2.weight(.bold))
                        Text(c.kind == .storm ? "Storm \(c.stormName ?? "")" : "Saved route").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(text: state.0, color: state.1)
                }
                HStack(spacing: 16) {
                    Label("\(c.stops.count) stop\(c.stops.count == 1 ? "" : "s")", systemImage: "mappin.and.ellipse")
                    Label("\(c.siteIDs.filter(done.contains).count) done", systemImage: "checkmark.circle")
                    if let inches = c.expectedInches, inches > 0 { Label(String(format: "%g in", inches), systemImage: "snowflake") }
                }
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                if c.kind == .savedRoute || c.stormFinishedAt == nil {
                    PrimaryActionButton(title: "Drive this route", icon: "steeringwheel") { start(c) }
                }
                Button {
                    withAnimation { if open.contains(c.id) { open.remove(c.id) } else { open.insert(c.id) } }
                } label: {
                    HStack {
                        Text(open.contains(c.id) ? "Hide stops" : "Show stops").font(.title3.weight(.medium))
                        Spacer()
                        Image(systemName: open.contains(c.id) ? "chevron.up" : "chevron.down")
                    }
                    .foregroundStyle(tint).padding(.vertical, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open.contains(c.id) || ScreenshotMode.shot == "subRoutes" {
                    ForEach(Array(c.stops.enumerated()), id: \.element.siteID) { i, stop in
                        RowDivider()
                        stopRow(i + 1, stop, done: done.contains(stop.siteID))
                    }
                }
            }
        }
    }

    private func stopRow(_ n: Int, _ s: SubStopCard, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Look.pill).frame(width: 34, height: 34)
                if done { Image(systemName: "checkmark").font(.headline).foregroundStyle(.white) } else { Text("\(n)").font(.headline) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(RouteText.addressLines(s.address).street).font(.title3.weight(.semibold))
                if !s.instructions.isEmpty {
                    Label(s.instructions, systemImage: "key.fill").font(.callout).foregroundStyle(.primary)
                }
                if !s.services.isEmpty {
                    Text(s.services.map(\.name).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                if let phone = s.clientPhone, let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                    Link(destination: url) { Label(phone, systemImage: "phone.fill").font(.callout.weight(.semibold)) }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func start(_ c: SubRouteCard) {
        problem = nil
        switch c.kind {
        case .storm:
            if let req = model.prepareStormRouteDrive(c.routeID) { drive = req } else { problem = model.notice ?? "This storm route could not open. Pull down to sync and try again." }
        case .savedRoute:
            if model.data.savedRoutes.contains(where: { $0.id == c.routeID }) {
                drive = DriveRequest(day: Date(), savedRouteID: c.routeID)
            } else {
                problem = "This route has not reached your phone yet. Open the app again with signal to sync it."
            }
        }
    }
}

// MARK: - On the sub's team page (owner side)

struct SubMemberCard: View {
    @Environment(AppModel.self) private var model
    let member: TeamMember
    @State private var company = ""
    @State private var loaded = false
    @State private var editingTerms = false
    @State private var message: String?

    var body: some View {
        CardGroup(title: "Subcontractor",
                  footer: "They see only the stops you send them: address, gate code, instructions, services (no prices), site notes and site maps. Never invoices, quotes, contracts or other clients.") {
            PillField(label: "Company", optional: true, placeholder: "Northside Plowing LLC", text: $company)
            if company.trimmingCharacters(in: .whitespacesAndNewlines) != (member.company ?? "") {
                SecondaryActionButton(title: "Save company name") {
                    message = model.setSubcontractorDetails(company: company, showsClientPhone: member.subShowsClientPhone == true, forMember: member.id)
                }
            }
            RowDivider()
            Toggle(isOn: Binding(get: { member.subShowsClientPhone == true }, set: { on in
                message = model.setSubcontractorDetails(company: member.company, showsClientPhone: on, forMember: member.id)
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show the client's phone at the stop").font(.title3)
                    Text("Only the phone number. Never their name, email or notes.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if model.data.canManageSubPay {
                RowDivider()
                Button { editingTerms = true } label: {
                    CardLinkRow(icon: "dollarsign.circle.fill", tint: .green, title: "How they are paid",
                                detail: (member.subPayTerms ?? SubPayTerms()).summaryLines.joined(separator: " · "))
                }
                .buttonStyle(.plain)
                RowDivider()
                NavigationLink { SubPayStatementView(memberID: member.id).environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                    CardLinkRow(icon: "doc.text.fill", tint: .indigo, title: "Pay statement",
                                detail: model.data.subStatement(memberID: member.id).map { "\($0.balanceAllTime.formatted) owed" })
                }
                .buttonStyle(.plain)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            company = member.company ?? ""
        }
        .sheet(isPresented: $editingTerms) { SubPayTermsSheet(memberID: member.id) }
    }
}

// MARK: - Pay terms

struct SubPayTermsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let memberID: UUID

    @State private var perPush = ""
    @State private var perVisit = ""
    @State private var hourly = ""
    @State private var perStorm = ""
    @State private var tier1Inches = ""
    @State private var tier1 = ""
    @State private var tier2Inches = ""
    @State private var tier2 = ""
    @State private var deeper = ""
    @State private var salt = ""
    @State private var treated = ""
    @State private var iceMelt = ""
    @State private var brine = ""
    @State private var requirePhotos = false
    @State private var note = ""
    @State private var problem: String?
    @State private var loaded = false

    private var member: TeamMember? { model.data.team.first { $0.id == memberID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CircleButton(icon: "xmark", label: "Cancel") { dismiss() }
                Spacer()
                Text("How \(member?.name ?? "they") get paid").font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                CircleButton(icon: "checkmark", label: "Save") { save() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(title: "Per job", footer: "Fill in the ones you use. They add up: $45 a push plus salt, for example.") {
                    PillField(label: "Per push ($)", optional: true, placeholder: "45", text: $perPush, kind: .number)
                    PillField(label: "Per property, once per storm ($)", optional: true, placeholder: "60", text: $perVisit, kind: .number)
                    PillField(label: "Per hour on site ($)", optional: true, placeholder: "65", text: $hourly, kind: .number)
                    PillField(label: "Flat per storm ($)", optional: true, placeholder: "150", text: $perStorm, kind: .number)
                }
                CardGroup(title: "By snow depth", footer: "Per push, by the depth the crew records at the stop.") {
                    HStack(spacing: 10) {
                        PillField(label: "Up to (in)", placeholder: "4", text: $tier1Inches, kind: .number)
                        PillField(label: "Pay ($)", placeholder: "45", text: $tier1, kind: .number)
                    }
                    HStack(spacing: 10) {
                        PillField(label: "Up to (in)", placeholder: "8", text: $tier2Inches, kind: .number)
                        PillField(label: "Pay ($)", placeholder: "65", text: $tier2, kind: .number)
                    }
                    PillField(label: "Deeper than that ($)", optional: true, placeholder: "90", text: $deeper, kind: .number)
                }
                CardGroup(title: "Materials they buy", footer: "Reimbursed for what they log at each stop.") {
                    PillField(label: "Rock salt ($ per lb)", optional: true, placeholder: "0.12", text: $salt, kind: .number)
                    PillField(label: "Treated salt ($ per lb)", optional: true, placeholder: "0.18", text: $treated, kind: .number)
                    PillField(label: "Ice melt ($ per bag)", optional: true, placeholder: "22", text: $iceMelt, kind: .number)
                    PillField(label: "Liquid brine ($ per gal)", optional: true, placeholder: "0.25", text: $brine, kind: .number)
                }
                CardGroup {
                    Toggle("Hold pay for a visit without before and after photos", isOn: $requirePhotos).font(.title3)
                    PillNotes(label: "Note", placeholder: "Paid every two weeks by check", text: $note)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .onAppear(perform: load)
    }

    private func load() {
        guard !loaded, let t = member?.subPayTerms else { loaded = true; return }
        loaded = true
        requirePhotos = t.requirePhotos
        note = t.note
        for rule in t.rules {
            switch rule {
            case .perPush(let m): perPush = SubPayText.typed(m)
            case .perVisit(let m), .perLot(let m): perVisit = SubPayText.typed(m)
            case .hourly(let m): hourly = SubPayText.typed(m)
            case .perStorm(let m): perStorm = SubPayText.typed(m)
            case .perInch(let tiers):
                let s = SubPayInchTier.sorted(tiers)
                let limited = s.filter { $0.upToInches != nil }
                if let a = limited.first { tier1Inches = String(format: "%g", a.upToInches ?? 0); tier1 = SubPayText.typed(a.amount) }
                if limited.count > 1 { tier2Inches = String(format: "%g", limited[1].upToInches ?? 0); tier2 = SubPayText.typed(limited[1].amount) }
                if let open = s.first(where: { $0.upToInches == nil }) { deeper = SubPayText.typed(open.amount) }
            case .materials(let rates):
                for r in rates {
                    switch r.type {
                    case .rockSalt: salt = SubPayText.typed(r.rate)
                    case .treatedSalt: treated = SubPayText.typed(r.rate)
                    case .iceMelt: iceMelt = SubPayText.typed(r.rate)
                    case .liquidBrine: brine = SubPayText.typed(r.rate)
                    default: break
                    }
                }
            case .percentOfJob: break
            }
        }
    }

    private func save() {
        func amount(_ text: String, _ what: String) throws -> Money? {
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            guard let m = SubPayText.money(text) else { throw SubPayTermsInputError(message: "\(what) must be a plain amount, like 45 or 0.12.") }
            return m
        }
        do {
            var rules: [PayRule] = []
            if let m = try amount(perPush, "Per push") { rules.append(.perPush(m)) }
            if let m = try amount(perVisit, "Per property") { rules.append(.perVisit(m)) }
            if let m = try amount(hourly, "Per hour") { rules.append(.hourly(m)) }
            if let m = try amount(perStorm, "Per storm") { rules.append(.perStorm(m)) }
            var tiers: [SubPayInchTier] = []
            for (inches, pay) in [(tier1Inches, tier1), (tier2Inches, tier2)] {
                guard let m = try amount(pay, "Depth pay") else { continue }
                guard let i = SubPayText.inches(inches) else { throw SubPayTermsInputError(message: "Say up to how many inches each depth pay is for.") }
                tiers.append(SubPayInchTier(upToInches: i, amount: m))
            }
            if let m = try amount(deeper, "Deeper pay") { tiers.append(SubPayInchTier(upToInches: nil, amount: m)) }
            if !tiers.isEmpty { rules.append(.perInch(tiers)) }
            var rates: [SubMaterialRate] = []
            if let m = try amount(salt, "Rock salt") { rates.append(SubMaterialRate(type: .rockSalt, unit: .pounds, rate: m)) }
            if let m = try amount(treated, "Treated salt") { rates.append(SubMaterialRate(type: .treatedSalt, unit: .pounds, rate: m)) }
            if let m = try amount(iceMelt, "Ice melt") { rates.append(SubMaterialRate(type: .iceMelt, unit: .bags, rate: m)) }
            if let m = try amount(brine, "Liquid brine") { rates.append(SubMaterialRate(type: .liquidBrine, unit: .gallons, rate: m)) }
            if !rates.isEmpty { rules.append(.materials(rates)) }
            let terms = SubPayTerms(rules: rules, requirePhotos: requirePhotos, note: String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)))
            problem = model.setSubPayTerms(rules.isEmpty && note.isEmpty && !requirePhotos ? nil : terms, forMember: memberID)
            if problem == nil { dismiss() }
        } catch let e as SubPayTermsInputError {
            problem = e.message
        } catch {
            problem = "Could not save."
        }
    }
}

private struct SubPayTermsInputError: Error { let message: String }

// MARK: - Statements (office)

/// Every subcontractor with what is owed to them.
struct SubPayListView: View {
    @Environment(AppModel.self) private var model
    /// After a downgrade from Crew: statements stay to look at and export, without Mark as paid (PlanGateViews.swift).
    @Environment(\.planReadOnly) private var readOnly

    var body: some View {
        AppPage(title: "Subcontractor pay", icon: "dollarsign.circle.fill") {
            let subs = model.data.subcontractors
            if subs.isEmpty {
                EmptyCard(icon: "person.2", title: "No subcontractors", message: "Add one in Team with the Subcontractor role.")
            }
            ForEach(subs) { m in
                let s = model.data.subStatement(memberID: m.id)
                NavigationLink { SubPayStatementView(memberID: m.id).environment(\.planReadOnly, readOnly).environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                    Card(padding: 14) {
                        HStack(spacing: 14) {
                            AvatarView(name: m.company ?? m.name, size: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.company ?? m.name).font(.headline).foregroundStyle(.primary)
                                Text("\(s?.storms.count ?? 0) storm\(s?.storms.count == 1 ? "" : "s") · \(m.name)").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text((s?.balanceAllTime ?? .zero).formatted).font(.headline).foregroundStyle(.primary)
                                Text("owed").font(.footnote).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

enum SubPayPeriod: String, CaseIterable, Hashable {
    case all, thisMonth, lastMonth, thisYear
    var title: String {
        switch self {
        case .all: return "All"
        case .thisMonth: return "Month"
        case .lastMonth: return "Last month"
        case .thisYear: return "Year"
        }
    }
    func interval(now: Date, calendar: Calendar = .current) -> DateInterval? {
        switch self {
        case .all: return nil
        case .thisMonth: return calendar.dateInterval(of: .month, for: now)
        case .lastMonth: return calendar.date(byAdding: .month, value: -1, to: now).flatMap { calendar.dateInterval(of: .month, for: $0) }
        case .thisYear: return calendar.dateInterval(of: .year, for: now)
        }
    }
}

/// One sub's statement for the office: per storm and per period, Mark as paid, CSV and PDF.
struct SubPayStatementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.planReadOnly) private var readOnly
    let memberID: UUID
    @State private var period: SubPayPeriod = .all
    @State private var paying = false
    @State private var editingTerms = false
    @State private var files: (csv: URL?, pdf: URL?)?

    var body: some View {
        let statement = model.data.subStatement(memberID: memberID, interval: period.interval(now: Date()))
        AppPage(title: "Pay statement", icon: "doc.text.fill") {
            if let name = statement?.displayName {
                Text(name).font(.title3.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
            PillChoice(options: SubPayPeriod.allCases.map { ($0, $0.title, String?.none) }, selection: $period)
            if let s = statement {
                SubStatementBody(statement: s)
                if model.data.canManageSubPay && !readOnly {
                    PrimaryActionButton(title: "Mark as paid", icon: "checkmark.circle") { paying = true }
                    SecondaryActionButton(title: "How they are paid", icon: "slider.horizontal.3") { editingTerms = true }
                }
                exportButtons(s)
            } else {
                EmptyCard(icon: "person.slash", title: "Not on the team", message: "This person is no longer a subcontractor here.")
            }
        }
        .sheet(isPresented: $paying) { MarkSubPaidSheet(memberID: memberID) }
        .sheet(isPresented: $editingTerms) { SubPayTermsSheet(memberID: memberID) }
        .onChange(of: period) { files = nil }
    }

    @ViewBuilder private func exportButtons(_ s: SubStatement) -> some View {
        if let files {
            HStack(spacing: 10) {
                if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
                if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
            }
        } else {
            SecondaryActionButton(title: "Export CSV and PDF", icon: "square.and.arrow.up") { files = model.subStatementFiles(s) }
        }
    }
}

func exportLabel(_ title: String, _ icon: String) -> some View {
    Label("Share \(title)", systemImage: icon).font(.title3.weight(.semibold)).foregroundStyle(.primary)
        .frame(maxWidth: .infinity).padding(.vertical, 16).background(Look.pill, in: Capsule())
}

/// What a statement shows: totals, each storm with its items and visits, and the payments. Holds no customer price.
struct SubStatementBody: View {
    let statement: SubStatement

    var body: some View {
        let s = statement
        Card {
            HStack(alignment: .top) {
                total("Owed", s.owed)
                Spacer()
                total("Paid", s.paid)
                Spacer()
                total("Balance", s.balance, color: s.balance.cents > 0 ? .orange : .green)
            }
        }
        if s.held.cents > 0 {
            Label("\(s.held.formatted) is held for visits without before and after photos.", systemImage: "camera.badge.ellipsis")
                .font(.callout).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
        }
        if s.unappliedCredit.cents > 0 {
            Text("\(s.unappliedCredit.formatted) paid ahead counts toward the next storm.").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
        }
        if !s.terms.isEmpty {
            CardGroup(title: "Pay terms") {
                ForEach(s.terms, id: \.self) { Text($0).font(.callout) }
            }
        }
        if s.storms.isEmpty {
            EmptyCard(icon: "snowflake", title: "No visits in this period", message: "Completed visits logged by this subcontractor show here, by storm.")
        }
        ForEach(s.storms) { storm in
            CardGroup(title: storm.title) {
                HStack(spacing: 8) {
                    Text(storm.start.formatted(date: .abbreviated, time: .omitted)).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(text: storm.balance.cents <= 0 ? "Paid" : (storm.paid.cents > 0 ? "Part paid" : "Owed"),
                               color: storm.balance.cents <= 0 ? .green : .orange)
                }
                ForEach(Array(storm.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.label).font(.callout.weight(.medium))
                            if !item.detail.isEmpty { Text(item.detail).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text(item.amount.formatted).font(.callout.weight(.semibold)).monospacedDigit()
                    }
                }
                RowDivider()
                ForEach(storm.visits.prefix(12)) { v in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(RouteText.addressLines(v.address).street).font(.callout)
                            Text([v.arrival.formatted(date: .omitted, time: .shortened), v.depthInches > 0 ? String(format: "%g in", v.depthInches) : "",
                                  v.crewNames.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                            if let held = v.heldReason { Text(held).font(.footnote).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Text(v.amount.formatted).font(.callout).monospacedDigit().foregroundStyle(v.heldReason == nil ? Color.primary : Color.orange)
                    }
                }
                if storm.visits.count > 12 {
                    Text("And \(storm.visits.count - 12) more visits (all in the CSV and PDF).").font(.footnote).foregroundStyle(.secondary)
                }
                RowDivider()
                FactRow(label: "Owed", value: storm.owed.formatted)
                FactRow(label: "Paid", value: storm.paid.formatted)
                FactRow(label: "Balance", value: storm.balance.formatted, valueColor: storm.balance.cents > 0 ? .orange : .green)
            }
        }
        if !s.payments.isEmpty {
            CardGroup(title: "Payments") {
                ForEach(Array(s.payments.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { RowDivider() }
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.paidAt.formatted(date: .abbreviated, time: .omitted)).font(.callout.weight(.medium))
                            Text([p.stormName.map { "Storm \($0)" } ?? "Oldest first", p.method, p.note].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(p.amount.formatted).font(.callout.weight(.semibold)).monospacedDigit()
                    }
                }
            }
        }
    }

    private func total(_ label: String, _ m: Money, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            CapsLabel(text: label)
            Text(m.formatted).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(color).minimumScaleFactor(0.6).lineLimit(1)
        }
    }
}

/// Records a payment to a sub.
struct MarkSubPaidSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let memberID: UUID
    @State private var amount = ""
    @State private var storm = ""
    @State private var method = ""
    @State private var note = ""
    @State private var paidAt = Date()
    @State private var problem: String?
    @State private var loaded = false

    private var open: [SubStormPay] { model.data.subStormPays(memberID: memberID).storms.filter { $0.balance.cents > 0 } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CircleButton(icon: "xmark", label: "Cancel") { dismiss() }
                Spacer()
                Text("Mark as paid").font(.title3.weight(.semibold))
                Spacer()
                CircleButton(icon: "checkmark", label: "Save") { save() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(footer: "A payment for a storm goes to that storm. Otherwise it pays the oldest storms first.") {
                    PillField(label: "Amount ($)", required: true, placeholder: "450", text: $amount, kind: .number)
                    PillMenu(label: "For", options: [("", "Oldest storms first")] + open.map { ($0.key, "\($0.title) · \($0.balance.formatted) owed") },
                             selection: $storm)
                    DatePicker("Paid on", selection: $paidAt, displayedComponents: .date).font(.title3)
                    PillField(label: "How", optional: true, placeholder: "Check 1042, Zelle, cash", text: $method)
                    PillNotes(label: "Note", placeholder: "", text: $note)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let owed = model.data.subStatement(memberID: memberID)?.balanceAllTime ?? .zero
            amount = SubPayText.typed(owed)
        }
        .onChange(of: storm) { _, key in
            if let s = open.first(where: { $0.key == key }) { amount = SubPayText.typed(s.balance) }
        }
    }

    private func save() {
        guard let m = SubPayText.money(amount) else { problem = "Type the amount paid, like 450 or 450.00."; return }
        problem = model.recordSubPayment(memberID: memberID, amount: m, paidAt: paidAt, method: method, note: note, stormName: storm.isEmpty ? nil : storm)
        if problem == nil { dismiss() }
    }
}

// MARK: - The sub's own statement

struct MySubPayView: View {
    @Environment(AppModel.self) private var model
    @State private var files: (csv: URL?, pdf: URL?)?

    var body: some View {
        AppPage(title: "My pay", icon: "dollarsign.circle.fill", trailing: model.data.subOwnStatement?.displayName ?? "") {
            if let s = model.data.subOwnStatement {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        CapsLabel(text: "Owed to you")
                        Text(s.balanceAllTime.formatted).font(.system(size: 44, weight: .bold, design: .rounded))
                        Text("What \(model.data.companyName.isEmpty ? "the office" : model.data.companyName) owes you for your visits, less what they have paid.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                SubStatementBody(statement: s)
                if let files {
                    HStack(spacing: 10) {
                        if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
                        if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
                    }
                } else {
                    SecondaryActionButton(title: "Export CSV and PDF", icon: "square.and.arrow.up") { files = model.subStatementFiles(s) }
                }
            } else {
                EmptyCard(icon: "dollarsign.circle", title: "No statement yet",
                          message: "Your statement shows here after the office's phone syncs. It lists your visits by storm, what you are owed and what was paid.")
            }
        }
    }
}
#endif
