import Foundation

/// The territories AIXM data sets cover: which ISO 3166 countries an open flightmaps region
/// contains, and which country an ICAO location indicator belongs to.
enum AIXMCountries {
  /// The countries of each open flightmaps region, which is named by its snapshot folder.
  static let regions: [String: [String]] = [
    "ebbu": ["BE", "LU"], "ed": ["DE"], "efin": ["FI"], "ehaa": ["NL"], "ekdk": ["DK"],
    "epww": ["PL"], "esaa": ["SE"], "fa": ["ZA", "LS", "SZ"], "fywh": ["NA"],
    "lbsr": ["BG", "RS", "ME"], "ldzo": ["HR", "BA"], "lf": ["FR"], "lggg": ["GR"],
    "lhcc": ["HU"], "li": ["IT"], "ljla": ["SI", "AL"], "lkaa": ["CZ"], "lmmm": ["MT"],
    "lovv": ["AT"], "lrbb": ["RO"], "lsas": ["CH", "LI"], "lzbb": ["SK"]
  ]

  /// The countries a source's data set covers; `dataset` names the region of an open flightmaps
  /// source.
  static func countries(of source: SourceName, dataset: String) -> [String] {
    switch source {
    case .ukAIP, .ukObstacles: ["GB"]
    case .ofm: regions[dataset] ?? []
    default: []
    }
  }

  /// The country of an airport, from its ICAO location indicator, or `fallback` when the
  /// indicator is missing or unassigned.
  static func country(icao: String?, fallback: String?) -> String? {
    guard let icao = icao?.uppercased(), icao.count == 4 else { return fallback }
    return [4, 2].lazy.compactMap { prefixes[String(icao.prefix($0))] }.first ?? fallback
  }

  private static let prefixes: [String: String] = [
    "EG": "GB", "EGJJ": "JE", "EGJA": "GG", "EGJB": "GG", "EGNS": "IM", "EGYP": "FK",
    "EB": "BE", "EL": "LU", "ED": "DE", "ET": "DE", "EF": "FI", "EH": "NL", "EK": "DK",
    "EP": "PL", "ES": "SE", "FA": "ZA", "FX": "LS", "FD": "SZ", "FY": "NA", "LB": "BG",
    "LY": "RS", "LYPG": "ME", "LYTV": "ME", "LD": "HR", "LQ": "BA", "LF": "FR", "LG": "GR",
    "LH": "HU", "LI": "IT", "LJ": "SI", "LA": "AL", "LK": "CZ", "LM": "MT", "LO": "AT",
    "LR": "RO", "LS": "CH", "LZ": "SK", "LW": "MK", "LXGB": "GI"
  ]
}
