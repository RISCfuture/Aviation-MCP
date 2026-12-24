import Foundation
import SwiftMETAR

extension ReportStandard {
  /// Prefixes of the stations that report the US way: those of the US and its territories, and
  /// Mexico's.
  private static let usPrefixes = ["K", "P", "TI", "TJ", "MM"]
  /// Kiribati's Line Islands, the one country among the `P` prefixes that reports the ICAO way.
  private static let lineIslandsPrefix = "PL"
  private static let canadianPrefix = "C"
  /// Stations the US runs in places whose own stations report the ICAO way.
  private static let usStationsAbroad: Set = [
    "BGTL", "EGUL", "EGUN", "EGVA", "ETAD", "ETAR", "ETEB", "ETIC", "ETIH", "ETIK", "ETOU", "FJDG",
    "MUGM", "NSTU", "NZCM", "NZFX", "NZSP", "NZWD", "OEPS", "OKAS", "OTBH", "RJOI", "RJTR", "RJTY",
    "RKJK", "RKSG", "RKSO", "RODN"
  ]

  /// The standard that the station named in a METAR or TAF reports by.
  init(report: String) {
    let station = report.split(whereSeparator: \.isWhitespace).first {
      $0.wholeMatch(of: /[A-Z][A-Z0-9]{3}/) != nil
    }
    self = station.map { Self(station: String($0)) } ?? .icao
  }

  private init(station: String) {
    if station.hasPrefix(Self.canadianPrefix) {
      self = .canada
    } else if Self.usStationsAbroad.contains(station) {
      self = .faa
    } else if station.hasPrefix(Self.lineIslandsPrefix) {
      self = .icao
    } else {
      self = Self.usPrefixes.contains(where: station.hasPrefix) ? .faa : .icao
    }
  }
}

extension METAR {
  /// Parses a METAR by its station's standard, as the station or aviationweather.gov wrote it.
  static func from(report: String, on reference: Date) async throws -> Self {
    try await from(
      string: report, on: reference, as: ReportStandard(report: report),
      source: .aviationWeatherCenter)
  }
}

extension TAF {
  /// Parses a TAF by its station's standard, as the station or aviationweather.gov wrote it.
  static func from(report: String, on reference: Date) async throws -> Self {
    try await from(
      string: report, on: reference, as: ReportStandard(report: report),
      source: .aviationWeatherCenter)
  }
}
