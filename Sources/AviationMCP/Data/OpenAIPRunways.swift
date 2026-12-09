import Foundation
import MCP
import SwiftOpenAIP

/// Maps the runways of an OpenAIP airport onto the NASR runway shape.
enum OpenAIPRunways {
  private static let pavedCompositions: Set<Runway.Surface.Composition> = [
    .asphalt, .concrete, .bituminous, .brick, .macadam, .nonBituminousMix
  ]

  static func maximumLength(_ runways: [Runway]) -> Value? {
    runways.compactMap { OpenAIPRecords.feet($0.length) }.max().map { .int(Int($0.rounded())) }
  }

  /// Joins the two directions OpenAIP lists separately into one runway with two ends.
  static func values(_ directions: [Runway]) -> [Value] {
    var order: [String] = []
    var groups: [String: [Runway]] = [:]
    for direction in directions {
      let key = pairingKey(direction.designator)
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(direction)
    }
    return order.compactMap { groups[$0] }.map(runway)
  }

  private static func runway(_ ends: [Runway]) -> Value {
    let ends = ends.sorted { $0.designator < $1.designator }
    let first = ends[0]
    return Normalization.object([
      "identifier": .string(ends.map(\.designator).joined(separator: "/")),
      "length_ft": OpenAIPRecords.wholeFeet(first.length),
      "width_ft": OpenAIPRecords.wholeFeet(first.width),
      "paved": first.surface.mainComposite.map { .bool(pavedCompositions.contains($0)) },
      "materials": .array(
        first.surface.composition.map(OpenAIPRecords.label).sorted(by: OpenAIPRecords.orderedText)),
      "surface_condition": first.surface.condition.map(OpenAIPRecords.label),
      "remarks": first.remarks.map(Value.string),
      "ends": .array(ends.map(end))
    ])
  }

  private static func end(_ runway: Runway) -> Value {
    Normalization.object([
      "identifier": .string(runway.designator),
      "threshold": runway.threshold.map(OpenAIPRecords.point),
      "threshold_elevation_msl_ft": OpenAIPRecords.feet(runway.threshold?.elevation).map(
        Value.double),
      "heading_true_deg": .double(runway.trueHeading.converted(to: .degrees).value),
      "tora_ft": OpenAIPRecords.wholeFeet(runway.declaredDistances.TORA),
      "toda_ft": OpenAIPRecords.wholeFeet(runway.declaredDistances.TODA),
      "asda_ft": OpenAIPRecords.wholeFeet(runway.declaredDistances.ASDA),
      "lda_ft": OpenAIPRecords.wholeFeet(runway.declaredDistances.LDA),
      "right_traffic": runway.turnDirection.map { .bool($0 == .right) },
      "remarks": runway.remarks.map(Value.string)
    ])
  }

  /// A key shared by the two directions of one runway: `09L` and `27R` both give `09L`.
  private static func pairingKey(_ designator: String) -> String {
    let digits = designator.prefix { $0.isNumber }
    guard let number = Int(digits), (1...36).contains(number) else { return designator }
    let reciprocal = (number + 18 - 1) % 36 + 1
    let side = designator.dropFirst(digits.count)
    let reciprocalSide =
      switch side {
      case "L": "R"
      case "R": "L"
      default: String(side)
      }
    return min(twoDigits(number) + side, twoDigits(reciprocal) + reciprocalSide)
  }

  private static func twoDigits(_ number: Int) -> String {
    number < 10 ? "0\(number)" : "\(number)"
  }
}
