import Foundation
import MCP
import SwiftACD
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
    let start = try #require(ISO8601DateFormatter().date(from: "2026-11-26T00:00:00Z"))
    return .init(
      source: source, dataset: dataset, cycle: "2612", effectiveFrom: start,
      effectiveUntil: start.addingTimeInterval(28 * 86400))
  }

  @Test
  func `normalizes UK AIP airports with identity keys, country and terms`() throws {
    let batch = try AIXMImporter.parse(
      fixtureURL("uk-aip-egmc", "xml"), release: release(.ukAIP))
    let airport = try #require(batch.records.first { $0.kind == "airport" })
    #expect(airport.identifier == "EGMC")
    #expect(airport.data["identity_keys"] == ["icao:EGMC"])
    #expect(airport.data["country"] == "GB")
    #expect(airport.geometry != nil)
    #expect(try #require(airport.data["runways"]?.arrayValue).isEmpty == false)
    let validation = try #require(batch.versions.first?.validation)
    #expect(validation["terms"]?.objectValue?["attribution"] != nil)
    #expect(batch.versions.first?.source == .ukAIP)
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
    #expect(obstacle.data["country"] == "GB")
  }

  @Test
  func `normalizes open flightmaps regions by ICAO country and dataset`() throws {
    let batch = try AIXMImporter.parse(
      fixtureURL("ofm-ljla", "ofmx"), release: release(.ofm, dataset: "ljla"))
    let airports = batch.records.filter { $0.kind == "airport" }
    #expect(Set(airports.map(\.identifier)) == ["LJPZ", "LJLJ"])
    #expect(airports.allSatisfy { $0.data["country"] == "SI" })
    #expect(airports.first { $0.identifier == "LJLJ" }?.data["iata_identifier"] == "LJU")
    let obstacle = try #require(batch.records.first { $0.kind == "obstacle" })
    #expect(obstacle.data["country"] == nil)
    #expect(batch.versions.first?.validation?["dataset"] == "ljla")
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
    #expect(Set(SourceDiscovery.openFlightmapsRegions) == Set(AIXMCountries.regions.keys))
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
    #expect(IdentityKeys.navaid(.VOR, country: "US", "sfo") == "navaid:VOR:US:SFO")
    #expect(NavaidFamily(.VORTAC) == .VOR)
    #expect(NavaidFamily(.TACAN) == .DME)
    #expect(NavaidFamily(.marineNDB_DME) == .NDB)
    #expect(NavaidFamily(.fanMarker) == nil)
    #expect(
      ["CA", "GU", "VI", "AS", "MP"].map { Territory.fromStateCode($0) } == [
        "US", "GU", "VI", "AS", "MP"
      ])
    #expect(Territory.fromNames(stateName: "PUERTO RICO", countryName: nil) == "PR")
    #expect(Territory.fromNames(stateName: "GEORGIA", countryName: nil) == "US")
    #expect(Territory.fromNames(stateName: nil, countryName: "Canada") == "CA")
    #expect(Territory.fromNames(stateName: nil, countryName: "Atlantis") == nil)
    #expect(
      ["KHAF", "TJSJ", "TIST", "PGUM", "PGSN", "NSTU", "PHNL", "CYVR", "MMMX", "EGLL"]
        .map(Territory.fromICAO) == ["US", "PR", "VI", "GU", "MP", "AS", "US", "CA", "MX", nil])
  }

  @Test
  func `maps an OurAirports release onto the airport and navaid record shapes`() async throws {
    let staged = try await OurAirportsImporter.parse(
      .fixture, release: "OURAIRPORTS-2026-12-08", publishedAt: .now)
    let version = try #require(staged.versions.first)
    #expect(version.source == .ourairports)
    #expect(version.effectiveUntil == nil)
    #expect(version.parseErrorCount == 2)
    let records = Dictionary(uniqueKeysWithValues: staged.records.map { ($0.identifier, $0) })
    #expect(records.count == 4)

    let heathrow = try #require(records["EGLL"])
    #expect(heathrow.identityKeys == ["icao:EGLL"])
    #expect(heathrow.country == "GB")
    #expect(heathrow.data["iata_code"] == "LHR")
    #expect(heathrow.data["public_use"] == true)
    #expect(heathrow.data["facility_type"] == "AIRPORT")
    #expect(heathrow.data["control_tower"] == true)
    #expect(heathrow.data["maximum_runway_length_ft"] == 12802)
    let runway = try #require(heathrow.data["runways"]?.arrayValue)
    #expect(runway.count == 1)
    #expect(runway[0].objectValue?["identifier"] == "09L/27R")
    #expect(runway[0].objectValue?["paved"] == true)
    #expect(heathrow.data["frequencies"]?.arrayValue?.count == 2)

    let heliport = try #require(records["00A"])
    #expect(heliport.data["facility_type"] == "HELIPORT")
    #expect(heliport.identityKeys == ["lid:US:00A"])
    #expect(heliport.data["runways"]?.arrayValue?.first?.objectValue?["paved"] == false)
    #expect(heliport.data["unicom_frequency"] == ["value": 122.8, "unit": "MHz"])
    #expect(heliport.data["public_use"] == nil)
    #expect(records["XX-0001"]?.data["status"] == "CI")

    let navaid = try #require(records["LAM"])
    #expect(navaid.kind == "navaid")
    #expect(navaid.data["facility_type"] == "VOR/DME")
    #expect(navaid.data["frequency"] == ["value": 115.6, "unit": "MHz"])
    #expect(navaid.identityKeys == ["navaid:VOR:GB:LAM"])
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
  func `reports only parse errors that may have dropped records of the requested kind`() {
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
  }

  @Test
  func `maps OpenAIP layers onto the common record shape with identity keys and country`() throws {
    var dataset = OpenAIPDataset()
    for layer in OpenAIPImporter.layers {
      let url = try #require(
        Bundle.module.url(
          forResource: "de_\(layer.rawValue)", withExtension: "json",
          subdirectory: "Fixtures/OpenAIP"))
      try dataset.read(data: Data(contentsOf: url), layer: layer)
    }
    let versionID = UUID()
    let airport = OpenAIPRecords.airport(try #require(dataset.airports.first), versionID: versionID)
    #expect(airport.identifier == "EDLI")
    #expect(airport.identityKeys == ["icao:EDLI"])
    #expect(airport.country == "DE")
    #expect(try #require(airport.elevationMSLFeet) - 452.76 < 0.01)
    let runways = try #require(airport.data["runways"]?.arrayValue)
    #expect(runways.count == 1)
    #expect(runways[0].objectValue?["identifier"] == "11/29")
    #expect(runways[0].objectValue?["ends"]?.arrayValue?.count == 2)
    #expect(airport.data["frequencies"]?.arrayValue?.first?.objectValue?["frequency"] != nil)

    let airspaces = dataset.airspaces.map { OpenAIPRecords.airspace($0, versionID: versionID) }
    #expect(airspaces.allSatisfy { $0.geometry?.objectValue?["type"] == "Polygon" })
    let terminal = try #require(airspaces.first { $0.name == "TMA DUEBENDORF 1" })
    #expect(
      terminal.data["upper_limit"]
        == .object(["value": 100, "unit": "flight_level", "datum": "standard_pressure"]))
    #expect(
      terminal.data["lower_limit"] == .object(["value": 3500, "unit": "ft", "datum": "MSL"]))
    let surface = try #require(airspaces.first { $0.name == "LOS GILES" })
    #expect(surface.data["lower_limit"] == .object(["reference": "ground"]))
    #expect(surface.data["upper_limit"]?.objectValue?["datum"] == "AGL")

    let navaids = dataset.navaids.map { OpenAIPRecords.navaid($0, versionID: versionID) }
    #expect(navaids.map(\.identityKeys) == [["navaid:DME:IE:GTG"], ["navaid:VOR:DE:HAM"]])

    let identifiers = Dictionary(
      uniqueKeysWithValues: dataset.airports.map { ($0.id, OpenAIPRecords.airportIdentifier($0)) })
    let point = OpenAIPRecords.reportingPoint(
      try #require(dataset.reportingPoints.first), airports: identifiers, versionID: versionID)
    #expect(point.kind == "reporting_point")
    #expect(point.airport == "EDLI")
    let obstacle = OpenAIPRecords.obstacle(
      try #require(dataset.obstacles.first), versionID: versionID)
    #expect(abs(try #require(obstacle.heightAGLFeet) - 262.47) < 0.01)
  }

  @Test
  func `plans OpenAIP exports by listing and republishes only changed countries`() throws {
    let page = """
      <ListBucketResult><IsTruncated>true</IsTruncated>\
      <NextContinuationToken>1abc+/=token</NextContinuationToken>\
      <Contents><Key>ch_apt.cup</Key><LastModified>2026-12-10T00:00:00.000Z</LastModified></Contents>\
      <Contents><Key>ch_apt.json</Key><LastModified>2026-12-09T01:02:22.259Z</LastModified></Contents>\
      <Contents><Key>ch_asp.json</Key><LastModified>2026-12-09T01:02:23Z</LastModified></Contents>\
      </ListBucketResult>
      """
    let plan = try SourceDiscovery.openAIP(listingPages: [page])
    #expect(plan.cycle == "2026-12-09T01:02:23Z")
    #expect(plan.effectiveUntil == nil)
    try RemoteIngestion.validate([plan])
    #expect(try SourceDiscovery.openAIPContinuation(page) == "1abc+/=token")
    #expect(
      SourceDiscovery.openAIPListing(continuationToken: "1abc+/=token").hasSuffix(
        "?list-type=2&continuation-token=1abc%2B%2F%3Dtoken"))
    #expect(throws: SourceDiscoveryError.self) {
      try SourceDiscovery.openAIP(listingPages: ["<ListBucketResult/>"])
    }

    func file(_ country: String, _ layer: Layer, modified: TimeInterval) -> ExportFile {
      ExportFile(
        country: Locale.Region(country), layer: layer,
        lastModified: Date(timeIntervalSince1970: modified), size: 10,
        url: URL(string: "https://example.com/\(country)_\(layer.rawValue).json")!)
    }
    let files = [
      file("CH", .airports, modified: 1000), file("CH", .airspaces, modified: 2000),
      file("DE", .airports, modified: 3000), file("DE", .hotspots, modified: 9000)
    ]
    let all = OpenAIPImporter.changedPartitions(files, published: [])
    #expect(all.map(\.country) == ["CH", "DE"])
    #expect(all[1].files.map(\.layer) == [.airports])
    #expect(all[0].version.dataset == "CH")
    #expect(all[0].version.validation?["license"]?.objectValue?["name"] == "CC BY-NC 4.0")
    let unchanged = OpenAIPImporter.changedPartitions(files, published: [all[0].version])
    #expect(unchanged.map(\.country) == ["DE"])
    var revised = files
    revised[1] = file("CH", .airspaces, modified: 2500)
    #expect(
      OpenAIPImporter.changedPartitions(revised, published: [all[0].version]).map(\.country)
        == ["CH", "DE"])
  }
}

extension OurAirportsImporter.Files {
  /// A London airport with two runways of which one is closed, a heliport, a closed airfield, a
  /// positionless airport and two navaids, one positionless.
  static var fixture: Self {
    let airports = """
      "id","ident","type","name","latitude_deg","longitude_deg","elevation_ft","continent",\
      "iso_country","iso_region","municipality","scheduled_service","icao_code","iata_code",\
      "gps_code","local_code","home_link","wikipedia_link","keywords"
      6523,"00A","heliport","Total Rf Heliport",40.07,-74.93,11,"NA","US","US-PA","Bensalem","no",\
      "","","K00A","00A","",,
      3682,"EGLL","large_airport","London Heathrow Airport",51.4706,-0.461941,83,"EU","GB",\
      "GB-ENG","London","yes","EGLL","LHR","EGLL","","https://www.heathrow.com/",,
      9999,"XX-0001","closed","Gone Airfield",10,10,,"EU","GB","GB-ENG","Nowhere","no","","","","",,,
      9998,"BAD","small_airport","No Position",,,,"EU","GB","GB-ENG","","no","","","","",,,

      """
    let runways = """
      "id","airport_ref","airport_ident","length_ft","width_ft","surface","lighted","closed",\
      "le_ident","le_latitude_deg","le_longitude_deg","le_elevation_ft","le_heading_degT",\
      "le_displaced_threshold_ft","he_ident","he_latitude_deg","he_longitude_deg",\
      "he_elevation_ft","he_heading_degT","he_displaced_threshold_ft"
      1,3682,"EGLL",12802,164,"ASP",1,0,"09L",51.4775,-0.4832,78,89.7,1013,"27R",51.4777,-0.4340,\
      79,269.7,
      2,3682,"EGLL",3000,100,"GRASS",0,1,"01",,,,,,"19",,,,,
      3,6523,"00A",80,80,"GRASS",0,0,"H1",,,,,,,,,,,

      """
    let frequencies = """
      "id","airport_ref","airport_ident","type","description","frequency_mhz"
      1,3682,"EGLL","TWR","Heathrow Tower",118.5
      2,3682,"EGLL","ATIS","ATIS",128.075
      3,6523,"00A","UNIC","UNICOM",122.8

      """
    let navaids = """
      "id","filename","ident","name","type","frequency_khz","latitude_deg","longitude_deg",\
      "elevation_ft","iso_country","dme_frequency_khz","dme_channel","associated_airport"
      1,"Lambourne","LAM","Lambourne","VOR-DME",115600,51.6464,0.1517,,"GB",115600,"103X",
      2,"Broken","BRK","Broken","NDB",375,,,,"GB",,,

      """

    return Self(
      airports: Data(airports.utf8), runways: Data(runways.utf8),
      frequencies: Data(frequencies.utf8), navaids: Data(navaids.utf8))
  }
}
