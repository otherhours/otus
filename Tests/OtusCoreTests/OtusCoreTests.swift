import Foundation
import XCTest
@testable import OtusCore

// MARK: - Deterministic Mock URLProtocol (Zero Live Network in Tests)

private final class MockURLProtocol: URLProtocol {
  static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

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
    var callOrder: [String] = []
    var shouldFailAppend = false

    let client = makeMockClient { req in
      let url = req.url!
      let method = req.httpMethod ?? "GET"
      callOrder.append("\(method) \(url.path)")

      switch (method, url.path) {
      case ("POST", "/blocks/append"):
        if shouldFailAppend {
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
    XCTAssertEqual(callOrder, ["POST /blocks/append", "DELETE /object", "DELETE /object"])

    let cachedAfter = try store1.loadCachedNotes()
    XCTAssertFalse(cachedAfter.contains { $0.id == sourceId })
    XCTAssertFalse(cachedAfter.contains { $0.id == loneTrashId })
    XCTAssertTrue(cachedAfter.contains { $0.id == targetId })

    // Case 2: Failed append -> paired source MUST NOT be trashed!
    shouldFailAppend = true
    callOrder = []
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
    XCTAssertEqual(callOrder, ["POST /blocks/append"]) // DELETE was NEVER called!
    XCTAssertTrue(try store2.loadCachedNotes().contains { $0.id == sourceId })
  }

  // MARK: - Local Backup Body Seeding & Deflated ZIP

  func testLocalBackupBodySeedingMatchesSyncedCapacitiesUUIDs() throws {
    let store = try SQLiteStore(url: nil)
    let uuid = "66666666-6666-4666-8666-666666666666"
    try store.upsertObjectSummaries([
      (CapacitiesObjectSummary(id: uuid, structureId: "RootPage", title: "Small Surface Area Software"), "Page", []),
    ])

    let sample = SampleVault.make()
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
}
