import Foundation

/// Suggests a tax name, rate and currency from where the business is: the country (ISO code such as "US", "CA", "GB")
/// and, for the US and Canada, the state or province (code such as "NY" or "ON", or its full name).
///
/// The place comes from the business address in Settings, the phone's region (`Locale.current.region`) or a one-time
/// location look-up, all in the UI layer. This file only holds the table, so it can be tested on Linux.
///
/// The rates are **standard** rates only: US state-level sales tax (no county or city tax), Canadian GST/HST/PST, and
/// standard VAT/GST elsewhere. Local taxes may add to them, and many places do not tax snow removal or landscaping at
/// all, so the app always shows `disclaimer` with a suggestion and the owner can change it.
public enum TaxSuggestion {
    /// When the table was last checked against published standard rates.
    public static let tableVersion = "2026-11-01"

    public static let disclaimer = "Suggested from your location. Local and county taxes may add to this, and some places don't tax snow removal or landscaping. Check with your accountant."

    public struct Result: Equatable, Sendable {
        /// "US-NY", "CA-ON", "GB".
        public let place: String
        /// A name for the place, for example "New York" or "United Kingdom".
        public let placeName: String
        public let label: String
        /// Thousandths of a percent (8.875% = 8875).
        public let rateMillipercent: Int
        public let pricesIncludeTax: Bool
        public let currencyCode: String
        /// Something specific to this place the owner should know, or "".
        public let note: String

        public var rateText: String { TaxSettings.percentText(rateMillipercent) }
    }

    // MARK: lookup

    /// The suggestion for a place, or nil when the country is not in the table (the owner then sets the rate by hand;
    /// the currency can still be found with `currencyCode(forCountry:)`).
    /// For the US or Canada with no known state or province, the result has no rate (0%) and asks for the state.
    public static func suggest(country: String?, region: String? = nil) -> Result? {
        guard let cc = normalizeCountry(country) else { return nil }
        switch cc {
        case "US":
            guard let st = usState(region), let row = usStates[st] else {
                return Result(place: "US", placeName: "United States", label: "Sales tax", rateMillipercent: 0, pricesIncludeTax: false,
                              currencyCode: "USD", note: "Sales tax is set by each state. Add your business address to get your state's rate.")
            }
            let note = row.rate == 0 ? "\(row.name) has no statewide sales tax. Some cities or boroughs do." : ""
            return Result(place: "US-\(st)", placeName: row.name, label: "Sales tax", rateMillipercent: row.rate, pricesIncludeTax: false,
                          currencyCode: "USD", note: note)
        case "CA":
            guard let pr = caProvince(region), let row = caProvinces[pr] else {
                return Result(place: "CA", placeName: "Canada", label: "GST", rateMillipercent: 5000, pricesIncludeTax: false,
                              currencyCode: "CAD", note: "Add your business address to include your province's HST or PST.")
            }
            return Result(place: "CA-\(pr)", placeName: row.name, label: row.label, rateMillipercent: row.rate, pricesIncludeTax: false,
                          currencyCode: "CAD", note: row.note)
        default:
            guard let row = countries[cc] else { return nil }
            return Result(place: cc, placeName: row.name, label: row.label, rateMillipercent: row.rate, pricesIncludeTax: true,
                          currencyCode: row.currency, note: "")
        }
    }

    /// The currency for a country code, or nil when unknown.
    public static func currencyCode(forCountry country: String?) -> String? {
        guard let cc = normalizeCountry(country) else { return nil }
        if cc == "US" { return "USD" }
        if cc == "CA" { return "CAD" }
        return countries[cc]?.currency ?? extraCurrencies[cc]
    }

    static func normalizeCountry(_ country: String?) -> String? {
        guard let raw = country?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let up = raw.uppercased()
        if up == "UK" { return "GB" }
        if up == "USA" || up == "UNITED STATES" || up == "UNITED STATES OF AMERICA" { return "US" }
        if up == "CANADA" { return "CA" }
        guard up.count == 2, up.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return countries.first { $0.value.name.uppercased() == up }?.key
        }
        return up
    }

    static func usState(_ region: String?) -> String? {
        guard let r = region?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !r.isEmpty else { return nil }
        let code = r.hasPrefix("US-") ? String(r.dropFirst(3)) : r
        if usStates[code] != nil { return code }
        return usStates.first { $0.value.name.uppercased() == code }?.key
    }

    static func caProvince(_ region: String?) -> String? {
        guard let r = region?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !r.isEmpty else { return nil }
        let code = r.hasPrefix("CA-") ? String(r.dropFirst(3)) : r
        if caProvinces[code] != nil { return code }
        if code == "QUÉBEC" { return "QC" }
        if code == "PEI" { return "PE" }
        return caProvinces.first { $0.value.name.uppercased() == code }?.key
    }

    // MARK: tables

    /// US state-level sales tax (no local tax), thousandths of a percent. Utah and Virginia include their statewide local
    /// part (Utah 6.1%, Virginia 5.3%), as usually quoted. Hawaii's is the general excise tax; New Mexico's the gross receipts tax.
    static let usStates: [String: (name: String, rate: Int)] = [
        "AL": ("Alabama", 4000), "AK": ("Alaska", 0), "AZ": ("Arizona", 5600), "AR": ("Arkansas", 6500),
        "CA": ("California", 7250), "CO": ("Colorado", 2900), "CT": ("Connecticut", 6350), "DE": ("Delaware", 0),
        "DC": ("District of Columbia", 6500), "FL": ("Florida", 6000), "GA": ("Georgia", 4000), "HI": ("Hawaii", 4000),
        "ID": ("Idaho", 6000), "IL": ("Illinois", 6250), "IN": ("Indiana", 7000), "IA": ("Iowa", 6000),
        "KS": ("Kansas", 6500), "KY": ("Kentucky", 6000), "LA": ("Louisiana", 5000), "ME": ("Maine", 5500),
        "MD": ("Maryland", 6000), "MA": ("Massachusetts", 6250), "MI": ("Michigan", 6000), "MN": ("Minnesota", 6875),
        "MS": ("Mississippi", 7000), "MO": ("Missouri", 4225), "MT": ("Montana", 0), "NE": ("Nebraska", 5500),
        "NV": ("Nevada", 6850), "NH": ("New Hampshire", 0), "NJ": ("New Jersey", 6625), "NM": ("New Mexico", 4875),
        "NY": ("New York", 4000), "NC": ("North Carolina", 4750), "ND": ("North Dakota", 5000), "OH": ("Ohio", 5750),
        "OK": ("Oklahoma", 4500), "OR": ("Oregon", 0), "PA": ("Pennsylvania", 6000), "RI": ("Rhode Island", 7000),
        "SC": ("South Carolina", 6000), "SD": ("South Dakota", 4200), "TN": ("Tennessee", 7000), "TX": ("Texas", 6250),
        "UT": ("Utah", 6100), "VT": ("Vermont", 6000), "VA": ("Virginia", 5300), "WA": ("Washington", 6500),
        "WV": ("West Virginia", 6000), "WI": ("Wisconsin", 5000), "WY": ("Wyoming", 4000),
    ]

    /// Canada: GST 5% everywhere; HST provinces charge one combined tax; BC, Manitoba, Saskatchewan and Quebec add their own.
    static let caProvinces: [String: (name: String, label: String, rate: Int, note: String)] = [
        "AB": ("Alberta", "GST", 5000, ""),
        "BC": ("British Columbia", "GST", 5000, "BC's 7% PST usually doesn't apply to services like snow removal or landscaping, so only GST is suggested. It can apply to goods you sell."),
        "MB": ("Manitoba", "GST + RST", 12000, "5% GST plus 7% Manitoba RST. RST doesn't apply to every service; check yours."),
        "NB": ("New Brunswick", "HST", 15000, ""),
        "NL": ("Newfoundland and Labrador", "HST", 15000, ""),
        "NS": ("Nova Scotia", "HST", 14000, ""),
        "ON": ("Ontario", "HST", 13000, ""),
        "PE": ("Prince Edward Island", "HST", 15000, ""),
        "QC": ("Quebec", "GST + QST", 14975, "5% GST plus 9.975% QST."),
        "SK": ("Saskatchewan", "GST + PST", 11000, "5% GST plus 6% Saskatchewan PST."),
        "NT": ("Northwest Territories", "GST", 5000, ""),
        "NU": ("Nunavut", "GST", 5000, ""),
        "YT": ("Yukon", "GST", 5000, ""),
    ]

    /// Standard VAT / GST by country (ISO code), with the currency.
    static let countries: [String: (name: String, label: String, rate: Int, currency: String)] = [
        "GB": ("United Kingdom", "VAT", 20000, "GBP"),
        "IE": ("Ireland", "VAT", 23000, "EUR"),
        "AT": ("Austria", "VAT", 20000, "EUR"),
        "BE": ("Belgium", "VAT", 21000, "EUR"),
        "BG": ("Bulgaria", "VAT", 20000, "EUR"),
        "HR": ("Croatia", "VAT", 25000, "EUR"),
        "CY": ("Cyprus", "VAT", 19000, "EUR"),
        "CZ": ("Czechia", "VAT", 21000, "CZK"),
        "DK": ("Denmark", "VAT", 25000, "DKK"),
        "EE": ("Estonia", "VAT", 24000, "EUR"),
        "FI": ("Finland", "VAT", 25500, "EUR"),
        "FR": ("France", "VAT", 20000, "EUR"),
        "DE": ("Germany", "VAT", 19000, "EUR"),
        "GR": ("Greece", "VAT", 24000, "EUR"),
        "HU": ("Hungary", "VAT", 27000, "HUF"),
        "IT": ("Italy", "VAT", 22000, "EUR"),
        "LV": ("Latvia", "VAT", 21000, "EUR"),
        "LT": ("Lithuania", "VAT", 21000, "EUR"),
        "LU": ("Luxembourg", "VAT", 17000, "EUR"),
        "MT": ("Malta", "VAT", 18000, "EUR"),
        "NL": ("Netherlands", "VAT", 21000, "EUR"),
        "PL": ("Poland", "VAT", 23000, "PLN"),
        "PT": ("Portugal", "VAT", 23000, "EUR"),
        "RO": ("Romania", "VAT", 21000, "RON"),
        "SK": ("Slovakia", "VAT", 23000, "EUR"),
        "SI": ("Slovenia", "VAT", 22000, "EUR"),
        "ES": ("Spain", "VAT", 21000, "EUR"),
        "SE": ("Sweden", "VAT", 25000, "SEK"),
        "NO": ("Norway", "VAT", 25000, "NOK"),
        "IS": ("Iceland", "VAT", 24000, "ISK"),
        "CH": ("Switzerland", "VAT", 8100, "CHF"),
        "LI": ("Liechtenstein", "VAT", 8100, "CHF"),
        "AU": ("Australia", "GST", 10000, "AUD"),
        "NZ": ("New Zealand", "GST", 15000, "NZD"),
        "JP": ("Japan", "Consumption tax", 10000, "JPY"),
        "KR": ("South Korea", "VAT", 10000, "KRW"),
        "SG": ("Singapore", "GST", 9000, "SGD"),
        "ZA": ("South Africa", "VAT", 15000, "ZAR"),
        "IN": ("India", "GST", 18000, "INR"),
        "MX": ("Mexico", "IVA", 16000, "MXN"),
        "CL": ("Chile", "IVA", 19000, "CLP"),
        "AE": ("United Arab Emirates", "VAT", 5000, "AED"),
        "SA": ("Saudi Arabia", "VAT", 15000, "SAR"),
        "IL": ("Israel", "VAT", 18000, "ILS"),
        "TR": ("Türkiye", "VAT", 20000, "TRY"),
    ]

    /// Currencies for places with no tax row (or a tax too varied to suggest).
    static let extraCurrencies: [String: String] = [
        "PR": "USD", "GU": "USD", "VI": "USD", "AS": "USD", "MP": "USD",
        "MC": "EUR", "SM": "EUR", "VA": "EUR", "AD": "EUR", "ME": "EUR", "XK": "EUR",
        "HK": "HKD", "TW": "TWD", "CN": "CNY", "BR": "BRL", "AR": "ARS", "CO": "COP", "PE": "PEN",
    ]
}
