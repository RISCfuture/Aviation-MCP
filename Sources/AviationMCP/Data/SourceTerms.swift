import MCP

/// The license and attribution under which a source's data is redistributed.
struct SourceTerms: Sendable {
  let license: String
  let attribution: String
  let url: String

  var value: Value {
    ["license": .string(license), "attribution": .string(attribution), "url": .string(url)]
  }

  /// The terms of an AIXM source, or nil for a source that is not one.
  static func terms(for source: SourceName) -> Self? {
    switch source {
    case .ukAIP:
      Self(
        license: "NATS (Services) Ltd digital data set terms of use",
        attribution: "UK AIP data set, published by NATS (Services) Ltd.",
        url: "https://nats-uk.ead-it.com/cms-nats/opencms/en/Publications/digital-datasets/")
    case .ukObstacles:
      Self(
        license: "NATS (Services) Ltd digital data set terms of use",
        attribution:
          "UK area 1 obstacle data set, published by NATS (Services) Ltd. "
          + "It lists obstacles of 100 m and higher and is not exhaustive.",
        url: "https://nats-uk.ead-it.com/cms-nats/opencms/en/Publications/digital-datasets/")
    case .ofm:
      Self(
        license: "open flightmaps terms of use",
        attribution: "Data © open flightmaps association and its contributors.",
        url: "https://www.openflightmaps.org/")
    default: nil
    }
  }
}
