import Foundation

// What an employee's phone keeps when their access changes (security review).
//
// Row security decides what the server sends, but rows a phone already received stay on it. So when the owner takes a
// permission away (or a different person signs in on a shared phone), the phone removes, right away, what that login
// may no longer read: invoices, quotes, contracts, expenses, property and job prices, edit-log lines about them,
// other people's jobs and the clients and properties that came only with those jobs. The server would not send them
// again anyway; this makes sure they are not left behind on the phone.

extension TeamSync {
    /// Removes from an employee's phone what their current permissions no longer allow them to read (everything, once the
    /// login is switched off). The owner's phone
    /// and a phone without team sync are left alone. Removed rows also lose their sync fingerprints, so the phone never
    /// sends them as deletes. Returns how many things were removed.
    @discardableResult
    public static func scrubUnreadable(_ data: inout AppData) -> Int {
        guard var state = data.teamSync, !state.isOwner else { return 0 }
        // A login the owner switched off keeps nothing of the business on this phone (the server sends it nothing
        // either). Signing in again after the owner turns the login back on starts from what the server sends.
        if state.disabled {
            let held = data.customers.count + data.sites.count + data.jobs.count + data.invoices.count + data.quotes.count
                + data.team.count + data.timeEntries.count + data.expenses.count + data.contracts.count
            data = data.erasedCopy()
            return held
        }
        let writer = SyncWriter(state: state)
        var removed = 0
        func forget(_ kind: SyncKind, _ id: UUID) {
            let key = TeamSync.key(kind, id)
            state.fingerprints[key] = nil
            state.tombstones[key] = nil
            removed += 1
        }
        func drop<T: Identifiable>(_ kind: SyncKind, _ list: inout [T], where unreadable: (T) -> Bool) where T.ID == UUID {
            let gone = list.filter(unreadable)
            guard !gone.isEmpty else { return }
            for item in gone { forget(kind, item.id) }
            let ids = Set(gone.map(\.id))
            list.removeAll { ids.contains($0.id) }
        }

        // Whole kinds.
        if !writer.mayRead(.invoice) { drop(.invoice, &data.invoices) { _ in true } }
        if !writer.mayRead(.quote) { drop(.quote, &data.quotes) { _ in true } }
        if !writer.mayRead(.contract) { drop(.contract, &data.contracts) { _ in true } }
        if !writer.mayRead(.expense) { drop(.expense, &data.expenses) { _ in true } }
        if !writer.mayRead(.subPayment) { drop(.subPayment, &data.subPayments) { _ in true } }
        drop(.auditEntry, &data.auditLog) { !writer.mayRead(.auditEntry, entity: $0.entityKind) }

        // Prices inside records the person still sees.
        if !writer.mayRead(.sitePrivate) {
            for i in data.sites.indices where !data.sites[i].privateDetails.isEmpty {
                data.sites[i].applyPrivate(SitePrivateDetails(siteID: data.sites[i].id))
                forget(.sitePrivate, data.sites[i].id)
            }
        }
        if !writer.mayRead(.jobPrivate) {
            for i in data.jobs.indices where !data.jobs[i].privateDetails.isEmpty {
                data.jobs[i].applyPrivate(JobPrivateDetails(jobID: data.jobs[i].id))
                forget(.jobPrivate, data.jobs[i].id)
            }
        }
        if !writer.mayRead(.memberPay) {
            for i in data.team.indices where data.team[i].hourlyRate != nil || data.team[i].subPayTerms != nil {
                data.team[i].hourlyRate = nil
                data.team[i].subPayTerms = nil
            }
        }

        // Rows: other people's jobs without viewAllJobs, and clients / properties that came only with those jobs.
        let me = state.memberID
        let p = writer.permissions
        if !writer.isSubcontractor {
            if !p.contains(.viewAllJobs) && !p.contains(.editJobs) {
                drop(.job, &data.jobs) { job in me.map { !job.assigneeIDs.contains($0) } ?? true }
            }
            if !p.contains(.viewClients) && !p.contains(.editClients) {
                let linkedSites = Set(data.jobs.compactMap(\.siteID))
                let linkedCustomers = Set(data.jobs.compactMap(\.customerID))
                    .union(data.sites.filter { linkedSites.contains($0.id) }.map(\.customerID))
                drop(.site, &data.sites) { !linkedSites.contains($0.id) }
                drop(.customer, &data.customers) { !linkedCustomers.contains($0.id) }
            }
        }
        data.teamSync = state
        return removed
    }

    /// Before an employee's login is linked on this phone: if the phone still holds the records of a DIFFERENT person
    /// of the same business (a shared phone), they are wiped first, so the new person starts from what the server sends
    /// them and never sees what the previous person could. The trial or plan of the phone is kept. Returns true when
    /// the phone was wiped.
    @discardableResult
    public static func prepareForEmployee(_ data: inout AppData, businessID: UUID, memberID: UUID, login: String) -> Bool {
        guard let linked = data.teamSync, linked.businessID == businessID, !linked.isOwner else { return false }
        let samePerson = linked.memberID == memberID && LoginRules.normalizedUsername(linked.login) == LoginRules.normalizedUsername(login)
        guard !samePerson else { return false }
        data = data.erasedCopy()
        return true
    }
}
