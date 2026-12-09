import Foundation

// Job prices kept out of the job row (security review, server migration 0009_security_hardening.sql).
//
// A job row is readable by the crew it is assigned to, so what a visit costs and which visits were billed travel in a
// separate `jobPrivate` row that only logins with revenue access read and write (never a subcontractor), the same way a
// property's prices travel in `sitePrivate`. The server enforces it too: it removes the price keys from every job row
// and keeps them in jobPrivate when the writer may change prices.

/// A job's prices and billed visits, as its `jobPrivate` row holds them.
public struct JobPrivateDetails: Equatable, Codable, Sendable {
    public var jobID: UUID
    public var priceLines: [JobPriceLine]?
    public var invoicedVisits: [String: UUID]?

    public init(jobID: UUID, priceLines: [JobPriceLine]? = nil, invoicedVisits: [String: UUID]? = nil) {
        self.jobID = jobID
        self.priceLines = priceLines
        self.invoicedVisits = invoicedVisits
    }

    public var isEmpty: Bool { (priceLines ?? []).isEmpty && (invoicedVisits ?? [:]).isEmpty }
}

extension Job {
    /// The job as every assigned crew member may see it: no prices, no billed visits.
    public var publicCopy: Job {
        var copy = self
        copy.priceLines = nil
        copy.invoicedVisits = nil
        return copy
    }

    /// The prices and billed visits split out of the job.
    public var privateDetails: JobPrivateDetails {
        JobPrivateDetails(jobID: id, priceLines: priceLines, invoicedVisits: invoicedVisits)
    }

    /// This job's prices put into `other` (a job row from the server, which carries none).
    public func mergingPrivate(into other: Job) -> Job {
        var copy = other
        copy.priceLines = priceLines
        copy.invoicedVisits = invoicedVisits
        return copy
    }

    public mutating func applyPrivate(_ details: JobPrivateDetails) {
        priceLines = details.priceLines
        invoicedVisits = details.invoicedVisits
    }
}

extension TeamSync {
    /// The server level of supabase/migrations/0009_security_hardening.sql (job prices in jobPrivate, sessions cut off).
    public static let jobPrivateLevel = 9

    /// True when job rows go without prices and the prices go in jobPrivate rows.
    static func splitsJobPrices(_ data: AppData) -> Bool {
        (data.teamSync?.serverLevel ?? 0) >= jobPrivateLevel
    }
}
