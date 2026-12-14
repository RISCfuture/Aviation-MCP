import Foundation
import Testing

@testable import AviationMCP

@Suite
struct `Standard atmosphere` {
  private static let metersPerFoot = 0.3048

  /// One altitude of the ICAO Standard Atmosphere table.
  private struct TableRow {
    let feet: Double
    let hectopascals: Double
    let ratio: Double
  }

  @Test
  func `matches ICAO table pressures and density ratios below and above the tropopause`() {
    let table = [
      TableRow(feet: 0, hectopascals: 1_013.25, ratio: 1),
      TableRow(feet: 10_000, hectopascals: 696.82, ratio: 0.7385),
      TableRow(feet: 36_089, hectopascals: 226.32, ratio: 0.2971),
      TableRow(feet: 40_000, hectopascals: 187.54, ratio: 0.2462),
      TableRow(feet: 60_000, hectopascals: 71.72, ratio: 0.0941)
    ]
    for row in table {
      let meters = row.feet * Self.metersPerFoot
      let pressure = StandardAtmosphere.pressureHPa(atMeters: meters)
      let density = StandardAtmosphere.density(
        pressureHPa: pressure, temperatureK: StandardAtmosphere.temperatureK(atMeters: meters),
        dewpointC: nil)
      #expect(abs(pressure - row.hectopascals) < 0.05, "\(row.feet) ft")
      #expect(abs(density / StandardAtmosphere.seaLevelDensity - row.ratio) < 0.0005)
      #expect(abs(StandardAtmosphere.altitudeMeters(atPressureHPa: pressure) - meters) < 0.01)
      #expect(abs(StandardAtmosphere.altitudeMeters(atDensity: density) - meters) < 0.01)
    }
  }

  @Test
  func `derives station pressure and density altitude from an altimeter setting`() throws {
    let standard = try AirConditions(
      temperatureC: 5.094, dewpointC: nil,
      level: .field(elevationFt: 5_000, altimeterHPa: StandardAtmosphere.seaLevelPressureHPa),
      sources: [:])
    #expect(abs(standard.pressureHPa - 843.07) < 0.05)
    #expect(abs(standard.pressureAltitudeFt - 5_000) < 1)

    let hot = try AirConditions(
      temperatureC: 30, dewpointC: 20, level: .pressureAltitude(feet: 5_000), sources: [:])
    let dry = try AirConditions(
      temperatureC: 30, dewpointC: nil, level: .pressureAltitude(feet: 5_000), sources: [:])
    #expect(hot.density < dry.density)
    #expect(
      abs(StandardAtmosphere.altitudeMeters(atDensity: dry.density) / Self.metersPerFoot - 7_802)
        < 5)
  }

  @Test
  func `converts calibrated airspeed and Mach through impact pressure`() {
    let pressure = StandardAtmosphere.pressureHPa(atMeters: 35_000 * Self.metersPerFoot)
    #expect(abs(StandardAtmosphere.calibratedKt(mach: 0.8, pressureHPa: pressure) - 271.9) < 0.2)
    #expect(abs(StandardAtmosphere.mach(calibratedKt: 271.9, pressureHPa: pressure) - 0.8) < 0.001)
    #expect(
      abs(StandardAtmosphere.mach(calibratedKt: 250, pressureHPa: 1_013.25) * 661.48 - 250) < 0.1)
  }
}
