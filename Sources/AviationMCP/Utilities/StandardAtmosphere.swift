import Foundation

/// The ICAO Standard Atmosphere through the lower stratosphere, with the pressure, density and
/// airspeed relations built on it.
///
/// Altitudes are geopotential, as pressure altimeters read them; pressures are in hectopascals
/// and temperatures in kelvins unless named otherwise.
enum StandardAtmosphere {
  static let seaLevelPressureHPa = 1_013.25
  static let seaLevelTemperatureK = 288.15
  static let seaLevelDensity = 1.225
  static let kelvinOffset = 273.15
  static let metersPerFoot = 0.3048
  static let hectopascalsPerInHg = 33.863_886_67

  /// The highest altitude modeled: the top of the isothermal layer, 20 km.
  static let ceilingMeters = 20_000.0

  private static let lapseRate = 0.0065
  private static let tropopauseMeters = 11_000.0
  private static let gasConstant = 287.052_87
  private static let gravity = 9.806_65
  private static let heatRatio = 1.4
  private static let metersPerSecondPerKnot = 1_852.0 / 3_600
  /// g / (L·R), the exponent relating pressure to temperature in the troposphere.
  private static let pressureExponent = gravity / (lapseRate * gasConstant)

  private static let tropopauseTemperatureK = seaLevelTemperatureK - lapseRate * tropopauseMeters
  private static let tropopausePressureHPa =
    seaLevelPressureHPa * pow(tropopauseTemperatureK / seaLevelTemperatureK, pressureExponent)

  /// The standard temperature at `meters`.
  static func temperatureK(atMeters meters: Double) -> Double {
    seaLevelTemperatureK - lapseRate * min(meters, tropopauseMeters)
  }

  /// The standard pressure at `meters`.
  static func pressureHPa(atMeters meters: Double) -> Double {
    guard meters > tropopauseMeters else {
      return seaLevelPressureHPa
        * pow(temperatureK(atMeters: meters) / seaLevelTemperatureK, pressureExponent)
    }
    return tropopausePressureHPa
      * exp(-gravity * (meters - tropopauseMeters) / (gasConstant * tropopauseTemperatureK))
  }

  /// The pressure altitude of `pressure`: where the standard atmosphere has that pressure.
  static func altitudeMeters(atPressureHPa pressure: Double) -> Double {
    guard pressure < tropopausePressureHPa else {
      return seaLevelTemperatureK / lapseRate
        * (1 - pow(pressure / seaLevelPressureHPa, 1 / pressureExponent))
    }
    return tropopauseMeters
      - gasConstant * tropopauseTemperatureK / gravity * log(pressure / tropopausePressureHPa)
  }

  /// The density altitude of `density`: where the standard atmosphere has that density.
  static func altitudeMeters(atDensity density: Double) -> Double {
    let ratio = density / seaLevelDensity
    let tropopauseRatio =
      tropopausePressureHPa / seaLevelPressureHPa * seaLevelTemperatureK / tropopauseTemperatureK
    guard ratio < tropopauseRatio else {
      return seaLevelTemperatureK / lapseRate * (1 - pow(ratio, 1 / (pressureExponent - 1)))
    }
    return tropopauseMeters
      - gasConstant * tropopauseTemperatureK / gravity * log(ratio / tropopauseRatio)
  }

  /// The pressure at a station of `elevationMeters` whose altimeter setting is `altimeterHPa`,
  /// by the relation the U.S. National Weather Service uses to derive one from the other.
  static func stationPressureHPa(altimeterHPa: Double, elevationMeters: Double) -> Double {
    let exponent = 1 / pressureExponent
    let height =
      lapseRate / seaLevelTemperatureK * pow(seaLevelPressureHPa, exponent) * elevationMeters
    return pow(pow(altimeterHPa, exponent) - height, 1 / exponent)
  }

  /// The density of air at `pressure` and `temperatureK`, made lighter by water vapor when a
  /// dewpoint is given.
  static func density(pressureHPa pressure: Double, temperatureK: Double, dewpointC: Double?)
    -> Double
  {
    let vaporPressure = dewpointC.map { 6.1078 * pow(10, 7.5 * $0 / (237.3 + $0)) } ?? 0
    let virtualTemperature = temperatureK / (1 - vaporPressure / pressure * (1 - 0.622))
    return pressure * 100 / (gasConstant * virtualTemperature)
  }

  /// The speed of sound in air at `temperatureK`, in knots.
  static func speedOfSoundKt(temperatureK: Double) -> Double {
    (heatRatio * gasConstant * temperatureK).squareRoot() / metersPerSecondPerKnot
  }

  /// The Mach number at static pressure `pressure` that gives the impact pressure of
  /// `calibratedKt` at sea level.
  static func mach(calibratedKt: Double, pressureHPa pressure: Double) -> Double {
    let seaLevelSound = speedOfSoundKt(temperatureK: seaLevelTemperatureK)
    let impact =
      seaLevelPressureHPa * (pow(1 + 0.2 * pow(calibratedKt / seaLevelSound, 2), 3.5) - 1)
    return (5 * (pow(impact / pressure + 1, 2 / 7.0) - 1)).squareRoot()
  }

  /// The calibrated airspeed whose impact pressure at sea level equals that of `mach` at static
  /// pressure `pressure`.
  static func calibratedKt(mach: Double, pressureHPa pressure: Double) -> Double {
    let seaLevelSound = speedOfSoundKt(temperatureK: seaLevelTemperatureK)
    let impact = pressure * (pow(1 + 0.2 * mach * mach, 3.5) - 1)
    return seaLevelSound * (5 * (pow(impact / seaLevelPressureHPa + 1, 2 / 7.0) - 1)).squareRoot()
  }
}
