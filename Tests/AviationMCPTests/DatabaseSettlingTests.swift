import Synchronization
import Testing

@testable import AviationMCP

@Suite
struct `Database settling` {
  @Test(arguments: [(0, 15), (4, 11), (15, 0), (3600, 0)])
  func `waits only for the unelapsed part of the settle period`(uptime: Int, remaining: Int) {
    #expect(DatabaseSettling.remaining(afterUptime: .seconds(uptime)) == .seconds(remaining))
  }

  @Test
  func `sleeps then probes again until the uptime is old enough`() async throws {
    let uptimes = Mutex<[Duration]>([.seconds(1), .seconds(10), .seconds(20)])
    let sleeps = Mutex<[Duration]>([])
    try await DatabaseSettling.wait(
      probe: { uptimes.withLock { $0.removeFirst() } },
      sleep: { delay in sleeps.withLock { $0.append(delay) } })
    #expect(sleeps.withLock { $0 } == [.seconds(14), .seconds(5)])
    #expect(uptimes.withLock { $0.isEmpty })
  }

  @Test
  func `does not sleep for a database that is already settled`() async throws {
    try await DatabaseSettling.wait(
      probe: { .seconds(600) }, sleep: { _ in Issue.record("slept") })
  }

  @Test
  func `fails when the database keeps restarting`() async throws {
    await #expect(throws: StorageError.self) {
      try await DatabaseSettling.wait(probe: { .zero }, sleep: { _ in })
    }
  }
}
