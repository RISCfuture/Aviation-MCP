extension SourceName {
  /// The terms under which the source's data is republished.
  var license: String {
    switch self {
    case .nasr, .cifp, .dof, .aircraft: "Public domain (U.S. Government work)"
    case .ourairports: "Public domain (OurAirports)"
    case .openaip: "CC BY-NC 4.0"
    case .ukAIP, .ukObstacles: "NATS UK AIP terms of use"
    case .ofm: "open flightmaps terms of use"
    }
  }

  /// The credit the source's terms ask anyone who shows its data to give.
  var attribution: String {
    switch self {
    case .nasr, .cifp, .dof, .aircraft: "U.S. Federal Aviation Administration"
    case .ourairports: "OurAirports (ourairports.com)"
    case .openaip: "openAIP (www.openaip.net)"
    case .ukAIP, .ukObstacles: "NATS Aeronautical Information Service (UK AIP)"
    case .ofm: "open flightmaps association (www.openflightmaps.org)"
    }
  }
}
