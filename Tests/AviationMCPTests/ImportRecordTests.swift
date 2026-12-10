import Foundation
import MCP
import SwiftACD
import SwiftAIXM
import SwiftNASR
import SwiftOpenAIP
import Testing

@testable import AviationMCP

extension `Normalized source imports` {
  @Test
  func `preserves published aircraft categories for distinct variants`() throws {
    let variants = [AircraftApproachCategory.c, .d].map { category in
      Variant(
        id: category.rawValue, manufacturer: "Boeing", model: "737-800",
        approachSpeedKt: nil, dimensions: nil, weights: nil, categories: .init(approach: category))
    }
    let profile = AircraftProfile(
      identity: .init(ICAOTypeDesignator: "B738", manufacturer: "Boeing", model: "737-800"),
      categories: .init(approach: .c), dimensions: nil, weights: nil, recognition: nil,
      performance: nil,
      variants: variants, sources: .ACD)
    let record = try AircraftImporter.record(profile, versionID: UUID())
    #expect(record.identifier == "B738")
    let normalized = try #require(record.data["variants"]?.arrayValue)
    #expect(normalized.map { $0.objectValue?["approach_category"]?.stringValue } == ["C", "D"])
    #expect(normalized.allSatisfy { $0.objectValue?["manufacturer"] == nil })
    #expect(record.data["contributing_sources"] == ["FAA ACD"])
    #expect(record.data["category_requires_variant_selection"] == true)
    #expect(record.data["identity"] == nil)
  }

  private func fixtureURL(_ name: String, _ fileExtension: String) throws -> URL {
    try #require(
      Bundle.module.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures"))
  }

  private func release(_ source: SourceName, dataset: String = "") throws -> AIXMImporter.Release {
    .init(source: source, dataset: dataset, cycle: try #require(AIRACCycle(identifier: "2612")))
  }

  @Test
  func `normalizes UK AIP airports with identity keys, country and terms`() throws {
    let batch = try AIXMImporter.parse(
      fixtureURL("uk-aip-egmc", "xml"), release: release(.ukAIP))
    let airport = try #require(batch.records.first { $0.kind == "airport" })
    #expect(airport.identifier == "EGMC")
    #expect(airport.identityKeys == ["icao:EGMC"])
    #expect(airport.country == "GB")
    #expect(airport.geometry != nil)
    #expect(try #require(airport.data["runways"]?.arrayValue).isEmpty == false)
    let validation = try #require(batch.versions.first?.validation)
    #expect(validation["terms"]?.objectValue?["attribution"] != nil)
    #expect(batch.versions.first?.source == .ukAIP)
    #expect(batch.versions.first?.effectiveFrom == AIRACCycle(identifier: "2612")?.effectiveDate)
    let frequencies = try #require(airport.data["frequencies"]?.arrayValue)
    #expect(frequencies.first?.objectValue?["facility"] == "SOUTHEND TOWER")
    #expect(frequencies.first?.objectValue?["uses"] == ["TWR"])
  }

  @Test
  func `normalizes UK localizers, designated points and airspace onto the shared record shapes`()
    throws
  {
    let batch = try AIXMImporter.parse(
      fixtureURL("uk-aip-egmc", "xml"), release: release(.ukAIP))
    let localizer = try #require(batch.records.first { $0.kind == "ils" && $0.identifier == "IND" })
    #expect(localizer.airport == "EGMC")
    #expect(localizer.data["runway"] == "23")
    #expect(localizer.data["localizer_frequency"]?.objectValue?["value"] == 111.35)
    #expect(localizer.country == "GB")
    let fix = try #require(batch.records.first { $0.kind == "fix" })
    #expect(fix.identifier == "SODVU")
    let reportingPoint = try #require(batch.records.first { $0.kind == "reporting_point" })
    #expect(reportingPoint.identifier == "VP408")
    #expect(reportingPoint.airport == "EGMC")
    #expect(
      reportingPoint.identityKeys == [
        "reporting_point_designator:GB:VP408", "reporting_point:GB:HANNINGFIELD RESERVOIR"
      ])
    let zone = try #require(batch.records.first { $0.identifier == "EGMC002" })
    #expect(zone.kind == "airspace")
    #expect(zone.data["airspace_type"] == "CTR")
    #expect(zone.data["lower_limit"] == ["reference": "ground"])
    #expect(zone.data["upper_limit"]?.objectValue?["datum"] == "MSL")
    #expect(zone.geometry?.objectValue?["type"] == "MultiPolygon")
    #expect(zone.country == "GB")
  }

  @Test
  func `normalizes UK obstacles in feet with the country of the data set`() throws {
    let batch = try AIXMImporter.parse(
      fixtureURL("uk-obstacles", "xml"), release: release(.ukObstacles))
    let obstacle = try #require(batch.records.first)
    #expect(batch.records.count == 1)
    #expect(obstacle.kind == "obstacle")
    #expect(obstacle.identifier == "UK0229G149F")
    #expect(obstacle.elevationMSLFeet == 977)
    #expect(obstacle.heightAGLFeet == 351)
    #expect(obstacle.country == "GB")
  }

  @Test
  func `normalizes open flightmaps regions by ICAO country and dataset`() throws {
    let batch = try AIXMImporter.parse(
      fixtureURL("ofm-ljla", "ofmx"), release: release(.ofm, dataset: "ljla"))
    let airports = batch.records.filter { $0.kind == "airport" }
    #expect(Set(airports.map(\.identifier)) == ["LJPZ", "LJLJ"])
    #expect(airports.allSatisfy { $0.country == "SI" })
    #expect(airports.first { $0.identifier == "LJLJ" }?.data["iata_code"] == "LJU")
    let obstacle = try #require(batch.records.first { $0.kind == "obstacle" })
    #expect(obstacle.country == nil)
    #expect(batch.versions.first?.dataset == "ljla")
    let reporting = try #require(batch.records.first { $0.kind == "reporting_point" })
    #expect(reporting.identityKeys == ["reporting_point:SI:WHISKEY1"])
    #expect(reporting.airport == "LJLJ")
    #expect(reporting.data["compulsory"] == true)
    let navaid = try #require(batch.records.first { $0.kind == "navaid" && $0.identifier == "LBL" })
    #expect(navaid.data["facility_type"] == "VOR_DME")
    #expect(navaid.data["channel"] == "119X")
    #expect(navaid.identityKeys == [])
    #expect(navaid.country == nil)
    let restricted = try #require(batch.records.first { $0.kind == "airspace" })
    #expect(restricted.data["upper_limit"]?.objectValue?["unit"] == "flight_level")
    let tower = try #require(airports.first { $0.identifier == "LJPZ" }?.data["frequencies"])
    #expect(tower.arrayValue?.first?.objectValue?["frequency"]?.objectValue?["value"] == 124.88)
  }

  @Test
  func `rejects a data set that is not AIXM`() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).xml")
    try Data("<html/>".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(throws: StorageError.self) {
      try AIXMImporter.parse(file, release: release(.ukAIP))
    }
  }

  @Test
  func `discovers AIRAC cycles for NATS and open flightmaps at 00:00Z`() throws {
    let now = try #require(ISO8601DateFormatter().date(from: "2026-11-25T23:59:00Z"))
    let before = try SourceDiscovery.openFlightmaps(region: "lf", at: now)
    #expect(before.map(\.cycle) == ["2611", "2612"])
    #expect(before[1].effectiveFrom == "2026-11-26T00:00:00Z")
    #expect(before[1].effectiveUntil == "2026-12-24T00:00:00Z")
    #expect(before[1].dataset == "lf")
    #expect(
      before[1].url
        == "https://snapshots.openflightmaps.org/live/2612/ofmx/lf/latest/isolated/ofmx_lf.ofmx")
    let after = try #require(ISO8601DateFormatter().date(from: "2026-11-26T00:00:00Z"))
    #expect(
      try SourceDiscovery.openFlightmaps(region: "lf", at: after).map(\.cycle).first == "2612")
    #expect(
      Set(SourceDiscovery.openFlightmapsRegions)
        == Set(OpenFlightmapsRegion.allCases.map(\.rawValue)))
    #expect(throws: SourceDiscoveryError.self) {
      try SourceDiscovery.openFlightmaps(region: "xx", at: now)
    }

    let archive = "/cms-nats/opencms/system/modules/uk.nats/resources/EG_AIP_DS_20261126_XML.zip"
    let page = """
      <a href="\(archive)">AIP</a>
      <a href="https://example.com/EG_AIP_DS_20261224_XML.zip">other host</a>
      <a href="/x/EG_OBS_DS_AREA1_FULL_20261126_XML.zip">obstacles</a>
      """
    let aip = try SourceDiscovery.nats("uk_aip", page: page, at: after)
    #expect(aip.map(\.cycle) == ["2612"])
    #expect(aip[0].url == "https://nats-uk.ead-it.com" + archive)
    #expect(try SourceDiscovery.nats("uk_obstacles", page: page, at: after).count == 1)
    #expect(throws: SourceDiscoveryError.self) {
      try SourceDiscovery.nats("uk_aip", page: page, at: now)
    }
  }

  @Test
  func `stores each kind in spatial clusters with unpositioned records last`() {
    func record(_ kind: String, _ id: String, _ geometry: Value?) -> AviationRecord {
      var record = AviationRecord(
        versionID: UUID(), kind: kind, id: id, identifier: id, name: id)
      record.geometry = geometry
      return record
    }
    let ordered = SpatialOrder.sorted([
      record("obstacle", "unpositioned", nil),
      record("obstacle", "new-york", Normalization.point(latitude: 40.7, longitude: -74)),
      record("obstacle", "oakland", Normalization.point(latitude: 37.7, longitude: -122.2)),
      record("airport", "boston", .object(["type": "Point", "coordinates": [-71, 42]])),
      record(
        "obstacle", "san-carlos",
        .object([
          "type": "Polygon",
          "coordinates": [[[-122.25, 37.5], [-122.2, 37.5], [-122.2, 37.6], [-122.25, 37.5]]]
        ]))
    ]).map(\.id)
    #expect(ordered.first == "boston")
    #expect(Set(ordered[1...2]) == ["oakland", "san-carlos"])
    #expect(ordered[3...] == ["new-york", "unpositioned"])
  }

  @Test
  func `groups airport frequencies by facility and ignores other serviced facilities`()
    async throws
  {
    let csv = """
      "FACILITY","FACILITY_TYPE","TOWER_HRS","SERVICED_FACILITY","SERVICED_SITE_TYPE",\
      "TOWER_OR_COMM_CALL","PRIMARY_APPROACH_RADIO_CALL","FREQ","SECTORIZATION","FREQ_USE","REMARK"
      "NCT","TRACON","","SQL","AIRPORT","SAN CARLOS","NORCAL","135.65","","APCH/S",""
      "NCT","TRACON","","SQL","AIRPORT","SAN CARLOS","NORCAL","135.65","NW","DEP/P",""
      "SQL","ATCT","0700-2100","SQL","AIRPORT","SAN CARLOS","NORCAL","119.0","","LCL/P",""
      "SQL","ATCT","","SQL","AIRPORT","","","119.0","","CTAF","ACTVT MIRL - CTAF."
      "ZOA","RCAG","","ZOA","RCAG","","","122.1R","","SAN CARLOS RCO",""
      "SQL","NAVAID","","SQL","VORTAC","","","113.9","","VOR",""

      """
    let frequencies = try await NASRFrequencies.parse(
      AsyncThrowingStream { continuation in
        continuation.yield(Data(csv.utf8))
        continuation.finish()
      })
    let fields = frequencies.fields(forAirport: "SQL")
    #expect(fields["tower_hours"] == "0700-2100")
    #expect(fields["tower_call"] == "SAN CARLOS")
    #expect(fields["approach_call"] == "NORCAL")
    #expect(
      fields["frequencies"]
        == [
          [
            "facility": "NCT", "frequency": ["value": 135.65, "unit": "MHz"],
            "uses": ["APCH/S", "DEP/P (NW)"]
          ],
          [
            "facility": "SQL", "frequency": ["value": 119.0, "unit": "MHz"],
            "uses": ["LCL/P", "CTAF"],
            "remarks": ["ACTVT MIRL - CTAF."]
          ]
        ])
    #expect(frequencies.fields(forAirport: "ZOA").isEmpty)
  }

  @Test
  func `derives identity keys and ISO countries with territories kept apart from the US`() {
    #expect(IdentityKeys.icao("ksql") == "icao:KSQL")
    #expect(IdentityKeys.icao("SQL") == nil)
    #expect(IdentityKeys.lid(country: "PR", "sju") == "lid:PR:SJU")
    #expect(IdentityKeys.navaid(.vor, country: "US", "sfo") == "navaid:VOR:US:SFO")
    #expect(NavaidFamily(.VORTAC) == .vor)
    #expect(NavaidFamily(.TACAN) == .dme)
    #expect(NavaidFamily(.marineNDB_DME) == .ndb)
    #expect(NavaidFamily(.fanMarker) == nil)
    #expect(
      ["CA", "GU", "VI", "AS", "MP"].map { Territory.fromStateCode($0) } == [
        "US", "GU", "VI", "AS", "MP"
      ])
    #expect(
      [
        ("CA", "CA", nil), (nil, "CN", "CAJ4"), (nil, "BS", "MYNN"), (nil, "MH", nil),
        ("", "AN", "TNCM"), ("", "AN", "TNCC"), (nil, "AN", nil), ("", "CA", nil), ("", "PR", nil),
        ("", "CO", "SKBO"), ("", "CO", nil)
      ].map { Territory.fromAirport(stateCode: $0, associatedStateCode: $1, icao: $2) }
        == ["US", "CA", "BS", "MH", "SX", "CW", nil, "US", "PR", "CO", "US"])
    #expect(Territory.fromNames(stateName: "PUERTO RICO", countryName: nil) == "PR")
    #expect(Territory.fromNames(stateName: "GEORGIA", countryName: nil) == "US")
    #expect(Territory.fromNames(stateName: nil, countryName: "Canada") == "CA")
    #expect(Territory.fromNames(stateName: nil, countryName: "Atlantis") == nil)
    #expect(
      ["KHAF", "TJSJ", "TIST", "PGUM", "PGSN", "NSTU", "PHNL", "CYVR", "MMMX", "EGLL"]
        .map(Territory.fromICAO) == ["US", "PR", "VI", "GU", "MP", "AS", "US", "CA", "MX", nil])
  }

  @Test
  func `withholds releases that lose record families or published records`() throws {
    var published = SourceVersion(
      id: UUID(), source: .nasr, cycle: "2026-10-29", effectiveFrom: .now, effectiveUntil: nil,
      checksum: "fixture", parserRevision: "fixture", validated: true)
    published.validation = ["record_counts": ["airport": 1000, "fix": 500, "fss": 10]]
    let gate = ReleaseCompleteness(
      snapshot: SourceSnapshot(
        ranked: [.init(.nasr): RankedVersion(version: published, status: .current)]))
    let staged = { (counts: [String: Int], families: [String]) in
      var version = published
      version.validation = [
        ReleaseCompleteness.failedFamiliesKey: .array(families.map(Value.string))
      ]
      let records = counts.flatMap { kind, count in
        (0..<count).map {
          AviationRecord(
            versionID: version.id, kind: kind, id: "\($0)", identifier: "\($0)", name: kind)
        }
      }
      return StagedImport(versions: [version], records: records)
    }
    try gate.verify(staged(["airport": 950, "fix": 500, "fss": 5], []))
    for incomplete in [
      staged(["airport": 1000, "fix": 400, "fss": 10], []),
      staged(["airport": 1000, "fix": 500], []),
      staged(["airport": 1000, "fix": 500, "fss": 10], ["fix"])
    ] {
      #expect(throws: IncompleteReleaseError.self) { try gate.verify(incomplete) }
    }
  }

  @Test
  func `builds one center polygon per altitude structure and closes each shape`() throws {
    func segment(_ sequence: Int, _ structure: String, _ degrees: (Int, Int), closes: Bool = false)
      -> [String: Any]
    {
      [
        "recordIdentifier": "ZOA\(structure)\(sequence)", "ARTCCIdentifier": "ZOA",
        "altitudeStructure": structure, "pointDesignator": "\(sequence)",
        "centerName": "OAKLAND", "altitudeStructureName": structure == "L" ? "LOW" : "HIGH",
        "position": ["latitudeArcsec": degrees.0 * 3600, "longitudeArcsec": degrees.1 * 3600],
        "boundaryDescription": closes ? "TO POINT OF BEGINNING" : "TO", "sequenceNumber": sequence
      ]
    }
    let records = [
      segment(30, "L", (38, -121), closes: true), segment(10, "L", (37, -122)),
      segment(20, "L", (38, -122)), segment(40, "L", (39, -122)), segment(50, "L", (40, -122)),
      segment(60, "L", (40, -121), closes: true), segment(10, "H", (37, -122)),
      segment(20, "H", (38, -122)), segment(30, "H", (38, -121), closes: true)
    ]
    let segments = try JSONDecoder().decode(
      [ARTCCBoundarySegment].self, from: JSONSerialization.data(withJSONObject: records))
    let centers = NASRAirspace.centerAirspaces(segments, versionID: UUID())
    #expect(centers.map(\.id) == ["ZOA/HIGH", "ZOA/LOW"])
    #expect(centers[0].geometry?.objectValue?["type"] == "Polygon")
    #expect(centers[0].data["lower_limit"]?.objectValue?["value"] == 180)
    let low = try #require(centers[1].geometry?.objectValue)
    #expect(low["type"] == "MultiPolygon")
    #expect(
      low["coordinates"]?.arrayValue?.map { $0.arrayValue?.first?.arrayValue?.count } == [4, 4])
    #expect(centers[1].data["upper_limit"] == centers[0].data["lower_limit"])
  }

  @Test
  func `reports only parse errors that may have dropped records of the requested kind`() throws {
    var diagnostics = NASRDiagnostics()
    diagnostics.record(
      .fieldError(
        recordType: .airports, recordID: "kept", field: "agreements", value: "X",
        underlying: StorageError.invalidImport("Unknown agreement")))
    diagnostics.record(
      .recordError(
        recordType: .airports, recordID: "dropped",
        underlying: StorageError.invalidImport("Missing coordinate")))
    var version = SourceVersion(
      id: UUID(), source: .nasr, cycle: "2026-10-29", effectiveFrom: .now, effectiveUntil: nil,
      checksum: "", parserRevision: "", validated: true)
    version.validation = diagnostics.errors.validation
    #expect(version.omissionWarnings(for: ["navaid"]).isEmpty)
    let airportWarnings = version.omissionWarnings(for: ["airport"])
    #expect(airportWarnings.count == 1)
    #expect(airportWarnings.first?.contains(": 1 airport source record(s) could not") == true)
    var parseErrors = try #require(version.validation?["parse_errors"]?.objectValue)
    parseErrors["count"] = .int((parseErrors["count"]?.intValue ?? 0) + 3)
    version.validation?["parse_errors"] = .object(parseErrors)
    let unattributed = "3 records of nasr cycle 2026-10-29 could not be read and may be missing."
    #expect(version.omissionWarnings(for: ["airport"]) == airportWarnings + [unattributed])
    #expect(version.omissionWarnings(for: ["navaid"]) == [unattributed])
    #expect(version.omissionWarnings(for: ["airport"], countries: ["CA"]).isEmpty)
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
