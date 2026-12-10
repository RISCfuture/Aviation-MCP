import Foundation
import MCP
import SwiftOpenAIP
import Testing

@testable import AviationMCP

extension `Normalized source imports` {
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
    #expect(point.identityKeys == ["reporting_point:DE:SA"])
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

    func file(
      _ country: String, _ layer: Layer, modified: TimeInterval, entityTag: String? = nil
    ) -> ExportFile {
      ExportFile(
        country: Locale.Region(country), layer: layer,
        lastModified: Date(timeIntervalSince1970: modified), size: 10,
        url: URL(string: "https://example.com/\(country)_\(layer.rawValue).json")!,
        entityTag: entityTag)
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
    let tagged = [file("CH", .airports, modified: 1000, entityTag: "abc-2")]
    let published = OpenAIPImporter.changedPartitions(tagged, published: []).map(\.version)
    let rewritten = [file("CH", .airports, modified: 1000, entityTag: "def-2")]
    #expect(
      OpenAIPImporter.changedPartitions(rewritten, published: published).map(\.country) == ["CH"])
    #expect(OpenAIPImporter.changedPartitions(tagged, published: published).isEmpty)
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
