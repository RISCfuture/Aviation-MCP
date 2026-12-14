import Foundation
import Testing

@testable import AviationMCP

@Suite
struct `Magnetic variation` {
  private static let epoch = Date(timeIntervalSince1970: 1_735_689_600)  // 2025-01-01T00:00Z

  @Test
  func `matches NOAA's test value and converts bearings with east variation positive`() throws {
    let variation = try MagneticVariation(
      at: GeoPoint(latitude: -80, longitude: -120), on: Self.epoch)
    #expect(abs(variation.declinationDeg - 68.78) < 0.01)
    #expect(abs(variation.annualChangeDeg - -0.12) < 0.01)
    #expect(abs((variation.gridVariationDeg ?? 0) - -51.22) < 0.01)
    #expect(abs(variation.magnetic(fromTrue: 10) - 301.22) < 0.01)
    #expect(abs(variation.trueBearing(fromMagnetic: 301.22) - 10) < 0.01)
    #expect(variation.reliabilityWarning == nil)
  }

  @Test
  func `warns near the north magnetic pole and refuses dates outside the model`() throws {
    let pole = try MagneticVariation(at: GeoPoint(latitude: 86, longitude: -140), on: Self.epoch)
    #expect(pole.reliabilityWarning?.contains("blackout zone") == true)
    #expect(throws: ToolInputError.self) {
      try MagneticVariation(
        at: GeoPoint(latitude: 37, longitude: -122), on: Date(timeIntervalSince1970: 0))
    }
  }
}
