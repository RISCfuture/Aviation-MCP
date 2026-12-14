import Testing

@testable import AviationMCP

@Suite
struct `Cold temperature correction` {
  /// ICAO PANS-OPS Table III-1-4-1 b): values to add for a sea-level altimeter setting source,
  /// rounded to steps of 10 ft.
  private static let heights: [Double] = [
    200, 300, 400, 500, 600, 700, 800, 900, 1_000, 1_500, 2_000, 3_000, 4_000, 5_000
  ]
  private static let table: [Double: [Double]] = [
    0: [20, 20, 30, 30, 40, 40, 50, 50, 60, 90, 120, 170, 230, 280],
    -10: [20, 30, 40, 50, 60, 70, 80, 90, 100, 150, 200, 290, 390, 490],
    -20: [30, 50, 60, 70, 90, 100, 120, 130, 140, 210, 280, 420, 570, 710],
    -30: [40, 60, 80, 100, 120, 140, 150, 170, 190, 280, 380, 570, 760, 950],
    -40: [50, 80, 100, 120, 150, 170, 190, 220, 240, 360, 480, 720, 970, 1_210],
    -50: [60, 90, 120, 150, 180, 210, 240, 270, 300, 450, 590, 890, 1_190, 1_500]
  ]

  @Test
  func `matches the PANS-OPS table to within one of its 10 ft steps`() {
    for (temperature, row) in Self.table {
      let field = ColdTemperature(elevationFt: 0, temperatureC: temperature)
      for (height, value) in zip(Self.heights, row) {
        let correction = field.correctionFt(altitudeFt: height)
        #expect(abs(correction - value) < 11, "\(temperature) °C, \(height) ft")
      }
    }
  }

  @Test
  func `corrects only above the field and below standard`() {
    let elevated = ColdTemperature(elevationFt: 5_000, temperatureC: -10)
    #expect(elevated.correctionFt(altitudeFt: 4_000) == 0)
    #expect(abs(elevated.isaDeviationC - -15.094) < 0.01)
    #expect(
      abs(
        elevated.correctionFt(altitudeFt: 6_000)
          - ColdTemperature(elevationFt: 0, temperatureC: 0).correctionFt(altitudeFt: 1_000))
        < 10)
    #expect(ColdTemperature(elevationFt: 0, temperatureC: 15).correctionFt(altitudeFt: 3_000) == 0)
  }
}
