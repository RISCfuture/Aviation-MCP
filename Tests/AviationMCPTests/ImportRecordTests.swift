import Foundation
import MCP
import SwiftACD
import SwiftNASR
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
