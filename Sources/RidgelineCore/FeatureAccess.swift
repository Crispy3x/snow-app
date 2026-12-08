import Foundation

// Which screens and actions each signed-in person may use (Ridgeline Ops Pro, phase 7). One table instead of a
// permission check copied into every screen, so the matrix can be tested (FeatureAccessTests) and every Pro screen
// (storm billing, card payments, claim packet, report queue, crew map, sub pay, timesheet approval) follows the same
// rules as the server's row security.

public enum AppFeature: String, CaseIterable, Sendable {
    // Office
    case clients, clientContactDetails, invoices, revenue, quotes, requests
    // Storms and dispatch
    case stormStart, stormBoard, stormDispatch, stormBilling, stormFinish, crewMap
    // Money settings and client emails
    case stripeSettings, customerNoticeSettings, reportQueue, settings
    // Field
    case logVisits, driveRoutes, proofOfService, claimPacket, timeClock
    // Team
    case team, manageTeam, timesheetsAll, timesheetApproval, subPayStatements, mySubStatement, myTimesheet

    public var title: String {
        switch self {
        case .clients: return "Clients"
        case .clientContactDetails: return "Client email, notes and full contact"
        case .invoices: return "Invoices"
        case .revenue: return "Revenue"
        case .quotes: return "Quotes"
        case .requests: return "Client requests"
        case .stormStart: return "Start a storm"
        case .stormBoard: return "Storm live board"
        case .stormDispatch: return "Send storm routes"
        case .stormBilling: return "Bill a storm"
        case .stormFinish: return "Finish a storm"
        case .crewMap: return "Crew map"
        case .stripeSettings: return "Card payments (Stripe)"
        case .customerNoticeSettings: return "Automatic emails"
        case .reportQueue: return "Service report queue"
        case .settings: return "Settings"
        case .logVisits: return "Log visits"
        case .driveRoutes: return "Drive routes"
        case .proofOfService: return "Proof of service"
        case .claimPacket: return "Claim packet"
        case .timeClock: return "Time clock"
        case .team: return "Team"
        case .manageTeam: return "Add people and change roles"
        case .timesheetsAll: return "Everyone's timesheets"
        case .timesheetApproval: return "Approve timesheets"
        case .subPayStatements: return "Subcontractor pay"
        case .mySubStatement: return "My pay statement"
        case .myTimesheet: return "My timesheet"
        }
    }
}

extension AppData {
    /// May the person signed in on this phone use this screen or action? The owner may use everything except the
    /// subcontractor-only "my pay statement". A subcontractor gets only field tools and their own statement and week.
    public func allows(_ f: AppFeature) -> Bool {
        let owner = isOwnerSession
        let sub = isSubcontractorSession
        if sub {
            switch f {
            case .logVisits, .driveRoutes, .proofOfService: return can(.logVisits)
            case .timeClock, .myTimesheet: return can(.useTimeClock)
            case .mySubStatement: return true
            default: return false
            }
        }
        switch f {
        case .clients: return can(.viewClients)
        case .clientContactDetails: return can(.viewClients)
        case .invoices, .revenue: return can(.viewRevenue)
        case .quotes: return can(.viewQuotes)
        case .requests: return can(.viewRequests)
        case .stormStart, .stormDispatch: return can(.editJobs)
        case .stormBoard: return can(.editJobs) || can(.viewAllJobs)
        case .stormBilling, .stormFinish: return can(.editJobs) && can(.viewRevenue)
        // Matches crew_locations row security: the owner, editJobs or manageTeam.
        case .crewMap: return owner || can(.editJobs) || can(.manageTeam)
        // Stripe and the automatic email settings hold the business's money and client-email setup: owner only.
        case .stripeSettings, .customerNoticeSettings: return owner
        // The report queue emails clients their visit photos from the owner's client-email setup: owner only, like
        // the automatic email settings it lives in.
        case .reportQueue: return owner
        case .settings: return owner || can(.manageSettings)
        case .logVisits, .proofOfService: return can(.logVisits)
        case .driveRoutes: return can(.logVisits) || can(.editJobs)
        // A claim packet holds the client's details, the agreement and every visit: client access is needed.
        case .claimPacket: return can(.viewClients) && (can(.logVisits) || can(.viewAllJobs))
        case .timeClock: return can(.useTimeClock)
        case .myTimesheet: return can(.useTimeClock) && !owner
        case .team, .timesheetsAll: return can(.viewTeam) || can(.manageTeam)
        case .manageTeam, .timesheetApproval: return can(.manageTeam)
        case .subPayStatements: return owner || can(.viewRevenue) || can(.manageTeam)
        case .mySubStatement: return false
        }
    }
}
