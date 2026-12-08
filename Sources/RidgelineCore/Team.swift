import Foundation

public enum TeamError: Error, Equatable {
    case emptyName
    case limitReached(limit: Int)
    case notFound
}

/// What a person can do in the app. The owner can do everything. Everyone else gets what the owner allows.
public enum Permission: String, Codable, CaseIterable, Sendable {
    case viewAllJobs, editJobs, logVisits, useTimeClock
    case viewClients, editClients, viewRequests, answerRequests
    case viewQuotes, editQuotes, viewRevenue
    case viewTeam, manageTeam, manageSettings

    public var title: String {
        switch self {
        case .viewAllJobs: return "See all jobs (not only their own)"
        case .editJobs: return "Create and change jobs"
        case .logVisits: return "Log visits and photos"
        case .useTimeClock: return "Use the time clock"
        case .viewClients: return "See clients"
        case .editClients: return "Add and change clients"
        case .viewRequests: return "See client requests"
        case .answerRequests: return "Answer client requests"
        case .viewQuotes: return "See quotes"
        case .editQuotes: return "Create quotes"
        case .viewRevenue: return "See revenue and invoices"
        case .viewTeam: return "See the team"
        case .manageTeam: return "Add people and change roles"
        case .manageSettings: return "Change settings"
        }
    }
}

/// Roles the owner can hand out. Each starts with sensible permissions that the owner can change one by one.
public enum TeamRole: String, Codable, CaseIterable, Sendable {
    case manager, dispatcher, crewLead, crewMember, office
    /// An outside company or operator (Ridgeline Ops Pro, phase 7, Subcontractors.swift). Sees only the stops sent to
    /// them and logs proof of service. Never prices, invoices, quotes, contracts, revenue or other clients: the app caps
    /// their permissions (`allowedPermissions`) and the server does the same (0007_subcontractors.sql).
    case subcontractor

    public var title: String {
        switch self {
        case .manager: return "Manager"
        case .dispatcher: return "Dispatcher"
        case .crewLead: return "Crew lead"
        case .crewMember: return "Crew member"
        case .office: return "Office"
        case .subcontractor: return "Subcontractor"
        }
    }

    public var summary: String {
        switch self {
        case .manager: return "Runs the day. Everything except billing the plan and deleting the account."
        case .dispatcher: return "Plans routes, assigns jobs and answers requests."
        case .crewLead: return "Sees the whole route, logs visits and runs the crew's clock."
        case .crewMember: return "Sees only their own jobs, logs visits and clocks in."
        case .office: return "Clients, quotes, requests and invoices. No field tools."
        case .subcontractor: return "An outside company or operator. Sees only the stops you send them and logs proof of service. Never sees prices, invoices or other clients."
        }
    }

    public var defaultPermissions: Set<Permission> {
        switch self {
        case .manager:
            return Set(Permission.allCases).subtracting([.manageSettings])
        case .dispatcher:
            return [.viewAllJobs, .editJobs, .logVisits, .viewClients, .viewRequests, .answerRequests, .viewTeam]
        case .crewLead:
            return [.viewAllJobs, .logVisits, .useTimeClock, .viewClients, .viewTeam]
        case .crewMember:
            return [.logVisits, .useTimeClock]
        case .office:
            return [.viewAllJobs, .editJobs, .viewClients, .editClients, .viewRequests, .answerRequests, .viewQuotes, .editQuotes, .viewRevenue]
        case .subcontractor:
            return [.logVisits]
        }
    }

    /// The permissions this role can ever have. A subcontractor can log visits and use the time clock, nothing else,
    /// whatever is ticked: the server enforces the same cap (0007_subcontractors.sql `has_perm`).
    public var allowedPermissions: Set<Permission> {
        self == .subcontractor ? TeamRole.subcontractorPermissions : Set(Permission.allCases)
    }

    public static let subcontractorPermissions: Set<Permission> = [.logVisits, .useTimeClock]

    /// Roles that run the business's own crew (not outside companies).
    public var isSubcontractor: Bool { self == .subcontractor }
}

public enum MemberStatus: String, Codable, Sendable {
    /// Added by the owner, has not signed in yet.
    case invited
    case active
    /// Switched off by the owner. They can no longer sign in.
    case disabled
}

public struct TeamMember: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var phone: String
    public var email: String
    public var role: TeamRole
    public var permissions: Set<Permission>
    public var status: MemberStatus
    public var createdAt: Date
    public var joinedAt: Date?
    /// What this person is paid per hour. Used only for the pay-owed figure on timesheets.
    public var hourlyRate: Money?
    /// Time clock PIN, as a salted one-way hash only (see ClockPIN.swift). Nil until the owner sets one.
    /// Kept out of the `member` sync row, like pay; it travels in the owner-only `memberPay` row.
    public var pinHash: String?
    public var pinSalt: String?
    public var pinIterations: Int?
    /// Wrong-PIN tries on this device. Never synced.
    public var pinLockout: PINLockout?
    // Subcontractors (phase 7). Optional and left out of the JSON when nil, so other members keep their sync fingerprint.
    /// The subcontractor's company ("Northside Plowing LLC").
    public var company: String?
    /// The owner lets this subcontractor see the client's phone number at the stop (never email, notes or prices).
    public var subShowsClientPhone: Bool?
    /// How this subcontractor is paid (SubPay.swift). Kept out of the `member` row like hourly pay: it travels in the
    /// `memberPay` row, which only revenue and team managers read.
    public var subPayTerms: SubPayTerms?

    public init(id: UUID = UUID(), name: String, phone: String = "", email: String = "", role: TeamRole,
                permissions: Set<Permission>? = nil, status: MemberStatus = .invited, createdAt: Date, joinedAt: Date? = nil,
                hourlyRate: Money? = nil) {
        self.hourlyRate = hourlyRate
        self.id = id
        self.name = name
        self.phone = phone
        self.email = email
        self.role = role
        self.permissions = permissions ?? role.defaultPermissions
        self.status = status
        self.createdAt = createdAt
        self.joinedAt = joinedAt
    }
}

/// Who is using the app on this device right now.
public enum SessionRole: String, Codable, Sendable {
    case owner, employee
}

public struct AppSession: Equatable, Codable, Sendable {
    public var role: SessionRole
    /// For an employee: which team member they are.
    public var memberID: UUID?
    public var startedAt: Date
    public init(role: SessionRole, memberID: UUID? = nil, startedAt: Date) {
        self.role = role
        self.memberID = memberID
        self.startedAt = startedAt
    }
}

public enum TeamRules {
    /// How many team members (employees, office staff and subcontractors) each plan allows. Nil: no limit. The owner is
    /// not counted. The numbers live in PlanConfig.
    public static func seatLimit(for tier: PlanTier) -> Int? { PlanConfig.definition(tier).limits.seats }

    /// "1 team member", "No limit on team members", "Just the owner".
    public static func seatText(for tier: PlanTier) -> String {
        guard let n = seatLimit(for: tier) else { return "No limit on team members" }
        return n == 0 ? "Just the owner" : "\(n) team member\(n == 1 ? "" : "s")"
    }

    /// What a typed hourly pay means.
    public enum TypedRate: Equatable, Sendable {
        /// Nothing typed, or zero: no pay rate.
        case empty
        case rate(Money)
        /// Not a plain amount from $0 to $1,000.
        case invalid
    }

    /// Reads hourly pay as typed: "20", "22.50", "22,50" or "$20". Anything else, such as letters, "inf" or a huge number,
    /// is `invalid` and never reaches a whole-number conversion that could crash.
    public static func hourlyRate(typed text: String) -> TypedRate {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        if t.hasPrefix("$") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if t.isEmpty { return .empty }
        guard t.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Double(t), value.isFinite,
              value >= 0, value <= 1000 else { return .invalid }
        let cents = Int((value * 100).rounded())
        return cents == 0 ? .empty : .rate(Money(cents: cents))
    }
}

extension AppData {
    /// The plan that sets the team limit now: the paid plan or Winter pass, the trial (Crew), else Free.
    public var seatPlan: PlanTier { planTier(now: Date()) }
    /// How many team members may be switched on now. `Int.max` for no limit, and always on a team phone (the plan is checked
    /// on the owner's phone). A business over the limit after a downgrade keeps everyone; only adding is stopped.
    public func employeeLimit(now: Date) -> Int { planLimit(.seat, now: now) ?? Int.max }
    public var employeeLimit: Int { employeeLimit(now: Date()) }
    /// People who count against the limit: everyone who is not switched off.
    public var employeeCount: Int { team.filter { $0.status != .disabled }.count }

    /// Adds a person and the login (username and password) the owner chose for them, in one step.
    /// Nothing is added unless everything is valid, and the password is stored only as a salted hash.
    @discardableResult
    public mutating func addTeamMember<G: RandomNumberGenerator>(name: String, role: TeamRole, phone: String = "", email: String = "",
                                                                 username: String, password: String, hourlyRate: Money? = nil, now: Date,
                                                                 iterations: Int = PasswordHasher.defaultIterations,
                                                                 using generator: inout G) throws -> TeamMember {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TeamError.emptyName }
        let limit = employeeLimit(now: now)
        guard employeeCount < limit else { throw TeamError.limitReached(limit: limit) }
        let user = try LoginRules.checkedUsername(username, existing: logins)
        try LoginRules.checkPassword(password, username: user)
        let member = TeamMember(name: String(clean.prefix(80)), phone: String(phone.prefix(40)), email: String(email.prefix(120)),
                                role: role, createdAt: now, hourlyRate: hourlyRate.flatMap { $0.cents >= 0 && $0.cents <= 100_000 ? $0 : nil })
        team.append(member)
        logins.append(LoginCredential.make(username: user, password: password, role: .employee, memberID: member.id, now: now, iterations: iterations, using: &generator))
        return member
    }

    @discardableResult
    public mutating func addTeamMember(name: String, role: TeamRole, phone: String = "", email: String = "",
                                       username: String, password: String, hourlyRate: Money? = nil, now: Date) throws -> TeamMember {
        var g = SystemRandomNumberGenerator()
        return try addTeamMember(name: name, role: role, phone: phone, email: email, username: username, password: password,
                                 hourlyRate: hourlyRate, now: now, using: &g)
    }

    public mutating func setHourlyRate(_ rate: Money?, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        team[i].hourlyRate = rate.flatMap { $0.cents >= 0 && $0.cents <= 100_000 ? $0 : nil }
    }

    /// Changing the role resets the permissions to that role's starting set. The owner can then adjust them.
    public mutating func setRole(_ role: TeamRole, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        team[i].role = role
        team[i].permissions = role.defaultPermissions
    }

    /// A permission the person's role can never have (a subcontractor seeing revenue) is not added.
    public mutating func setPermission(_ permission: Permission, allowed: Bool, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        if allowed {
            guard team[i].role.allowedPermissions.contains(permission) else { return }
            team[i].permissions.insert(permission)
        } else { team[i].permissions.remove(permission) }
    }

    /// Subcontractor details: company name and whether the client's phone shows at the stop.
    public mutating func setSubcontractorDetails(company: String?, showsClientPhone: Bool, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        let clean = company?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        team[i].company = clean.isEmpty ? nil : String(clean.prefix(80))
        team[i].subShowsClientPhone = showsClientPhone ? true : nil
    }

    /// Switching a person off keeps their history. Switching back on counts against the plan's limit again.
    public mutating func setMemberEnabled(_ enabled: Bool, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        if enabled && team[i].status == .disabled {
            guard employeeCount < employeeLimit else { throw TeamError.limitReached(limit: employeeLimit) }
            team[i].status = team[i].joinedAt == nil ? .invited : .active
        } else if !enabled {
            team[i].status = .disabled
            if session?.memberID == id { session = nil }
        }
    }

    public mutating func removeTeamMember(_ id: UUID) throws {
        guard team.contains(where: { $0.id == id }) else { throw TeamError.notFound }
        team.removeAll { $0.id == id }
        logins.removeAll { $0.memberID == id }
        for i in jobs.indices { jobs[i].assigneeIDs.removeAll { $0 == id } }
        if session?.memberID == id { session = nil }
    }

    public var currentMember: TeamMember? {
        guard session?.role == .employee, let id = session?.memberID else { return nil }
        return team.first { $0.id == id }
    }

    public var isOwnerSession: Bool { session == nil || session?.role == .owner }

    /// The owner can do everything. An employee can do what the owner allowed, within what their role may ever have.
    public func can(_ permission: Permission) -> Bool {
        if isOwnerSession { return true }
        guard let member = currentMember, member.status != .disabled else { return false }
        if isSubcontractorSession && !TeamRole.subcontractorPermissions.contains(permission) { return false }
        return member.permissions.contains(permission) && member.role.allowedPermissions.contains(permission)
    }

    /// A subcontractor is signed in on this phone (their own login, or the owner previewing one).
    public var isSubcontractorSession: Bool {
        if isOwnerSession { return false }
        if currentMember?.role == .subcontractor { return true }
        return teamSync.map { !$0.isOwner && $0.role == TeamRole.subcontractor.rawValue } ?? false
    }
}
