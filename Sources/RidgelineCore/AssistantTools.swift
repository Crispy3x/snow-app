import Foundation

public struct ToolCall: Equatable, Sendable {
    public let id: String
    public let name: String
    public let input: JSONValue

    public init(id: String, name: String, input: JSONValue) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// Something the assistant prepared that only a person can finish, such as emailing an invoice to a client.
public struct PendingAction: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case sendInvoice(number: String), sendReminders(count: Int), sendSeasonLinks(count: Int)
        /// An answer to a client's request. The client sees it on their page, so it waits for a tap like every other send.
        case answerRequest(id: UUID, accept: Bool, message: String)
        /// Routes the assistant built (SavedRoutes.swift). Nothing is saved until the person taps Save.
        case saveRoutes([SavedRouteDraft])
        /// Drive a saved route now. Drive mode opens only when the person taps Start.
        case startRoute(id: UUID, name: String)
    }
    public let id: UUID
    public let kind: Kind
    public let title: String
    public let detail: String

    public init(id: UUID = UUID(), kind: Kind, title: String, detail: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

public enum ToolOutcome: Equatable, Sendable {
    case text(String)
    case error(String)
    /// Prepared, not done. The text goes back to the assistant; the action waits for the person to confirm.
    case needsConfirmation(PendingAction, String)
    /// This tool needs the screen's own machinery (route planning, weather, invoice creation).
    case hostTool
}

public enum InvoiceEmailPlan: Equatable, Sendable {
    case ready(PlannedMessage)
    case problem(String)
}

extension AppData {
    /// The email for an invoice, or the plain reason it cannot be sent. Same rules as automatic invoices: the client
    /// must have agreed to messages, must not have opted out, and needs a valid address.
    public func invoiceEmail(number: String, calendar: Calendar = .current) -> InvoiceEmailPlan {
        guard let invoice = invoices.first(where: { $0.number.caseInsensitiveCompare(number) == .orderedSame }) else { return .problem("There is no invoice \(number).") }
        guard !invoice.isVoid else { return .problem("Invoice \(invoice.number) is void.") }
        guard invoice.balance.cents > 0 else { return .problem("Invoice \(invoice.number) is already paid.") }
        guard let customer = customers.first(where: { $0.id == invoice.customerID }), let site = sites.first(where: { $0.id == invoice.siteID }) else {
            return .problem("Invoice \(invoice.number) has no client on file.")
        }
        guard !customer.emailStopped, customer.emailConsent else { return .problem("\(customer.name) has not agreed to emails, so it cannot be emailed. You can send it another way and mark it sent in Invoices.") }
        guard ContactValidation.isValidEmail(customer.email) else { return .problem("\(customer.name) has no valid email address.") }
        let base = clientPageBaseURL
        let token = portalLinks.first { $0.siteID == site.id }?.token
        let portal = (RoutingServerSettings.validatedURL(base) != nil && token != nil) ? "\(base.hasSuffix("/") ? String(base.dropLast()) : base)/c/\(token!)" : nil
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Your snow crew" : companyName
        var message = InvoiceMessage.compose(invoice: invoice, customer: customer, site: site, company: company, portalURL: portal,
                                             howToPay: profile.paymentInstructions, payLink: invoicePayLink(invoice), calendar: calendar)
        if let pdf = invoicePDF(number: invoice.number, calendar: calendar) { message.attachment = EmailAttachment(filename: pdf.filename, data: pdf.data) }
        return .ready(message)
    }
}

/// The things the assistant can do. Each tool checks what the signed-in person is allowed to do, so the assistant can
/// never do more than the person could do themselves. Anything that reaches a client waits for a tap.
public enum AssistantTools {
    private static func schema(_ props: [String: (String, String)], required: [String] = []) -> JSONValue {
        .object(["type": .string("object"),
                 "properties": .object(props.mapValues { .object(["type": .string($0.0), "description": .string($0.1)]) }),
                 "required": .array(required.map { .string($0) }),
                 "additionalProperties": .bool(false)])
    }

    private static let all: [(tool: AssistantTool, needs: Permission?)] = [
        (AssistantTool(name: "get_schedule", description: "List the jobs and tasks scheduled for one day, with their ids. A job marked (repeats) comes back on other days with the same id.",
                       inputSchema: schema(["date": ("string", "The day as YYYY-MM-DD. Leave out for today.")])), nil),
        (AssistantTool(name: "list_clients", description: "Find clients by name or address. Returns names, addresses and whether they are leads. Contact details are not included.",
                       inputSchema: schema(["query": ("string", "Part of a name or address. Leave out to list the first few.")])), .viewClients),
        (AssistantTool(name: "add_client", description: "Add a client or lead. Nobody is assumed to have agreed to messages.",
                       inputSchema: schema(["name": ("string", "Full name"), "phone": ("string", "Phone number"), "email": ("string", "Email address"),
                                            "address": ("string", "Service address"), "is_lead": ("boolean", "True if they are only asking about service")], required: ["name"])), .editClients),
        (AssistantTool(name: "create_job", description: "Schedule a job, or a reminder or task. The job goes on the route only if its site has a map location.",
                       inputSchema: schema(["title": ("string", "What to do, for example Plow and salt"),
                                            "client_name": ("string", "An existing client's name"), "address": ("string", "Which of the client's addresses, if they have more than one"),
                                            "start": ("string", "When, as YYYY-MM-DD HH:mm in local time (24 hour). A date alone means 8:00 AM."),
                                            "duration_minutes": ("integer", "How long, default 60"), "assignee": ("string", "A team member's name"),
                                            "notes": ("string", "Extra instructions"), "is_task": ("boolean", "True for a reminder or task with no site"),
                                            "price": ("number", "What the job costs in dollars, if the person said. Leave out otherwise.")], required: ["title", "start"])), .editJobs),
        (AssistantTool(name: "update_job_status", description: "Change the status of one visit of a job. Get the id and the day from get_schedule. For a job that repeats, only the visit on that day changes (cancelled skips just that visit); every other visit stays as it is.",
                       inputSchema: schema(["job_id": ("string", "The job id"), "status": ("string", "scheduled, inProgress, done or cancelled"),
                                            "date": ("string", "The day of the visit as YYYY-MM-DD, as get_schedule shows it. Needed for a job that repeats; not used for other jobs.")], required: ["job_id", "status"])), .logVisits),
        (AssistantTool(name: "list_invoices", description: "List invoices with client, total, balance and due date.",
                       inputSchema: schema(["filter": ("string", "unpaid, overdue, draft or all. Default unpaid.")])), .viewRevenue),
        (AssistantTool(name: "create_invoice", description: "Create a draft invoice for a client's storms that have not been billed yet. It is a draft and is not sent.",
                       inputSchema: schema(["client_name": ("string", "An existing client's name")], required: ["client_name"])), .viewRevenue),
        (AssistantTool(name: "bill_finished_jobs", description: "Create draft invoices for finished jobs that have a price and are not invoiced yet: one invoice per client, one line per visit. They are drafts and are not sent.",
                       inputSchema: schema(["client_name": ("string", "Bill only this client. Leave out to bill every client with finished work.")])), .viewRevenue),
        (AssistantTool(name: "send_invoice", description: "Prepare to email an invoice to the client. The person must confirm in the app before anything is sent, so never say it was sent.",
                       inputSchema: schema(["invoice_number": ("string", "For example INV-0003")], required: ["invoice_number"])), .viewRevenue),
        (AssistantTool(name: "record_payment", description: "Record a payment received on an invoice (cash, check, card or bank transfer). Leave the amount out to record the full balance.",
                       inputSchema: schema(["invoice_number": ("string", "For example INV-0003"), "amount": ("number", "Dollars received. Leave out for the whole balance."),
                                            "method": ("string", "cash, check, card, bankTransfer or other")], required: ["invoice_number"])), .viewRevenue),
        (AssistantTool(name: "get_revenue", description: "Money received: the total for a period, how it compares with the period before, and the latest payments.",
                       inputSchema: schema(["period": ("string", "thisMonth, lastMonth, thisYear or allTime. Default thisMonth.")])), .viewRevenue),
        (AssistantTool(name: "send_reminders", description: "Prepare friendly payment reminders for overdue invoices, to clients who agreed to emails. The person must confirm before anything is sent.",
                       inputSchema: schema([:])), .viewRevenue),
        (AssistantTool(name: "list_requests", description: "List client requests and kind messages that are waiting, with their ids.",
                       inputSchema: schema([:])), .viewRequests),
        (AssistantTool(name: "answer_request", description: "Prepare an answer to a waiting client request: accept or decline, with a short note. The client sees the answer on their page, so the person must confirm in the app first; never say it was answered. Use read only for a kind message (thanks): that marks it read at once.",
                       inputSchema: schema(["request_id": ("string", "The request id from list_requests"), "decision": ("string", "accept, decline or read"),
                                            "message": ("string", "A short note the client will see")], required: ["request_id", "decision"])), .answerRequests),
        (AssistantTool(name: "send_season_links", description: "Prepare the start-of-winter email with each client's private page link (map, arrival time, requests, bills). The person must confirm before anything is sent.",
                       inputSchema: schema([:])), .editClients),
        (AssistantTool(name: "plan_route", description: "Put one day's jobs in the quickest driving order using Apple Maps drive times. Returns the order and the total driving time.",
                       inputSchema: schema(["date": ("string", "The day as YYYY-MM-DD. Leave out for today.")])), nil),
        (AssistantTool(name: "build_route", description: "Put together a named saved route, like Crew 1 or Commercial Snow Route, from the clients that match. It is NOT saved: the person sees a preview and taps Save, so never say it was saved. Leave filters out to use all clients.",
                       inputSchema: schema(["name": ("string", "The route's name, for example Crew 1"),
                                            "service_type": ("string", "snow, landscaping or any. Default any."),
                                            "property_type": ("string", "commercial, residential or any. Default any."),
                                            "max_priority": ("integer", "Only properties at this priority or more important (1 is the most important)."),
                                            "area": ("string", "Only addresses containing this town, street or ZIP code."),
                                            "tag": ("string", "Only clients whose notes or property instructions mention this word."),
                                            "client_names": ("string", "Only these clients, comma separated."),
                                            "crew": ("string", "Team member names who drive it, comma separated."),
                                            "optimize": ("boolean", "Put the stops in the quickest driving order. Default true."),
                                            "split": ("integer", "Split into this many routes (2 to 4), named <name> A, <name> B. Default 1."),
                                            "replace_existing": ("boolean", "True only if the person agreed to replace a saved route of the same name."),
                                            "notes": ("string", "Notes for the crew")], required: ["name"])), .editJobs),
        (AssistantTool(name: "list_routes", description: "List the saved routes with their ids, number of stops, crew and when each was last driven.",
                       inputSchema: schema([:])), nil),
        (AssistantTool(name: "start_route", description: "Prepare to drive a saved route in Drive mode. The person must tap Start in the app, so never say it has started.",
                       inputSchema: schema(["route": ("string", "The saved route's name or id")], required: ["route"])), nil),
        (AssistantTool(name: "get_weather", description: "The latest forecast for the yard: snowfall, low temperature, wind, any weather alerts, and the outlook (plow, salt or mow, and how many sites are over their snow trigger). Says if it has not been loaded.",
                       inputSchema: schema([:])), nil),
    ]

    /// Only the tools this person may use, so the assistant is never offered something it would be refused.
    public static func definitions(for data: AppData) -> [AssistantTool] {
        all.filter { $0.needs.map(data.can) ?? true }.map(\.tool)
    }

    static func permission(for name: String) -> Permission?? {
        all.first { $0.tool.name == name }.map { $0.needs }
    }

    // MARK: running a tool

    public static func execute(_ call: ToolCall, data: inout AppData, now: Date, calendar: Calendar = .current) -> ToolOutcome {
        guard let needs = permission(for: call.name) else { return .error("There is no tool called \(call.name).") }
        if let needs, !data.can(needs) { return .error("This person is not allowed to do that. Say so and do not try another way.") }
        switch call.name {
        case "get_schedule": return schedule(call.input, data, now, calendar)
        case "list_clients": return listClients(call.input, data)
        case "add_client": return addClient(call.input, &data, now)
        case "create_job": return createJob(call.input, &data, now, calendar)
        case "update_job_status": return updateStatus(call.input, &data, now, calendar)
        case "list_invoices": return listInvoices(call.input, data, now)
        case "send_invoice": return prepareSend(call.input, data, calendar)
        case "record_payment": return recordPayment(call.input, &data, now)
        case "get_revenue": return revenue(call.input, data, now, calendar)
        case "list_requests": return listRequests(data)
        case "bill_finished_jobs": return billFinishedJobs(call.input, &data, now, calendar)   // JobBilling.swift
        case "build_route": return buildRoute(call.input, data)
        case "list_routes": return listRoutes(data, calendar)
        case "start_route": return prepareStartRoute(call.input, data)
        default: return .hostTool                  // plan_route, get_weather, create_invoice, send_reminders, send_season_links, answer_request
        }
    }

    // MARK: pieces

    public static func day(from text: String?, now: Date, calendar: Calendar) -> Date? {
        guard let text, !text.isEmpty else { return now }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)
    }

    static func moment(from text: String, calendar: Calendar) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: text.trimmingCharacters(in: .whitespaces)) {
                return format == "yyyy-MM-dd" ? calendar.date(bySettingHour: 8, minute: 0, second: 0, of: d) : d
            }
        }
        return nil
    }

    static func describe(_ d: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEE MMM d, h:mm a"
        return f.string(from: d)
    }

    static func schedule(_ input: JSONValue, _ data: AppData, _ now: Date, _ calendar: Calendar) -> ToolOutcome {
        guard let d = day(from: input["date"]?.string, now: now, calendar: calendar) else { return .error("Use a date like 2026-11-20.") }
        let jobs = data.jobs(on: d, calendar: calendar)
        if jobs.isEmpty { return .text("Nothing is scheduled for that day.") }
        let lines = jobs.prefix(30).map { j -> String in
            let who = data.customerName(forJob: j), place = data.address(forJob: j)
            let people = data.team.filter { j.assigneeIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
            return "- \(describe(j.start, calendar: calendar)) | \(j.title)\(j.isTask ? " (task)" : "")\(j.repeats ? " (repeats)" : "") | \(j.status.rawValue)"
                + (who.isEmpty ? "" : " | client: \(who)") + (place.isEmpty ? "" : " | \(place)") + (people.isEmpty ? "" : " | team: \(people)") + " | id: \(j.id.uuidString)"
        }
        return .text(lines.joined(separator: "\n") + (jobs.count > 30 ? "\n(\(jobs.count - 30) more not shown.)" : ""))
    }

    static func listClients(_ input: JSONValue, _ data: AppData) -> ToolOutcome {
        let q = (input["query"]?.string ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let list = data.customers.filter { c in
            q.isEmpty || c.name.lowercased().contains(q) || data.sites.contains { $0.customerID == c.id && $0.address.lowercased().contains(q) }
        }
        if list.isEmpty { return .text("No clients match.") }
        let lines = list.prefix(15).map { c -> String in
            let places = data.sites.filter { $0.customerID == c.id }.map(\.address).joined(separator: "; ")
            return "- \(c.name)\(c.isLead ? " (lead)" : "")" + (places.isEmpty ? " | no address yet" : " | \(places)")
        }
        return .text(lines.joined(separator: "\n") + (list.count > 15 ? "\n(\(list.count - 15) more not shown.)" : ""))
    }

    /// Finds one client by name. Ambiguity is an answer, not a guess.
    public static func client(named name: String, in data: AppData) -> (Customer?, String?) {
        let q = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return (nil, "Which client?") }
        if let exact = data.customers.filter({ $0.name.lowercased() == q }).onlyElement { return (exact, nil) }
        let partial = data.customers.filter { $0.name.lowercased().contains(q) }
        if partial.count == 1 { return (partial[0], nil) }
        if partial.isEmpty { return (nil, "No client is called \(name).") }
        return (nil, "More than one client matches \(name): \(partial.prefix(5).map(\.name).joined(separator: ", ")). Ask which one.")
    }

    static func addClient(_ input: JSONValue, _ data: inout AppData, _ now: Date) -> ToolOutcome {
        let name = (input["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .error("A name is needed.") }
        guard !data.customers.contains(where: { $0.name.lowercased() == name.lowercased() }) else { return .error("\(name) is already a client.") }
        let email = (input["email"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        guard email.isEmpty || ContactValidation.isValidEmail(email) else { return .error("That email address does not look right.") }
        let isLead = input["is_lead"]?.bool ?? false
        let address = (input["address"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // The plan's client and property limits (PlanAccess.swift). A lead does not count as a client.
        if !isLead, let blocked = data.planBlocksAdding(.client, now: now) { return .error(blocked.message) }
        if !address.isEmpty, let blocked = data.planBlocksAdding(.property, now: now) { return .error(blocked.message) }
        let c = Customer(name: String(name.prefix(80)), phone: String((input["phone"]?.string ?? "").prefix(40)), email: email,
                         isLead: isLead)
        data.customers.append(c)
        if !address.isEmpty {
            data.sites.append(Site(customerID: c.id, address: String(address.prefix(200)), priority: 3, triggerInches: data.profile.defaultTriggerInches))
            data.ensurePortalLinks(now: now)
        }
        return .text("Added \(c.name)\(c.isLead ? " as a lead" : "")." + (address.isEmpty ? "" : " The address has no map location or pricing yet; the owner sets those in Clients.")
                     + " They have not agreed to messages.")
    }

    static func createJob(_ input: JSONValue, _ data: inout AppData, _ now: Date, _ calendar: Calendar) -> ToolOutcome {
        guard let title = input["title"]?.string, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return .error("A job title is needed.") }
        guard let startText = input["start"]?.string, let start = moment(from: startText, calendar: calendar) else { return .error("Give the start as YYYY-MM-DD HH:mm.") }
        let isTask = input["is_task"]?.bool ?? false
        var customerID: UUID?, siteID: UUID?
        if !isTask, let n = input["client_name"]?.string, !n.isEmpty {
            let (c, problem) = client(named: n, in: data)
            guard let c else { return .error(problem ?? "No such client.") }
            customerID = c.id
            let sites = data.sites.filter { $0.customerID == c.id }
            if let a = input["address"]?.string, !a.isEmpty {
                let matches = sites.filter { AppData.normalizedAddress($0.address).contains(AppData.normalizedAddress(a)) }
                guard let s = matches.onlyElement else { return .error(matches.isEmpty ? "\(c.name) has no address like \(a)." : "More than one address matches. Ask which.") }
                siteID = s.id
            } else if let only = sites.onlyElement {
                siteID = only.id
            } else if sites.count > 1 {
                return .error("\(c.name) has \(sites.count) addresses: \(sites.map(\.address).joined(separator: "; ")). Ask which one.")
            }
        }
        var assignees: [UUID] = []
        if let a = input["assignee"]?.string, !a.isEmpty {
            let matches = data.team.filter { $0.status != .disabled && $0.name.lowercased().contains(a.lowercased()) }
            guard let m = matches.onlyElement else { return .error(matches.isEmpty ? "No team member is called \(a)." : "More than one team member matches \(a).") }
            assignees = [m.id]
        }
        do {
            let job = try data.addJob(title: title, kind: .other, customerID: customerID, siteID: siteID, start: start,
                                      durationMinutes: input["duration_minutes"]?.int ?? 60, assigneeIDs: assignees,
                                      notes: input["notes"]?.string ?? "", isTask: isTask, now: now)
            let place = data.address(forJob: job)
            let priced = applyPrice(input["price"]?.double, to: job, in: &data)   // JobBilling.swift
            return .text("Created \(isTask ? "task" : "job") \"\(job.title)\" for \(describe(job.start, calendar: calendar))"
                         + (place.isEmpty ? "" : " at \(place)") + (isTask || siteID != nil ? "" : ". It has no site, so it will not appear on the route") + ". id: \(job.id.uuidString)" + priced)
        } catch { return .error("The job could not be created.") }
    }

    static let repeatsNeedsDate = "This job repeats. Give the visit's date."

    /// Changes one visit. A job that repeats is never changed as a whole: only the visit on the given day, using the
    /// same per-visit code as the Jobs screen (`setOccurrenceStatus` in RecurringJobs.swift).
    static func updateStatus(_ input: JSONValue, _ data: inout AppData, _ now: Date, _ calendar: Calendar) -> ToolOutcome {
        guard let idText = input["job_id"]?.string, let id = UUID(uuidString: idText.trimmingCharacters(in: .whitespaces)),
              let raw = input["status"]?.string, let status = JobStatus(rawValue: raw) else {
            return .error("Give the job id from get_schedule and a status of scheduled, inProgress, done or cancelled.")
        }
        guard let job = data.visibleJobs.first(where: { $0.id == id }) else { return .error("That job was not found.") }
        guard job.repeats else {
            // Happens once: the job itself changes. Its own day is passed on, so an automatic invoice is dated correctly.
            do { try data.setOccurrenceStatus(status, id: id, on: job.start, calendar: calendar) } catch { return .error("That job was not found.") }
            return .text("Marked \"\(job.title)\" \(status.title.lowercased()).")
        }
        // A job that repeats is never guessed at: without a day that really has a visit, nothing changes.
        let dateText = (input["date"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        guard !dateText.isEmpty, let wanted = Self.day(from: dateText, now: now, calendar: calendar),
              let visit = job.occurrenceStart(on: wanted, calendar: calendar) else {
            return .error(repeatsNeedsDate)
        }
        do { try data.setOccurrenceStatus(status, id: id, on: visit, calendar: calendar) } catch { return .error("That visit was not found.") }
        let when = describe(visit, calendar: calendar)
        if status == .cancelled { return .text("Skipped the \(when) visit of \"\(job.title)\". Its other visits stay on the schedule.") }
        return .text("Marked the \(when) visit of \"\(job.title)\" \(status.title.lowercased()). Its other visits are unchanged.")
    }

    static func listInvoices(_ input: JSONValue, _ data: AppData, _ now: Date) -> ToolOutcome {
        let filter = input["filter"]?.string ?? "unpaid"
        let list = data.invoices.filter { inv in
            guard !inv.isVoid else { return false }
            switch filter {
            case "all": return true
            case "draft": return inv.sentAt == nil
            case "overdue": return inv.sentAt != nil && inv.status(now: now) == .overdue
            default: return inv.sentAt != nil && inv.balance.cents > 0
            }
        }
        if list.isEmpty { return .text("No \(filter == "all" ? "" : filter + " ")invoices.") }
        let f = DateFormatter(); f.dateFormat = "MMM d"; f.locale = Locale(identifier: "en_US_POSIX")
        let lines = list.prefix(20).map { inv in
            "- \(inv.number) | \(data.customers.first { $0.id == inv.customerID }?.name ?? "?") | total \(inv.total.formatted) | balance \(inv.balance.formatted) | due \(f.string(from: inv.dueDate)) | \(inv.sentAt == nil ? "draft" : inv.status(now: now).rawValue)"
        }
        return .text(lines.joined(separator: "\n") + (list.count > 20 ? "\n(\(list.count - 20) more not shown.)" : ""))
    }

    static func recordPayment(_ input: JSONValue, _ data: inout AppData, _ now: Date) -> ToolOutcome {
        guard let number = input["invoice_number"]?.string, let i = data.invoices.firstIndex(where: { $0.number.caseInsensitiveCompare(number) == .orderedSame }) else {
            return .error("There is no invoice \(input["invoice_number"]?.string ?? "like that").")
        }
        let inv = data.invoices[i]
        guard !inv.isVoid else { return .error("Invoice \(inv.number) is void.") }
        guard inv.balance.cents > 0 else { return .error("Invoice \(inv.number) is already paid in full.") }
        let cents = input["amount"]?.double.map { Int(($0 * 100).rounded()) } ?? inv.balance.cents
        guard cents > 0 else { return .error("The amount must be more than zero.") }
        guard cents <= inv.balance.cents else { return .error("That is more than the balance of \(inv.balance.formatted).") }
        let method = PaymentMethod(rawValue: input["method"]?.string ?? "other") ?? .other
        do { try data.invoices[i].record(ManualPayment(amount: Money(cents: cents), date: now, method: method)) } catch { return .error("The payment could not be recorded.") }
        let left = data.invoices[i].balance
        return .text("Recorded \(Money(cents: cents).formatted) on \(inv.number) (\(method.rawValue)). " + (left.cents == 0 ? "It is now paid in full." : "\(left.formatted) is still owed."))
    }

    static func revenue(_ input: JSONValue, _ data: AppData, _ now: Date, _ calendar: Calendar) -> ToolOutcome {
        let period = RevenuePeriod(rawValue: input["period"]?.string ?? "thisMonth") ?? .thisMonth
        let r = RevenueReport.compute(for: data, period: period, now: now, calendar: calendar)
        var lines = ["\(period.title): \(r.periodTotal.formatted) received. All time: \(r.allTime.formatted)."]
        if let c = r.percentChange { lines.append("Compared with the period before: \(c >= 0 ? "+" : "")\(String(format: "%g", c))%.") }
        for e in r.recent.prefix(5) { lines.append("- \(DateFormatter.shortDate(e.date)) \(e.invoiceNumber) \(e.client) \(e.amount.formatted)") }
        return .text(lines.joined(separator: "\n"))
    }

    static func listRequests(_ data: AppData) -> ToolOutcome {
        let waiting = data.serviceRequests.filter { $0.status == .pending }.sorted { $0.createdAt < $1.createdAt }
        if waiting.isEmpty { return .text("Nothing is waiting.") }
        let lines = waiting.prefix(20).map { r -> String in
            let place = data.sites.first { $0.id == r.siteID }?.address ?? "?"
            return "- \(r.kind.rawValue) | \(place)" + (r.note.isEmpty ? "" : " | \"\(r.note.prefix(100))\"") + " | id: \(r.id.uuidString)"
        }
        return .text(lines.joined(separator: "\n"))
    }

    static func prepareSend(_ input: JSONValue, _ data: AppData, _ calendar: Calendar) -> ToolOutcome {
        guard let number = input["invoice_number"]?.string, !number.isEmpty else { return .error("Which invoice number?") }
        switch data.invoiceEmail(number: number, calendar: calendar) {
        case .problem(let why): return .error(why)
        case .ready(let message):
            let inv = data.invoices.first { $0.number.caseInsensitiveCompare(number) == .orderedSame }!
            let who = data.customers.first { $0.id == inv.customerID }?.name ?? "the client"
            let action = PendingAction(kind: .sendInvoice(number: inv.number), title: "Email invoice \(inv.number) to \(who)?",
                                       detail: "\(inv.total.formatted) due \(DateFormatter.shortDate(inv.dueDate)). Goes to \(message.to).")
            return .needsConfirmation(action, "Prepared invoice \(inv.number) for \(who). It has NOT been sent. The owner must tap Send in the app to confirm. Tell them it is ready and waiting.")
        }
    }
}

// MARK: saved routes (SavedRoutes.swift)

extension AssistantTools {
    /// Builds the route(s) and asks the person to save them. Nothing changes until they tap Save.
    static func buildRoute(_ input: JSONValue, _ data: AppData) -> ToolOutcome {
        let request = RouteBuildRequest(json: input)
        switch RouteBuilder.build(request, data: data) {
        case .problem(let why): return .error(why)
        case .drafts(let drafts, let skipped):
            let names = drafts.map(\.name).joined(separator: " and ")
            let stops = drafts.reduce(0) { $0 + $1.stopCount }
            let title = drafts.count == 1 ? "Save the route \(drafts[0].name)?" : "Save \(drafts.count) routes: \(names)?"
            let detail = drafts.map(RouteBuilder.describe).joined(separator: "\n")
            let action = PendingAction(kind: .saveRoutes(drafts), title: title, detail: detail)
            var text = "Built \(names) with \(stops) stop\(stops == 1 ? "" : "s"). It has NOT been saved: the person must tap Save in the app (or Edit to change it first). Tell them it is ready to look over.\n" + detail
            if drafts.contains(where: { $0.replacesID != nil }) { text += "\nSaving replaces the stops of the saved route with the same name." }
            if !skipped.isEmpty { text += "\nLeft out: \(skipped.joined(separator: "; "))." }
            return .needsConfirmation(action, text)
        }
    }

    static func listRoutes(_ data: AppData, _ calendar: Calendar) -> ToolOutcome {
        let routes = data.visibleSavedRoutes
        if routes.isEmpty { return .text("There are no saved routes yet. build_route can make one.") }
        let lines = routes.prefix(30).map { r -> String in
            let count = data.sites(of: r).count
            let crew = data.crewNames(of: r)
            let last = r.lastRunAt.map { "last driven \(DateFormatter.shortDate($0))" } ?? "never driven"
            return "- \(r.name) | \(count) stop\(count == 1 ? "" : "s") | \(r.serviceFilter.title.lowercased())" + (crew.isEmpty ? "" : " | crew: \(crew)") + " | \(last) | id: \(r.id.uuidString)"
        }
        return .text(lines.joined(separator: "\n"))
    }

    static func prepareStartRoute(_ input: JSONValue, _ data: AppData) -> ToolOutcome {
        let key = (input["route"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return .error("Which saved route?") }
        let routes = data.visibleSavedRoutes
        let found = UUID(uuidString: key).flatMap { id in routes.first { $0.id == id } }
            ?? routes.first { SavedRoute.sameName($0.name, key) }
            ?? routes.filter { $0.name.lowercased().contains(key.lowercased()) }.onlyElement
        guard let route = found else { return .error("No saved route is called \(key). Use list_routes to see them.") }
        guard data.canStart(route) else { return .error("This person is not allowed to drive that route. Say so and do not try another way.") }
        let located = data.sites(of: route).filter { $0.latitude != nil && $0.longitude != nil }.count
        guard located > 0 else { return .error("\(route.name) has no stops with a map location, so it cannot be driven yet.") }
        let action = PendingAction(kind: .startRoute(id: route.id, name: route.name), title: "Start \(route.name)?",
                                   detail: "\(located) stop\(located == 1 ? "" : "s") in Drive mode, in the saved order.")
        return .needsConfirmation(action, "Prepared \(route.name) (\(located) stops). It has NOT started. The person must tap Start in the app.")
    }
}

extension Array {
    var onlyElement: Element? { count == 1 ? self[0] : nil }
}

extension DateFormatter {
    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM d"; return f.string(from: d)
    }
}
