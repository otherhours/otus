import Foundation

public struct NotePreviewLink: Identifiable, Hashable, Sendable {
  public var id: String { "\(label)|\(urlString)" }
  public let label: String
  public let urlString: String

  public init(label: String, urlString: String) {
    self.label = label
    self.urlString = urlString
  }
}

/// Cleaned, human-readable preview extracted from a note body for compact comparison cards.
public struct NotePreviewSummary: Hashable, Sendable {
  public let summaryText: String
  public let hasImageAttachment: Bool
  public let ocrText: String?
  public let links: [NotePreviewLink]
  public let totalLinkCount: Int
  public let metadataTags: [String]

  public init(
    summaryText: String,
    hasImageAttachment: Bool,
    ocrText: String?,
    links: [NotePreviewLink],
    totalLinkCount: Int,
    metadataTags: [String]
  ) {
    self.summaryText = summaryText
    self.hasImageAttachment = hasImageAttachment
    self.ocrText = ocrText
    self.links = links
    self.totalLinkCount = totalLinkCount
    self.metadataTags = metadataTags
  }
}

/// Error thrown when attempting to compose merge Markdown for an unsafe or empty source note.
public enum MergeCompositionError: Error, LocalizedError, Equatable, Sendable {
  case unhydratedSource(String)
  case emptySourceContent(String)

  public var errorDescription: String? {
    switch self {
    case .unhydratedSource(let title):
      return "Cannot merge \"\(title)\" yet because its text has not been loaded from Capacities."
    case .emptySourceContent(let title):
      return "\"\(title)\" has no body text or description to merge."
    }
  }
}

/// Builds a ranked, plain-English queue of notes that are potentially useless, outdated,
/// redundant, or worth folding into another note — plus safe merge text composition.
public enum PruningEngine {
  static let ignoredTypes: Set<String> = [
    "Image", "Images", "MediaImage",
    "File", "PDF", "Audio", "Video",
    "Purchase", "Purchases",
    "Service", "Services",
    "Application", "Applications",
    "Person", "People",
    "Query", "Queries",
    "Tag", "Tags",
  ]

  public static func buildQueue(
    notes: [VaultNote],
    duplicates: [DuplicatePair],
    decisions: [String: NoteDecision],
    skippedIds: Set<String> = [],
    filter: QueueFilter = .all,
    today: CalendarDay = .today()
  ) -> [QueueCandidate] {
    let eligibleNotes = notes.filter { isEligible($0, decisions: decisions, skippedIds: skippedIds) }
    let eligibleIds = Set(eligibleNotes.map(\.id))
    let bestDuplicateByNote = activeBestDuplicates(duplicates: duplicates, eligibleIds: eligibleIds)

    var candidates: [QueueCandidate] = []
    candidates.reserveCapacity(eligibleNotes.count)
    for note in eligibleNotes {
      let candidate = classify(note: note, dupPair: bestDuplicateByNote[note.id], today: today)
      if matches(candidate: candidate, filter: filter, today: today) {
        candidates.append(candidate)
      }
    }

    // Strict weak ordering: quantized score bucket -> case-insensitive title -> exact title -> id
    candidates.sort { lhs, rhs in
      let lBucket = (lhs.priorityScore * 100.0).rounded()
      let rBucket = (rhs.priorityScore * 100.0).rounded()
      if lBucket != rBucket {
        return lBucket > rBucket
      }
      let titleOrder = lhs.note.title.localizedCaseInsensitiveCompare(rhs.note.title)
      if titleOrder != .orderedSame {
        return titleOrder == .orderedAscending
      }
      if lhs.note.title != rhs.note.title {
        return lhs.note.title < rhs.note.title
      }
      return lhs.note.id < rhs.note.id
    }

    return candidates
  }

  public static func filterCounts(
    notes: [VaultNote],
    duplicates: [DuplicatePair],
    decisions: [String: NoteDecision],
    skippedIds: Set<String> = [],
    today: CalendarDay = .today()
  ) -> [QueueFilter: Int] {
    var counts: [QueueFilter: Int] = [:]
    for f in QueueFilter.allCases { counts[f] = 0 }

    let eligibleNotes = notes.filter { isEligible($0, decisions: decisions, skippedIds: skippedIds) }
    let eligibleIds = Set(eligibleNotes.map(\.id))
    let bestDuplicateByNote = activeBestDuplicates(duplicates: duplicates, eligibleIds: eligibleIds)

    for note in eligibleNotes {
      let candidate = classify(note: note, dupPair: bestDuplicateByNote[note.id], today: today)
      for filter in QueueFilter.allCases {
        if matches(candidate: candidate, filter: filter, today: today) {
          counts[filter, default: 0] += 1
        }
      }
    }

    return counts
  }

  /// Filters and sorts an already-built queue deterministically for the Overview/Focus UI.
  /// Search is case- and diacritic-insensitive across title, type, tags, reason, excerpt,
  /// domain, and duplicate partner title. Reads live metadata from `notesById` when provided.
  public static func filterAndSortQueue(
    _ candidates: [QueueCandidate],
    query: String,
    sort: QueueSortOrder,
    notesById: [String: VaultNote] = [:],
    today: CalendarDay = .today()
  ) -> [QueueCandidate] {
    let foldedQuery = query
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    let terms = foldedQuery
      .split(whereSeparator: { $0.isWhitespace })
      .map(String.init)

    var result = terms.isEmpty
      ? candidates
      : candidates.filter { matchesQuery($0, terms: terms, notesById: notesById) }

    result.sort { lhs, rhs in
      let lhsNote = notesById[lhs.note.id] ?? lhs.note
      let rhsNote = notesById[rhs.note.id] ?? rhs.note

      switch sort {
      case .priority:
        let lBucket = (lhs.priorityScore * 100.0).rounded()
        let rBucket = (rhs.priorityScore * 100.0).rounded()
        if lBucket != rBucket { return lBucket > rBucket }

      case .oldest:
        let lAge = lhsNote.knownAgeDays(on: today)
        let rAge = rhsNote.knownAgeDays(on: today)
        if lAge != rAge {
          switch (lAge, rAge) {
          case let (l?, r?): return l > r
          case (_?, nil): return true
          case (nil, _?): return false
          case (nil, nil): break
          }
        }

      case .newest:
        let lAge = lhsNote.knownAgeDays(on: today)
        let rAge = rhsNote.knownAgeDays(on: today)
        if lAge != rAge {
          switch (lAge, rAge) {
          case let (l?, r?): return l < r
          case (_?, nil): return true
          case (nil, _?): return false
          case (nil, nil): break
          }
        }

      case .fewestWords:
        if lhsNote.hasLoadedBody != rhsNote.hasLoadedBody {
          return lhsNote.hasLoadedBody
        }
        if lhsNote.wordCount != rhsNote.wordCount {
          return lhsNote.wordCount < rhsNote.wordCount
        }

      case .title:
        break

      case .flag:
        let lRank = flagSortRank(lhs.flag)
        let rRank = flagSortRank(rhs.flag)
        if lRank != rRank { return lRank < rRank }
        let lBucket = (lhs.priorityScore * 100.0).rounded()
        let rBucket = (rhs.priorityScore * 100.0).rounded()
        if lBucket != rBucket { return lBucket > rBucket }

      case .type:
        let typeOrder = lhsNote.objectType.localizedCaseInsensitiveCompare(rhsNote.objectType)
        if typeOrder != .orderedSame { return typeOrder == .orderedAscending }
        if lhsNote.objectType != rhsNote.objectType { return lhsNote.objectType < rhsNote.objectType }
        let lBucket = (lhs.priorityScore * 100.0).rounded()
        let rBucket = (rhs.priorityScore * 100.0).rounded()
        if lBucket != rBucket { return lBucket > rBucket }
      }

      let titleOrder = lhsNote.title.localizedCaseInsensitiveCompare(rhsNote.title)
      if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
      if lhsNote.title != rhsNote.title { return lhsNote.title < rhsNote.title }
      return lhs.note.id < rhs.note.id
    }

    return result
  }

  private static func matchesQuery(
    _ candidate: QueueCandidate,
    terms: [String],
    notesById: [String: VaultNote]
  ) -> Bool {
    let note = notesById[candidate.note.id] ?? candidate.note
    let partnerTitle = candidate.duplicatePartnerId.flatMap { notesById[$0]?.title }
      ?? candidate.duplicatePartnerTitle
      ?? ""
    let haystack = ([
      note.title,
      note.objectType,
      candidate.reason,
      note.excerpt,
      note.domain ?? "",
      partnerTitle,
    ] + note.tags)
      .joined(separator: "\n")
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    return terms.allSatisfy { haystack.contains($0) }
  }

  private static func flagSortRank(_ flag: QueueFlag) -> Int {
    switch flag {
    case .duplicate: return 0
    case .shortNote: return 1
    case .oldBookmark: return 2
    case .oldUnlinked: return 3
    case .unreviewedDaily: return 4
    case .oldDaily: return 5
    case .review: return 6
    }
  }

  private static func isEligible(
    _ note: VaultNote,
    decisions: [String: NoteDecision],
    skippedIds: Set<String>
  ) -> Bool {
    // Excludes persisted decisions (including `.skipped`) from queue & active duplicate pairs.
    if decisions[note.id] != nil { return false }
    guard !skippedIds.contains(note.id) else { return false }
    guard !ignoredTypes.contains(note.objectType) else { return false }
    guard !note.isCompletedTask else { return false }
    return true
  }

  private static func activeBestDuplicates(
    duplicates: [DuplicatePair],
    eligibleIds: Set<String>
  ) -> [String: DuplicatePair] {
    var bestByNote: [String: DuplicatePair] = [:]

    func shouldReplace(existing: DuplicatePair?, with candidate: DuplicatePair) -> Bool {
      guard let existing else { return true }
      let candScore = (candidate.similarity * 1000.0).rounded()
      let existScore = (existing.similarity * 1000.0).rounded()
      if candScore != existScore {
        return candScore > existScore
      }
      return candidate.id < existing.id
    }

    for pair in duplicates {
      guard eligibleIds.contains(pair.firstId), eligibleIds.contains(pair.secondId) else {
        continue
      }
      if shouldReplace(existing: bestByNote[pair.firstId], with: pair) {
        bestByNote[pair.firstId] = pair
      }
      if shouldReplace(existing: bestByNote[pair.secondId], with: pair) {
        bestByNote[pair.secondId] = pair
      }
    }

    return bestByNote
  }

  /// Suggests target notes when merging `source` into another existing Capacities note.
  public static func suggestedMergeTargets(
    for source: VaultNote,
    duplicatePartnerId: String?,
    in notes: [VaultNote],
    decisions: [String: NoteDecision],
    searchQuery: String = "",
    limit: Int = 10
  ) -> [RelatedSuggestion] {
    let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    let pool = notes.filter { candidate in
      guard candidate.id != source.id else { return false }
      guard !ignoredTypes.contains(candidate.objectType) else { return false }
      if let d = decisions[candidate.id], d.status == .trashed || d.status == .merged {
        return false
      }
      return true
    }

    if !q.isEmpty {
      return pool
        .filter { $0.title.lowercased().contains(q) || $0.objectType.lowercased().contains(q) }
        .sorted { lhs, rhs in
          let lPrefix = lhs.title.lowercased().hasPrefix(q)
          let rPrefix = rhs.title.lowercased().hasPrefix(q)
          if lPrefix != rPrefix { return lPrefix }
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        .prefix(limit)
        .map { RelatedSuggestion(noteId: $0.id, title: $0.title, objectType: $0.objectType, reason: "Search match", score: 1.0) }
    }

    var results: [RelatedSuggestion] = []
    var seen = Set<String>()

    if let partnerId = duplicatePartnerId,
       let partner = pool.first(where: { $0.id == partnerId }) {
      results.append(RelatedSuggestion(
        noteId: partner.id,
        title: partner.title,
        objectType: partner.objectType,
        reason: "Possible duplicate",
        score: 100.0
      ))
      seen.insert(partner.id)
    }

    let related = VaultLoader.findRelated(for: source, in: pool, limit: limit)
    for item in related where !seen.contains(item.noteId) {
      results.append(item)
      seen.insert(item.noteId)
    }

    return Array(results.prefix(limit))
  }

  /// Composes clean Markdown to append to the target note when merging `source` into it.
  public static func composeMergeMarkdown(
    source: VaultNote,
    noteToKeep: String = "",
    day: CalendarDay = .today()
  ) -> String {
    let cleanTitle = sanitizedHeadingTitle(source.title)
    let custom = noteToKeep.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawBody = source.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackDesc = (source.descriptionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    var lines: [String] = ["### Merged from \(cleanTitle) (\(day.isoString))"]

    if let rawURL = source.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
      let url = rawURL
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
      lines.append("")
      lines.append("Source link: \(url)")
    }

    if !custom.isEmpty {
      lines.append("")
      lines.append(custom)
    } else if !rawBody.isEmpty {
      lines.append("")
      lines.append(rawBody)
    } else if !fallbackDesc.isEmpty {
      lines.append("")
      lines.append(fallbackDesc)
    }

    return lines.joined(separator: "\n")
  }

  /// Safe variant of `composeMergeMarkdown` that refuses to compose from unhydrated or
  /// completely empty source notes unless `allowUnhydrated` is explicitly true.
  public static func composeMergeMarkdownChecked(
    source: VaultNote,
    noteToKeep: String = "",
    day: CalendarDay = .today(),
    allowUnhydrated: Bool = false
  ) throws -> String {
    let cleanTitle = sanitizedHeadingTitle(source.title)
    let custom = noteToKeep.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawBody = source.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackDesc = (source.descriptionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let url = source.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    if !source.hasLoadedBody && !allowUnhydrated {
      throw MergeCompositionError.unhydratedSource(cleanTitle)
    }
    if !allowUnhydrated && custom.isEmpty && rawBody.isEmpty && fallbackDesc.isEmpty && url.isEmpty {
      throw MergeCompositionError.emptySourceContent(cleanTitle)
    }

    return composeMergeMarkdown(source: source, noteToKeep: noteToKeep, day: day)
  }

  private static func sanitizedHeadingTitle(_ raw: String) -> String {
    let collapsed = raw
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return collapsed.isEmpty ? "Untitled" : collapsed
  }

  public static func formatAge(_ days: Int) -> String {
    if days < 30 { return "\(days)d old" }
    if days < 365 { return "\(max(1, days / 30)) mo old" }
    let years = Double(days) / 365.0
    if years < 1.2 { return "1 yr old" }
    return String(format: "%.1f yrs old", years)
  }

  /// Returns an honest, human-readable match badge for a duplicate candidate.
  public static func duplicateMatchLabel(duplicateReason: String?, overlapPercent: Int?) -> String {
    if let reason = duplicateReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
      let lower = reason.lowercased()
      if lower.contains("same link url") {
        return "Same link URL"
      }
      if lower.hasPrefix("same title") {
        return "Exact title match"
      }
      if lower.hasPrefix("similar title") {
        if let pct = overlapPercent {
          return "Similar title (\(pct)%)"
        }
        return "Similar title"
      }
      if lower.hasPrefix("overlapping text") {
        if let pct = overlapPercent {
          return "Overlapping text (\(pct)%)"
        }
        return "Overlapping text"
      }
    }
    if let pct = overlapPercent {
      return pct >= 100 ? "Exact title match" : "\(pct)% overlap"
    }
    return "Possible duplicate"
  }

  /// Extracts a clean, scannable preview summary for comparison cards, stripping raw
  /// Capacities image-analysis metadata and separating links/tags from prose.
  public static func summarizePreview(for note: VaultNote) -> NotePreviewSummary {
    let raw = note.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackDesc = (note.descriptionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceText = raw.isEmpty ? fallbackDesc : raw

    let lower = sourceText.lowercased()
    let hasImage = note.objectType.lowercased() == "image"
      || lower.contains("media: !image")
      || lower.contains("!image analysis::")
      || lower.contains("ocr text:")
      || sourceText.range(of: #"!\[[^\]]*\]\([^)]+\)"#, options: .regularExpression) != nil

    // Extract OCR text when Capacities emits inline image-analysis text
    var ocrText: String? = nil
    if let ocrRange = sourceText.range(
      of: #"OCR\s+text:\s*(.+?)(?=\s+Description:|\n|$)"#,
      options: [.regularExpression, .caseInsensitive]
    ) {
      let full = String(sourceText[ocrRange])
      if let colon = full.range(of: ":") {
        let extracted = full[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !extracted.isEmpty {
          ocrText = extracted
        }
      }
    }

    // Extract external links (markdown links first, then bare URLs)
    var seenURLs = Set<String>()
    var links: [NotePreviewLink] = []
    let nsSource = sourceText as NSString

    if let mdLinkRegex = try? NSRegularExpression(pattern: #"(?<!!)\[([^\]]+)\]\((https?://[^)\s]+)\)"#) {
      for match in mdLinkRegex.matches(in: sourceText, range: NSRange(location: 0, length: nsSource.length)) {
        guard match.numberOfRanges > 2 else { continue }
        let rawLabel = nsSource.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr = nsSource.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard seenURLs.insert(urlStr).inserted else { continue }
        let label = rawLabel.isEmpty ? compactURLDisplay(urlStr) : rawLabel
        links.append(NotePreviewLink(label: label, urlString: urlStr))
      }
    }

    if let bareRegex = try? NSRegularExpression(pattern: #"https?://[^\s)>\]]+"#) {
      for match in bareRegex.matches(in: sourceText, range: NSRange(location: 0, length: nsSource.length)) {
        let urlStr = nsSource.substring(with: match.range)
          .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'"))
        guard seenURLs.insert(urlStr).inserted else { continue }
        links.append(NotePreviewLink(label: compactURLDisplay(urlStr), urlString: urlStr))
      }
    }

    // Build clean prose snippet skipping raw media markers, dates, and URL-only lines
    var cleanedParagraphs: [String] = []
    if hasImage, let descRange = sourceText.range(of: #"Description:\s*"#, options: [.regularExpression, .caseInsensitive]) {
      let descBody = String(sourceText[descRange.upperBound...])
        .components(separatedBy: "\n")
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !descBody.isEmpty {
        cleanedParagraphs.append(descBody)
      }
    } else {
      for rawLine in sourceText.components(separatedBy: "\n") {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line == "---" || line == "***" || line.hasPrefix("```") || line.hasPrefix("![") {
          continue
        }
        // Skip Capacities internal metadata lines
        let low = line.lowercased()
        if low.hasPrefix("media: !image") || low.hasPrefix("!image analysis::") {
          continue
        }
        if line.range(of: #"^date/\d{4}-\d{2}-\d{2}$"#, options: [.regularExpression, .caseInsensitive]) != nil {
          continue
        }
        // Strip leading markdown syntax
        line = line
          .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
          .replacingOccurrences(of: #"^[-*•>]\s+"#, with: "", options: .regularExpression)
          .replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)]+)\)"#, with: "$1", options: .regularExpression)
          .replacingOccurrences(of: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#, with: "$1", options: .regularExpression)
          .replacingOccurrences(of: "**", with: "")
          .replacingOccurrences(of: "__", with: "")
          .trimmingCharacters(in: .whitespacesAndNewlines)

        // Skip lines that are just a bare URL or were pure link bullets
        if line.isEmpty || line.hasPrefix("http://") || line.hasPrefix("https://") {
          continue
        }
        if links.contains(where: { $0.label == line }) {
          continue
        }
        // Skip inline OCR-only line since we surface it separately
        if low.hasPrefix("ocr text:") {
          continue
        }
        cleanedParagraphs.append(line)
        if cleanedParagraphs.joined(separator: " ").count >= 240 {
          break
        }
      }
    }

    var summary = cleanedParagraphs.joined(separator: " ")
    if summary.isEmpty && !note.excerpt.isEmpty && !hasImage {
      summary = note.excerpt
    }
    if summary.count > 220 {
      summary = String(summary.prefix(217)).trimmingCharacters(in: .whitespaces) + "…"
    }

    var metaTags: [String] = []
    var seenTags = Set<String>()
    for item in note.collections + note.tags {
      let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !clean.isEmpty, seenTags.insert(clean.lowercased()).inserted else { continue }
      metaTags.append(clean)
      if metaTags.count >= 6 { break }
    }

    return NotePreviewSummary(
      summaryText: summary,
      hasImageAttachment: hasImage,
      ocrText: ocrText,
      links: Array(links.prefix(4)),
      totalLinkCount: links.count,
      metadataTags: metaTags
    )
  }

  private static func compactURLDisplay(_ rawURL: String) -> String {
    guard let url = URL(string: rawURL), let host = url.host else {
      return rawURL
    }
    let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let path = url.path == "/" ? "" : url.path
    let combined = cleanHost + path
    if combined.count <= 42 { return combined }
    return String(combined.prefix(41)) + "…"
  }

  // MARK: - Classification

  private static func classify(
    note: VaultNote,
    dupPair: DuplicatePair?,
    today: CalendarDay
  ) -> QueueCandidate {
    let knownAge = note.knownAgeDays(on: today)
    let ageBonus = knownAge.map { min(15.0, Double($0) / 90.0) } ?? 0.0

    var allFlags: [QueueFlag] = []
    if dupPair != nil {
      allFlags.append(.duplicate)
    }
    if note.isShortNote {
      allFlags.append(.shortNote)
    }
    if note.isWeblink && (knownAge ?? -1) >= 90 {
      allFlags.append(.oldBookmark)
    }
    if !note.isDailyNote && !note.isWeblink && (knownAge ?? -1) >= 365 && (!note.hasLoadedBody || note.isUnlinked) {
      allFlags.append(.oldUnlinked)
    }
    if note.isDailyNote {
      if note.reviewed == false {
        allFlags.append(.unreviewedDaily)
      } else if (knownAge ?? -1) >= 365 {
        allFlags.append(.oldDaily)
      }
    }
    if allFlags.isEmpty {
      allFlags.append(.review)
    }

    if let pair = dupPair {
      let partnerId = pair.firstId == note.id ? pair.secondId : pair.firstId
      let partnerTitle = pair.firstId == note.id ? pair.secondTitle : pair.firstTitle
      let pct = Int((pair.similarity * 100).rounded())
      let lowerReason = pair.reason.lowercased()
      let reason: String
      if lowerReason.contains("same link url") {
        reason = "Same link URL as \"\(partnerTitle)\""
      } else if lowerReason.hasPrefix("same title") {
        reason = "Same title as \"\(partnerTitle)\""
      } else if lowerReason.hasPrefix("similar title") {
        reason = "\(pct)% title overlap with \"\(partnerTitle)\""
      } else if lowerReason.hasPrefix("overlapping text") {
        reason = "\(pct)% text overlap with \"\(partnerTitle)\""
      } else if pct >= 100 {
        reason = "Same title as \"\(partnerTitle)\""
      } else {
        reason = "\(pct)% overlap with \"\(partnerTitle)\""
      }
      return QueueCandidate(
        note: note,
        flag: .duplicate,
        reason: reason,
        priorityScore: 100.0 + pair.similarity * 20.0 + ageBonus * 0.2,
        duplicatePartnerId: partnerId,
        duplicatePartnerTitle: partnerTitle,
        duplicateReason: pair.reason,
        overlapPercent: pct,
        flags: allFlags
      )
    }

    // Score each active non-duplicate flag so primary flag matches the highest-priority reason.
    // Short notes scale steeply with age so brand-new stubs (55) never outrank 5-year-old unlinked pages (75).
    func score(for flag: QueueFlag) -> Double {
      switch flag {
      case .duplicate: return 100.0
      case .oldBookmark: return 62.0 + ageBonus
      case .oldUnlinked: return 60.0 + ageBonus
      case .shortNote: return 55.0 + ageBonus * 2.0
      case .unreviewedDaily: return 50.0 + ageBonus
      case .oldDaily: return 42.0 + ageBonus
      case .review: return 20.0 + ageBonus
      }
    }

    let orderedFlags = allFlags.sorted { score(for: $0) > score(for: $1) }
    let primaryFlag = orderedFlags.first ?? .review
    let primaryScore = score(for: primaryFlag)
    let reason = reasonText(for: primaryFlag, note: note, knownAge: knownAge)

    return QueueCandidate(
      note: note,
      flag: primaryFlag,
      reason: reason,
      priorityScore: primaryScore,
      flags: orderedFlags
    )
  }

  private static func reasonText(for flag: QueueFlag, note: VaultNote, knownAge: Int?) -> String {
    switch flag {
    case .duplicate:
      return "Possible duplicate"
    case .shortNote:
      let base: String
      if note.wordCount <= 0 {
        base = "Empty note (0 words)"
      } else if note.wordCount == 1 {
        base = "Only 1 word"
      } else {
        base = "Only \(note.wordCount) words"
      }
      if let age = knownAge, age >= 60 {
        return "\(base) · \(formatAge(age))"
      }
      return base
    case .oldBookmark:
      let host = note.domain ?? "saved link"
      if let age = knownAge, age >= 30 {
        return "\(host) · \(formatAge(age))"
      }
      return host
    case .oldUnlinked:
      let agePart = knownAge.map(formatAge) ?? "old"
      let linkPart = (note.hasLoadedBody && note.hasLoadedLinks) ? " · 0 links" : ""
      return "Untouched \(agePart)\(linkPart)"
    case .unreviewedDaily:
      if let age = knownAge, age >= 30 {
        return "Unreviewed daily note · \(formatAge(age))"
      }
      return "Unreviewed daily note"
    case .oldDaily:
      if let age = knownAge {
        return "Old daily note · \(formatAge(age))"
      }
      return "Old daily note"
    case .review:
      var parts: [String] = []
      if note.isWeblink {
        parts.append(note.domain ?? "saved link")
      }
      if let age = knownAge, age >= 30 {
        parts.append(formatAge(age))
      }
      if note.hasLoadedBody {
        parts.append(note.wordCount == 1 ? "1 word" : "\(note.wordCount) words")
      }
      if note.hasLoadedBody && note.hasLoadedLinks && note.isUnlinked {
        parts.append("0 links")
      }
      return parts.isEmpty ? note.objectType : parts.joined(separator: " · ")
    }
  }

  private static func matches(candidate: QueueCandidate, filter: QueueFilter, today: CalendarDay) -> Bool {
    let note = candidate.note
    let knownAge = note.knownAgeDays(on: today)

    switch filter {
    case .all:
      return true
    case .duplicates:
      return candidate.flags.contains(.duplicate)
    case .oldPages:
      return !note.isDailyNote && !note.isWeblink && (knownAge ?? -1) >= 365
    case .weblinks:
      return note.isWeblink
    case .shortNotes:
      return note.isShortNote
    case .dailyNotes:
      return note.isDailyNote
    }
  }
}
