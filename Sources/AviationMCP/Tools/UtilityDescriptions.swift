extension ToolDefinition {
  /// The description of a tool that computes from published data rather than searching it, and
  /// none for any other tool.
  var utilityDescription: String {
    switch self {
    case .magneticVariation:
      "Magnetic variation (east positive) from the World Magnetic Model at an airport, a "
        + "position or up to 200 positions, at any time from 2025 through 2029, with its annual "
        + "change, and a bearing converted between true and magnetic. For an airport it also "
        + "gives the variation its source publishes, which may date from an older epoch."
    case .getDaylight:
      "Sunrise, sunset, solar noon and civil, nautical and astronomical twilight at an airport "
        + "or position for up to 7 local days, in UTC and local time, and the U.S. night "
        + "periods each evening begins: 14 CFR 1.1 night (civil twilight; ICAO and EASA define "
        + "night the same way), 61.57(b) passenger-currency night (1 h after sunset to 1 h "
        + "before sunrise) and 91.209 position-light time (sunset to sunrise). Polar day and "
        + "night are stated, not left blank."
    case .runwayWind:
      "Headwind (negative for a tailwind) and crosswind, steady and gusting, on every runway end "
        + "of an airport, best end first, from the METAR or TAF wind at a time or a supplied "
        + "wind. Reported winds are true and runway numbers magnetic; this resolves both, and "
        + "takes a supplied ATIS or tower wind as magnetic when given that way. A variable wind "
        + "is taken as a tailwind on every end."
    case .atmosphere:
      "Pressure altitude, density altitude (humidity-corrected when the dewpoint is known), "
        + "standard temperature and deviation, air density and the speed of sound, from an "
        + "airport's reported temperature, dewpoint and altimeter setting or supplied values, "
        + "on the ICAO Standard Atmosphere to 65,617 ft. Converts an airspeed given as "
        + "calibrated, true or Mach to the others and equivalent airspeed, with compressibility."
    case .coldTemperatureCorrection:
      "Cold temperature corrections to add to published altitudes, or to every altitude "
        + "restriction of an airport's procedure (an approach's or a departure's), for the "
        + "field's reported or a supplied temperature below standard, by the ICAO PANS-OPS "
        + "method: each altitude's correction, the corrected altitude and that rounded up to "
        + "the next 100 ft. Corrections apply to heights above the field on its altimeter "
        + "setting; the FAA requires them only at listed Cold Temperature Airports. Approach "
        + "minimums are not in procedure data: pass the DA or MDA in altitudes_ft."
    case .holdingEntry:
      "Holding pattern entry (direct, teardrop or parallel) for an aircraft heading to the "
        + "fix, from a hold NASR publishes at a fix or an inbound course and turn direction: "
        + "the entry sectors by the 70° line, the outbound course and teardrop or parallel "
        + "heading, the other entry when within 5° of a sector boundary, the published or "
        + "standard leg, and the maximum holding speed at an altitude under FAA or ICAO rules. "
        + "A published hold's altitude and speed restrictions are returned and take precedence."
    default: ""
    }
  }
}
