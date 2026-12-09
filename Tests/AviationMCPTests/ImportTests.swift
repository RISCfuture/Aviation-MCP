import Foundation
import MCP
import SwiftCIFP
import SwiftNASR
import Testing

@testable import AviationMCP

@Suite
struct `Normalized source imports` {
  @Test
  func `discovers current and next cycles without treating DOF currency as release`() throws {
    let now = try #require(ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z"))
    let nasr = try SourceDiscovery.navigation("nasr", at: now)
    let cifp = try SourceDiscovery.navigation("cifp", at: now)
    #expect(nasr.map(\.effectiveFrom) == cifp.map(\.effectiveFrom))
    #expect(nasr.map(\.cycle) == ["2026-10-01", "2026-10-29"])
    #expect(nasr[1].url.hasSuffix("29_Oct_2026_CSV.zip"))
    #expect(nasr[1].effectiveFrom == "2026-10-29T09:01:00Z")
    for (time, cycle) in [("08:59", "2026-10-01"), ("09:02", "2026-10-29")] {
      let instant = try #require(ISO8601DateFormatter().date(from: "2026-10-29T\(time):00Z"))
      #expect(try SourceDiscovery.navigation("nasr", at: instant).first?.cycle == cycle)
    }
    let html = """
      <table><tr><th>Release Date</th></tr>
      <tr><td><a href="https://aeronav.faa.gov/Obst_Data/DOF_260927.zip">DOF</a></td>
      <td>August 03, 2026</td><td>September 27, 2026</td><td>September 29, 2026</td></tr>
      <tr><td>DOF (Next)</td><td>September 28, 2026</td><td>November 22, 2026</td>
      <td>November 24, 2026</td></tr></table>
      """
    let dof = try SourceDiscovery.obstacles(html, at: now)
    #expect(dof.count == 1)
    #expect(dof[0].effectiveFrom == "2026-09-29T00:00:00Z")
    #expect(dof[0].effectiveUntil == "2026-11-24T00:00:00Z")
    let releaseDay = try #require(ISO8601DateFormatter().date(from: "2026-11-24T06:00:00Z"))
    #expect(throws: SourceDiscoveryError.self) {
      try SourceDiscovery.obstacles(html, at: releaseDay)
    }
    let posted = html.replacingOccurrences(
      of: "<td>DOF (Next)</td>",
      with: #"<td><a href="https://aeronav.faa.gov/Obst_Data/DOF_261122.zip">DOF</a></td>"#)
    let preloaded = try SourceDiscovery.obstacles(posted, at: now)
    #expect(preloaded.map(\.effectiveFrom) == ["2026-09-29T00:00:00Z", "2026-11-24T00:00:00Z"])
    #expect(preloaded[1].effectiveUntil == "2027-01-19T00:00:00Z")
    #expect(throws: SourceDiscoveryError.self) {
      try SourceDiscovery.obstacles("<table><tr><td>unrecognized layout</td></tr></table>", at: now)
    }
    let aircraft = try SourceDiscovery.aircraft(lastModified: "Fri, 03 Jan 2025 16:14:25 GMT")
    #expect(aircraft.effectiveUntil == nil)
    try RemoteIngestion.validate([aircraft])
    var version = SourceVersion(
      id: UUID(), source: .aircraft, cycle: aircraft.cycle, effectiveFrom: now, effectiveUntil: nil,
      checksum: "fixture", parserRevision: AircraftImporter.revision, validated: true)
    version.validation = ["download": try .encoded(aircraft)]
    #expect(RemoteIngestion.publishedVersion(of: aircraft, in: [version]) != nil)
    var changed = aircraft
    changed.etag = "updated"
    #expect(RemoteIngestion.publishedVersion(of: changed, in: [version]) == nil)
    #expect(throws: StorageError.self) { try RemoteIngestion.validate([nasr[0]]) }
  }

  @Test
  func `discovers an OurAirports release without an effective period`() throws {
    let ourAirports = try SourceDiscovery.ourAirports(lastModified: "Tue, 08 Dec 2026 04:30:12 GMT")
    #expect(ourAirports.cycle == "OURAIRPORTS-2026-12-08")
    #expect(ourAirports.effectiveUntil == nil)
    try RemoteIngestion.validate([ourAirports])
    let nasr = try SourceDiscovery.navigation("nasr", at: .now)
    #expect(throws: StorageError.self) { try RemoteIngestion.validate([ourAirports, nasr[0]]) }
  }

  @Test
  func `recognizes a reimport of published content`() {
    let version = { (checksum: String) in
      SourceVersion(
        id: UUID(), source: .dof, cycle: "20260927", effectiveFrom: .now, effectiveUntil: nil,
        checksum: checksum, parserRevision: DOFImporter.revision, validated: true)
    }
    let published = version("fixture")
    #expect(
      StagedImport(versions: [version("fixture")], records: []).repeated(in: [published]) != nil)
    #expect(
      StagedImport(versions: [version("revised")], records: []).repeated(in: [published]) == nil)
  }

  @Test
  func `normalizes NASR coordinates and preserves unrepresentable optional fields`() async throws {
    let csv = "\"EFF_DATE\",\"ARPT_ID\"\n\"2026/10/01\",\"OAK\"\n"
    let cycle = try await NASRCycle.parse(
      AsyncThrowingStream { continuation in
        continuation.yield(Data(csv.utf8))
        continuation.finish()
      })
    #expect(cycle.id == "2026-10-01")
    await #expect(throws: StorageError.self) {
      try await NASRCycle.parse(
        AsyncThrowingStream { continuation in
          continuation.yield(Data((csv + "\"2026/10/29\",\"SFO\"\n").utf8))
          continuation.finish()
        })
    }
    let point = NASRNormalization.point(.init(latitudeArcsec: 133200, longitudeArcsec: -440100))
    #expect(point.objectValue?["coordinates"] == .array([.double(-122.25), .double(37)]))
    #expect(NASRNormalization.altitude(.init(800, datum: .AGL)).objectValue?["datum"] == "AGL")
    var diagnostics = NASRDiagnostics()
    diagnostics.record(
      .fieldError(
        recordType: .airports, recordID: "test", field: "runway[H1].materials",
        value: "OR", underlying: StorageError.invalidImport("Unknown material")))
    var airport = AviationRecord(
      versionID: UUID(), kind: "airport", id: "test", identifier: "OR83", name: "Heliport")
    airport.data["runways"] = .array([.object(["identifier": "H1", "paved": true])])
    let result = diagnostics.applying(to: [airport])
    #expect(result[0].data["runways"]?.arrayValue?.first?.objectValue?["paved"] == .null)
    #expect(result[0].data["source_warnings"]?.arrayValue?.count == 1)
    diagnostics.record(
      .recordError(
        recordType: .airports, recordID: "other",
        underlying: StorageError.invalidImport("Missing coordinate")))
    #expect(diagnostics.applying(to: [airport]).count == 1)
    diagnostics.record(
      .recordError(
        recordType: .airways, recordID: nil,
        underlying: StorageError.invalidImport("Rejected airway segment")))
    var airway = AviationRecord(
      versionID: UUID(), kind: "airway", id: "V23/federal", identifier: "V23", name: "V23")
    airway.geometry = .object([
      "type": "LineString", "coordinates": .array([.array([-122, 37]), .array([-123, 38])])
    ])
    let partialAirway = diagnostics.applying(to: [airway])[0]
    #expect(partialAirway.geometry == nil)
    #expect(partialAirway.data["source_warnings"]?.arrayValue?.count == 1)
  }

  @Test
  func `preserves procedure constraints and breaks geometry at unresolved legs`() throws {
    let encoded = """
      {"sequenceNumber":10,"fixId":"IAF","pathTerminator":"IF","isTurnDirectionValid":false}
      """
    var fields = try JSONDecoder().decode([String: Value].self, from: Data(encoded.utf8))
    fields["altitudeConstraint"] = try .encoded(AltitudeConstraint.atOrAbove(.feet(3000, .msl)))
    fields["speedConstraint"] = try .encoded(SpeedConstraint.atOrBelow(knots: 210))
    fields["course"] = .object(["degrees": 123, "reference": "T"])
    fields["length"] = try .encoded(
      ProcedureLeg.Length.time(.init(value: 90, unit: .seconds)))
    fields["waypointDescription"] = .object([
      "fixType": try .encoded(WaypointDescriptionCode.FixType.essential),
      "approachRole": try .encoded(WaypointDescriptionCode.ApproachRole.initialApproachFix)
    ])
    let leg = try JSONDecoder().decode(ProcedureLeg.self, from: JSONEncoder().encode(fields))
    let value = CIFPRestrictions.leg(leg, coordinate: nil)
    #expect(value.objectValue?["altitude_constraint"]?.objectValue?["code"] == "+")
    #expect(
      value.objectValue?["altitude_constraint"]?.objectValue?["altitude"]?.objectValue?["datum"]
        == "MSL")
    #expect(value.objectValue?["speed_constraint"]?.objectValue?["knots"] == 210)
    #expect(
      CIFPRestrictions.altitude(.flightLevel(180)).objectValue?["datum"] == "standard_pressure")
    #expect(value.objectValue?["course"] == .object(["degrees": .double(123), "reference": "true"]))
    #expect(value.objectValue?["length"] == .object(["value": 1.5, "unit": "min"]))
    #expect(value.objectValue?["is_initial_approach_fix"] == true)
    #expect(value.objectValue?["waypoint_description"] == "E  A")
    let glideSlope = CIFPRestrictions.constraint(
      .atOrAboveWithGlideSlope(.feet(2000, .msl), glideSlope: .feet(2200, .msl)))
    #expect(glideSlope.objectValue?["altitude"]?.objectValue?["value"] == 2000)
    #expect(glideSlope.objectValue?["glide_slope_altitude"]?.objectValue?["value"] == 2200)
    #expect(glideSlope.objectValue?["upper"] == nil)
    var path = ProcedurePath()
    path.append(
      sequence: 10, terminator: "IF",
      coordinate: try JSONDecoder().decode(
        Coordinate.self, from: Data(#"{"latitudeDeg":37,"longitudeDeg":-122}"#.utf8)))
    path.append(
      sequence: 20, terminator: "TF",
      coordinate: try JSONDecoder().decode(
        Coordinate.self, from: Data(#"{"latitudeDeg":38,"longitudeDeg":-122}"#.utf8)))
    path.append(sequence: 30, terminator: "VM", coordinate: nil)
    path.append(
      sequence: 40, terminator: "TF",
      coordinate: try JSONDecoder().decode(
        Coordinate.self, from: Data(#"{"latitudeDeg":39,"longitudeDeg":-122}"#.utf8)))
    #expect(path.segments.count == 1)
    #expect(path.gaps.count == 2)
    #expect(path.geometry?.objectValue?["type"] == "MultiLineString")
  }

  @Test
  func `keeps obstacle datums separate and retains valid records from partial distributions`()
    throws
  {
    let source = """
      CURRENCY DATE = 09/27/26
      header
      header
      ---
      01-001459 O US AL DAUPHIN ISLAND   30 11 20.00N 088 07 15.00W RIG                1 00240 00241 \
      R 5 D M 1992ASO02229OE C 2014138
      """
    let start = try #require(ISO8601DateFormatter().date(from: "2026-09-29T00:00:00Z"))
    let end = try #require(ISO8601DateFormatter().date(from: "2026-11-24T00:00:00Z"))
    let batch = try DOFImporter.parse(Data(source.utf8), effectiveFrom: start, effectiveUntil: end)
    #expect(batch.versions.first?.effectiveFrom == start)
    #expect(batch.versions.first?.effectiveUntil == end)
    #expect(batch.records.first?.data["currency_date"] == "2026-09-27")
    let obstacle = try #require(batch.records.first)
    #expect(obstacle.elevationMSLFeet == 241)
    #expect(obstacle.heightAGLFeet == 240)
    #expect(obstacle.geometry?.objectValue?["type"] == "Point")
    #expect(obstacle.identityKeys == ["oas:01-001459"])
    #expect(batch.versions.first?.checksum.count == 64)
    for (state, country) in [("US AL", "US"), ("US PR", "PR"), ("CA   ", "CA")] {
      let other = try DOFImporter.parse(
        Data(source.replacingOccurrences(of: "US AL", with: state).utf8),
        effectiveFrom: start, effectiveUntil: end)
      #expect(other.records.first?.country == country)
    }
    let partial = try DOFImporter.parse(
      Data((source + "\nmalformed obstacle record").utf8), effectiveFrom: start,
      effectiveUntil: end)
    #expect(partial.records.count == 1)
    #expect(partial.versions.first?.validated == true)
    #expect(partial.versions.first?.validation?["parse_errors"]?.objectValue?["count"] == 1)
  }

  @Test(arguments: ["KHAF", "HAF "])
  func `withholds procedure geometry across rejected legs`(airport: String) async throws {
    let fixture = try #require(
      Bundle.module.url(forResource: "KHAF", withExtension: "cifp", subdirectory: "Fixtures"))
    let source = try String(contentsOf: fixture, encoding: .utf8)
      .replacingOccurrences(of: "KHAF", with: airport)
    let complete = try await CIFPImporter.parse(Data(source.utf8))
    #expect(complete.versions.first?.validated == true)
    let airspaces = complete.records.filter { $0.kind == "airspace" && $0.identifier == "KRIV" }
    #expect(Set(airspaces.compactMap { $0.data["class"]?.stringValue }) == ["C", "D"])
    #expect(Set(airspaces.map(\.id)).count == airspaces.count)
    #expect(
      airspaces.allSatisfy { $0.airport == "KRIV" && $0.data["geometry_status"] == "polygon" })
    let completeProcedure = try #require(complete.records.first { $0.kind == "procedure" })
    #expect(completeProcedure.country == (airport == "KHAF" ? "US" : nil))
    #expect(airspaces.allSatisfy { $0.country == "US" })
    #expect(completeProcedure.geometry != nil)
    #expect(completeProcedure.data["approach_name"] == "RNAV (GPS) RWY 30")
    let corrupted = source.split(separator: "\n").map { line in
      guard line.contains("021MAVKC") else { return String(line) }
      var bytes = Array(line.utf8)
      bytes[118] = UInt8(ascii: "!")
      return String(bytes: bytes, encoding: .ascii) ?? ""
    }.joined(separator: "\r\n")
    let partial = try await CIFPImporter.parse(Data(corrupted.utf8))
    let procedure = try #require(partial.records.first { $0.kind == "procedure" })
    #expect(partial.versions.first?.parseErrorCount == 1)
    #expect(procedure.geometry == nil)
    #expect(procedure.data["source_warnings"]?.arrayValue?.count == 1)
    #expect(procedure.data["legs"]?.arrayValue?.isEmpty == false)
    #expect(procedure.data["geometry_scope"] == "unavailable_due_to_parse_errors")
  }

  @Test
  func `orders military centerlines and leaves missing positions disconnected`() throws {
    let route = try JSONDecoder().decode(
      MilitaryTrainingRoute.self,
      from: Data(
        #"""
        {"routeType":"IR","routeIdentifier":"1","ARTCCIdentifiers":[],"FSSIdentifiers":[],
         "operatingProcedures":[],"routeWidthDescriptions":["Width varies"],
         "terrainFollowingOperations":[],"agencies":[],"routePoints":[
          {"pointId":"B","sequenceNumber":20,"position":{"latitudeArcsec":136800,"longitudeArcsec":-439200}},
          {"pointId":"A","sequenceNumber":10,"position":{"latitudeArcsec":133200,"longitudeArcsec":-439200}},
          {"pointId":"C","sequenceNumber":30},
          {"pointId":"D","sequenceNumber":40,"position":{"latitudeArcsec":144000,"longitudeArcsec":-439200}}
         ]}
        """#.utf8))
    let record = try NASRAirspace.military(route, versionID: UUID())
    #expect(record.geometry?.objectValue?["coordinates"]?.arrayValue?.count == 1)
    #expect(record.data["geometry_gap_sequences"] == .array([20, 30]))
    #expect(record.data["geometry_scope"] == "centerline_only")
    #expect(record.data["width_descriptions"] == .array(["Width varies"]))
  }
}
