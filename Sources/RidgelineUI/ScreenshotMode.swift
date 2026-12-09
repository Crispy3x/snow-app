#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: launching with `-uiShot <name>` fills the app with sample data and opens one screen, so the
/// build machine can take a picture of every screen. It never runs in App Store builds.
enum ScreenshotMode {
    static var shot: String? {
        #if DEBUG
        let s = UserDefaults.standard.string(forKey: "uiShot")
        return (s?.isEmpty ?? true) ? nil : s
        #else
        return nil
        #endif
    }
    static var light: Bool { UserDefaults.standard.bool(forKey: "uiLight") }
    /// The first-run question a screenshot starts on (`-uiStep 2`); -1, the intro, in normal use.
    static var onboardingStep: Int {
        guard shot == "onboarding", let raw = UserDefaults.standard.string(forKey: "uiStep"), let n = Int(raw) else { return -1 }
        return min(max(n, -1), Onboarding.steps.count - 1)
    }
    /// `-uiAnchor 0.5` starts scrolling pages half-way down, `1` at the bottom, so long pages can be photographed in parts.
    static var anchor: UnitPoint? {
        #if DEBUG
        let y = UserDefaults.standard.double(forKey: "uiAnchor")
        return y > 0 ? UnitPoint(x: 0.5, y: min(y, 1)) : nil
        #else
        return nil
        #endif
    }

    /// `-uiOptimize YES` with a route picture: the "Optimizing route" card stays up (RoutePlannerView.swift).
    static var showOptimizing: Bool {
        #if DEBUG
        return shot != nil && UserDefaults.standard.bool(forKey: "uiOptimize")
        #else
        return false
        #endif
    }

    /// The route planner's panel height for the route pictures: mostly map, the usual half, or the full stop list.
    static var routeDetent: PresentationDetent {
        switch shot {
        case "routeMap": return .height(220)
        case "routeList": return .large
        default: return .medium
        }
    }

    /// A full morning of residential stops for the route pictures, already put in the best order.
    static func addRouteDay(_ d: inout AppData, today: Date, at: (Int, Int, Int) -> Date) {
        let homes: [(String, String, Double, Double)] = [
            ("Chris Walker", "18 Juniper Ln", 0.022, 0.018), ("Megan Hart", "305 Cedar Ave", 0.026, 0.004),
            ("Tom Nguyen", "42 Hawthorne Dr", 0.034, -0.008), ("Lisa Romero", "9 Aspen Way", 0.012, -0.036),
            ("Ben Carter", "77 Willow St", -0.004, -0.042), ("Ava Brooks", "260 Summit Ave", -0.016, -0.018),
            ("Ryan Patel", "15 Lakeview Ter", -0.026, 0.006), ("Grace Kim", "88 River Rd", -0.030, 0.026),
            ("Jake Olson", "131 Prairie Ct", -0.012, 0.052), ("Nora Fields", "6 Elmwood Pl", 0.006, 0.048),
            ("Eli Turner", "402 Pine St", 0.044, 0.036), ("Zoe Martin", "51 Spruce Rd", 0.050, -0.020),
            ("Owen Price", "23 Ridge Ct", 0.002, 0.024), ("Mia Lopez", "70 Harbor Ln", -0.036, -0.032),
        ]
        for (i, h) in homes.enumerated() {
            let c = Customer(name: h.0, phone: AppData.samplePhone)
            let s = Site(customerID: c.id, address: "\(h.1), Minneapolis, MN", latitude: AppData.sampleYard.latitude + h.2,
                         longitude: AppData.sampleYard.longitude + h.3, priority: 3, triggerInches: 2)
            d.customers.append(c)
            d.sites.append(s)
            _ = try? d.addJob(title: i % 4 == 3 ? "Plow and salt" : "Plow driveway", kind: .snowPlowing, customerID: c.id,
                              siteID: s.id, start: at(0, 11, i * 15), durationMinutes: 15, now: Date())
        }
        d.routeSettings.defaultBreak = RouteBreak(minutes: 30, afterHours: 3)
        let stops = d.plannerStops(on: today)
        guard let start = d.routeStartCoordinate ?? stops.first?.coordinate else { return }
        let plan = RouteDayPlanner.optimize(stops: stops, start: start, end: d.routeFinishCoordinate(start: start),
                                            startTime: d.routeStartTime(on: today), breakRule: d.routeSettings.defaultBreak,
                                            provider: HaversineDriveTime())
        d.setRouteOrder(plan.stops.map(\.stop.id), on: today, optimized: true)
    }

    /// Drive mode's picture: the first stop has a gate code and a note from the last visit, as a crew would see them.
    static func addDriveNotes(_ d: inout AppData, today: Date) {
        guard let first = d.orderedPlannerStops(on: today).first,
              let siteID = d.jobs.first(where: { $0.id == first.id })?.siteID else { return }
        try? d.setSiteInstructions(siteID: siteID, instructions: "Gate code 4411. Pile snow left of the garage, not on the lawn.")
        if let i = d.sites.firstIndex(where: { $0.id == siteID }) {   // the field log's services and spread rate (FieldFlowViews.swift)
            d.sites[i].services = ["Plow driveway", "Shovel walks", "Salt walks and steps"].map { PropertyServiceItem(name: $0) }
            d.sites[i].saltAreaSqFt = 2_500
        }
        d.visitLog.append(VisitRecord(siteID: siteID, crewMemberName: "Sam", stormID: "Sample storm", arrival: today.addingTimeInterval(-3 * 86_400),
                                      note: "Dog in the back yard. Close the side gate."))
    }

    /// The Invoices picture: besides the paid, sent and overdue ones every shot has, a part-paid invoice and a draft.
    static func addInvoiceSamples(_ d: inout AppData, prices: [ServicePrice]) {
        guard prices.count > 1 else { return }
        let rest = Array(d.customers.dropFirst(3).prefix(2))
        for (i, c) in rest.enumerated() {
            let picks = [QuickInvoicePick(service: prices[(i + 1) % prices.count], quantity: 2 + i)]
            let issued = Date().addingTimeInterval(Double(-i - 2) * 86_400)
            guard let inv = try? d.createQuickInvoice(customerID: c.id, picks: picks, now: issued),
                  let idx = d.invoices.firstIndex(where: { $0.id == inv.id }) else { continue }
            if i == 0 {
                try? d.invoices[idx].markSent(at: issued)
                try? d.invoices[idx].record(ManualPayment(amount: Money(cents: inv.total.cents / 2), date: Date(), method: .card))
            }
        }
    }

    /// Screens shown on their own, outside the main shell.
    static let standalone: Set<String> = Set<String>(["welcome", "onboarding", "clientDetail", "invoices", "quickInvoice", "jobEditor", "jobDetail", "invoiceDetail", "stormStart", "addMember", "paywall", "timeClockPin", "crewClockIn", "memberPin", "timesheetEdit", "reports", "transactions", "customers", "broadcast", "taxCurrency", "propertyDetails", "stormFromRoutes", "stormBoard", "stormRouteStops", "crewMap", "quoteEditor", "stormBatch", "stripeSettings", "proofWeather", "claimPacket", "claimPacketPDF", "noticeSettings", "reportQueue", "subMyPay", "subPay", "timesheetApproval", "timesheetPDF", "bulkImportMap", "bulkImportCheck", "stormReports", "propertyReport", "quickBooks", "planLocked", "planSeatLimit", "planClientLimit", "planSettings", "planReadOnly"]).union(pricingShots)
        .union(accountSyncShots)   // ScreenshotMode+AccountSync.swift

    @MainActor static func prepare(_ model: AppModel) {
        guard let shot else { return }
        if shot == "welcome" { if light { model.data.profile.appearance = "light" }; return }
        var d = AppData()
        d.subscription = .startTrial(at: Date().addingTimeInterval(-2 * 86_400))
        try? d.startOwnerSessionWithoutLogin(now: Date())
        if shot == "onboarding" { if light { d.profile.appearance = "light" }; model.data = d; return }
        d.companyName = "Ridge Plow & Lawn"
        d.profile.onboardingCompletedAt = Date()
        d.profile.services = [.snowPlowing, .salting, .mowing]
        if light { d.profile.appearance = "light" }
        if shot != "tutorial" { d.tutorialsSeen = ["owner"] }
        d.grantAssistantConsent(now: Date())
        model.data = d
        model.loadDemoData()
        d = model.data
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(byAdding: .minute, value: hour * 60 + minute, to: cal.date(byAdding: .day, value: dayOffset, to: today) ?? today) ?? today
        }
        let plan: [(Int, Int, Int, String, JobKind)] = [(0, 7, 30, "Plow and salt", .snowPlowing), (0, 8, 15, "Plow driveway", .snowPlowing),
                                                        (0, 9, 0, "Plow lot", .snowPlowing), (0, 10, 30, "Salt walkways", .salting),
                                                        (1, 8, 0, "Fall cleanup", .cleanup), (1, 13, 0, "Mow and trim", .lawnCare), (3, 9, 0, "Plow and salt", .snowPlowing)]
        for (i, p) in plan.enumerated() where !d.sites.isEmpty {
            let site = d.sites[i % d.sites.count]
            _ = try? d.addJob(title: p.3, kind: p.4, customerID: site.customerID, siteID: site.id, start: at(p.0, p.1, p.2),
                              durationMinutes: 45, now: Date())
        }
        if let first = d.jobs.first { try? d.setJobStatus(.done, id: first.id) }
        if shot.hasPrefix("route") || shot.hasPrefix("drive") { addRouteDay(&d, today: today, at: at) }
        if shot.hasPrefix("drive") { addDriveNotes(&d, today: today) }
        if shot == "savedRoutes" || shot == "aiRoute" { addRouteDay(&d, today: today, at: at) }   // SavedRoutesViews.swift
        if shot == "savedRoutes" { addSavedRouteSamples(&d) }
        if Self.stormDispatchShots.contains(shot) { addStormDispatchSamples(&d, today: today) }   // StormDispatchViews.swift
        _ = try? d.addJob(title: "Order more salt", start: at(0, 15), isTask: true, now: Date())
        let prices = d.priceList
        for (i, c) in d.customers.prefix(3).enumerated() where !prices.isEmpty {
            let picks = [QuickInvoicePick(service: prices[i % prices.count], quantity: i + 1)]
            if let inv = try? d.createQuickInvoice(customerID: c.id, picks: picks, now: Date().addingTimeInterval(Double(-i) * 9 * 86_400)),
               let idx = d.invoices.firstIndex(where: { $0.id == inv.id }) {
                try? d.invoices[idx].markSent(at: Date().addingTimeInterval(Double(-i) * 9 * 86_400))
                if i == 0 { try? d.invoices[idx].record(ManualPayment(amount: inv.total, date: Date().addingTimeInterval(-86_400), method: .check)) }
            }
        }
        if shot == "invoices" { addInvoiceSamples(&d, prices: prices) }
        if shot == "quotes" || shot == "quoteEditor" { addAgreementQuoteSample(&d) }   // AgreementViews.swift
        if shot == "stormBatch" { addStormBatchSamples(&d) }
        if shot == "stripeSettings" { addCardPaymentSample(&d) }
        if Self.claimShots.contains(shot) { addAgreementQuoteSample(&d); addClaimSamples(&d) }   // ScreenshotMode+Claim.swift
        if CustomerNoticeSamples.shots.contains(shot) { CustomerNoticeSamples.add(&d) }            // CustomerNoticeViews.swift
        if shot == "weather" {
            // Four big lots with deeper triggers, so the snowfall card shows some sites still under theirs.
            let lots: [(String, String)] = [("Northgate Mall", "2400 Northgate Dr"), ("St. Mary's Church", "55 Chapel Rd"),
                                            ("Riverside Apartments", "300 River Pkwy"), ("Hilltop Storage", "18 Summit Ln")]
            for (i, lot) in lots.enumerated() {
                let c = Customer(name: lot.0, phone: AppData.samplePhone)
                d.customers.append(c)
                d.sites.append(Site(customerID: c.id, address: lot.1, latitude: AppData.sampleYard.latitude - 0.02 + Double(i) * 0.01,
                                    longitude: AppData.sampleYard.longitude + 0.05, priority: 2, triggerInches: 6))
            }
        }
        if shot.hasPrefix("timeClock") || shot == "memberPin" || shot == "timesheetEdit" || shot == "crewClockIn" { addClockTeam(&d) }
        if shot == "crewClockIn" { addCrewLead(&d) }
        if shot == "timesheetEdit" { addEditedShift(&d, today: today) }
        if shot == "reports" { ReportsSample.add(to: &d, now: Date()) }   // ReportsSnapshot.swift: fifteen months of made-up numbers
        if shot == "customers" || shot == "broadcast" || shot == "clients" { addBlastSamples(&d) }   // ClientsPage.swift
        if shot == "transactions" { addLedgerSamples(&d, at: at) }   // TransactionsView.swift
        if shot == "clientDetail" || shot == "propertyDetails" { addPropertyDetailsSample(&d) }   // PropertyDetailsViews.swift
        if shot == "taxCurrency", let mn = TaxSuggestion.suggest(country: "US", region: "MN") {   // TaxCurrencySettingsView.swift
            var t = TaxSettings(taxID: "MN Tax ID 1234567")
            t.adopt(mn, force: true)
            t.enabled = true
            d.profile.taxSettings = t
            d.profile.currencySettings = CurrencySettings(code: "USD", source: .suggested)
        }
        // Home with nothing scheduled today (`-uiNoJobs YES`): the empty card must scroll clear of Plan route.
        if UserDefaults.standard.bool(forKey: "uiNoJobs") { d.jobs.removeAll() }
        model.data = d
        if shot == "weather" || shot == "stormFromRoutes" { model.useSampleWeather() }   // AppModel+Weather.swift: a storm day, never fetched
        if shot == "notifications" || shot == "notificationSettings" { addNotificationSamples(model) }   // ActivityNotifier.swift
        if shot == "aiRoute" { addAssistantRouteSample(model) }   // SavedRoutesViews.swift
        if phase7Shots.contains(shot) { addPhase7Samples(model) }   // ScreenshotMode+Phase7.swift
        if phase8Shots.contains(shot) { addPhase8Samples(model) }   // ScreenshotMode+Phase8.swift
        if phase9Shots.contains(shot) { addPhase9Samples(model) }   // ScreenshotMode+Phase9.swift
        if accountSyncShots.contains(shot) { addAccountSyncSamples(model) }   // ScreenshotMode+AccountSync.swift
        if shot == "assistant" { addBobSamples(model) }   // ScreenshotMode+Bob.swift
    }

    static let stormDispatchShots: Set<String> = ["stormFromRoutes", "stormBoard", "stormRouteStops", "crewMap", "stormBatch"]

    /// The quote editor's picture: a seasonal agreement with per-push overage, salt by the pound, an optional roof rake,
    /// a 25% deposit and three installments, for the first client.
    @MainActor static func addAgreementQuoteSample(_ d: inout AppData) {
        guard let c = d.customers.first else { return }
        var a = AgreementTerms(lines: [
            AgreementLine(kind: .seasonal, title: "Seasonal driveway and walks", amount: Money(dollars: 1150)),
            AgreementLine(kind: .perPush, title: "Pushes after the first 12", amount: Money(dollars: 65), includedPushes: 12),
            AgreementLine(kind: .materials, title: "Ice melt on walks", amount: Money(cents: 45), materialType: .iceMelt, materialUnit: .pounds),
            AgreementLine(kind: .extra, title: "Roof raking", amount: Money(dollars: 175), isOptional: true, isSelected: false),
        ], secondPass: .percent(50), triggerInches: 2, seasonalCap: Money(dollars: 2400), deposit: .percent(25), installmentCount: 3,
           firstInstallmentDue: Calendar.current.date(byAdding: .month, value: 1, to: Date()))
        a.rebuildSchedule(start: Date())
        var q = Quote(number: "Q-0012", customerID: c.id, address: d.sites.first { $0.customerID == c.id }?.address ?? "14 Elm Ave, Minneapolis, MN",
                      season: AppModel.currentSeason(), terms: a.primaryTerms, createdAt: Date().addingTimeInterval(-86_400), validDays: 30)
        q.setAgreement(a)
        q.markSent(at: Date().addingTimeInterval(-86_400))
        d.quotes.append(q)
    }

    /// The storm batch picture: agreements on the board's first route, with a second pass, one under the trigger,
    /// a capped one and a visit missing its after photo.
    @MainActor static func addStormBatchSamples(_ d: inout AppData) {
        guard let run = d.activeStormRun, let route = run.routes?.first else { return }
        for (i, siteID) in route.siteIDs.prefix(8).enumerated() {
            var lines = [AgreementLine(kind: .perPush, title: "Driveway plowing", amount: Money(dollars: 55 + 5 * (i % 3)))]
            if i % 3 == 1 { lines.append(AgreementLine(kind: .materials, title: "Salt", amount: Money(cents: 35), materialType: .rockSalt, materialUnit: .pounds)) }
            let a = AgreementTerms(lines: lines, secondPass: i == 2 ? .percent(50) : .extraPush, triggerInches: i == 4 ? 6 : 2,
                                   seasonalCap: i == 6 ? Money(dollars: 40) : nil)
            d.contracts.append(SnowContract(siteID: siteID, season: AppModel.currentSeason(), terms: a.primaryTerms, agreement: a))
            if let ci = d.sites.first(where: { $0.id == siteID }).flatMap({ s in d.customers.firstIndex { $0.id == s.customerID } }) {
                d.customers[ci].email = "client\(i + 1)@example.com"
                d.customers[ci].emailConsent = true
            }
        }
        if route.siteIDs.count > 2 {   // a return trip at the third property
            let t = Date().addingTimeInterval(-20 * 60)
            d.visitLog.append(VisitRecord(siteID: route.siteIDs[2], crewMemberName: "Dana Reyes", stormID: run.stormName, arrival: t.addingTimeInterval(-5 * 60),
                                          departure: t, snowDepthInches: 5))
        }
    }

    /// The card payments picture: Stripe connected, a 2.9% credit card fee in Minnesota, automatic payments on.
    static func addCardPaymentSample(_ d: inout AppData) {
        d.onlinePayments.accountID = "acct_sample"
        d.onlinePayments.chargesEnabled = true
        d.onlinePayments.enabled = true
        d.onlinePayments.passCardFee = true
        d.onlinePayments.businessState = "MN"
        d.onlinePayments.autopayEnabled = true
    }

    /// Storm dispatch pictures (StormDispatchViews.swift, CrewMapView.swift): the saved routes with their crews, and for
    /// the board a storm made from them an hour and a half ago, sent to the crews, with stops done, one skipped and one
    /// being worked on.
    static func addStormDispatchSamples(_ d: inout AppData, today: Date) {
        addRouteDay(&d, today: today, at: { day, hour, minute in
            Calendar.current.date(byAdding: .minute, value: hour * 60 + minute, to: Calendar.current.date(byAdding: .day, value: day, to: today) ?? today) ?? today
        })
        addSavedRouteSamples(&d)
        d.team.append(TeamMember(name: "Lee Park", role: .crewLead, status: .active, createdAt: Date(), joinedAt: Date()))
        guard shot == "stormBoard" || shot == "stormRouteStops" || shot == "stormBatch" else { return }
        let started = Date().addingTimeInterval(-95 * 60)
        let routes = d.savedRoutes.filter { $0.serviceFilter == .snow }.map(StormRouteDraft.init)
        let forecast = StormDispatchForecast.make(report: WeatherReport.sampleWinterStorm(now: started), now: started)
        guard let run = try? d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 5, routes: routes, forecast: forecast, dispatch: true,
                                                    dispatcherName: "Jordan Lee", now: started),
              let plans = run.routes, let crew1 = plans.first else { return }
        // Crew 1: seven done, one skipped, Dana at the next one.
        for (i, site) in crew1.siteIDs.prefix(8).enumerated() {
            let left = started.addingTimeInterval(Double(i + 1) * 10 * 60)
            let status: VisitStatus = i == 5 ? .skipped(reason: "Car blocking the driveway") : .completed
            d.visitLog.append(VisitRecord(siteID: site, crewMemberName: "Dana Reyes", stormID: run.stormName, arrival: left.addingTimeInterval(-6 * 60),
                                          departure: left, status: status, snowDepthInches: 5))
        }
        if crew1.siteIDs.count > 8, let dana = d.team.first(where: { $0.name == "Dana Reyes" }) {
            d.claimStormStop(runID: run.id, routeID: crew1.id, siteID: crew1.siteIDs[8], memberID: dana.id, name: dana.name,
                             status: .claimed, now: Date().addingTimeInterval(-4 * 60))
        }
        // The commercial route: Sam has done two.
        if plans.count > 1 {
            for (i, site) in plans[1].siteIDs.prefix(2).enumerated() {
                let left = started.addingTimeInterval(Double(i + 1) * 25 * 60)
                d.visitLog.append(VisitRecord(siteID: site, crewMemberName: "Sam Ortiz", stormID: run.stormName, arrival: left.addingTimeInterval(-15 * 60),
                                              departure: left, snowDepthInches: 5))
            }
        }
    }

    /// Notifications switched on, and a client tip, a client note and a weather alert in the list, written the way the app
    /// writes real ones (RidgelineCore/PhoneNotifications.swift).
    @MainActor static func addNotificationSamples(_ model: AppModel) {
        var d = model.data
        d.profile.remindersEnabled = true
        d.notificationSettings.morningOutlook = true
        let now = Date()
        func who(_ name: String) -> (String, UUID?) {
            guard let c = d.customers.first(where: { $0.name == name }) else { return (name, nil) }
            let address = d.sites.first { $0.customerID == c.id }?.address ?? ""
            return (address.isEmpty ? name : "\(name) \u{00B7} \(address)", c.id)
        }
        let pat = who("Pat Miller"), clinic = who("Lakeside Clinic")
        let alert = WeatherAlertInfo(id: "sample", event: "Winter Storm Warning", severity: "Severe",
                                     headline: "Winter Storm Warning until 6 PM tomorrow. Snow 5 to 8 inches, gusts to 35 mph.")
        var items = WeatherNotifyRules.items(alerts: [alert], forecast: nil, data: d, now: now.addingTimeInterval(-25 * 60))
        items.append(ActivityItem(id: "client.sample-tip", kind: .tip, at: now.addingTimeInterval(-12 * 60), title: pat.0,
                                  body: ClientActivity.wording(kind: .tip, text: nil, request: nil), customerID: pat.1))
        items.append(ActivityItem(id: "client.sample-note", kind: .note, at: now.addingTimeInterval(-48 * 60), title: clinic.0,
                                  body: ClientActivity.wording(kind: .note, text: "Thanks for the early push! The lot was clear before our first patients.", request: nil),
                                  customerID: clinic.1))
        ActivityFeed.add(items, to: &d, now: now)
        model.data = d
    }

    /// Three crew members with time clock PINs (TimeClockPINViews.swift), one of them on the clock.
    static func addClockTeam(_ d: inout AppData) {
        // Few hashing rounds: a debug build hashes slowly, and the picture is taken 3 seconds after launch.
        var g = SystemRandomNumberGenerator()
        for (name, pin) in [("Dana Reyes", "4821"), ("Sam Ortiz", "3907"), ("Lee Park", "6150")] {
            let m = TeamMember(name: name, role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date())
            d.team.append(m)
            try? d.setClockPIN(pin, forMember: m.id, iterations: 10, using: &g)
        }
        try? d.clockIn(member: "Sam Ortiz", siteID: d.sites.first?.id, now: Date().addingTimeInterval(-95 * 60))
    }

    /// Crewmate clock-in (CrewClock.swift): the owner on the clock with Lee riding along, Dana ready to add.
    static func addCrewLead(_ d: inout AppData) {
        let owner = d.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lead = owner.isEmpty ? "Jordan Lee" : owner
        UserDefaults.standard.set(lead, forKey: "crewMemberName")
        let start = Date().addingTimeInterval(-70 * 60)
        try? d.clockIn(member: lead, siteID: d.sites.first?.id, now: start)
        if let lee = d.team.first(where: { $0.name == "Lee Park" }) {
            try? d.clockInCrewmate(lee.id, lead: lead, leadMemberID: nil, siteID: d.sites.first?.id, now: start)
        }
    }

    /// A week of money in and out for the Transactions picture: part payments, expenses and two shifts of crew pay.
    static func addLedgerSamples(_ d: inout AppData, at: (Int, Int, Int) -> Date) {
        let methods: [PaymentMethod] = [.card, .cash, .bankTransfer]
        for (i, inv) in d.invoices.enumerated() where i < 3 && inv.balance.cents > 0 {
            try? d.invoices[i].record(ManualPayment(amount: inv.balance.percent(i == 1 ? 50 : 100), date: at(-i, 10 + i, 20),
                                                    method: methods[i % methods.count], note: i == 1 ? "Half now, half after the next storm" : ""))
        }
        try? d.saveExpense(Expense(date: at(0, 7, 5), category: .fuel, amount: Money(cents: 8_642), vendor: "Shell"))
        try? d.saveExpense(Expense(date: at(-1, 15, 40), category: .saltAndMaterials, amount: Money(cents: 41_250), vendor: "Northland Salt Supply",
                                   note: "2 tons bulk rock salt"))
        try? d.saveExpense(Expense(date: at(-2, 17, 0), mileage: MileageTrip(miles: 38, centsPerMile: 70), note: "Supply runs"))
        try? d.saveExpense(Expense(date: at(-3, 12, 0), category: .repairs, amount: Money(cents: 18_900), vendor: "Mike's Small Engine",
                                   note: "Blower carburetor"))
        let dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date(), hourlyRate: Money(dollars: 24))
        d.team.append(dana)
        d.timeEntries.append(TimeEntry(memberName: dana.name, start: at(-1, 4, 30), end: at(-1, 11, 0), siteID: d.sites.first?.id))
        d.timeEntries.append(TimeEntry(memberName: dana.name, start: at(-3, 5, 0), end: at(-3, 9, 15)))
    }

    /// Yesterday's shift for Dana, fixed by the owner once (TimesheetEdits.swift), for the timesheet edit picture.
    static func addEditedShift(_ d: inout AppData, today: Date) {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: -1, to: today) ?? today
        func at(_ h: Int, _ m: Int) -> Date { cal.date(byAdding: .minute, value: h * 60 + m, to: day) ?? day }
        let entry = TimeEntry(memberName: "Dana Reyes", start: at(6, 58), end: at(19, 40), siteID: d.sites.first?.id)
        d.timeEntries.append(entry)
        try? d.editTimeEntry(id: entry.id, start: at(6, 58), end: at(15, 30), siteID: entry.siteID, by: "Owner",
                             reason: "Forgot to clock out, left at 3:30", now: at(20, 5))
    }

    @MainActor @ViewBuilder static func standaloneView(_ model: AppModel) -> some View {
        switch shot {
        case "timesheetEdit":
            if let e = model.data.timeEntries.first(where: { $0.isEdited }) { TimeEntryEditSheet(target: .edit(e.id)) }
        case "timeClockPin", "crewClockIn": TimeClockView()
        case "memberPin":
            if let m = model.data.team.first { NavigationStack { MemberDetailView(memberID: m.id).pageBackground() } }
        case "clientDetail":
            if let c = model.data.customers.first { NavigationStack { ClientDetailView(customerID: c.id).pageBackground() } }
        case "invoices": NavigationStack { InvoicesView().environment(\.embeddedInStack, true) }
        case "transactions": NavigationStack { TransactionsView().environment(\.embeddedInStack, true) }
        case "quickInvoice": QuickInvoiceSheet()
        case "jobEditor": JobEditorSheet()
        case "jobDetail":
            if let j = model.data.jobs.first(where: { !$0.isTask && $0.status == .scheduled }) { JobDetailSheet(jobID: j.id) }
        case "invoiceDetail":
            if let inv = model.data.invoices.last { InvoiceDetailSheet(number: inv.number) }
        case "stormStart": StartStormSheet()
        case "addMember": AddMemberSheet()
        case "paywall", "planLocked", "planSeatLimit", "planClientLimit", "planSettings", "planReadOnly": phase9View(model)   // ScreenshotMode+Phase9.swift
        case "taxCurrency": NavigationStack { TaxCurrencySettingsView().pageBackground() }
        case "reports": NavigationStack { ReportsView().environment(\.embeddedInStack, true) }
        case "customers": ClientsTabView()
        case "broadcast": blastSheet(model)
        case "stormFromRoutes": StormFromRoutesSheet()
        case "stormBoard": StormBoardView()
        case "stormRouteStops":
            if let route = model.data.activeStormRoutes.first { StormRouteStopsSheet(routeID: route.id) }
        case "crewMap": CrewMapView()
        case "quoteEditor":
            if let q = model.data.quotes.last { AgreementQuoteEditor(quoteID: q.id) }
        case "stormBatch":
            if let run = model.data.activeStormRun { StormBatchReviewSheet(stormName: run.stormName) }
        case "stripeSettings": NavigationStack { AppPage(title: "Settings", icon: "gearshape.fill") { StripeSettingsCard() }.pageBackground() }
        case "proofWeather":   // as the menu shows it: the hero above (MainShell.swift)
            VStack(spacing: 0) {
                ScreenHeader(icon: "checkmark.seal", title: "Proof of service", trailing: "")
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                ProofView()
            }
            .background(PageBackdrop())
        case "noticeSettings": NavigationStack { CustomerNoticeSettingsView() }
        case "reportQueue": NavigationStack { ServiceReportQueueView() }
        case "claimPacket": ClaimPacketSheet(siteIDs: model.data.sites.map(\.id), startSiteID: model.data.sites.first?.id)
        case "claimPacketPDF": ClaimPacketPagePreview(page: pdfPage)
        case "subMyPay", "subPay", "timesheetApproval", "timesheetPDF": phase7View(model)   // ScreenshotMode+Phase7.swift
        case "bulkImportMap", "bulkImportCheck", "stormReports", "propertyReport", "quickBooks": phase8View(model)   // ScreenshotMode+Phase8.swift
        case "pricingGuide", "pricingSnow", "pricingDetail", "pricingLesson", "pricingCalculator": pricingView(model)   // ScreenshotMode+Pricing.swift
        case "propertyDetails":
            if let c = model.data.customers.first, let site = model.data.sites.first(where: { $0.customerID == c.id }) {
                PropertyDetailsSheet(siteID: site.id, showMoney: true)
            }
        case _ where showsAccountSync: accountSyncView(model)   // ScreenshotMode+AccountSync.swift
        default: EmptyView()
        }
    }
}

extension AppModel {
    /// The app's model. In a debug build started for screenshots it is filled with sample data and never saved to disk.
    @MainActor static func launch() -> AppModel {
        guard ScreenshotMode.shot != nil else { return AppModel() }
        let model = AppModel(store: nil, photoStorage: nil)
        ScreenshotMode.prepare(model)
        return model
    }
}
#endif
