import Foundation

public struct Customer: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var phone: String
    public var email: String
    public var notes: String
    /// The client agreed to storm emails. Never assumed: it must be recorded.
    public var emailConsent: Bool
    public var smsConsent: Bool
    public var consentRecordedAt: Date?
    /// How the consent was given, for example "ticked when the quote was accepted".
    public var consentSource: String
    /// Set when the client asked to stop. Overrides any consent.
    public var optedOutAt: Date?
    /// Someone who has asked about your service but is not a client yet.
    public var isLead: Bool
    /// When the owner last asked this client for a review (see ReviewRequests.swift). Nil means never.
    public var reviewAskedAt: Date? = nil
    /// No longer used: clients now sign in to the website tracker with `email` and their house number (PortalLookup.swift).
    /// Kept so files saved while sign-in used a last name still load and save unchanged.
    public var portalLastName: String = ""
    /// The client does not pay sales tax (a charity, a school, a reseller). New invoices for them get no tax.
    public var taxExempt: Bool = false
    /// The owner switched this client's automatic emails off (On my way, service reports, payment reminders; see
    /// CustomerNotices.swift). Their page and the emails sent by hand are not affected.
    public var autoEmailsOff: Bool = false
    /// The client used the unsubscribe link in an email (a blast, On my way, a service report or a payment reminder). Stops
    /// every email from the business, and nothing else: their client page and texts they agreed to are not affected (an
    /// email unsubscribe only has to stop emails). Cleared when they resubscribe from the same link, or a fresh recorded yes.
    public var emailsStoppedAt: Date? = nil

    /// True when no email may go to this client: they asked to stop everything, or unsubscribed from emails.
    public var emailStopped: Bool { optedOutAt != nil || emailsStoppedAt != nil }

    public init(id: UUID = UUID(), name: String, phone: String = "", email: String = "", notes: String = "",
                emailConsent: Bool = false, smsConsent: Bool = false, consentRecordedAt: Date? = nil,
                consentSource: String = "", optedOutAt: Date? = nil, isLead: Bool = false) {
        self.id = id
        self.name = name
        self.phone = phone
        self.email = email
        self.notes = notes
        self.emailConsent = emailConsent
        self.smsConsent = smsConsent
        self.consentRecordedAt = consentRecordedAt
        self.consentSource = consentSource
        self.optedOutAt = optedOutAt
        self.isLead = isLead
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, phone, email, notes, emailConsent, smsConsent, consentRecordedAt, consentSource, optedOutAt, isLead, reviewAskedAt, portalLastName, taxExempt
        case autoEmailsOff, emailsStoppedAt
    }

    // Older saved files have no consent fields, so they fall back to "no consent".
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        emailConsent = try c.decodeIfPresent(Bool.self, forKey: .emailConsent) ?? false
        smsConsent = try c.decodeIfPresent(Bool.self, forKey: .smsConsent) ?? false
        consentRecordedAt = try c.decodeIfPresent(Date.self, forKey: .consentRecordedAt)
        consentSource = try c.decodeIfPresent(String.self, forKey: .consentSource) ?? ""
        optedOutAt = try c.decodeIfPresent(Date.self, forKey: .optedOutAt)
        isLead = try c.decodeIfPresent(Bool.self, forKey: .isLead) ?? false
        reviewAskedAt = try c.decodeIfPresent(Date.self, forKey: .reviewAskedAt)
        portalLastName = try c.decodeIfPresent(String.self, forKey: .portalLastName) ?? ""
        taxExempt = try c.decodeIfPresent(Bool.self, forKey: .taxExempt) ?? false
        autoEmailsOff = try c.decodeIfPresent(Bool.self, forKey: .autoEmailsOff) ?? false
        emailsStoppedAt = try c.decodeIfPresent(Date.self, forKey: .emailsStoppedAt)
    }

    // Written like the synthesized encoder, except that `autoEmailsOff` is left out while it is false (and `emailsStoppedAt`
    // while it is nil), so every client saved
    // before it existed keeps the same JSON (and the same team sync fingerprint).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(phone, forKey: .phone)
        try c.encode(email, forKey: .email)
        try c.encode(notes, forKey: .notes)
        try c.encode(emailConsent, forKey: .emailConsent)
        try c.encode(smsConsent, forKey: .smsConsent)
        try c.encodeIfPresent(consentRecordedAt, forKey: .consentRecordedAt)
        try c.encode(consentSource, forKey: .consentSource)
        try c.encodeIfPresent(optedOutAt, forKey: .optedOutAt)
        try c.encode(isLead, forKey: .isLead)
        try c.encodeIfPresent(reviewAskedAt, forKey: .reviewAskedAt)
        try c.encode(portalLastName, forKey: .portalLastName)
        try c.encode(taxExempt, forKey: .taxExempt)
        if autoEmailsOff { try c.encode(true, forKey: .autoEmailsOff) }
        try c.encodeIfPresent(emailsStoppedAt, forKey: .emailsStoppedAt)
    }
}

public enum ContactValidation {
    /// A basic check that stops obvious mistakes and header-injection tricks. It does not prove the address works.
    public static func isValidEmail(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t == text, t.count <= 254, !t.contains(" "), !t.contains(","), !t.contains(";"), !t.contains("\n"), !t.contains("\r"), !t.contains("<"), !t.contains(">") else { return false }
        let parts = t.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].count <= 64 else { return false }
        let domain = parts[1]
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else { return false }
        return true
    }

    public static func isValidPhone(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber)
        return digits.count >= 10 && digits.count <= 15
    }

    /// For a field where the email is optional: nil when it is empty or could work, otherwise what to tell the person.
    public static func emailProblem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || isValidEmail(t) ? nil : "That email address does not look right. Fix it or leave it empty."
    }

    /// For a field where the phone is optional: nil when it is empty or looks like a number someone could call
    /// (7 to 15 digits, with the usual punctuation or an extension), otherwise what to tell the person.
    public static func phoneProblem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let digits = t.filter(\.isNumber).count
        let oddLetters = t.contains { $0.isLetter && !"extEXT".contains($0) }
        return (7...15).contains(digits) && !oddLetters ? nil : "That phone number does not look right. Use 7 to 15 digits, or leave it empty."
    }
}

/// A place a crew services (a driveway, a lot, a set of walks).
public struct Site: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var customerID: UUID
    public var address: String
    public var latitude: Double?
    public var longitude: Double?
    /// 1 = most important (hospital lot), larger = lower priority. Used for dispatch order.
    public var priority: Int
    /// Snow depth (inches) that triggers service for this site.
    public var triggerInches: Double
    /// Standing instructions shown to the crew (gate codes, "don't pile on the lawn").
    public var instructions: String
    /// Lawn or lot size measured on the satellite map, in square feet. nil until someone measures it.
    public var lawnAreaSqFt: Double? = nil
    /// Short labels for sorting and filtering ("Commercial", "Priority", "Salt only"). See PropertyDetails.swift.
    public var tags: [String] = []
    /// The services done at this property, in the order the crew does them (PropertyDetails.swift).
    public var services: [PropertyServiceItem] = []
    /// Where piles go, drains, walkways: free text plus optional pinned items (PropertyDetails.swift).
    public var siteNotes = PropertySiteNotes()
    /// Files kept for this property: contract, insurance certificate, preseason photos, site map (PropertyDetails.swift).
    public var documents: [PropertyDocument] = []
    /// The paved area the crew salts (lot, drive and walks), in square feet. Gives each visit's spread rate (FieldVisit.swift).
    public var saltAreaSqFt: Double? = nil

    public init(id: UUID = UUID(), customerID: UUID, address: String, latitude: Double? = nil,
                longitude: Double? = nil, priority: Int = 3, triggerInches: Double = 2,
                instructions: String = "") {
        self.id = id
        self.customerID = customerID
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.priority = priority
        self.triggerInches = triggerInches
        self.instructions = instructions
    }

    private enum CodingKeys: String, CodingKey {
        case id, customerID, address, latitude, longitude, priority, triggerInches, instructions, lawnAreaSqFt
        case tags, services, siteNotes, documents, saltAreaSqFt
    }

    // Older saved files and sync rows have none of the property details, so each falls back to empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        customerID = try c.decode(UUID.self, forKey: .customerID)
        address = try c.decode(String.self, forKey: .address)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        priority = try c.decode(Int.self, forKey: .priority)
        triggerInches = try c.decode(Double.self, forKey: .triggerInches)
        instructions = try c.decode(String.self, forKey: .instructions)
        lawnAreaSqFt = try c.decodeIfPresent(Double.self, forKey: .lawnAreaSqFt)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        services = (try? c.decodeIfPresent([PropertyServiceItem].self, forKey: .services)) ?? []
        siteNotes = (try? c.decodeIfPresent(PropertySiteNotes.self, forKey: .siteNotes)) ?? PropertySiteNotes()
        documents = (try? c.decodeIfPresent([PropertyDocument].self, forKey: .documents)) ?? []
        saltAreaSqFt = try? c.decodeIfPresent(Double.self, forKey: .saltAreaSqFt)
    }

    // Empty property details are left out, so a site nobody added details to is written exactly as before
    // (its sync fingerprint does not change and older app versions read it unchanged).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(customerID, forKey: .customerID)
        try c.encode(address, forKey: .address)
        try c.encodeIfPresent(latitude, forKey: .latitude)
        try c.encodeIfPresent(longitude, forKey: .longitude)
        try c.encode(priority, forKey: .priority)
        try c.encode(triggerInches, forKey: .triggerInches)
        try c.encode(instructions, forKey: .instructions)
        try c.encodeIfPresent(lawnAreaSqFt, forKey: .lawnAreaSqFt)
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        if !services.isEmpty { try c.encode(services, forKey: .services) }
        if !siteNotes.isEmpty { try c.encode(siteNotes, forKey: .siteNotes) }
        if !documents.isEmpty { try c.encode(documents, forKey: .documents) }
        try c.encodeIfPresent(saltAreaSqFt, forKey: .saltAreaSqFt)
    }
}

public struct SnowContract: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var siteID: UUID
    /// Season label, e.g. "2026-27".
    public var season: String
    public var terms: ContractTerms
    /// A multi-line agreement (Agreements.swift). When set, billing follows it and `terms` is only its summary for older
    /// screens. Nil on contracts made before agreements: they bill by `terms` exactly as before.
    public var agreement: AgreementTerms?
    /// The quote this contract came from.
    public var quoteID: UUID?
    /// When the agreement started (the quote was accepted), so the schedule and the cap count from there.
    public var startedAt: Date?

    public init(id: UUID = UUID(), siteID: UUID, season: String, terms: ContractTerms, agreement: AgreementTerms? = nil,
                quoteID: UUID? = nil, startedAt: Date? = nil) {
        self.id = id
        self.siteID = siteID
        self.season = season
        self.terms = terms
        self.agreement = agreement
        self.quoteID = quoteID
        self.startedAt = startedAt
    }

    /// The contract's terms in the multi-line form, for display: the agreement, or the old terms converted.
    public var effectiveAgreement: AgreementTerms { agreement ?? AgreementTerms(legacy: terms) }

    /// One plain sentence describing the contract.
    public var summary: String { agreement?.summary ?? terms.summary }
}
