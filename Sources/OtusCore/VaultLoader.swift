import Foundation
import NaturalLanguage

/// Loads optional local Capacities backup folders or `.zip` exports (for fast offline body seeding)
/// and provides on-device duplicate detection and Apple `NaturalLanguage` related-object retrieval.
public enum VaultLoader {
  private struct RawDocument {
    let id: String
    let relativePath: String
    let absoluteURL: URL?
    let folderName: String
    let rawMarkdown: String
    let fileModifiedDay: CalendarDay?
  }

  private static let capacitiesFolderToType: [String: String] = [
    "pages": "Page",
    "dailynotes": "DailyNote",
    "weblinks": "Weblink",
    "tasks": "Task",
    "aichats": "AIChat",
    "meetings": "Meeting",
    "services": "Service",
    "people": "Person",
    "purchases": "Purchase",
    "applications": "Application",
    "queries": "Query",
    "images": "Image",
    "books": "Book",
    "concepts": "Concept",
    "zettels": "Zettel",
    "projects": "Project",
  ]

  public static func loadLocalCapacitiesBackup(url: URL) throws -> VaultLoadResult {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
      throw OtusError.vaultNotFound(url.lastPathComponent)
    }

    if !isDir.boolValue && url.pathExtension.lowercased() == "zip" {
      return try loadCapacitiesZip(url: url)
    }

    guard isDir.boolValue else {
      throw OtusError.vaultNotFound("Select a Capacities backup folder or .zip archive.")
    }

    return try loadBackupFolder(url: url)
  }

  public static func loadCapacitiesZip(url: URL) throws -> VaultLoadResult {
    let entries = try ZipReader.readEntries(from: url) { path in
      let ext = (path as NSString).pathExtension.lowercased()
      return ext == "md" || ext == "csv"
    }

    var rawDocs: [RawDocument] = []
    var collectionMemberships: [String: Set<String>] = [:]

    for entry in entries {
      let ext = (entry.path as NSString).pathExtension.lowercased()
      guard let text = String(data: entry.data, encoding: .utf8)
        ?? String(data: entry.data, encoding: .macOSRoman) else {
        continue
      }

      if ext == "csv" {
        let csvDir = (entry.path as NSString).deletingLastPathComponent
        let collectionName = ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension
        for ref in MarkdownParser.parseCapacitiesCollectionCSV(text) {
          let resolved = normalizeCanonicalId(resolveRelativePath(baseDir: csvDir, target: ref))
          collectionMemberships[resolved, default: []].insert(collectionName)
        }
      } else if ext == "md" {
        let canonical = normalizeCanonicalId(entry.path)
        let folder = topFolderName(of: canonical)
        let modDay = entry.modifiedDate.map { CalendarDay.from(date: $0) }
        rawDocs.append(RawDocument(
          id: canonical,
          relativePath: entry.path,
          absoluteURL: nil,
          folderName: folder,
          rawMarkdown: text,
          fileModifiedDay: modDay
        ))
      }
    }

    let source = VaultSource(
      name: url.deletingPathExtension().lastPathComponent,
      kind: .capacitiesZip,
      rootURL: url,
      noteCount: rawDocs.count,
      hydratedCount: rawDocs.count
    )

    return finalizeBackup(source: source, rawDocs: rawDocs, collectionMemberships: collectionMemberships)
  }

  private static func loadBackupFolder(url: URL) throws -> VaultLoadResult {
    let fm = FileManager.default
    var isDir: ObjCBool = false

    let contentRoot: URL
    let currentNotes = url.appendingPathComponent("Current/Notes")
    let directNotes = url.appendingPathComponent("Notes")

    if fm.fileExists(atPath: currentNotes.path, isDirectory: &isDir), isDir.boolValue {
      contentRoot = currentNotes.resolvingSymlinksInPath()
    } else if fm.fileExists(atPath: directNotes.path, isDirectory: &isDir), isDir.boolValue {
      contentRoot = directNotes.resolvingSymlinksInPath()
    } else if let newestZip = findNewestZip(in: url) {
      return try loadCapacitiesZip(url: newestZip)
    } else {
      contentRoot = url.resolvingSymlinksInPath()
    }

    guard let enumerator = fm.enumerator(
      at: contentRoot,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else {
      throw OtusError.vaultNotFound(contentRoot.lastPathComponent)
    }

    var rawDocs: [RawDocument] = []
    var collectionMemberships: [String: Set<String>] = [:]
    let resolvedRoot = contentRoot.resolvingSymlinksInPath().standardizedFileURL
    let rootPrefix = resolvedRoot.path.hasSuffix("/")
      ? resolvedRoot.path
      : resolvedRoot.path + "/"

    for case let fileURL as URL in enumerator {
      let ext = fileURL.pathExtension.lowercased()
      guard ext == "md" || ext == "csv" else { continue }
      let resolvedFileURL = fileURL.resolvingSymlinksInPath().standardizedFileURL
      let stdPath = resolvedFileURL.path
      let relPath: String
      if stdPath.hasPrefix(rootPrefix) {
        relPath = String(stdPath.dropFirst(rootPrefix.count))
      } else if let prefixRange = stdPath.range(of: rootPrefix, options: [.anchored, .caseInsensitive]) {
        relPath = String(stdPath[prefixRange.upperBound...])
      } else {
        relPath = resolvedFileURL.lastPathComponent
      }

      guard let data = try? Data(contentsOf: resolvedFileURL),
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .macOSRoman) else {
        continue
      }

      if ext == "csv" {
        let csvDir = (relPath as NSString).deletingLastPathComponent
        let collectionName = resolvedFileURL.deletingPathExtension().lastPathComponent
        for ref in MarkdownParser.parseCapacitiesCollectionCSV(text) {
          let resolvedId = normalizeCanonicalId(resolveRelativePath(baseDir: csvDir, target: ref))
          collectionMemberships[resolvedId, default: []].insert(collectionName)
        }
      } else if ext == "md" {
        let canonical = normalizeCanonicalId(relPath)
        let folder = topFolderName(of: canonical)
        let modDay = (try? resolvedFileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          .map { CalendarDay.from(date: $0) }
        rawDocs.append(RawDocument(
          id: canonical,
          relativePath: relPath,
          absoluteURL: resolvedFileURL,
          folderName: folder,
          rawMarkdown: text,
          fileModifiedDay: modDay
        ))
      }
    }

    let source = VaultSource(
      name: "Capacities Backup",
      kind: .capacitiesBackup,
      rootURL: url,
      noteCount: rawDocs.count,
      hydratedCount: rawDocs.count
    )

    return finalizeBackup(source: source, rawDocs: rawDocs, collectionMemberships: collectionMemberships)
  }

  private static func findNewestZip(in dir: URL, maxDepth: Int = 2) -> URL? {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
      at: dir,
      includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return nil }

    var best: (url: URL, date: Date)? = nil
    for case let item as URL in enumerator {
      let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
      if values?.isDirectory == true {
        if enumerator.level >= maxDepth {
          enumerator.skipDescendants()
        }
        continue
      }
      guard item.pathExtension.lowercased() == "zip" else { continue }
      let date = values?.contentModificationDate ?? .distantPast
      if best == nil || date > best!.date { best = (item, date) }
    }
    return best?.url
  }

  private static func finalizeBackup(
    source: VaultSource,
    rawDocs: [RawDocument],
    collectionMemberships: [String: Set<String>]
  ) -> VaultLoadResult {
    var draftNotes: [(note: VaultNote, relLinks: [String], wikilinks: [String])] = []
    var titleToIds: [String: [String]] = [:]
    var knownIds = Set<String>()

    for doc in rawDocs {
      let parsed = MarkdownParser.parse(doc.rawMarkdown)
      let fm = parsed.frontmatter
      let fileStem = ((doc.id as NSString).lastPathComponent as NSString).deletingPathExtension
      let title = (fm["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fileStem

      let objectType = fm["type"].flatMap { $0.isEmpty ? nil : $0 }
        ?? capacitiesFolderToType[doc.folderName.lowercased()]
        ?? (doc.folderName.isEmpty ? "Page" : doc.folderName)

      let createdDay = fm["createdAt"].flatMap(CalendarDay.init(isoString:))
        ?? fm["date"].flatMap(CalendarDay.init(isoString:))
        ?? fm["purchaseDate"].flatMap(CalendarDay.init(isoString:))
        ?? CalendarDay(isoString: fileStem)
        ?? doc.fileModifiedDay

      let updatedDay = fm["lastUpdated"].flatMap(CalendarDay.init(isoString:))
        ?? fm["lastReviewed"].flatMap(CalendarDay.init(isoString:))
        ?? fm["completed"].flatMap(CalendarDay.init(isoString:))
        ?? doc.fileModifiedDay
        ?? createdDay

      let reviewed: Bool? = fm["reviewed"].flatMap {
        switch $0.lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
      }

      let note = VaultNote(
        id: doc.id,
        structureId: nil,
        relativePath: doc.relativePath,
        absoluteURL: doc.absoluteURL,
        title: title,
        objectType: objectType,
        bodyMarkdown: parsed.body,
        hasLoadedBody: true,
        frontmatter: fm,
        tags: parsed.tags,
        collections: [],
        createdDay: createdDay,
        updatedDay: updatedDay,
        reviewed: reviewed,
        taskStatus: fm["status"],
        externalURL: fm["url"] ?? fm["link"],
        domain: fm["domain"],
        descriptionText: fm["description"],
        wordCount: parsed.wordCount,
        excerpt: parsed.excerpt
      )

      knownIds.insert(doc.id)
      titleToIds[title.lowercased(), default: []].append(doc.id)
      titleToIds[fileStem.lowercased(), default: []].append(doc.id)
      draftNotes.append((note, parsed.relativeMarkdownLinks, parsed.wikilinks))
    }

    var outboundMap: [String: Set<String>] = [:]
    var inboundMap: [String: Set<String>] = [:]

    for item in draftNotes {
      let srcId = item.note.id
      let srcDir = (srcId as NSString).deletingLastPathComponent
      for rel in item.relLinks {
        let resolved = normalizeCanonicalId(resolveRelativePath(baseDir: srcDir, target: rel))
        if resolved != srcId, knownIds.contains(resolved) {
          outboundMap[srcId, default: []].insert(resolved)
          inboundMap[resolved, default: []].insert(srcId)
        }
      }
      for wiki in item.wikilinks {
        if let matches = titleToIds[wiki.lowercased()] {
          for targetId in matches where targetId != srcId {
            outboundMap[srcId, default: []].insert(targetId)
            inboundMap[targetId, default: []].insert(srcId)
          }
        }
      }
    }

    var finalNotes: [VaultNote] = []
    var typeCounts: [String: Int] = [:]
    for item in draftNotes {
      let id = item.note.id
      let enriched = item.note.withLinks(
        outbound: Array(outboundMap[id] ?? []).sorted(),
        inbound: Array(inboundMap[id] ?? []).sorted(),
        collections: Array(collectionMemberships[id] ?? []).sorted()
      )
      finalNotes.append(enriched)
      typeCounts[enriched.objectType, default: 0] += 1
    }

    let duplicates = detectLikelyDuplicates(in: finalNotes)
    return VaultLoadResult(source: source, notes: finalNotes, objectTypeCounts: typeCounts, duplicates: duplicates)
  }

  // MARK: - Duplicate Detection & Local NaturalLanguage Similarity

  private static let embeddingLock = NSLock()
  private static var cachedSentenceEmbedding: NLEmbedding? = nil
  private static var didLoadSentenceEmbedding = false

  private static func englishSentenceEmbedding() -> NLEmbedding? {
    embeddingLock.lock()
    defer { embeddingLock.unlock() }
    if !didLoadSentenceEmbedding {
      didLoadSentenceEmbedding = true
      cachedSentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
    }
    return cachedSentenceEmbedding
  }

  public static func detectLikelyDuplicates(in notes: [VaultNote], limit: Int = 100) -> [DuplicatePair] {
    let eligible = notes.filter {
      !$0.isDailyNote
        && !PruningEngine.ignoredTypes.contains($0.objectType)
        && !$0.isCompletedTask
    }
    var pairs: [DuplicatePair] = []
    var seenPairs = Set<String>()

    func appendPair(_ a: VaultNote, _ b: VaultNote, similarity: Double, reason: String) {
      let lo = a.id <= b.id ? a : b
      let hi = a.id <= b.id ? b : a
      let key = "\(lo.id)|\(hi.id)"
      guard seenPairs.insert(key).inserted else { return }
      pairs.append(DuplicatePair(
        firstId: lo.id,
        secondId: hi.id,
        firstTitle: lo.title,
        secondTitle: hi.title,
        similarity: similarity,
        reason: reason
      ))
    }

    // 1. Exact matching bookmark URLs (ignoring scheme, www., trailing slash, fragments, and tracking params)
    // Runs on all eligible notes including short titles (< 3 chars).
    var byNormURL: [String: [VaultNote]] = [:]
    for note in eligible {
      guard let rawURL = note.externalURL,
            let normURL = normalizeURLForMatching(rawURL) else { continue }
      byNormURL[normURL, default: []].append(note)
    }
    for key in byNormURL.keys.sorted() {
      guard let rawGroup = byNormURL[key], rawGroup.count >= 2 else { continue }
      let group = rawGroup.sorted { $0.id < $1.id }
      for i in 0..<group.count {
        for j in (i + 1)..<group.count {
          appendPair(group[i], group[j], similarity: 1.0, reason: "Same link URL")
        }
      }
    }

    // 2. Exact normalized title match (title length >= 3)
    var byNormTitle: [String: [VaultNote]] = [:]
    for note in eligible where note.title.count >= 3 {
      let norm = normalizeForMatching(note.title)
      guard norm.count >= 4 else { continue }
      byNormTitle[norm, default: []].append(note)
    }
    for key in byNormTitle.keys.sorted() {
      guard let rawGroup = byNormTitle[key], rawGroup.count >= 2 else { continue }
      let group = rawGroup.sorted { $0.id < $1.id }
      for i in 0..<group.count {
        for j in (i + 1)..<group.count {
          let a = group[i], b = group[j]
          appendPair(a, b, similarity: 1.0, reason: "Same title (\(a.objectType) & \(b.objectType))")
        }
      }
    }

    // 3. Stemmed title token overlap (catches "tool" vs "tooling", plurals, verb forms)
    var titleTokenSets: [String: Set<String>] = [:]
    var titleInverted: [String: [Int]] = [:]
    for (idx, note) in eligible.enumerated() where note.title.count >= 3 {
      let tokens = stemmedTokens(from: note.title)
      guard tokens.count >= 2 else { continue }
      titleTokenSets[note.id] = tokens
      for tok in tokens { titleInverted[tok, default: []].append(idx) }
    }

    var titleCandidates = Set<Int64>()
    for (_, indices) in titleInverted where indices.count >= 2 && indices.count <= 25 {
      for i in 0..<indices.count {
        for j in (i + 1)..<indices.count {
          let lo = min(indices[i], indices[j]), hi = max(indices[i], indices[j])
          titleCandidates.insert((Int64(lo) << 32) | Int64(hi))
        }
      }
    }

    for encoded in titleCandidates.sorted() {
      let a = eligible[Int(encoded >> 32)]
      let b = eligible[Int(encoded & 0xFFFFFFFF)]
      guard let ta = titleTokenSets[a.id], let tb = titleTokenSets[b.id] else { continue }
      let inter = ta.intersection(tb).count
      let union = ta.union(tb).count
      guard union > 0 else { continue }
      let jaccard = Double(inter) / Double(union)
      if jaccard >= 0.65 && inter >= 2 {
        let capped = min(0.95, jaccard)
        appendPair(
          a,
          b,
          similarity: capped,
          reason: "Similar title (\(Int((capped * 100).rounded()))%)"
        )
      }
    }

    // 4. Cached body text overlap (catches same-idea notes saved under different titles)
    var bodyTokenSets: [String: Set<String>] = [:]
    var bodyEligibleIndices: [Int] = []
    var bodyInverted: [String: [Int]] = [:]
    for (idx, note) in eligible.enumerated() {
      guard note.hasLoadedBody else { continue }
      let text = note.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
      guard text.count >= 80 else { continue }
      let tokens = stemmedTokens(from: String(text.prefix(4000)))
      guard tokens.count >= 12 else { continue }
      bodyTokenSets[note.id] = tokens
      bodyEligibleIndices.append(idx)
      for tok in tokens { bodyInverted[tok, default: []].append(idx) }
    }

    if bodyEligibleIndices.count >= 2 {
      var sharedCounts: [Int64: Int] = [:]
      for (_, indices) in bodyInverted where indices.count >= 2 && indices.count <= 20 {
        for i in 0..<indices.count {
          for j in (i + 1)..<indices.count {
            let lo = min(indices[i], indices[j]), hi = max(indices[i], indices[j])
            let code = (Int64(lo) << 32) | Int64(hi)
            sharedCounts[code, default: 0] += 1
          }
        }
      }

      for encoded in sharedCounts.keys.sorted() {
        guard let rareHits = sharedCounts[encoded], rareHits >= 6 else { continue }
        let a = eligible[Int(encoded >> 32)]
        let b = eligible[Int(encoded & 0xFFFFFFFF)]
        let key = a.id < b.id ? "\(a.id)|\(b.id)" : "\(b.id)|\(a.id)"
        guard !seenPairs.contains(key),
              let ta = bodyTokenSets[a.id],
              let tb = bodyTokenSets[b.id] else { continue }
        let inter = ta.intersection(tb).count
        let union = ta.union(tb).count
        guard union > 0 else { continue }
        let jaccard = Double(inter) / Double(union)
        if jaccard >= 0.45 && inter >= 8 {
          let capped = min(0.92, jaccard)
          appendPair(
            a,
            b,
            similarity: capped,
            reason: "Overlapping text (\(Int((capped * 100).rounded()))%)"
          )
        }
      }
    }

    pairs.sort { lhs, rhs in
      let lScore = (lhs.similarity * 1000.0).rounded()
      let rScore = (rhs.similarity * 1000.0).rounded()
      if lScore != rScore {
        return lScore > rScore
      }
      let titleOrder = lhs.firstTitle.localizedCaseInsensitiveCompare(rhs.firstTitle)
      if titleOrder != .orderedSame {
        return titleOrder == .orderedAscending
      }
      if lhs.firstId != rhs.firstId {
        return lhs.firstId < rhs.firstId
      }
      return lhs.secondId < rhs.secondId
    }
    return Array(pairs.prefix(limit))
  }

  public static func findRelated(
    for target: VaultNote,
    queryBoost: String = "",
    in allNotes: [VaultNote],
    limit: Int = 6
  ) -> [RelatedSuggestion] {
    let directOutbound = Set(target.outboundLinks)
    let directInbound = Set(target.inboundLinks)
    let targetTags = Set(target.tags)
    let targetCollections = Set(target.collections)

    let targetSeedText = [target.title, queryBoost, target.descriptionText ?? "", target.excerpt]
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    let targetTokens = meaningfulTokens(from: targetSeedText)

    let sentenceEmbedding = englishSentenceEmbedding()
    let targetAnchor = [target.title, queryBoost].filter { !$0.isEmpty }.joined(separator: ". ")

    var scored: [RelatedSuggestion] = []

    for candidate in allNotes {
      guard candidate.id != target.id else { continue }
      if candidate.objectType == "Image" { continue }

      var score = 0.0
      var reasons: [String] = []

      if directInbound.contains(candidate.id) {
        score += 3.0
        reasons.append("Links to this object")
      }
      if directOutbound.contains(candidate.id) {
        score += 2.6
        reasons.append("Linked from this object")
      }

      let sharedCols = targetCollections.intersection(candidate.collections)
      if !sharedCols.isEmpty {
        score += 1.4
        reasons.append("Collection: \(sharedCols.sorted().first!)")
      }

      let sharedTags = targetTags.intersection(candidate.tags)
      if !sharedTags.isEmpty {
        score += min(1.5, Double(sharedTags.count) * 0.7)
        reasons.append("#\(sharedTags.sorted().first!)")
      }

      let candTokens = meaningfulTokens(from: "\(candidate.title) \(candidate.excerpt)")
      if !targetTokens.isEmpty && !candTokens.isEmpty {
        let overlap = targetTokens.intersection(candTokens).count
        if overlap >= 2 {
          let denom = sqrt(Double(targetTokens.count * candTokens.count))
          let cosine = denom > 0 ? Double(overlap) / denom : 0
          if cosine >= 0.14 {
            score += cosine * 2.5
            if reasons.isEmpty { reasons.append("Shared vocabulary") }
          }
        }
      }

      if score > 0.15 || (!candidate.isDailyNote && candidate.title.count >= 6),
         let emb = sentenceEmbedding,
         !targetAnchor.isEmpty {
        let distance = emb.distance(between: targetAnchor, and: candidate.title, distanceType: .cosine)
        if distance.isFinite && distance < 0.70 {
          let semScore = (1.0 - distance) * 2.2
          if semScore > 0.72 {
            score += semScore
            if reasons.isEmpty { reasons.append("Semantically related") }
          }
        }
      }

      if score >= 0.85 {
        scored.append(RelatedSuggestion(
          noteId: candidate.id,
          title: candidate.title,
          objectType: candidate.objectType,
          reason: reasons.first ?? "Related",
          score: score
        ))
      }
    }

    scored.sort { $0.score > $1.score }
    return Array(scored.prefix(limit))
  }

  // MARK: - Helpers

  public static func normalizeCanonicalId(_ path: String) -> String {
    var clean = path.replacingOccurrences(of: "\\", with: "/")
    while clean.hasPrefix("./") { clean = String(clean.dropFirst(2)) }
    while clean.hasPrefix("/") { clean = String(clean.dropFirst()) }
    if clean.hasPrefix("Notes/") { clean = String(clean.dropFirst("Notes/".count)) }
    return clean
  }

  public static func resolveRelativePath(baseDir: String, target: String) -> String {
    let normBase = baseDir.replacingOccurrences(of: "\\", with: "/")
    let normTarget = target.replacingOccurrences(of: "\\", with: "/")
    var parts = normBase.split(separator: "/").map(String.init)
    for seg in normTarget.split(separator: "/").map(String.init) {
      if seg == "." || seg.isEmpty { continue }
      if seg == ".." { if !parts.isEmpty { parts.removeLast() } } else { parts.append(seg) }
    }
    return parts.joined(separator: "/")
  }

  private static func topFolderName(of path: String) -> String {
    let parts = path.split(separator: "/")
    return parts.count >= 2 ? String(parts[0]) : ""
  }

  private static func normalizeForMatching(_ text: String) -> String {
    text.lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  private static let trackingQueryParams: Set<String> = [
    "fbclid", "gclid", "igshid", "mc_cid", "mc_eid", "ref", "ref_src", "si",
  ]

  public static func normalizeURLForMatching(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return nil }
    guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
          var host = components.host?.lowercased(), !host.isEmpty else {
      return nil
    }
    if host.hasPrefix("www.") {
      host = String(host.dropFirst(4))
    }

    let defaultPort = (scheme == "http") ? 80 : 443
    let hostWithPort: String
    if let port = components.port, port != defaultPort {
      hostWithPort = "\(host):\(port)"
    } else {
      hostWithPort = host
    }

    // Preserve URL path case per RFC 3986
    var path = components.path
    while path.count > 1 && path.hasSuffix("/") {
      path.removeLast()
    }
    if path == "/" { path = "" }

    components.fragment = nil
    let keptItems = (components.queryItems ?? [])
      .filter { item in
        let name = item.name.lowercased()
        return !name.hasPrefix("utm_") && !trackingQueryParams.contains(name)
      }
      .sorted { $0.name.lowercased() < $1.name.lowercased() }

    if keptItems.isEmpty {
      return "\(hostWithPort)\(path)"
    }
    let query = keptItems
      .map { item in
        let key = item.name.lowercased()
        let val = item.value ?? ""
        return val.isEmpty ? key : "\(key)=\(val)"
      }
      .joined(separator: "&")
    return "\(hostWithPort)\(path)?\(query)"
  }

  private static let stopWords: Set<String> = [
    "the", "and", "for", "with", "that", "this", "from", "your", "have", "about",
    "into", "what", "when", "where", "how", "why", "will", "just", "more", "than",
    "note", "notes", "page", "pages", "http", "https", "www", "com", "org", "html",
    "they", "them", "their", "there", "been", "were", "being", "some", "also",
    "would", "could", "should", "after", "before", "over", "under", "between",
  ]

  public static func meaningfulTokens(from text: String) -> Set<String> {
    let lowered = text.lowercased()
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = lowered
    var result = Set<String>()
    tokenizer.enumerateTokens(in: lowered.startIndex..<lowered.endIndex) { range, _ in
      let token = String(lowered[range])
      if token.count >= 3, !stopWords.contains(token), token.rangeOfCharacter(from: .letters) != nil {
        result.insert(token)
      }
      return true
    }
    return result
  }

  public static func stemmedTokens(from text: String) -> Set<String> {
    Set(meaningfulTokens(from: text).map(stemToken))
  }

  private static let invariantPlurals: Set<String> = [
    "series", "species",
  ]

  private static let iePluralExceptions: Set<String> = [
    "movies", "cookies", "zombies", "brownies", "goalies", "calories", "selfies",
  ]

  private static func stemToken(_ token: String) -> String {
    guard token.count >= 4 else { return token }
    if invariantPlurals.contains(token) { return token }
    if iePluralExceptions.contains(token) { return String(token.dropLast()) }

    if token.hasSuffix("ies"), token.count >= 5 {
      return String(token.dropLast(3)) + "y"
    }
    if token.hasSuffix("ing"), token.count >= 6 {
      return stripDoubledFinalConsonant(String(token.dropLast(3)))
    }
    if token.hasSuffix("ed"), token.count >= 5 {
      return stripDoubledFinalConsonant(String(token.dropLast(2)))
    }
    if token.hasSuffix("es"), token.count >= 5 {
      let base = String(token.dropLast(2))
      if base.hasSuffix("s") || base.hasSuffix("x") || base.hasSuffix("z") || base.hasSuffix("ch") || base.hasSuffix("sh") {
        return base
      }
    }
    if token.hasSuffix("s"), !token.hasSuffix("ss"), !token.hasSuffix("us"), !token.hasSuffix("is"), token.count >= 4 {
      return String(token.dropLast())
    }
    return token
  }

  private static func stripDoubledFinalConsonant(_ stem: String) -> String {
    guard stem.count >= 4,
          let last = stem.last,
          stem.dropLast().last == last,
          !"slzf".contains(last) else {
      return stem
    }
    return String(stem.dropLast())
  }
}
