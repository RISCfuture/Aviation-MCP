import Foundation
import SwiftAIXM

extension AIXMSource {
  /// The AIXM source a stored source and dataset name, or `nil` for a source that is not published
  /// as AIXM or an open flightmaps region that does not exist.
  init?(_ source: SourceName, dataset: String) {
    switch source {
    case .ukAIP: self = .UKAIP
    case .ukObstacles: self = .UKObstacles
    case .ofm:
      guard let region = OpenFlightmapsRegion(rawValue: dataset) else { return nil }
      self = .openFlightmaps(region)
    default: return nil
    }
  }
}

extension AIXMSource {
  /// The AIXM source of a download, or `nil` for a source published in another format.
  init?(_ download: SourceDownload) {
    guard let source = SourceName(rawValue: download.source) else { return nil }
    self.init(source, dataset: download.dataset ?? "")
  }
}

/// Which country an ICAO location indicator belongs to, for airports whose data set names none.
enum AIXMCountries {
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
    "LR": "RO", "LS": "CH", "LZ": "SK", "LW": "MK", "LXGB": "GI",
    "SK": "CO",
    "TNCB": "BQ", "TNCC": "CW", "TNCE": "BQ", "TNCM": "SX", "TNCS": "BQ"
  ]
}
