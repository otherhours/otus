import Foundation
import XCTest
@testable import OtusCore

final class Phase1To3RegressionTests: XCTestCase {
  // MARK: - Helpers

  private func appendU16(_ out: inout Data, _ v: UInt16) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
  }

  private func appendU32(_ out: inout Data, _ v: UInt32) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))
  }

  private func writeU16(_ data: inout Data, at offset: Int, _ v: UInt16) {
    data[offset] = UInt8(v & 0xFF)
    data[offset + 1] = UInt8((v >> 8) & 0xFF)
  }

  private func makeSingleEntryZip(
    path: String,
    method: UInt16,
    gpFlags: UInt16 = 0x0800,
    crc: UInt32 = 0,
    compressedPayload: Data,
    uncompressedSize: UInt32
  ) -> Data {
    let nameBytes = Data(path.utf8)
    var out = Data()
    var central = Data()

    // Local File Header
    appendU32(&out, 0x04034b50)
    appendU16(&out, 20)
    appendU16(&out, gpFlags)
    appendU16(&out, method)
    appendU16(&out, 0)
    appendU16(&out, 0)
    appendU32(&out, crc)
    appendU32(&out, UInt32(compressedPayload.count))
    appendU32(&out, uncompressedSize)
    appendU16(&out, UInt16(nameBytes.count))
    appendU16(&out, 0)
    out.append(nameBytes)
    out.append(compressedPayload)

    // Central Directory Header
    appendU32(&central, 0x02014b50)
    appendU16(&central, 20)
    appendU16(&central, 20)
    appendU16(&central, gpFlags)
    appendU16(&central, method)
    appendU16(&central, 0)
    appendU16(&central, 0)
    appendU32(&central, crc)
    appendU32(&central, UInt32(compressedPayload.count))
    appendU32(&central, uncompressedSize)
    appendU16(&central, UInt16(nameBytes.count))
    appendU16(&central, 0)
    appendU16(&central, 0)
    appendU16(&central, 0)
    appendU16(&central, 0)
    appendU32(&central, 0)
    appendU32(&central, 0)
    central.append(nameBytes)

    let centralOffset = UInt32(out.count)
    let centralSize = UInt32(central.count)
    out.append(central)

    // EOCD
    appendU32(&out, 0x06054b50)
    appendU16(&out, 0)
    appendU16(&out, 0)
    appendU16(&out, 1)
    appendU16(&out, 1)
    appendU32(&out, centralSize)
    appendU32(&out, centralOffset)
    appendU16(&out, 0)

    return out
  }

  // MARK: - ZipReader Safety & Integrity

  func testZipReaderRoundTripsStoredArchive() throws {
    let payloadA = Data("Hello, Otus!".utf8)
    let payloadB = Data("Second note body.".utf8)
    let archive = ZipReader.createStoredArchive(entries: [
      (path: "Pages/Alpha.md", data: payloadA),
      (path: "Pages/Beta.md", data: payloadB),
    ])

    let entries = try ZipReader.readEntries(from: archive)
    XCTAssertEqual(entries.count, 2)
    XCTAssertEqual(entries[0].path, "Pages/Alpha.md")
    XCTAssertEqual(entries[0].data, payloadA)
    XCTAssertEqual(entries[1].path, "Pages/Beta.md")
    XCTAssertEqual(entries[1].data, payloadB)
  }

  func testZipReaderSkipsBackslashTraversalPath() throws {
    let archive = ZipReader.createStoredArchive(entries: [
      (path: #"Pages\..\..\secret.md"#, data: Data("nope".utf8)),
      (path: "Pages/Safe.md", data: Data("ok".utf8)),
    ])

    let entries = try ZipReader.readEntries(from: archive)
    XCTAssertEqual(entries.map(\.path), ["Pages/Safe.md"])
  }

  func testZipReaderRejectsTruncatedDeflateStream() {
    let zip = makeSingleEntryZip(
      path: "Pages/Truncated.md",
      method: 8,
      compressedPayload: Data([0x4B, 0xCB]), // incomplete deflate block
      uncompressedSize: 10
    )

    XCTAssertThrowsError(try ZipReader.readEntries(from: zip)) { error in
      XCTAssertTrue(error.localizedDescription.lowercased().contains("zip"))
    }
  }

  func testZipReaderRejectsCRC32Mismatch() {
    var archive = ZipReader.createStoredArchive(entries: [
      (path: "Pages/Corrupt.md", data: Data("original".utf8)),
    ])
    // Local header (30) + "Pages/Corrupt.md" (16) = payload starts at byte 46.
    archive[46] ^= 0xFF

    XCTAssertThrowsError(try ZipReader.readEntries(from: archive)) { error in
      XCTAssertTrue(error.localizedDescription.contains("CRC-32"))
    }
  }

  func testZipReaderRejectsEncryptedEntry() {
    let zip = makeSingleEntryZip(
      path: "Pages/Secret.md",
      method: 0,
      gpFlags: 0x0001,
      compressedPayload: Data("cipher".utf8),
      uncompressedSize: 6
    )

    XCTAssertThrowsError(try ZipReader.readEntries(from: zip)) { error in
      XCTAssertTrue(error.localizedDescription.lowercased().contains("encrypted"))
    }
  }

  func testZipReaderRejectsZIP64Sentinel() {
    var archive = ZipReader.createStoredArchive(entries: [
      (path: "Pages/Normal.md", data: Data("hello".utf8)),
    ])
    // EOCD is the final 22 bytes; entryCount sits at +10.
    let eocdOffset = archive.count - 22
    writeU16(&archive, at: eocdOffset + 10, 0xFFFF)

    XCTAssertThrowsError(try ZipReader.readEntries(from: archive)) { error in
      XCTAssertTrue(error.localizedDescription.contains("ZIP64"))
    }
  }

  // MARK: - VaultLoader Unicode, URLs & Duplicate Filtering

  func testMeaningfulTokensHandlesTurkishCapitalDottedI() {
    let tokens = VaultLoader.meaningfulTokens(from: "İstanbul İçerik Checklist")
    XCTAssertFalse(tokens.isEmpty)
    XCTAssertTrue(tokens.contains("checklist"))
  }

  func testURLNormalizationDistinguishesSearchCaseAndPortsAndMatchesShortTitles() {
    XCTAssertNotEqual(
      VaultLoader.normalizeURLForMatching("https://example.com/?s=rust"),
      VaultLoader.normalizeURLForMatching("https://example.com/?s=swift")
    )
    XCTAssertNotEqual(
      VaultLoader.normalizeURLForMatching("https://youtu.be/AbCdEf"),
      VaultLoader.normalizeURLForMatching("https://youtu.be/abcdef")
    )
    XCTAssertNotEqual(
      VaultLoader.normalizeURLForMatching("http://localhost:3000/docs"),
      VaultLoader.normalizeURLForMatching("http://localhost:8080/docs")
    )
    XCTAssertEqual(
      VaultLoader.normalizeURLForMatching("https://www.example.com/Path/?utm_source=a&fbclid=b#top"),
      VaultLoader.normalizeURLForMatching("http://example.com/Path")
    )

    let shortTitleBookmarks = [
      VaultNote(id: "u1", title: "AI", objectType: "Weblink", externalURL: "https://example.com/guide"),
      VaultNote(id: "u2", title: "Go", objectType: "Weblink", externalURL: "https://www.example.com/guide/"),
    ]
    let pairs = VaultLoader.detectLikelyDuplicates(in: shortTitleBookmarks)
    XCTAssertEqual(pairs.count, 1)
    XCTAssertEqual(pairs.first?.reason, "Same link URL")
  }

  func testDetectLikelyDuplicatesExcludesIgnoredTypesAndCompletedTasks() {
    let notes = [
      VaultNote(id: "p1", title: "Stripe Billing", objectType: "Page", bodyMarkdown: "Billing notes"),
      VaultNote(id: "s1", title: "Stripe Billing", objectType: "Service", bodyMarkdown: "Service object"),
      VaultNote(id: "t1", title: "Stripe Billing", objectType: "Task", taskStatus: "completed"),
    ]
    let pairs = VaultLoader.detectLikelyDuplicates(in: notes)
    XCTAssertTrue(pairs.isEmpty)
  }

  // MARK: - PruningEngine Safety, Heuristics & Sorting

  func testComposeMergeMarkdownCheckedRejectsUnhydratedAndEmptySources() {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let unhydrated = VaultNote(
      id: "unh-1",
      title: "Draft\nHeading",
      objectType: "Page",
      bodyMarkdown: "",
      hasLoadedBody: false
    )

    XCTAssertThrowsError(try PruningEngine.composeMergeMarkdownChecked(source: unhydrated, day: today)) { err in
      XCTAssertEqual(err as? MergeCompositionError, .unhydratedSource("Draft Heading"))
    }

    let empty = VaultNote(
      id: "emp-1",
      title: "Blank",
      objectType: "Page",
      bodyMarkdown: "   ",
      hasLoadedBody: true
    )
    XCTAssertThrowsError(try PruningEngine.composeMergeMarkdownChecked(source: empty, day: today)) { err in
      XCTAssertEqual(err as? MergeCompositionError, .emptySourceContent("Blank"))
    }

    let allowed = try? PruningEngine.composeMergeMarkdownChecked(source: unhydrated, day: today, allowUnhydrated: true)
    XCTAssertEqual(allowed, "### Merged from Draft Heading (2026-12-26)")
  }

  func testDuplicatePartnerExcludedOnceDecidedSkippedOrIgnored() {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let pageA = VaultNote(id: "a", title: "System Architecture", objectType: "Page", bodyMarkdown: "Long enough text for a normal page body that exceeds thirty words easily so it is not classified as a short note when its duplicate partner is removed from the active queue.")
    let pageB = VaultNote(id: "b", title: "System Architecture", objectType: "Page", bodyMarkdown: "Duplicate page text.")
    let service = VaultNote(id: "s", title: "System Architecture", objectType: "Service", bodyMarkdown: "Ignored.")
    let injectedPairs = [
      DuplicatePair(firstId: "a", secondId: "b", firstTitle: pageA.title, secondTitle: pageB.title, similarity: 1.0, reason: "Same title (Page & Page)"),
      DuplicatePair(firstId: "a", secondId: "s", firstTitle: pageA.title, secondTitle: service.title, similarity: 1.0, reason: "Same title (Page & Service)"),
    ]

    let keptDecision = NoteDecision(noteId: "b", noteTitle: pageB.title, noteObjectType: "Page", status: .kept, decidedDay: today)
    let afterKept = PruningEngine.buildQueue(notes: [pageA, pageB, service], duplicates: injectedPairs, decisions: ["b": keptDecision], today: today)
    XCTAssertEqual(afterKept.count, 1)
    XCTAssertNotEqual(afterKept.first?.flag, .duplicate)

    let skippedDecision = NoteDecision(noteId: "b", noteTitle: pageB.title, noteObjectType: "Page", status: .skipped, decidedDay: today)
    let afterSkipped = PruningEngine.buildQueue(notes: [pageA, pageB, service], duplicates: injectedPairs, decisions: ["b": skippedDecision], today: today)
    XCTAssertEqual(afterSkipped.count, 1)
    XCTAssertNotEqual(afterSkipped.first?.flag, .duplicate)

    let counts = PruningEngine.filterCounts(notes: [pageA, pageB, service], duplicates: injectedPairs, decisions: ["b": skippedDecision], today: today)
    XCTAssertEqual(counts[.duplicates], 0)
  }

  func testDailyFlagsBookmarkGatePluralizationAndShortNoteAgeWeighting() {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let oldReviewedDaily = VaultNote(id: "d1", title: "2024-01-01", objectType: "DailyNote", createdDay: today.adding(days: -500), updatedDay: today.adding(days: -500), reviewed: true, wordCount: 40)
    let unreviewedDaily = VaultNote(id: "d2", title: "2024-02-01", objectType: "DailyNote", createdDay: today.adding(days: -400), updatedDay: today.adding(days: -400), reviewed: false, wordCount: 40)
    let recentUnknownDaily = VaultNote(id: "d3", title: "2026-12-20", objectType: "DailyNote", createdDay: today.adding(days: -6), updatedDay: today.adding(days: -6), reviewed: nil, wordCount: 40)
    let freshBookmark = VaultNote(id: "w1", title: "Fresh Link", objectType: "Weblink", createdDay: today, updatedDay: today, externalURL: "https://fresh.example", domain: "fresh.example", wordCount: 5)
    let oldBookmark = VaultNote(id: "w2", title: "Old Link", objectType: "Weblink", createdDay: today.adding(days: -120), updatedDay: today.adding(days: -120), externalURL: "https://old.example", domain: "old.example", wordCount: 5)
    let zeroWordNote = VaultNote(id: "s0", title: "Empty", objectType: "Page", createdDay: today, updatedDay: today, wordCount: 0)
    let oneWordNote = VaultNote(id: "s1", title: "Tiny", objectType: "Page", createdDay: today, updatedDay: today, wordCount: 1)
    let fiveYrUnlinked = VaultNote(id: "o1", title: "Ancient", objectType: "Page", createdDay: today.adding(days: -1825), updatedDay: today.adding(days: -1825), wordCount: 100)

    let queue = PruningEngine.buildQueue(
      notes: [oldReviewedDaily, unreviewedDaily, recentUnknownDaily, freshBookmark, oldBookmark, zeroWordNote, oneWordNote, fiveYrUnlinked],
      duplicates: [],
      decisions: [:],
      today: today
    )
    let byId = Dictionary(uniqueKeysWithValues: queue.map { ($0.id, $0) })

    XCTAssertEqual(byId["d1"]?.flag, .oldDaily)
    XCTAssertEqual(byId["d2"]?.flag, .unreviewedDaily)
    XCTAssertEqual(byId["d3"]?.flag, .review)
    XCTAssertEqual(byId["w1"]?.flag, .review)
    XCTAssertEqual(byId["w2"]?.flag, .oldBookmark)
    XCTAssertTrue(byId["s0"]?.reason.contains("Empty note (0 words)") == true)
    XCTAssertTrue(byId["s1"]?.reason.contains("Only 1 word") == true)
    XCTAssertFalse(byId["s1"]?.reason.contains("words") == true)
    XCTAssertGreaterThan(byId["o1"]!.priorityScore, byId["s0"]!.priorityScore)
  }

  func testQueueCountsMatchAcrossAllFiltersFor45Items() {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    var notes: [VaultNote] = []
    for i in 0..<45 {
      let age = (i % 5) * 200
      let day = today.adding(days: -age)
      let type: String
      switch i % 6 {
      case 0: type = "Weblink"
      case 1: type = "DailyNote"
      case 2: type = "Service" // ignored
      default: type = "Page"
      }
      notes.append(VaultNote(
        id: String(format: "n-%02d", i),
        title: i < 2 ? "Shared Duplicate Title" : "Note \(i)",
        objectType: type,
        bodyMarkdown: i % 4 == 0 ? "Short stub." : String(repeating: "Content word ", count: 25),
        createdDay: day,
        updatedDay: day,
        reviewed: type == "DailyNote" ? (i % 2 == 0) : nil,
        externalURL: type == "Weblink" ? "https://example.com/\(i)" : nil,
        wordCount: i % 4 == 0 ? 2 : 50
      ))
    }
    let duplicates = VaultLoader.detectLikelyDuplicates(in: notes)
    let counts = PruningEngine.filterCounts(notes: notes, duplicates: duplicates, decisions: [:], today: today)

    for filter in QueueFilter.allCases {
      let filtered = PruningEngine.buildQueue(notes: notes, duplicates: duplicates, decisions: [:], filter: filter, today: today)
      XCTAssertEqual(filtered.count, counts[filter], "Mismatch for filter \(filter.rawValue)")
    }
  }

  func testFilterAndSortQueueSupportsAllSortOrdersAndDiacriticSearch() {
    let today = CalendarDay(year: 2026, month: 12, day: 26)!
    let nOld = VaultNote(id: "1", title: "Café Espresso Notes", objectType: "Page", createdDay: today.adding(days: -900), updatedDay: today.adding(days: -900), wordCount: 80)
    let nNew = VaultNote(id: "2", title: "Beta Link", objectType: "Weblink", createdDay: today.adding(days: -10), updatedDay: today.adding(days: -10), externalURL: "https://beta.example", wordCount: 5)
    let nUnknown = VaultNote(id: "3", title: "Alpha Uncached", objectType: "Page", hasLoadedBody: false, createdDay: nil, updatedDay: nil, wordCount: 0)

    let queue = PruningEngine.buildQueue(notes: [nOld, nNew, nUnknown], duplicates: [], decisions: [:], today: today)

    let searched = PruningEngine.filterAndSortQueue(queue, query: "cafe espresso", sort: .priority, today: today)
    XCTAssertEqual(searched.map(\.id), ["1"])

    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .oldest, today: today).map(\.id), ["1", "2", "3"])
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .newest, today: today).map(\.id), ["2", "1", "3"])
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .fewestWords, today: today).map(\.id), ["2", "1", "3"])
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .title, today: today).map(\.id), ["3", "2", "1"])
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .type, today: today).last?.id, "2")
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .flag, today: today).first?.id, "1")
    XCTAssertEqual(PruningEngine.filterAndSortQueue(queue, query: "", sort: .priority, today: today).count, 3)
  }

  // MARK: - MarkdownParser Edge Cases

  func testLeadingHorizontalRuleAndCommentLinesNotStrippedAsYAML() {
    let hrDoc = "---\nOpening paragraph.\n---"
    let parsedHR = MarkdownParser.parse(hrDoc)
    XCTAssertTrue(parsedHR.frontmatter.isEmpty)
    XCTAssertTrue(parsedHR.body.contains("Opening paragraph."))

    let headingDoc = "---\n# Heading\n---"
    let parsedHeading = MarkdownParser.parse(headingDoc)
    XCTAssertTrue(parsedHeading.frontmatter.isEmpty)
    XCTAssertTrue(parsedHeading.body.contains("# Heading"))

    let blankDoc = "---\n\n---"
    let parsedBlank = MarkdownParser.parse(blankDoc)
    XCTAssertTrue(parsedBlank.frontmatter.isEmpty)
    XCTAssertEqual(parsedBlank.body, "---\n\n---")
  }

  func testFrontmatterKeepsBracketedScalarTitleAndQuotedNull() {
    let md = """
    ---
    title: [WIP] Spec [v2]
    description: "null"
    tags: [alpha, beta]
    ---

    Body copy.
    """
    let parsed = MarkdownParser.parse(md)
    XCTAssertEqual(parsed.frontmatter["title"], "[WIP] Spec [v2]")
    XCTAssertEqual(parsed.frontmatter["description"], "null")
    XCTAssertEqual(parsed.tags, ["alpha", "beta"])
  }

  func testCollectionCSVHandlesQuotedSemicolonsAndUTF8BOM() {
    let csv = "\u{FEFF}Name;Reference;Note\r\n\"A; B\";\"Pages/My%20Note.md\";ok\r\n"
    let refs = MarkdownParser.parseCapacitiesCollectionCSV(csv)
    XCTAssertEqual(refs, ["Pages/My Note.md"])
  }

  func testParseBlocksHandlesTildeFourBacktickOrderedAndTabs() {
    let md = """
    ~~~swift
    let x = 1
    ~~~

    ````md
    ```
    nested
    ```
    ````

    1. First item
    \t- Nested bullet
    """
    let blocks = MarkdownParser.parseBlocks(md)
    XCTAssertEqual(blocks.count, 4)
    if case .code(_, let lang, let content) = blocks[0] {
      XCTAssertEqual(lang, "swift")
      XCTAssertEqual(content, "let x = 1")
    } else {
      XCTFail("Expected tilde code block")
    }
    if case .code(_, let lang, let content) = blocks[1] {
      XCTAssertEqual(lang, "md")
      XCTAssertTrue(content.contains("nested"))
    } else {
      XCTFail("Expected 4-backtick code block")
    }
    if case .bullet(_, let text, _) = blocks[2] {
      XCTAssertEqual(text, "1. First item")
    } else {
      XCTFail("Expected ordered list item")
    }
    if case .bullet(_, let text, let indent) = blocks[3] {
      XCTAssertEqual(text, "Nested bullet")
      XCTAssertEqual(indent, 1)
    } else {
      XCTFail("Expected indented tab bullet")
    }
  }

  func testCodeBlocksExcludedFromTagsWikilinksAndExcerpts() {
    let md = """
    ```c
    #include <stdio.h>
    int grid = [[1, 2]];
    ```

    Inline `#ignored` and [[Real Note|Display Name]] plus [[Fallback|]].
    """
    let parsed = MarkdownParser.parse(md)
    XCTAssertFalse(parsed.tags.contains("include"))
    XCTAssertFalse(parsed.tags.contains("ignored"))
    XCTAssertEqual(parsed.wikilinks, ["Real Note", "Fallback"])
    XCTAssertFalse(parsed.excerpt.contains("#include"))
    XCTAssertTrue(parsed.excerpt.contains("Display Name"))
    XCTAssertTrue(parsed.excerpt.contains("Fallback"))
  }
}
