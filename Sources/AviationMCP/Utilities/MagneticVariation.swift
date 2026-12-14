import Foundation
import SwiftGeomagnetism

/// The World Magnetic Model's magnetic variation at a point and instant.
struct MagneticVariation: Equatable, Sendable {
  /// The model's name, as results cite it.
  static let modelName = "WMM2025"

  /// The horizontal field strengths, in nanoteslas, below which the model's declination is
  /// unreliable (its blackout zone) or degraded (its caution zone) around the magnetic poles.
  private static let blackoutNanoteslas = 2_000.0
  private static let cautionNanoteslas = 6_000.0

  /// Degrees magnetic north lies east of true north; negative is west.
  let declinationDeg: Double
  /// The change in ``declinationDeg`` per year.
  let annualChangeDeg: Double
  /// The horizontal field strength a compass aligns with, in nanoteslas.
  let horizontalIntensityNT: Double
  /// The angle from grid north to magnetic north, east positive, poleward of 55° latitude.
  let gridVariationDeg: Double?

  /// The variation at `point` (on the WGS84 ellipsoid) at `date`.
  ///
  /// - Throws: ``ToolInputError`` when `date` is outside the model's validity period.
  init(at point: GeoPoint, on date: Date) throws {
    let field: MagneticField
    do {
      field = try MagneticModel.wmm2025.field(
        latitude: point.latitude, longitude: point.longitude, date: date)
    } catch {
      throw ToolInputError(
        reason: error.failureReason ?? "The magnetic model cannot evaluate this point.")
    }
    declinationDeg = field.declination
    annualChangeDeg = field.secularVariation.declination
    horizontalIntensityNT = field.horizontalIntensity
    gridVariationDeg = field.gridVariation
  }

  /// The magnetic bearing equal to the true bearing `bearing`.
  func magnetic(fromTrue bearing: Double) -> Double {
    Self.normalized(bearing - declinationDeg)
  }

  /// The true bearing equal to the magnetic bearing `bearing`.
  func trueBearing(fromMagnetic bearing: Double) -> Double {
    Self.normalized(bearing + declinationDeg)
  }

  /// Why a compass, and so this variation, cannot be relied on here, or `nil` when it can.
  var reliabilityWarning: String? {
    if horizontalIntensityNT < Self.blackoutNanoteslas {
      return "The point is in the World Magnetic Model's blackout zone near a magnetic pole, "
        + "where the variation is unreliable and a compass cannot be trusted."
    }
    if horizontalIntensityNT < Self.cautionNanoteslas {
      return "The point is in the World Magnetic Model's caution zone near a magnetic pole, "
        + "where the variation is degraded and a compass may be erratic."
    }
    return nil
  }

  /// `degrees` within 0..<360.
  private static func normalized(_ degrees: Double) -> Double {
    let remainder = degrees.truncatingRemainder(dividingBy: 360)
    return remainder < 0 ? remainder + 360 : remainder
  }
}
