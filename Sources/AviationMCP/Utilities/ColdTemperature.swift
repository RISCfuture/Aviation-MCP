import Foundation

/// The altitude to add to a published altitude so that, flown on the field's altimeter setting
/// in air colder than standard, it still gives its published height above the field.
///
/// The column above the field is taken to be uniformly as far from standard as the field's
/// temperature, the assumption under the ICAO PANS-OPS (Doc 8168) correction tables; the
/// correction comes from integrating that column rather than from the tables' linear
/// approximation, and agrees with the tables to within one of their 10 ft steps.
struct ColdTemperature: Sendable {
  let elevationFt: Double
  let temperatureC: Double

  /// How far the field's temperature is from standard at its elevation, in °C.
  var isaDeviationC: Double {
    temperatureC + StandardAtmosphere.kelvinOffset - standardTemperatureK
  }

  /// The correction for `altitudeFt`, or zero when the air is at or above standard or the
  /// altitude is at or below the field.
  func correctionFt(altitudeFt: Double) -> Double {
    let height = (altitudeFt - elevationFt) * StandardAtmosphere.metersPerFoot
    guard isaDeviationC < 0, height > 0 else { return 0 }
    var indicated = height
    for _ in 0..<8 {
      indicated -= (trueHeight(indicated) - height) / trueHeightSlope(indicated)
    }
    return (indicated - height) / StandardAtmosphere.metersPerFoot
  }

  private var standardTemperatureK: Double {
    StandardAtmosphere.temperatureK(atMeters: elevationFt * StandardAtmosphere.metersPerFoot)
  }

  /// The true height above the field at which the altimeter reads `indicated` above it.
  private func trueHeight(_ indicated: Double) -> Double {
    let lapse = StandardAtmosphere.lapseRate
    return indicated + isaDeviationC / lapse
      * log(standardTemperatureK / (standardTemperatureK - lapse * indicated))
  }

  /// The derivative of ``trueHeight(_:)``: actual over standard temperature at that height.
  private func trueHeightSlope(_ indicated: Double) -> Double {
    let standard = standardTemperatureK - StandardAtmosphere.lapseRate * indicated
    return (standard + isaDeviationC) / standard
  }
}
