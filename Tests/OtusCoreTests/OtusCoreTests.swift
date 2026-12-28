import Foundation
import XCTest
@testable import OtusCore

// MARK: - Thread-Safe Helpers & Deterministic Mock URLProtocol

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) {
    self.storage = value
  }

  var value: Value {
    get {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      storage = newValue
    }
  }

  @discardableResult
  func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
    lock.lock()
    defer { lock.unlock() }
    return try body(&storage)
  }
}

private final class MockURLProtocol: URLProtocol {
  private static let handlerLock = NSLock()
  private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

  static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
    get {
      handlerLock.lock()
      defer { handlerLock.unlock() }
      return _handler
    }
    set {
      handlerLock.lock()
      defer { handlerLock.unlock() }
      _handler = newValue
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let handler = Self.handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    do {
      let (resp, data) = try handler(request)
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}

final class OtusCoreTests: XCTestCase {
  override func tearDown() {
    MockURLProtocol.handler = nil
    super.tearDown()
  }

  private func makeMockClient(
    handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
  ) -> CapacitiesAPIClient {
    MockURLProtocol.handler = handler
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: cfg)
    return CapacitiesAPIClient(
      token: "cap-api-test-token",
      baseURL: URL(string: "https://api.capacities.io")!,
      session: session
    )
  }

  private func jsonResp(_ url: URL, status: Int = 200, obj: Any) throws -> (HTTPURLResponse, Data) {
    let data = try JSONSerialization.data(withJSONObject: obj)
    let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    return (resp, data)
  }

  // MARK: - CalendarDay

  func testCalendarDayParsingAndArithmetic() {
    let day = CalendarDay(isoString: "2026-12-26T14:30:00.000Z")
    XCTAssertEqual(day?.isoString, "2026-12-26")
    let twoWeeks = day!.adding(days: 14)
    XCTAssertEqual(twoWeeks.isoString, "2027-01-09")
    XCTAssertEqual(twoWeeks.days(since: day!), 14)
    XCTAssertNil(CalendarDay(isoString: "2026-02-30"))
  }

  // MARK: - Capacities API 2.0 Sync & Lazy Hydration

  func testCapacitiesFullSyncDeltaSyncAndLazyHydrationIntoSQLite() async throws {
    let spaceId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    let obj1 = "11111111-1111-4111-8111-111111111111"
    let obj2 = "22222222-2222-4222-8222-222222222222"

    let client = makeMockClient { req in
      let url = req.url!
      XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer cap-api-test-token")

      switch url.path {
      case "/space":
        return try self.jsonResp(url, obj: ["id": spaceId, "title": "Hugo's Mind"])
      case "/space/structures":
        return try self.jsonResp(url, obj: [
          "structures": [
            ["id": "RootPage", "title": "Page", "pluralName": "Pages", "collections": []],
            ["id": "MediaWebResource", "title": "Weblink", "pluralName": "Weblinks", "collections": []],
          ],
        ])
      case "/objects/structure":
        let structId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
          .queryItems?.first(where: { $0.name == "id" })?.value
        if structId == "RootPage" {
          return try self.jsonResp(url, obj: [
            "results": [["id": obj1, "structureId": "RootPage", "title": "Old Checklist"]],
            "nextCursor": NSNull(),
            "hasMore": false,
          ])
        } else {
          return try self.jsonResp(url, obj: [
            "results": [["id": obj2, "structureId": "MediaWebResource", "title": "Saved Link"]],
            "nextCursor": NSNull(),
            "hasMore": false,
          ])
        }
      case "/object/markdown":
        let md = """
        ---
        title: Old Checklist
        createdAt: '2023-03-10T00:00:00.000Z'
        lastUpdated: '2023-04-01T00:00:00.000Z'
        tags: [macos]
        ---

        Verify entitlements before tagging.
        """
        return try self.jsonResp(url, obj: ["id": obj1, "structureId": "RootPage", "markdown": md])
      case "/objects/backlinks":
        return try self.jsonResp(url, obj: [
          "results": [["id": obj2, "structureId": "MediaWebResource", "title": "Saved Link"]],
          "nextCursor": NSNull(),
          "hasMore": false,
        ])
      case "/objects/time":
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(q.contains(where: { $0.name == "mode" && $0.value == "lastUpdated" }))
        XCTAssertTrue(q.contains(where: { $0.name == "range[from]" }))
        return try self.jsonResp(url, obj: [
          "results": [["id": obj1, "structureId": "RootPage", "title": "Old Checklist (Updated)"]],
          "nextCursor": NSNull(),
          "hasMore": false,
        ])
      default:
        return try self.jsonResp(url, status: 404, obj: ["error": "unexpected path \(url.path)"])
      }
    }

    let store = try SQLiteStore(url: nil)

    let fullSummary = try await CapacitiesSyncEngine.syncIndex(client: client, store: store)
    XCTAssertFalse(fullSummary.wasIncremental)
    XCTAssertEqual(fullSummary.syncedObjectCount, 2)

    let page = try XCTUnwrap(try store.loadCachedNotes().first { $0.id == obj1 })
    XCTAssertFalse(page.hasLoadedBody)
    XCTAssertEqual(page.capacitiesDeepLink(spaceId: spaceId)?.absoluteString, "capacities://\(spaceId)/\(obj1)")

    let hydratedOpt = try await CapacitiesSyncEngine.hydrateObject(note: page, client: client, store: store)
    let hydrated = try XCTUnwrap(hydratedOpt)
    XCTAssertTrue(hydrated.hasLoadedBody)
    XCTAssertEqual(hydrated.inboundLinks, [obj2])
    XCTAssertEqual(hydrated.tags, ["macos"])

    let deltaSummary = try await CapacitiesSyncEngine.syncIndex(client: client, store: store)
    XCTAssertTrue(deltaSummary.wasIncremental)
    let refreshed = try XCTUnwrap(try store.loadCachedNotes().first { $0.id == obj1 })
    XCTAssertEqual(refreshed.title, "Old Checklist (Updated)")
    XCTAssertFalse(refreshed.hasLoadedBody)
  }

  // MARK: - Pruning Queue Ranking, Filters & Merge Composition

  func testPruningQueueRanksDuplicatesFirstAndIncludesDailyNotesInAll() throws {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let sample = SampleVault.make(today: today)

    let allQueue = PruningEngine.buildQueue(
      notes: sample.notes,
      duplicates: sample.duplicates,
      decisions: [:],
      filter: .all,
      today: today
    )
    XCTAssertFalse(allQueue.isEmpty)
    XCTAssertEqual(allQueue.first?.flag, .duplicate)
    XCTAssertNotNil(allQueue.first?.duplicatePartnerId)
    XCTAssertTrue(allQueue.contains { $0.note.isDailyNote })

    let dailyQueue = PruningEngine.buildQueue(
      notes: sample.notes,
      duplicates: sample.duplicates,
      decisions: [:],
      filter: .dailyNotes,
      today: today
    )
    XCTAssertEqual(dailyQueue.count, 1)
    XCTAssertEqual(dailyQueue.first?.flag, .unreviewedDaily)

    let counts = PruningEngine.filterCounts(
      notes: sample.notes,
      duplicates: sample.duplicates,
      decisions: [:],
      today: today
    )
    XCTAssertEqual(counts[.all], allQueue.count)
    XCTAssertEqual(counts[.duplicates], 2)
    XCTAssertEqual(counts[.weblinks], 2)
    XCTAssertEqual(counts[.dailyNotes], dailyQueue.count)

    // Keeping a note removes it from Queue and filter counts
    let keepNote = allQueue[0].note
    let decision = NoteDecision(
      noteId: keepNote.id,
      noteTitle: keepNote.title,
      noteObjectType: keepNote.objectType,
      status: .kept,
      decidedDay: today
    )
    let afterKeep = PruningEngine.buildQueue(
      notes: sample.notes,
      duplicates: sample.duplicates,
      decisions: [keepNote.id: decision],
      filter: .all,
      today: today
    )
    XCTAssertFalse(afterKeep.contains { $0.note.id == keepNote.id })

    // Merge target suggestion puts duplicate partner first and composes clean markdown
    let targets = PruningEngine.suggestedMergeTargets(
      for: allQueue[0].note,
      duplicatePartnerId: allQueue[0].duplicatePartnerId,
      in: sample.notes,
      decisions: [:]
    )
    XCTAssertEqual(targets.first?.noteId, allQueue[0].duplicatePartnerId)

    let md = PruningEngine.composeMergeMarkdown(source: allQueue[0].note, day: today)
    XCTAssertTrue(md.contains("### Merged from \(allQueue[0].note.title) (2026-12-26)"))
  }

  // MARK: - Safe Ordered Pending Sync (Append FIRST, Trash ONLY if Append Succeeds)

  func testPendingSyncAppendsBeforeTrashingAndProtectsSourceOnAppendFailure() async throws {
    let sourceId = "33333333-3333-4333-8333-333333333333"
    let targetId = "44444444-4444-4444-8444-444444444444"
    let loneTrashId = "55555555-5555-4555-8555-555555555555"
    let callOrder = LockedBox<[String]>([])
    let shouldFailAppend = LockedBox<Bool>(false)

    let client = makeMockClient { req in
      let url = req.url!
      let method = req.httpMethod ?? "GET"
      callOrder.withLock { $0.append("\(method) \(url.path)") }

      switch (method, url.path) {
      case ("POST", "/blocks/append"):
        if shouldFailAppend.value {
          return try self.jsonResp(url, status: 500, obj: ["error": "server error"])
        }
        XCTAssertNotNil(req.value(forHTTPHeaderField: "Idempotency-Key"))
        return try self.jsonResp(url, obj: ["id": targetId, "structureId": "RootPage"])
      case ("DELETE", "/object"):
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(q.contains(where: { $0.name == "hardDelete" && $0.value == "false" }))
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
      default:
        return try self.jsonResp(url, status: 404, obj: ["error": "unexpected"])
      }
    }

    let today = CalendarDay(year: 2026, month: 12, day: 26)!

    // Case 1: Successful merge -> append runs BEFORE trash
    let store1 = try SQLiteStore(url: nil)
    try store1.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: sourceId, structureId: "RootPage", title: "Dup Note"), "Page", []),
      (CapacitiesObjectSummary(id: targetId, structureId: "RootPage", title: "Main Note"), "Page", []),
      (CapacitiesObjectSummary(id: loneTrashId, structureId: "RootPage", title: "Junk"), "Page", []),
    ])
    let pairId = "pair-1"
    let ops = [
      PendingAction(kind: .trash, pairGroupId: pairId, sourceNoteId: sourceId, sourceTitle: "Dup Note", sourceObjectType: "Page", targetNoteId: targetId, targetTitle: "Main Note", targetObjectType: "Page", createdDay: today),
      PendingAction(kind: .mergeAppend, pairGroupId: pairId, sourceNoteId: sourceId, sourceTitle: "Dup Note", sourceObjectType: "Page", targetNoteId: targetId, targetTitle: "Main Note", targetObjectType: "Page", appendMarkdown: "### Merged\nText", createdDay: today),
      PendingAction(kind: .trash, sourceNoteId: loneTrashId, sourceTitle: "Junk", sourceObjectType: "Page", createdDay: today),
    ]
    for op in ops { try store1.savePendingAction(op) }

    let report1 = await PendingSyncEngine.syncPending(actions: ops, client: client, store: store1, today: today)
    XCTAssertEqual(report1.syncedIds.count, 3)
    XCTAssertTrue(report1.failedItems.isEmpty)
    XCTAssertEqual(callOrder.value, ["POST /blocks/append", "DELETE /object", "DELETE /object"])

    let cachedAfter = try store1.loadCachedNotes()
    XCTAssertFalse(cachedAfter.contains { $0.id == sourceId })
    XCTAssertFalse(cachedAfter.contains { $0.id == loneTrashId })
    XCTAssertTrue(cachedAfter.contains { $0.id == targetId })

    // Case 2: Failed append -> paired source MUST NOT be trashed!
    shouldFailAppend.value = true
    callOrder.value = []
    let store2 = try SQLiteStore(url: nil)
    try store2.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: sourceId, structureId: "RootPage", title: "Dup Note"), "Page", []),
      (CapacitiesObjectSummary(id: targetId, structureId: "RootPage", title: "Main Note"), "Page", []),
    ])
    let pairOps = [
      PendingAction(kind: .mergeAppend, pairGroupId: "pair-2", sourceNoteId: sourceId, sourceTitle: "Dup Note", sourceObjectType: "Page", targetNoteId: targetId, targetTitle: "Main Note", targetObjectType: "Page", appendMarkdown: "### Merged\nText", createdDay: today),
      PendingAction(kind: .trash, pairGroupId: "pair-2", sourceNoteId: sourceId, sourceTitle: "Dup Note", sourceObjectType: "Page", targetNoteId: targetId, targetTitle: "Main Note", targetObjectType: "Page", createdDay: today),
    ]
    for op in pairOps { try store2.savePendingAction(op) }

    let report2 = await PendingSyncEngine.syncPending(actions: pairOps, client: client, store: store2, today: today)
    XCTAssertEqual(report2.syncedIds.count, 0)
    XCTAssertEqual(report2.failedItems.count, 2)
    XCTAssertEqual(callOrder.value, ["POST /blocks/append"]) // DELETE was NEVER called!
    XCTAssertTrue(try store2.loadCachedNotes().contains { $0.id == sourceId })
  }

  // MARK: - Local Backup Body Seeding & Deflated ZIP

  func testLocalBackupBodySeedingMatchesSyncedCapacitiesUUIDs() throws {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let store = try SQLiteStore(url: nil)
    let uuid = "66666666-6666-4666-8666-666666666666"
    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: uuid, structureId: "RootPage", title: "Small Surface Area Software"), "Page", []),
    ])

    let sample = SampleVault.make(today: today)
    let seeded = try store.seedBodiesFromBackupNotes(sample.notes)
    XCTAssertEqual(seeded, 1)

    let hydrated = try XCTUnwrap(try store.loadCachedNotes().first { $0.id == uuid })
    XCTAssertTrue(hydrated.hasLoadedBody)
    XCTAssertGreaterThan(hydrated.wordCount, 30)
  }

  func testDeflatedZipArchiveViaSystemZip() throws {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("otus-deflate-\(UUID().uuidString)", isDirectory: true)
    let pagesDir = work.appendingPathComponent("Notes/Pages", isDirectory: true)
    try fm.createDirectory(at: pagesDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    let noteBody = String(repeating: "Keep the notes that matter and clear the rest. ", count: 30)
    let noteText = "---\ntype: 'Page'\ntitle: Deflated Test Page\ncreatedAt: '2025-05-01'\n---\n\n\(noteBody)\n"
    try noteText.write(to: pagesDir.appendingPathComponent("Deflated Test Page.md"), atomically: true, encoding: .utf8)

    let zipURL = work.appendingPathComponent("backup.zip")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    proc.currentDirectoryURL = work
    proc.arguments = ["-r", "-q", zipURL.path, "Notes"]
    try proc.run()
    proc.waitUntilExit()
    XCTAssertEqual(proc.terminationStatus, 0)

    let loaded = try VaultLoader.loadLocalCapacitiesBackup(url: zipURL)
    XCTAssertEqual(loaded.source.kind, .capacitiesZip)
    XCTAssertEqual(loaded.notes.count, 1)
    XCTAssertEqual(loaded.notes.first?.title, "Deflated Test Page")
  }

  // MARK: - Duplicate Detection (URLs, Stemmed Titles, Body Overlap)

  func testDuplicateDetectionMatchesURLsStemsAndBodyOverlap() throws {
    let notes: [VaultNote] = [
      // Same URL ignoring scheme, www, trailing slash, fragment, tracking params
      VaultNote(
        id: "url-1",
        title: "Article Saved in Spring",
        objectType: "Weblink",
        externalURL: "https://www.example.com/essays/calm-tools/?utm_source=newsletter&fbclid=abc#intro"
      ),
      VaultNote(
        id: "url-2",
        title: "Calm Tools Essay",
        objectType: "Weblink",
        externalURL: "http://example.com/essays/calm-tools"
      ),
      // Different query value — must NOT match
      VaultNote(
        id: "url-3",
        title: "Video One",
        objectType: "Weblink",
        externalURL: "https://youtube.com/watch?v=111"
      ),
      VaultNote(
        id: "url-4",
        title: "Video Two",
        objectType: "Weblink",
        externalURL: "https://youtube.com/watch?v=222"
      ),
      // Stemmed title match ("tool" vs "tooling")
      VaultNote(
        id: "stem-1",
        title: "Local-First Tool Checklist",
        objectType: "Page",
        bodyMarkdown: "Short note A"
      ),
      VaultNote(
        id: "stem-2",
        title: "Local First Tooling Checklist",
        objectType: "Page",
        bodyMarkdown: "Short note B"
      ),
      // Different titles, overlapping bodies
      VaultNote(
        id: "body-1",
        title: "Morning Coffee Notes",
        objectType: "Page",
        bodyMarkdown: "Grind medium fine beans with filtered water heated ninety three degrees celsius, bloom thirty seconds, pour slow concentric circles through conical dripper."
      ),
      VaultNote(
        id: "body-2",
        title: "Pour-Over Recipe Draft",
        objectType: "Page",
        bodyMarkdown: "Grind medium fine beans with filtered water heated ninety three degrees celsius, bloom thirty seconds, pour slow concentric circles through conical paper filter."
      ),
      // Daily notes must be excluded from duplicate matching
      VaultNote(
        id: "daily-1",
        title: "2024-01-01",
        objectType: "DailyNote",
        bodyMarkdown: "Grind medium fine beans with filtered water heated ninety three degrees celsius, bloom thirty seconds, pour slow concentric circles through conical dripper."
      ),
    ]

    let pairs = VaultLoader.detectLikelyDuplicates(in: notes)

    XCTAssertTrue(pairs.contains {
      Set([$0.firstId, $0.secondId]) == Set(["url-1", "url-2"])
        && $0.similarity == 1.0
        && $0.reason == "Same link URL"
    })
    XCTAssertFalse(pairs.contains {
      Set([$0.firstId, $0.secondId]) == Set(["url-3", "url-4"])
    })
    XCTAssertTrue(pairs.contains {
      Set([$0.firstId, $0.secondId]) == Set(["stem-1", "stem-2"])
        && $0.reason.contains("Similar title")
    })
    XCTAssertTrue(pairs.contains {
      Set([$0.firstId, $0.secondId]) == Set(["body-1", "body-2"])
        && $0.reason.contains("Overlapping text")
    })
    XCTAssertFalse(pairs.contains {
      $0.firstId == "daily-1" || $0.secondId == "daily-1"
    })
  }

  // MARK: - Duplicate Match Labels & Preview Cleaning

  func testDuplicateMatchLabelsAreHonestAndPreserveReason() {
    XCTAssertEqual(
      PruningEngine.duplicateMatchLabel(duplicateReason: "Same link URL", overlapPercent: 100),
      "Same link URL"
    )
    XCTAssertEqual(
      PruningEngine.duplicateMatchLabel(duplicateReason: "Same title (Page & Page)", overlapPercent: 100),
      "Exact title match"
    )
    XCTAssertEqual(
      PruningEngine.duplicateMatchLabel(duplicateReason: "Similar title (78%)", overlapPercent: 78),
      "Similar title (78%)"
    )
    XCTAssertEqual(
      PruningEngine.duplicateMatchLabel(duplicateReason: "Overlapping text (62%)", overlapPercent: 62),
      "Overlapping text (62%)"
    )

    let notes = [
      VaultNote(id: "a", title: "Saved Essay", objectType: "Weblink", externalURL: "https://example.com/post"),
      VaultNote(id: "b", title: "Another Title", objectType: "Weblink", externalURL: "https://example.com/post"),
    ]
    let pairs = VaultLoader.detectLikelyDuplicates(in: notes)
    let queue = PruningEngine.buildQueue(notes: notes, duplicates: pairs, decisions: [:])
    XCTAssertEqual(queue.first?.duplicateReason, "Same link URL")
    XCTAssertTrue(queue.first?.reason.contains("Same link URL") == true)
  }

  func testSummarizePreviewCleansImageAnalysisAndExtractsLinks() {
    let imageNote = VaultNote(
      id: "img-1",
      title: "Meaning of Life?",
      objectType: "Page",
      bodyMarkdown: "Media: !Image analysis:: OCR text: MEANING OF LIFE? Description: A hand-drawn illustration depicting a person contemplating the meaning of life."
    )
    let imgSummary = PruningEngine.summarizePreview(for: imageNote)
    XCTAssertTrue(imgSummary.hasImageAttachment)
    XCTAssertEqual(imgSummary.ocrText, "MEANING OF LIFE?")
    XCTAssertEqual(
      imgSummary.summaryText,
      "A hand-drawn illustration depicting a person contemplating the meaning of life."
    )
    XCTAssertFalse(imgSummary.summaryText.contains("!Image analysis"))

    let essayNote = VaultNote(
      id: "essay-1",
      title: "Meaning of Life",
      objectType: "Page",
      bodyMarkdown: """
      Date/2015-07-02
      - [The Tao Te Ching Summary](https://example.com/tao)
      - https://personaltao.com/purpose/

      From a western perspective, the meaning of life ends up as a destination.
      """,
      tags: ["Taoism"]
    )
    let essaySummary = PruningEngine.summarizePreview(for: essayNote)
    XCTAssertFalse(essaySummary.hasImageAttachment)
    XCTAssertNil(essaySummary.ocrText)
    XCTAssertEqual(essaySummary.totalLinkCount, 2)
    XCTAssertEqual(essaySummary.links.first?.label, "The Tao Te Ching Summary")
    XCTAssertFalse(essaySummary.summaryText.contains("Date/2015-07-02"))
    XCTAssertTrue(essaySummary.summaryText.contains("From a western perspective"))
    XCTAssertEqual(essaySummary.metadataTags, ["Taoism"])

    // Regular note mentioning "Description:" should NOT trigger image-analysis extraction
    let regularNote = VaultNote(
      id: "reg-1",
      title: "API Spec",
      objectType: "Page",
      bodyMarkdown: "Overview paragraph.\n\nDescription: Field details belong here."
    )
    let regSummary = PruningEngine.summarizePreview(for: regularNote)
    XCTAssertFalse(regSummary.hasImageAttachment)
    XCTAssertTrue(regSummary.summaryText.contains("Overview paragraph."))
  }

  // MARK: - Phase 1–3 Core Safety & Persistence Regressions

  func testCalendarDayRejectsTrailingGarbageAndAcceptsValidISO() {
    XCTAssertEqual(CalendarDay(isoString: "2026-12-26")?.isoString, "2026-12-26")
    XCTAssertEqual(CalendarDay(isoString: "2026-12-26T14:30:00Z")?.isoString, "2026-12-26")
    XCTAssertEqual(CalendarDay(isoString: "2026-12-26T14:30:00.123+02:00")?.isoString, "2026-12-26")
    XCTAssertEqual(CalendarDay(isoString: "2026-12-26 09:15:00")?.isoString, "2026-12-26")

    XCTAssertNil(CalendarDay(isoString: "2026-12-26abc"))
    XCTAssertNil(CalendarDay(isoString: "2026-12-26-extra"))
    XCTAssertNil(CalendarDay(isoString: "2026-12-26T25:00:00Z"))
    XCTAssertNil(CalendarDay(isoString: "2026-12-26T12:99Z"))
    XCTAssertNil(CalendarDay(isoString: "2026-12-26T"))
    XCTAssertNil(CalendarDay(isoString: "2026-02-30"))
  }

  func testPendingSyncReportEqualityComparesFailedIDsAndReasons() {
    let base = PendingSyncReport(
      syncedIds: ["ok-1"],
      failedItems: [(id: "fail-1", reason: "timeout")]
    )
    let same = PendingSyncReport(
      syncedIds: ["ok-1"],
      failedItems: [(id: "fail-1", reason: "timeout")]
    )
    let differentId = PendingSyncReport(
      syncedIds: ["ok-1"],
      failedItems: [(id: "fail-2", reason: "timeout")]
    )
    let differentReason = PendingSyncReport(
      syncedIds: ["ok-1"],
      failedItems: [(id: "fail-1", reason: "rate limit")]
    )

    XCTAssertEqual(base, same)
    XCTAssertNotEqual(base, differentId)
    XCTAssertNotEqual(base, differentReason)
  }

  func testCapacitiesAPIClientMaps403ToForbiddenAndRethrowsCancellation() async throws {
    let forbiddenClient = makeMockClient { req in
      try self.jsonResp(req.url!, status: 403, obj: ["message": "missing write scope"])
    }
    do {
      _ = try await forbiddenClient.fetchSpace()
      XCTFail("Expected CapacitiesAPIError.forbidden")
    } catch let error as CapacitiesAPIError {
      XCTAssertEqual(error, .forbidden("missing write scope"))
    }

    let cancelledClient = makeMockClient { _ in
      throw URLError(.cancelled)
    }
    do {
      _ = try await cancelledClient.fetchSpace()
      XCTFail("Expected CancellationError")
    } catch is CancellationError {
      // Expected
    } catch {
      XCTFail("Expected CancellationError, got \(error)")
    }
  }

  func testSQLiteStoreHydrationPreservesDeletedAndNilInboundLinks() throws {
    let store = try SQLiteStore(url: nil)
    let objA = "aaaaaaaa-1111-4111-8111-111111111111"
    let objB = "bbbbbbbb-2222-4222-8222-222222222222"
    let linkId = "cccccccc-3333-4333-8333-333333333333"

    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: objA, structureId: "RootPage", title: "Note A"), "Page", []),
      (CapacitiesObjectSummary(id: objB, structureId: "RootPage", title: "Note B"), "Page", []),
    ])

    try store.saveHydratedObject(
      id: objA,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Note A",
      rawMarkdown: "Body A",
      inboundLinkIds: [linkId],
      outboundLinkIds: []
    )
    let hydratedA = try XCTUnwrap(try store.loadCachedNote(id: objA))
    XCTAssertTrue(hydratedA.hasLoadedLinks)
    XCTAssertEqual(hydratedA.inboundLinks, [linkId])

    // nil inboundLinkIds must preserve existing links and links_hydrated flag.
    try store.saveHydratedObject(
      id: objA,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Note A",
      rawMarkdown: "Updated Body A",
      inboundLinkIds: nil,
      outboundLinkIds: []
    )
    let refreshedA = try XCTUnwrap(try store.loadCachedNote(id: objA))
    XCTAssertTrue(refreshedA.hasLoadedLinks)
    XCTAssertEqual(refreshedA.inboundLinks, [linkId])

    // Hydrating body with nil inboundLinkIds on an unlinked stub must NOT mark links_hydrated = true.
    try store.saveHydratedObject(
      id: objB,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Note B",
      rawMarkdown: "Body B",
      inboundLinkIds: nil,
      outboundLinkIds: []
    )
    let hydratedB = try XCTUnwrap(try store.loadCachedNote(id: objB))
    XCTAssertTrue(hydratedB.hasLoadedBody)
    XCTAssertFalse(hydratedB.hasLoadedLinks)
    XCTAssertFalse(hydratedB.isUnlinked)

    // In-flight hydrate after soft-delete must NOT resurrect the deleted row.
    try store.markCachedObjectDeleted(id: objB)
    try store.saveHydratedObject(
      id: objB,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Note B",
      rawMarkdown: "Stale Body B",
      inboundLinkIds: [],
      outboundLinkIds: []
    )
    XCTAssertNil(try store.loadCachedNote(id: objB))
  }

  func testSQLiteStoreBackupSeedSkipsStaleAndCrossTypeAndCountsActualChanges() throws {
    let store = try SQLiteStore(url: nil)
    let staleId = "11111111-1111-4111-8111-000000000001"
    let freshId = "11111111-1111-4111-8111-000000000002"
    let alreadyId = "11111111-1111-4111-8111-000000000003"
    let wrongTypeId = "11111111-1111-4111-8111-000000000004"

    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: staleId, structureId: "RootPage", title: "Stale Note"), "Page", []),
      (CapacitiesObjectSummary(id: freshId, structureId: "RootPage", title: "Fresh Note"), "Page", []),
      (CapacitiesObjectSummary(id: alreadyId, structureId: "RootPage", title: "Already Hydrated"), "Page", []),
      (CapacitiesObjectSummary(id: wrongTypeId, structureId: "MediaWebResource", title: "Shared Title"), "Weblink", []),
    ])
    // Delta-invalidate staleId so body_stale = 1.
    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: staleId, structureId: "RootPage", title: "Stale Note"), "Page", []),
    ], invalidateBodies: true)
    try store.saveHydratedObject(
      id: alreadyId,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Already Hydrated",
      rawMarkdown: "Original API text",
      inboundLinkIds: [],
      outboundLinkIds: []
    )

    let backupNotes: [VaultNote] = [
      VaultNote(id: "b1", title: "Stale Note", objectType: "Page", bodyMarkdown: "Old backup text", wordCount: 3),
      VaultNote(id: "b2", title: "Fresh Note", objectType: "Page", bodyMarkdown: "Fresh backup text", wordCount: 3),
      VaultNote(id: "b3", title: "Already Hydrated", objectType: "Page", bodyMarkdown: "Backup overwrite", wordCount: 2),
      VaultNote(id: "b4", title: "Shared Title", objectType: "Page", bodyMarkdown: "Wrong object type", wordCount: 3),
    ]

    let updated = try store.seedBodiesFromBackupNotes(backupNotes)
    XCTAssertEqual(updated, 1)

    XCTAssertFalse(try XCTUnwrap(try store.loadCachedNote(id: staleId)).hasLoadedBody)
    XCTAssertTrue(try XCTUnwrap(try store.loadCachedNote(id: freshId)).hasLoadedBody)
    XCTAssertEqual(try XCTUnwrap(try store.loadCachedNote(id: alreadyId)).bodyMarkdown, "Original API text")
    XCTAssertFalse(try XCTUnwrap(try store.loadCachedNote(id: wrongTypeId)).hasLoadedBody)
  }

  func testSQLiteStoreNoteSummariesUpdatedAtSkippedAndBulkBatchUndo() throws {
    let today = CalendarDay(year: 2026, month: 12, day: 27)!
    let store = try SQLiteStore(url: nil)
    let id1 = "11111111-aaaa-4aaa-8aaa-000000000001"
    let id2 = "11111111-aaaa-4aaa-8aaa-000000000002"
    let id3 = "11111111-aaaa-4aaa-8aaa-000000000003"

    try store.saveHydratedObject(
      id: id1,
      structureId: "RootPage",
      objectType: "Page",
      fallbackTitle: "Summary Check",
      rawMarkdown: "Alpha beta gamma delta epsilon.",
      inboundLinkIds: [id2],
      outboundLinkIds: [id3]
    )

    let summaries = try store.loadCachedNoteSummaries()
    let summary = try XCTUnwrap(summaries.first { $0.id == id1 })
    XCTAssertEqual(summary.title, "Summary Check")
    XCTAssertEqual(summary.inboundLinkCount, 1)
    XCTAssertEqual(summary.outboundLinkCount, 1)
    XCTAssertEqual(summary.wordCount, 5)
    XCTAssertTrue(summary.hasLoadedBody)
    XCTAssertTrue(summary.hasLoadedLinks)

    // Persist skipped decision and verify updatedAtISO is populated.
    let skipDecision = NoteDecision(
      noteId: id1,
      noteTitle: "Summary Check",
      noteObjectType: "Page",
      status: .skipped,
      decidedDay: today
    )
    try store.commitBulkDecisions([skipDecision])
    let loadedAfterSkip = try store.loadDecisions()
    XCTAssertEqual(loadedAfterSkip[id1]?.status, .skipped)
    XCTAssertFalse((loadedAfterSkip[id1]?.updatedAtISO ?? "").isEmpty)

    // Seed prior decision on id2, then bulk trash id2 + id3 and undo atomically.
    let keptId2 = NoteDecision(
      noteId: id2,
      noteTitle: "Note Two",
      noteObjectType: "Page",
      status: .kept,
      decidedDay: today
    )
    try store.saveDecision(keptId2)

    let trash2 = PendingAction(id: "bulk-t-2", kind: .trash, sourceNoteId: id2, sourceTitle: "Note Two", sourceObjectType: "Page", createdDay: today)
    let trash3 = PendingAction(id: "bulk-t-3", kind: .trash, sourceNoteId: id3, sourceTitle: "Note Three", sourceObjectType: "Page", createdDay: today)
    let dec2 = NoteDecision(noteId: id2, noteTitle: "Note Two", noteObjectType: "Page", status: .trashed, decidedDay: today)
    let dec3 = NoteDecision(noteId: id3, noteTitle: "Note Three", noteObjectType: "Page", status: .trashed, decidedDay: today)

    try store.commitBulkTrash(decisions: [dec2, dec3], trashActions: [trash2, trash3])
    XCTAssertEqual(try store.loadPendingActions().count, 2)
    XCTAssertEqual(try store.loadDecisions()[id2]?.status, .trashed)
    XCTAssertEqual(try store.loadDecisions()[id3]?.status, .trashed)

    try store.applyBatchUndo([
      (noteId: id2, previousDecision: keptId2, deletePendingIds: ["bulk-t-2"], recreatePendingActions: []),
      (noteId: id3, previousDecision: nil, deletePendingIds: ["bulk-t-3"], recreatePendingActions: []),
    ])
    XCTAssertTrue(try store.loadPendingActions().isEmpty)
    XCTAssertEqual(try store.loadDecisions()[id2]?.status, .kept)
    XCTAssertNil(try store.loadDecisions()[id3])
  }

  func testPendingSyncBlocksSelfChainedAndTrashedTargetMergesAndEmitsProgress() async throws {
    let today = CalendarDay(year: 2026, month: 12, day: 27)!
    let noteA = "aaaaaaaa-0000-4000-8000-000000000001"
    let noteB = "aaaaaaaa-0000-4000-8000-000000000002"
    let noteC = "aaaaaaaa-0000-4000-8000-000000000003"
    let noteD = "aaaaaaaa-0000-4000-8000-000000000004"
    let noteE = "aaaaaaaa-0000-4000-8000-000000000005"
    let noteSelf = "aaaaaaaa-0000-4000-8000-000000000006"

    let calls = LockedBox<[String]>([])
    let progressEvents = LockedBox<[SyncProgress]>([])

    let client = makeMockClient { req in
      let url = req.url!
      let method = req.httpMethod ?? "GET"
      calls.withLock { $0.append("\(method) \(url.path)") }
      switch (method, url.path) {
      case ("POST", "/blocks/append"):
        return try self.jsonResp(url, obj: ["id": noteC, "structureId": "RootPage"])
      case ("DELETE", "/object"):
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
      default:
        return try self.jsonResp(url, status: 404, obj: ["error": "unexpected"])
      }
    }

    let store = try SQLiteStore(url: nil)
    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: noteA, structureId: "RootPage", title: "A"), "Page", []),
      (CapacitiesObjectSummary(id: noteB, structureId: "RootPage", title: "B"), "Page", []),
      (CapacitiesObjectSummary(id: noteC, structureId: "RootPage", title: "C"), "Page", []),
      (CapacitiesObjectSummary(id: noteD, structureId: "RootPage", title: "D"), "Page", []),
      (CapacitiesObjectSummary(id: noteE, structureId: "RootPage", title: "E"), "Page", []),
      (CapacitiesObjectSummary(id: noteSelf, structureId: "RootPage", title: "Self"), "Page", []),
    ])

    let ops: [PendingAction] = [
      // Self merge: must fail both merge and paired trash.
      PendingAction(id: "m-self", kind: .mergeAppend, pairGroupId: "p-self", sourceNoteId: noteSelf, sourceTitle: "Self", sourceObjectType: "Page", targetNoteId: noteSelf, targetTitle: "Self", targetObjectType: "Page", appendMarkdown: "### Self", createdDay: today),
      PendingAction(id: "t-self", kind: .trash, pairGroupId: "p-self", sourceNoteId: noteSelf, sourceTitle: "Self", sourceObjectType: "Page", targetNoteId: noteSelf, targetTitle: "Self", targetObjectType: "Page", createdDay: today),
      // Chained merge A -> B and B -> C: A -> B must fail and skip A trash; B -> C succeeds.
      PendingAction(id: "m-ab", kind: .mergeAppend, pairGroupId: "p-ab", sourceNoteId: noteA, sourceTitle: "A", sourceObjectType: "Page", targetNoteId: noteB, targetTitle: "B", targetObjectType: "Page", appendMarkdown: "### From A", createdDay: today),
      PendingAction(id: "t-ab", kind: .trash, pairGroupId: "p-ab", sourceNoteId: noteA, sourceTitle: "A", sourceObjectType: "Page", targetNoteId: noteB, targetTitle: "B", targetObjectType: "Page", createdDay: today),
      PendingAction(id: "m-bc", kind: .mergeAppend, pairGroupId: "p-bc", sourceNoteId: noteB, sourceTitle: "B", sourceObjectType: "Page", targetNoteId: noteC, targetTitle: "C", targetObjectType: "Page", appendMarkdown: "### From B", createdDay: today),
      PendingAction(id: "t-bc", kind: .trash, pairGroupId: "p-bc", sourceNoteId: noteB, sourceTitle: "B", sourceObjectType: "Page", targetNoteId: noteC, targetTitle: "C", targetObjectType: "Page", createdDay: today),
      // Merge D -> E plus standalone trash(E): all three must fail safely.
      PendingAction(id: "m-de", kind: .mergeAppend, pairGroupId: "p-de", sourceNoteId: noteD, sourceTitle: "D", sourceObjectType: "Page", targetNoteId: noteE, targetTitle: "E", targetObjectType: "Page", appendMarkdown: "### From D", createdDay: today),
      PendingAction(id: "t-de", kind: .trash, pairGroupId: "p-de", sourceNoteId: noteD, sourceTitle: "D", sourceObjectType: "Page", targetNoteId: noteE, targetTitle: "E", targetObjectType: "Page", createdDay: today),
      PendingAction(id: "t-e", kind: .trash, sourceNoteId: noteE, sourceTitle: "E", sourceObjectType: "Page", createdDay: today),
    ]
    for op in ops { try store.savePendingAction(op) }

    let report = await PendingSyncEngine.syncPending(
      actions: ops,
      client: client,
      store: store,
      today: today,
      onProgress: { progress in
        progressEvents.withLock { $0.append(progress) }
      }
    )

    XCTAssertEqual(Set(report.syncedIds), Set(["m-bc"]))
    XCTAssertEqual(report.failedItems.count, 8)
    XCTAssertEqual(calls.value, ["POST /blocks/append"])
    XCTAssertFalse(progressEvents.value.isEmpty)
    XCTAssertEqual(progressEvents.value.last?.completed, ops.count)
    XCTAssertEqual(progressEvents.value.last?.total, ops.count)

    XCTAssertNotNil(try store.loadCachedNote(id: noteA))
    // B stays alive because pending m-ab still targets B, preventing premature Trash.
    XCTAssertNotNil(try store.loadCachedNote(id: noteB))
    XCTAssertNotNil(try store.loadCachedNote(id: noteC))
    XCTAssertNotNil(try store.loadCachedNote(id: noteD))
    XCTAssertNotNil(try store.loadCachedNote(id: noteE))
    XCTAssertNotNil(try store.loadCachedNote(id: noteSelf))
  }

  func testPendingSyncCancellationReturnsPartialReportWithoutStampingErrors() async throws {
    let today = CalendarDay(year: 2026, month: 12, day: 27)!
    let ids = [
      "dddddddd-0000-4000-8000-000000000001",
      "dddddddd-0000-4000-8000-000000000002",
      "dddddddd-0000-4000-8000-000000000003",
    ]

    let client = makeMockClient { req in
      (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
    }

    let store = try SQLiteStore(url: nil)
    let ops = ids.enumerated().map { idx, id in
      PendingAction(
        id: "cancel-t-\(idx + 1)",
        kind: .trash,
        sourceNoteId: id,
        sourceTitle: "Trash \(idx + 1)",
        sourceObjectType: "Page",
        createdDay: today
      )
    }
    for op in ops { try store.savePendingAction(op) }

    // Run in a dedicated Task and cancel deterministically inside onProgress right after cancel-t-1 commits.
    let report = await Task<PendingSyncReport, Never> {
      await PendingSyncEngine.syncPending(
        actions: ops,
        client: client,
        store: store,
        today: today,
        onProgress: { progress in
          if progress.completed == 1 {
            withUnsafeCurrentTask { $0?.cancel() }
          }
        }
      )
    }.value

    XCTAssertEqual(report.syncedIds, ["cancel-t-1"])
    XCTAssertTrue(report.failedItems.isEmpty)

    let remaining = try store.loadPendingActions().filter { $0.status == .pending }
    XCTAssertEqual(Set(remaining.map(\.id)), Set(["cancel-t-2", "cancel-t-3"]))
    XCTAssertTrue(remaining.allSatisfy { $0.lastError == nil })
  }
}
