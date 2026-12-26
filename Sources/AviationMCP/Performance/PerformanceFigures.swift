import AircraftPerformance
import Foundation
import MCP
import MeasurementKit

/// Turns a report's figures into JSON, collecting a warning for each figure the aircraft's data
/// doesn't give.
///
/// Every figure becomes `{status, value?, uncertainty?, unit?, read_from?, data_statuses?, notes?,
/// reason?}`. `status` is `value`, `uncertain`, `offscale_high`, `offscale_low`, `not_available`,
/// `not_authorized`, `choice_required` or `invalid`; `notes` holds the codes of the report's notes
/// that concern the figure, and `reason` says why there is no value.
struct FigureEncoder {
  /// How a figure becomes a whole number.
  enum Rounding {
    /// More than a unit conversion's error and far less than a figure's precision.
    private static let conversionError = 1e-6

    case toNearest
    /// For a maximum the caller must stay within, or a climb it may count on.
    case down

    func callAsFunction(_ value: Double) -> Double {
      switch self {
      case .toNearest: value.rounded()
      case .down: (value + Self.conversionError).rounded(.down)
      }
    }
  }

  /// Text sent to every performance result.
  static let disclaimer =
    "This tool has not been approved by the FAA or by any aircraft manufacturer as an official "
    + "source of performance information. Always verify performance information with official "
    + "sources when using this tool. For pre-flight planning only, not for cockpit use."
  /// The manuals' qualification of their contaminated-runway data.
  static let contaminationDisclaimer =
    "Contaminated runway performance data is considered supplemental and is not FAA approved."

  let model: PerformanceModel
  private(set) var warnings: [String] = []
  private(set) var isPartial = false
  private var suggestsRegression = false

  init(model: PerformanceModel) {
    self.model = model
  }

  /// The collected warnings, ending with a suggestion to retry with the regression model when a
  /// tabular figure was offscale or not available.
  var allWarnings: [String] {
    warnings
      + (suggestsRegression
        ? [
          "Retry with model \"regression\", which extrapolates past the manual's tables where the "
            + "aircraft has fitted equations, and reports an uncertainty."
        ] : [])
  }

  /// A figure in whole units of `unit`.
  mutating func encode<UnitType: Dimension>(
    _ figure: ReportFigure<UnitType>, _ name: String, in unit: UnitType,
    notes: [PerformanceNote] = [], rounding: Rounding = .toNearest
  ) -> MCP.Value {
    let concerning = notes.filter { $0.fields.contains(figure.field) }
    var fields = Self.json(figure.value) { .double(rounding($0.converted(to: unit).value)) }
    fields["unit"] = .string(unit.symbol)
    if let question = figure.question {
      fields["status"] = "choice_required"
      fields["reason"] = .string(question.message)
      refuse(name, "needs a choice: \(question.message)", suggestingRegression: false)
    } else if figure.value.nominal == nil {
      let reason =
        figure.figure?.refusal?.message
        ?? concerning.first { $0.severity == .warning }?.message()
      fields["reason"] = reason.map(MCP.Value.string)
      refuse(figure.value, name, because: reason)
    } else {
      fields["read_from"] = figure.figure.map { $0.reader == .equation ? "equation" : "table" }
      fields["data_statuses"] = PerformanceJSON.statuses(figure.statuses)
    }
    fields["notes"] = PerformanceJSON.codes(concerning)
    return .object(fields)
  }

  /// A figure calculated from others, in whole units, whose own figures carry the details.
  ///
  /// - Parameter warns: Whether a figure without a value adds a warning, which one that is missing
  ///   for the same reason as another doesn't need.
  mutating func encode(
    _ figure: AircraftPerformance.Value<Double>, _ name: String, unit: String,
    because reason: String? = nil, rounding: Rounding = .toNearest, warns: Bool = true
  ) -> MCP.Value {
    var fields = Self.json(figure) { .double(rounding($0)) }
    fields["unit"] = .string(unit)
    if figure.nominal == nil {
      fields["reason"] = reason.map(MCP.Value.string)
      if warns { refuse(figure, name, because: reason) }
    }
    return .object(fields)
  }

  /// A yes-or-no answer.
  mutating func encode(_ answer: ReportAnswer, _ name: String, notes: [PerformanceNote])
    -> MCP.Value
  {
    var fields = Self.json(answer.value, number: MCP.Value.bool)
    if answer.value.nominal == nil {
      let refusal = answer.figure?.refusal
      fields["reason"] = (refusal?.message).map(MCP.Value.string)
      if let refusal, case .choiceRequired = refusal.kind {
        fields["status"] = "choice_required"
        refuse(name, "needs a choice: \(refusal.message)", suggestingRegression: false)
      } else {
        refuse(answer.value, name, because: refusal?.message)
      }
    }
    fields["notes"] = PerformanceJSON.codes(notes.filter { $0.fields.contains(answer.field) })
    return .object(fields)
  }

  /// Records a warning that a result rests on figures the manual's tables do not cover.
  mutating func noteOffscale(_ name: String) {
    isPartial = true
    warnings.append(
      "\(name) rests on figures read at or beyond the edge of the manual's tables, so the manual "
        + "does not fully support it.")
    suggestsRegression = suggestsRegression || model == .tabular
  }

  /// Marks the result partial with a warning of its own.
  mutating func warn(_ warning: String) {
    isPartial = true
    warnings.append(warning)
  }

  /// Marks the result partial for each choice its figures wait for.
  mutating func ask(_ questions: [ChoiceQuestion]) {
    for question in questions {
      warn(
        "\(question.message) Set options.\(question.axis) to one of "
          + "\(question.values.map(\.rawValue).joined(separator: ", ")).")
    }
  }

  /// A value's status, number and uncertainty.
  static func json<T>(
    _ value: AircraftPerformance.Value<T>, number: (T) -> MCP.Value
  ) -> [String: MCP.Value] {
    switch value {
    case .value(let value): ["status": "value", "value": number(value)]
    case .valueWithUncertainty(let value, let uncertainty):
      ["status": "uncertain", "value": number(value), "uncertainty": number(uncertainty)]
    case .offscaleHigh: ["status": "offscale_high"]
    case .offscaleLow: ["status": "offscale_low"]
    case .notAvailable: ["status": "not_available"]
    case .notAuthorized: ["status": "not_authorized"]
    case .invalid: ["status": "invalid"]
    }
  }

  private mutating func refuse<T>(
    _ value: AircraftPerformance.Value<T>, _ name: String, because reason: String?
  ) {
    let explanation = reason.map { ": \($0)" }
    switch value {
    case .value, .valueWithUncertainty: break
    case .offscaleHigh, .offscaleLow:
      refuse(
        name,
        "is offscale \(value.isOffscaleHigh ? "high" : "low")"
          + (explanation ?? ": the conditions lie beyond the manual's tables."),
        suggestingRegression: true)
    case .notAvailable:
      refuse(
        name, "is not available" + (explanation ?? ": the manual gives no figure here."),
        suggestingRegression: true)
    case .notAuthorized:
      refuse(
        name, "is not authorized" + (explanation ?? ": the manual does not permit this."),
        suggestingRegression: false)
    case .invalid:
      refuse(
        name, "is invalid" + (explanation ?? " for these inputs."), suggestingRegression: false)
    }
  }

  private mutating func refuse(_ name: String, _ reason: String, suggestingRegression: Bool) {
    isPartial = true
    warnings.append("\(name) \(reason)")
    suggestsRegression = suggestsRegression || (suggestingRegression && model == .tabular)
  }
}

/// JSON for the parts of a performance report that are not single figures.
enum PerformanceJSON {
  /// A length's manual figure and each correction applied to it, in order, with the length after
  /// it. A length without a value has no corrections.
  static func breakdown(_ figure: ReportFigure<UnitLength>) -> MCP.Value {
    guard let breakdown = figure.breakdown,
      let unit = breakdown.unit?.dimension as? UnitLength
    else {
      return .object([
        "base_ft": .object(FigureEncoder.json(figure.value) { feet($0) }), "adjustments": []
      ])
    }
    func value(_ length: Double) -> MCP.Value {
      .object(["status": "value", "value": feet(Measurement(value: length, unit: unit))])
    }
    return .object([
      "base_ft": value(breakdown.base),
      "adjustments": .array(
        breakdown.adjustments.map { adjustment in
          var fields: [String: MCP.Value] = [
            "kind": .string(adjustment.kind.rawValue), "description": .string(adjustment.label),
            "result_ft": value(adjustment.after)
          ]
          fields["multiplier"] = adjustment.multiplier.map {
            .double(($0 * 1000).rounded() / 1000)
          }
          return .object(fields)
        })
    ])
  }

  /// Each note as a code, a severity, its message and the figures it concerns.
  static func notes(_ notes: [PerformanceNote]) -> MCP.Value {
    .array(
      notes.map { note in
        var fields: [String: MCP.Value] = [
          "code": .string(note.code), "severity": .string(note.severity.rawValue),
          "message": .string(note.message())
        ]
        if !note.fields.isEmpty {
          fields["concerns"] = .array(note.fields.map(\.rawValue).sorted().map(MCP.Value.string))
        }
        return .object(fields)
      })
  }

  /// The codes of notes, each once, or `nil` for none.
  static func codes(_ notes: [PerformanceNote]) -> MCP.Value? {
    let codes = Set(notes.map(\.code)).sorted()
    return codes.isEmpty ? nil : .array(codes.map(MCP.Value.string))
  }

  /// What qualifies the data behind a figure, or `nil` for a figure the manual gives without
  /// reservation.
  static func statuses(_ statuses: Set<DataStatus>) -> MCP.Value? {
    let qualifying = statuses.subtracting([.approved])
    guard !qualifying.isEmpty else { return nil }
    return .array(qualifying.map(\.rawValue).sorted().map(MCP.Value.string))
  }

  /// A manual or supplement a figure may come from, with its status when it isn't approved.
  static func document(_ document: DocumentInfo) -> MCP.Value {
    var fields: [String: MCP.Value] = [
      "title": .string(document.title), "part_number": .string(document.partNumber),
      "revision": .string(document.revision), "supplement": .bool(document.kind == .supplement)
    ]
    if document.status != .approved { fields["status"] = .string(document.status.rawValue) }
    return .object(fields)
  }

  /// The choices a calculation waits for, each with the values that answer it in `options`, or
  /// `nil` for none.
  static func questions(_ questions: [ChoiceQuestion]) -> MCP.Value? {
    guard !questions.isEmpty else { return nil }
    return .array(
      questions.map { question in
        .object([
          "option": .string(question.axis.rawValue), "label": .string(question.label),
          "values": .array(question.values.map { .string($0.rawValue) }),
          "message": .string(question.message),
          "concerns": .array(question.fields.map(\.rawValue).sorted().map(MCP.Value.string))
        ])
      })
  }

  /// What the options on `axes` settled on, and whether the caller or the aircraft's data decided
  /// each.
  static func options(_ choices: ResolvedChoices, on axes: Set<Axis>) -> MCP.Value {
    let settled = choices.selection.valuesByAxis.filter { axes.contains($0.key) }
    return .object(
      Dictionary(
        uniqueKeysWithValues: settled.map { axis, chosen in
          let values = chosen.values.sorted().map { MCP.Value.string($0.rawValue) }
          return (
            axis.rawValue,
            .object([
              "value": values.count == 1 ? values[0] : .array(values),
              "origin": .string(origin(choices.origins[axis]))
            ])
          )
        }))
  }

  private static func origin(_ origin: ChoiceOrigin?) -> String {
    switch origin {
    case .caller: "override"
    case .equipment: "equipment"
    case .implied: "implied"
    case .embodied: "airframe"
    case .baseline: "default"
    case .onlyValueWithData: "only_value_with_data"
    case nil: "unknown"
    }
  }

  /// A required length against the available one.
  static func margin(
    required: ReportFigure<UnitLength>, available: Measurement<UnitLength>
  ) -> MCP.Value {
    let availableFt = available.converted(to: .feet).value.rounded()
    var fields: [String: MCP.Value] = ["available_ft": .double(availableFt)]
    if let requiredFt = required.value.nominal?.converted(to: .feet).value.rounded() {
      fields["required_ft"] = .double(requiredFt)
      fields["margin_ft"] = .double(availableFt - requiredFt)
    }
    return .object(fields)
  }

  /// The wind resolved along and across the runway; positive is a headwind and a crosswind from
  /// the right.
  static func windComponents(_ runway: RunwayInput, conditions: Conditions) -> MCP.Value {
    .object([
      "headwind_kt": .double(
        (runway.headwind(conditions: conditions).converted(to: .knots).value * 10).rounded() / 10),
      "crosswind_kt": .double(
        (runway.crosswind(conditions: conditions).converted(to: .knots).value * 10).rounded() / 10)
    ])
  }

  /// A climb gradient in whole feet per nautical mile.
  static func feetPerNauticalMile(_ gradient: Measurement<UnitSlope>) -> Double {
    gradient.converted(to: .feetPerNauticalMile).value.rounded()
  }

  private static func feet(_ length: Measurement<UnitLength>) -> MCP.Value {
    .double(length.converted(to: .feet).value.rounded())
  }
}
