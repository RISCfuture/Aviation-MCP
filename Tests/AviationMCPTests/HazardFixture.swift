import Foundation
import MCP

@testable import AviationMCP

/// AWC entries for the hazard tests, over a one-degree square west of Denver.
enum HazardFixture {
  /// 2026-12-22T03:00:00Z, the first snapshot of the fixture G-AIRMET package.
  static let packageStart = Date(timeIntervalSince1970: 1_797_908_400)

  static func feed(_ entries: [[String: Value]]) -> HazardFeed {
    HazardFeed(entries: entries, retrievedAt: packageStart)
  }

  private static let square: Value = [
    ["lat": "39.00", "lon": "-106.00"], ["lat": "39.00", "lon": "-105.00"],
    ["lat": "40.00", "lon": "-105.00"], ["lat": "40.00", "lon": "-106.00"],
    ["lat": "39.00", "lon": "-106.00"]
  ]

  private static func validTime(_ hour: Int) -> Value {
    .string(packageStart.addingTimeInterval(Double(hour) * 3600).ISO8601Format())
  }

  static func icing(top: String, hour: Int = 0, tag: String = "1C") -> [String: Value] {
    [
      "product": "ZULU", "hazard": "ICE", "tag": .string(tag), "severity": "MOD",
      "geometryType": "AREA", "geom": "AREA", "forecastHour": .int(hour),
      "validTime": validTime(hour), "issueTime": 1_797_907_500, "top": .string(top),
      "base": "FZL", "fzltop": "080", "fzlbase": "SFC", "status": "NRML", "coords": square
    ]
  }

  static func freezingLevel(_ level: String, hour: Int = 0) -> [String: Value] {
    [
      "product": "ZULU", "hazard": "FZLVL", "tag": "1C", "geometryType": "LINE", "geom": "LINE",
      "forecastHour": .int(hour), "validTime": validTime(hour), "issueTime": 1_797_907_500,
      "level": .string(level),
      "coords": [["lat": "39.60", "lon": "-106.50"], ["lat": "39.60", "lon": "-104.50"]]
    ]
  }

  static func sigmet(
    hazard: String, top: Int, from: Double, until: Double,
    raw: String = "CONVECTIVE SIGMET 4W VALID UNTIL 0455Z"
  ) -> [String: Value] {
    [
      "icaoId": "KKCI", "firId": "KMKC", "firName": "US WEST", "seriesId": "4W",
      "sigmetType": "OBS", "hazard": .string(hazard), "qualifier": "EMBD",
      "issueTime": "2026-12-22T02:55:00.000Z",
      "validTimeFrom": .double(packageStart.timeIntervalSince1970 + from),
      "validTimeTo": .double(packageStart.timeIntervalSince1970 + until),
      "base": .null, "top": .int(top), "geom": "AREA", "coords": square, "dir": "80", "spd": "55",
      "chng": .null, "rawSigmet": .string(raw)
    ]
  }

  /// An international SIGMET over two areas, the first of which crosses the antimeridian.
  static let twoAreaSIGMET: [String: Value] = [
    "icaoId": "NFFN", "firId": "NFFF", "firName": "NFFF NADI", "seriesId": "02",
    "sigmetType": "FCST", "hazard": "TS", "qualifier": "EMBD",
    "validTimeFrom": .double(packageStart.timeIntervalSince1970),
    "validTimeTo": .double(packageStart.timeIntervalSince1970 + 14400), "base": .null,
    "top": 52000, "geom": "AREAS",
    "coords": [
      [
        ["lat": -15, "lon": 178], ["lat": -15, "lon": 182.5], ["lat": -18, "lon": 182.5],
        ["lat": -18, "lon": 178], ["lat": -15, "lon": 178]
      ],
      [
        ["lat": -10, "lon": 170], ["lat": -10, "lon": 172], ["lat": -12, "lon": 172],
        ["lat": -12, "lon": 170], ["lat": -10, "lon": 170]
      ]
    ], "dir": "SSW", "spd": "10", "chng": "INTSF",
    "rawSigmet": "EMBD TS FCST TOP\nABV FL520 MOV SSW 10KT INTSF="
  ]

  static func pirep(
    latitude: Double, altitude: Int, icing: String?, observedMinutesAgo: Double,
    urgent: Bool = false
  ) -> [String: Value] {
    [
      "lat": .double(latitude), "lon": -105.5, "fltLvl": .int(altitude), "fltLvlType": "DURD",
      "obsTime": .double(packageStart.timeIntervalSince1970 - observedMinutesAgo * 60),
      "acType": "C208", "pirepType": urgent ? "Urgent PIREP" : "PIREP",
      "icgInt1": .string(icing ?? ""), "icgType1": icing == nil ? "" : "RIME",
      "icgBas1": icing == nil ? .null : 80, "icgTop1": icing == nil ? .null : 110,
      "tbInt1": "", "clouds": .null, "rawOb": "DEN UA /OV DEN/TM 0240/FL090/TP C208/IC MOD RIME"
    ]
  }
}
