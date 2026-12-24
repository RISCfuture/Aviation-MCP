import Foundation
import MCP

/// A request for Aviation Weather Center advisories and pilot reports near a position, an airport
/// or a route.
struct HazardQuery: Sendable {
  static let supportedProducts = ["gairmet", "sigmet", "pirep"]
  static let defaultRadiusNM = 25.0
  static let maximumRadiusNM = 200.0
  static let defaultPIREPHours = 3.0
  static let maximumPIREPHours = 12.0
  /// How far back AWC keeps its products.
  static let archiveDays = 30

  var products: [String]
  /// The airport named instead of a position or route.
  var airport: String?
  /// The position, or the route's points in order, searched within `radiusNM`.
  var path: [GeoPoint]
  let radiusNM: Double
  let instant: Date
  /// An MSL altitude the advisories and reports must span or lie near.
  let altitudeFT: Double?
  let pirepHours: Double
  let pirepLimit: Int
  let includeGeometry: Bool
  /// The airport source that located `airport`.
  var locationSource: SourceStamp?

  var isRoute: Bool { path.count > 1 }

  init(
    products: [String] = supportedProducts, path: [GeoPoint], radiusNM: Double = defaultRadiusNM,
    instant: Date, altitudeFT: Double? = nil, pirepHours: Double = defaultPIREPHours,
    pirepLimit: Int = 50, includeGeometry: Bool = false
  ) {
    self.products = products
    self.path = path
    self.radiusNM = radiusNM
    self.instant = instant
    self.altitudeFT = altitudeFT
    self.pirepHours = pirepHours
    self.pirepLimit = pirepLimit
    self.includeGeometry = includeGeometry
  }

  init(arguments: ToolArguments) throws {
    products = try arguments.strings("products") ?? Self.supportedProducts
    guard !products.isEmpty, Set(products).isSubset(of: Set(Self.supportedProducts)) else {
      throw MCPError.invalidParams(
        "products must contain only " + Self.supportedProducts.joined(separator: ", "))
    }
    products = Self.supportedProducts.filter(products.contains)
    airport = try arguments.string("airport")?.uppercased()
    let coordinate = try arguments.coordinate()
    let route =
      arguments.values["route"] == nil
      ? [] : try arguments.coordinatePairs("route", count: 2...200).map(Self.point)
    let locations = [airport != nil, coordinate != nil, !route.isEmpty].filter { $0 }.count
    guard locations == 1 else {
      throw MCPError.invalidParams(
        "Supply exactly one of airport, latitude and longitude, or route")
    }
    let length = HazardArea.lengthNM(route)
    guard length <= HazardArea.maximumRouteNM else {
      throw MCPError.invalidParams(
        "route is \(Int(length)) nautical miles long; search at most "
          + "\(Int(HazardArea.maximumRouteNM)) at a time")
    }
    if let coordinate {
      path = [GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)]
    } else {
      path = route
    }
    radiusNM =
      try arguments.number(
        "radius_nm", default: Self.defaultRadiusNM, range: 0...Self.maximumRadiusNM)
      ?? Self.defaultRadiusNM
    instant = try arguments.instant("time", default: .now) ?? .now
    guard instant >= .now.addingTimeInterval(-Double(Self.archiveDays) * 86400) else {
      throw MCPError.invalidParams("time must be within the past \(Self.archiveDays) days")
    }
    altitudeFT = try arguments.number("altitude_ft", range: -1500...60000)
    pirepHours =
      try arguments.number(
        "pirep_hours", default: Self.defaultPIREPHours, range: 1...Self.maximumPIREPHours)
      ?? Self.defaultPIREPHours
    guard pirepHours.rounded() == pirepHours else {
      throw MCPError.invalidParams("pirep_hours must be a whole number of hours")
    }
    let limit = try arguments.number("pirep_limit", default: 50, range: 1...200) ?? 50
    guard limit.rounded() == limit else {
      throw MCPError.invalidParams("pirep_limit must be an integer")
    }
    pirepLimit = Int(limit)
    includeGeometry = try arguments.boolean("include_geometry") ?? false
  }

  private static func point(_ pair: Value) -> GeoPoint {
    let values = pair.arrayValue ?? []
    let number = { (value: Value) in value.doubleValue ?? value.intValue.map(Double.init) ?? 0 }
    return GeoPoint(latitude: number(values[1]), longitude: number(values[0]))
  }
}
