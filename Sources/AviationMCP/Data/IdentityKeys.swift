import Foundation

/// The kind of radio navaid an identity key names; combined facilities collapse to the
/// component a pilot tunes, so a VORTAC and a VOR/DME with one identifier share a key.
enum NavaidFamily: String, Sendable {
  case vor = "VOR"
  case ndb = "NDB"
  case dme = "DME"
}

/// Source-independent keys that identify one real-world entity across sources. A key is a
/// colon-separated string such as `icao:KSQL`, `lid:US:SQL` or `navaid:VOR:US:SFO`.
enum IdentityKeys {
  private static let icaoLength = 4

  static func icao(_ code: String?) -> String? {
    guard let code = code?.uppercased(), code.count == icaoLength,
      code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
    else { return nil }
    return "icao:" + code
  }

  static func lid(country: String?, _ code: String?) -> String? {
    guard let country, let code = code?.uppercased(), !code.isEmpty else { return nil }
    return "lid:\(country):\(code)"
  }

  static func navaid(_ family: NavaidFamily?, country: String?, _ identifier: String?) -> String? {
    guard let family, let country, let identifier = identifier?.uppercased(), !identifier.isEmpty
    else { return nil }
    return "navaid:\(family.rawValue):\(country):\(identifier)"
  }

  /// The key of a reporting point by its name within a country: uppercased, with colons, which
  /// separate key components, read as spaces and runs of whitespace collapsed.
  static func reportingPoint(country: String?, name: String) -> String? {
    let name = name.uppercased().replacing(":", with: " ").split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    guard let country, !name.isEmpty else { return nil }
    return "reporting_point:\(country):\(name)"
  }

  /// What every key of a reporting point by a publisher's designator begins with.
  static let reportingPointDesignatorPrefix = "reporting_point_designator:"

  /// The key of a reporting point by a designator its publisher assigns uniquely within a country.
  static func reportingPointDesignator(country: String?, _ designator: String) -> String? {
    guard let country else { return nil }
    return "\(reportingPointDesignatorPrefix)\(country):\(designator.uppercased())"
  }

  static func obstacle(_ oasNumber: String) -> String { "oas:" + oasNumber }
}

/// ISO 3166-1 alpha-2 countries and territories. U.S. territories are reported under their own
/// codes, never as `US`.
enum Territory {
  static let unitedStates = "US"

  private static let territoryNames = [
    "PUERTO RICO": "PR", "GUAM": "GU", "VIRGIN ISLANDS": "VI", "U.S. VIRGIN ISLANDS": "VI",
    "AMERICAN SAMOA": "AS", "NORTHERN MARIANA ISLANDS": "MP",
    "COMMONWEALTH OF THE NORTHERN MARIANA ISLANDS": "MP"
  ]
  private static let separateCodes: Set<String> = [
    "PR", "GU", "VI", "AS", "MP", "UM", "FM", "MH", "PW"
  ]
  private static let icaoPrefixes = [
    "TJ": "PR", "TI": "VI", "NS": "AS", "PA": "US", "PH": "US", "K": "US", "C": "CA", "MM": "MX"
  ]
  private static let guamPrefix = "PGU"
  private static let marianasPrefix = "PG"

  private static let isoCodes = Set(Locale.Region.isoRegions.map(\.identifier))
  private static let associatedStateCountries = ["CN": "CA"]
  private static let usTerritoryCodes: Set<String> = ["PR", "GU", "VI", "AS", "MP", "UM"]
  private static let usStateCodes: Set<String> = [
    "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA",
    "KS", "KY", "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM",
    "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA",
    "WV", "WI", "WY"
  ]
  private static let regionsByName: [String: String] = {
    let english = Locale(identifier: "en_US")
    return Dictionary(
      Locale.Region.isoRegions.compactMap { region in
        english.localizedString(forRegionCode: region.identifier).map {
          ($0.uppercased(), region.identifier)
        }
      }, uniquingKeysWith: { first, _ in first })
  }()

  /// The country for a NASR two-letter state post-office code; any code that is not a
  /// territory or freely associated state is a U.S. state.
  static func fromStateCode(_ code: String?) -> String {
    guard let code = code?.uppercased(), separateCodes.contains(code) else { return unitedStates }
    return code
  }

  /// The country for a NASR airport. A U.S. airport has a state code. A foreign one has none and
  /// names its country in the code of its associated state, which may also be a U.S. postal code
  /// (`CO` is Colombia and Colorado). A non-U.S. ICAO identifier therefore decides first. Otherwise
  /// the code is a U.S. state or territory, Canada's `CN`, or an ISO country code. Any other code
  /// falls back to the ICAO identifier's country; nil when neither names one.
  static func fromAirport(stateCode: String?, associatedStateCode: String?, icao: String?)
    -> String?
  {
    if let stateCode, !stateCode.isEmpty { return fromStateCode(stateCode) }
    if let country = AIXMCountries.country(icao: icao, fallback: nil), country != unitedStates {
      return country
    }
    let code = associatedStateCode?.uppercased()
    if let code, usStateCodes.contains(code) { return unitedStates }
    if let code, usTerritoryCodes.contains(code) { return code }
    if let code, let country = associatedStateCountries[code] { return country }
    if let code, isoCodes.contains(code) { return code }
    return AIXMCountries.country(icao: icao, fallback: nil)
  }

  /// The country for NASR records that name their state and, outside the U.S., their country.
  /// A territory's state name wins over its country name, which NASR gives as the United States.
  static func fromNames(stateName: String?, countryName: String?) -> String? {
    if let territory = stateName.flatMap({ territoryNames[$0.uppercased()] }) { return territory }
    if let countryName = countryName?.uppercased(), !countryName.isEmpty {
      return territoryNames[countryName] ?? regionsByName[countryName]
    }
    return unitedStates
  }

  /// The country for a DOF record: its ISO country code, with U.S. territories as themselves.
  static func fromDOF(country: String, state: String?) -> String {
    let country = country.uppercased()
    return country == unitedStates ? fromStateCode(state) : country
  }

  /// The country for an ICAO airport identifier or airspace region, where the prefix belongs to
  /// a country the FAA publishes data for.
  static func fromICAO(_ code: String) -> String? {
    let code = code.uppercased()
    if code.hasPrefix(guamPrefix) { return "GU" }
    if code.hasPrefix(marianasPrefix) { return "MP" }
    return icaoPrefixes[String(code.prefix(2))] ?? icaoPrefixes[String(code.prefix(1))]
  }
}
