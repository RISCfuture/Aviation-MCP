import Foundation
import MCP
import Testing

@testable import AviationMCP

@Suite
struct `Hazard search area` {
  @Test
  func `measures positions and routes against areas and lines`() throws {
    let square = [
      GeoPoint(latitude: 39, longitude: -106), GeoPoint(latitude: 39, longitude: -105),
      GeoPoint(latitude: 40, longitude: -105), GeoPoint(latitude: 40, longitude: -106)
    ]
    let inside = HazardArea(path: [GeoPoint(latitude: 39.5, longitude: -105.5)], radiusNM: 0)
    let match = inside.match(polygon: square)
    #expect(match?.inside == true)
    #expect(match?.distanceNM == 0)
    #expect(match?.routeSegmentsNM == nil)

    let east = HazardArea(path: [GeoPoint(latitude: 39.5, longitude: -104.5)], radiusNM: 30)
    let near = try #require(east.match(polygon: square))
    #expect(near.inside == false)
    #expect(abs(near.distanceNM - 23.1) < 0.5)
    #expect(HazardArea(path: east.samples.map(\.point), radiusNM: 20).match(polygon: square) == nil)

    let route = HazardArea(
      path: [GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104)],
      radiusNM: 0)
    let crossing = try #require(route.match(polygon: square))
    #expect(crossing.inside == true)
    let segments = try #require(crossing.routeSegmentsNM)
    #expect(segments.count == 1)
    #expect(abs(segments[0].lowerBound - 46.3) < 1.5)
    #expect(abs(segments[0].upperBound - 92.6) < 1.5)
    let twice = HazardArea(
      path: [
        GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104),
        GeoPoint(latitude: 41, longitude: -104), GeoPoint(latitude: 41, longitude: -107),
        GeoPoint(latitude: 39.7, longitude: -107), GeoPoint(latitude: 39.7, longitude: -105.5)
      ], radiusNM: 0)
    #expect(try #require(twice.match(polygon: square)).routeSegmentsNM?.count == 2)

    let line = [GeoPoint(latitude: 41, longitude: -106), GeoPoint(latitude: 41, longitude: -104)]
    #expect(inside.match(line: line) == nil)
    let lineNearby = HazardArea(path: [GeoPoint(latitude: 40.5, longitude: -105)], radiusNM: 40)
    #expect(abs(try #require(lineNearby.match(line: line)).distanceNM - 30) < 0.5)
  }

  @Test(arguments: [
    (-16.5, 179.0, true), (-16.5, -179.0, true), (-11, 171, true), (-16.5, -176, false)
  ])
  func `finds an advisory's areas on either side of the antimeridian`(
    latitude: Double, longitude: Double, inside: Bool
  ) throws {
    let sigmet = try #require(HazardRecords.sigmet(HazardFixture.twoAreaSIGMET))
    let area = HazardArea(
      path: [GeoPoint(latitude: latitude, longitude: longitude)], radiusNM: 100)
    let match = try #require(area.match(shapes: sigmet.shapes, isArea: true))
    #expect(match.inside == inside)
    #expect(inside == (match.distanceNM == 0))
    // The same shape with longitudes kept within 180 degrees.
    let wrapped = sigmet.shapes.map { shape in
      shape.map {
        GeoPoint(
          latitude: $0.latitude, longitude: $0.longitude > 180 ? $0.longitude - 360 : $0.longitude)
      }
    }
    #expect(area.match(shapes: wrapped, isArea: true)?.inside == inside)
  }

  @Test
  func `joins the parts of a route that an advisory's areas affect`() throws {
    let shape = { (west: Double, east: Double) in
      [
        GeoPoint(latitude: 39, longitude: west), GeoPoint(latitude: 39, longitude: east),
        GeoPoint(latitude: 40, longitude: east), GeoPoint(latitude: 40, longitude: west)
      ]
    }
    let route = HazardArea(
      path: [GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -100)],
      radiusNM: 0)
    let match = try #require(
      route.match(
        shapes: [shape(-102, -101), shape(-106, -104.5), shape(-105, -104)], isArea: true))
    let segments = try #require(match.routeSegmentsNM)
    #expect(segments.count == 2)
    #expect(abs(segments[0].lowerBound - 46.3) < 3)
    #expect(abs(segments[0].upperBound - 138.9) < 3)
  }
}
