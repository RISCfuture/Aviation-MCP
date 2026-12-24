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
    let match = inside.match(shapes: [square], isArea: true)
    #expect(match?.inside == true)
    #expect(match?.distanceNM == 0)
    #expect(match?.routeSegmentsNM == nil)

    let east = HazardArea(path: [GeoPoint(latitude: 39.5, longitude: -104.5)], radiusNM: 30)
    let near = try #require(east.match(shapes: [square], isArea: true))
    #expect(near.inside == false)
    #expect(abs(near.distanceNM - 23.1) < 0.5)
    #expect(HazardArea(path: east.path, radiusNM: 20).match(shapes: [square], isArea: true) == nil)

    let route = HazardArea(
      path: [GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104)],
      radiusNM: 0)
    let crossing = try #require(route.match(shapes: [square], isArea: true))
    #expect(crossing.inside == true)
    let segments = try #require(crossing.routeSegmentsNM)
    #expect(segments.count == 1)
    #expect(abs(segments[0].lowerBound - 46.3) < 0.3)
    #expect(abs(segments[0].upperBound - 92.6) < 0.3)
    let twice = HazardArea(
      path: [
        GeoPoint(latitude: 39.5, longitude: -107), GeoPoint(latitude: 39.5, longitude: -104),
        GeoPoint(latitude: 41, longitude: -104), GeoPoint(latitude: 41, longitude: -107),
        GeoPoint(latitude: 39.7, longitude: -107), GeoPoint(latitude: 39.7, longitude: -105.5)
      ], radiusNM: 0)
    #expect(try #require(twice.match(shapes: [square], isArea: true)).routeSegmentsNM?.count == 2)

    let line = [GeoPoint(latitude: 41, longitude: -106), GeoPoint(latitude: 41, longitude: -104)]
    #expect(inside.match(shapes: [line], isArea: false) == nil)
    let lineNearby = HazardArea(path: [GeoPoint(latitude: 40.5, longitude: -105)], radiusNM: 40)
    #expect(
      abs(try #require(lineNearby.match(shapes: [line], isArea: false)).distanceNM - 30) < 0.5)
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
    #expect(abs(segments[0].lowerBound - 46.3) < 0.3)
    #expect(abs(segments[0].upperBound - 138.9) < 0.3)
  }

  @Test(arguments: [0.0, 0.5])
  func `finds a short line across a route between its points`(offset: Double) throws {
    // An 80 NM leg along the equator, crossed at 41 NM by a line 2 NM long.
    let route = HazardArea(
      path: [GeoPoint(latitude: 0, longitude: 0), GeoPoint(latitude: 0, longitude: 80 / 60)],
      radiusNM: offset)
    let line = [
      GeoPoint(latitude: offset / 60, longitude: 41 / 60),
      GeoPoint(latitude: (offset + 2) / 60, longitude: 41 / 60)
    ]
    let match = try #require(route.match(shapes: [line], isArea: false))
    #expect(abs(match.distanceNM - offset) < 0.01)
    let segments = try #require(match.routeSegmentsNM)
    #expect(segments.count == 1)
    #expect(abs(segments[0].lowerBound - 41) < 0.2)
    #expect(abs(segments[0].upperBound - 41) < 0.2)
    #expect(route.match(point: GeoPoint(latitude: 0.02, longitude: 0.5)) == nil)
  }

  @Test
  func `finds an area that lies within a leg's reach but between its points`() throws {
    let route = HazardArea(
      path: [GeoPoint(latitude: 40, longitude: -110), GeoPoint(latitude: 40, longitude: -90)],
      radiusNM: 0)
    // The great circle passes about 40 NM north of the parallel at its middle.
    let small = { (latitude: Double) in
      [
        GeoPoint(latitude: latitude - 0.02, longitude: -100.02),
        GeoPoint(latitude: latitude - 0.02, longitude: -99.98),
        GeoPoint(latitude: latitude + 0.02, longitude: -100)
      ]
    }
    let match = try #require(route.match(shapes: [small(40.431)], isArea: true))
    #expect(match.inside)
    #expect(try #require(match.routeSegmentsNM?.first).lowerBound > 450)
    #expect(route.match(shapes: [small(40)], isArea: true) == nil)
  }

  @Test
  func `takes in every latitude and longitude of the route in its bounding boxes`() {
    let boxes = { (path: [GeoPoint], radius: Double) in
      HazardArea(path: path, radiusNM: radius).boundingBoxes
    }
    let north = boxes(
      [GeoPoint(latitude: 40, longitude: -110), GeoPoint(latitude: 40, longitude: -90)], 0)
    #expect(north == ["40.000,-110.000,40.433,-90.000"])
    let pacific = [GeoPoint(latitude: 51, longitude: 178), GeoPoint(latitude: 52, longitude: -178)]
    let sides = ["51.000,178.000,52.000,180.000", "51.000,-180.000,52.000,-178.000"]
    #expect(boxes(pacific, 0) == sides)
    #expect(boxes(pacific.reversed(), 0) == sides)
    #expect(
      boxes([GeoPoint(latitude: 89.5, longitude: 0)], 0) == ["89.500,-180.000,89.500,180.000"])
  }

  @Test(arguments: [0.1, 0.5, 0.9, 0.95])
  func `finds an area that a very long leg crosses`(fraction: Double) throws {
    let ends = [
      GeoPoint(latitude: 37.62, longitude: -122.38), GeoPoint(latitude: -33.95, longitude: 151.18)
    ]
    let leg = SphericalArc(from: SphericalVector(ends[0]), to: SphericalVector(ends[1]))
    let center = leg.position(at: leg.length * fraction)
    let latitude = asin(center.z) * 180 / .pi
    let longitude = atan2(center.y, center.x) * 180 / .pi
    let square = [(-2.0, -2.0), (-2, 2), (2, 2), (2, -2)].map {
      GeoPoint(latitude: latitude + $0.0, longitude: longitude + $0.1)
    }
    let match = try #require(
      HazardArea(path: ends, radiusNM: 0).match(shapes: [square], isArea: true))
    #expect(match.inside)
    let segments = try #require(match.routeSegmentsNM)
    #expect(segments.count == 1)
    #expect(segments[0].contains(HazardArea.lengthNM(ends) * fraction))
  }
}
