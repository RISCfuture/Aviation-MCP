/// A record count that a person checked against the publisher's own notices, so a release may be
/// published although it has far fewer records than the one before it.
struct ReviewedCount: Hashable, Sendable {
  /// The approved counts. Each entry names, in a comment, the notice that confirms the change.
  static let approved: Set<Self> = []

  let partition: SourcePartition
  let cycle: String
  let kind: String
  let count: Int

  init(_ partition: SourcePartition, cycle: String, kind: String, count: Int) {
    self.partition = partition
    self.cycle = cycle
    self.kind = kind
    self.count = count
  }
}
