import Foundation

/// The kind of airspace a record describes, in terms every source's airspace types map onto, so
/// that copies of one airspace published by different sources can be recognized.
enum AirspaceFamily: String, Sendable {
  /// Control zones, control and terminal areas, airways, and airspace a source types only by its
  /// ICAO class.
  case controlled
  /// Restricted, prohibited, danger, warning, alert, military operations and protected areas.
  case specialUse = "special_use"
  /// Aerodrome traffic, radio and transponder mandatory, traffic information and temporarily
  /// reserved zones.
  case zone
  /// Flight information regions and control or information sectors.
  case region
  /// Gliding, hang gliding and other sporting or recreational activity areas.
  case activity
}

/// Where an airspace type sits among the families, and the designation within its family that
/// two copies of one airspace share, such as `restricted` or `rmz`. Controlled airspace is
/// designated by its ICAO class instead.
struct AirspaceKind: Sendable {
  /// The designation of a type that stands for any designation of its family.
  static let anyDesignation = "*"
  private static let reservedDesignation = "reserved"

  let family: AirspaceFamily
  let designation: String?

  /// Whether the airspace is reserved only while an activity needs it.
  var isTemporarilyReserved: Bool { family == .zone && designation == Self.reservedDesignation }

  /// The family followed by the designation, when the type has one.
  var components: [String] { [family.rawValue] + (designation.map { [$0] } ?? []) }
}

/// The airspace type names one source uses.
enum AirspaceVocabulary: Sendable {
  case faa, openAIP, aixm

  /// The vocabulary of a source's airspace records, or nil for a source that publishes none.
  init?(_ source: SourceName) {
    switch source {
    case .cifp: self = .faa
    case .openaip: self = .openAIP
    case .ukAIP, .ofm: self = .aixm
    default: return nil
    }
  }

  /// The kind of each airspace type the vocabulary names. FAA special-use airspace is named by
  /// its type and restrictive type, such as `special_use/R`.
  var kinds: [String: AirspaceKind] {
    switch self {
    case .faa: Self.faaKinds
    case .openAIP: Self.openAIPKinds
    case .aixm: Self.aixmKinds
    }
  }

  /// The kinds as a JSON object from each type to its family and designation.
  var json: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(kinds.mapValues(\.components)),
      let json = String(bytes: data, encoding: .utf8)
    else {
      preconditionFailure("String arrays always encode as UTF-8 JSON.")
    }
    return json
  }

  private static func kinds(
    _ family: AirspaceFamily, _ designations: [String: String?]
  ) -> [String: AirspaceKind] {
    designations.mapValues { AirspaceKind(family: family, designation: $0) }
  }

  private static func merged(_ groups: [String: AirspaceKind]...) -> [String: AirspaceKind] {
    groups.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
  }

  private static let faaKinds = merged(
    kinds(.controlled, ["controlled": nil]),
    kinds(
      .specialUse,
      [
        "special_use": nil, "special_use/R": "restricted", "special_use/P": "prohibited",
        "special_use/W": "danger", "special_use/D": "danger", "special_use/C": "danger",
        "special_use/A": "alert", "special_use/M": "military", "special_use/T": "military"
      ]))

  private static let openAIPKinds = merged(
    kinds(
      .controlled,
      ["CTR": nil, "CTA": nil, "TMA": nil, "LTA": nil, "UTA": nil, "MCTR": nil, "airway": nil]),
    kinds(
      .specialUse,
      [
        "restricted": "restricted", "prohibited": "prohibited", "danger": "danger",
        "warning": "danger", "alert": "alert", "MTA": "military", "protected": "protected",
        "lowAltitudeOverflightRestriction": "protected", "ADIZ": "adiz"
      ]),
    kinds(
      .zone,
      [
        "ATZ": "traffic", "MATZ": "traffic", "HTZ": "traffic", "RMZ": "rmz", "TMZ": "tmz",
        "TRA": "reserved", "TSA": "reserved", "TIZ": "information", "TIA": "information"
      ]),
    kinds(
      .region,
      [
        "FIR": "fir", "UIR": "uir", "ACCSector": "sector", "FISSector": "sector",
        "VFRSector": "sector"
      ]),
    kinds(.activity, ["glidingSector": nil, "aerialSportingOrRecreationalActivity": nil]))

  /// AIXM 5.1 and OFMX types. The UK AIP types its aerodrome traffic, radio and transponder
  /// mandatory zones as regulated or other airspace, so those match any designation of a zone.
  private static let aixmKinds = merged(
    kinds(
      .controlled,
      [
        "CTR": nil, "CTR_P": nil, "CTA": nil, "CTA_P": nil, "TMA": nil, "TMA_P": nil,
        "OCA": nil, "OCA_P": nil, "UTA": nil, "UTA_P": nil, "CLASS": nil, "AWY": nil
      ]),
    kinds(
      .specialUse,
      [
        "R": "restricted", "R-AMC": "restricted", "P": "prohibited", "D": "danger",
        "D_OTHER": "danger", "D-AMC": "danger", "W": "danger", "A": "alert",
        "PROTECT": "protected", "NRA": "protected", "ADIZ": "adiz"
      ]),
    kinds(
      .zone,
      [
        "ATZ": "traffic", "ATZ_P": "traffic", "HTZ": "traffic", "RMZ": "rmz", "TMZ": "tmz",
        "TRA": "reserved", "TSA": "reserved", "CBA": "reserved", "FIZ": "information",
        "TIZ": "information", "RAS": AirspaceKind.anyDesignation,
        "OTHER": AirspaceKind.anyDesignation
      ]),
    kinds(
      .region,
      [
        "FIR": "fir", "FIR_P": "fir", "UIR": "uir", "UIR_P": "uir", "SECTOR": "sector",
        "SECTOR_C": "sector", "VFR-SECTOR": "sector"
      ]),
    kinds(
      .activity, ["GLDR": nil, "HPGLDR": nil, "ULM": nil, "ACRO": nil, "PARA": nil, "MODEL": nil]
    ))
}
