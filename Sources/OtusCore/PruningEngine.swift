import Foundation

/// Builds a ranked, plain-English queue of notes that are potentially useless, outdated,
/// redundant, or worth folding into another note — plus safe merge text composition.
public enum PruningEngine {
  private static let ignoredTypes: Set<String> = [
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
    var bestDuplicateByNote: [String: DuplicatePair] = [:]
    for pair in duplicates {
      if bestDuplicateByNote[pair.firstId] == nil || pair.similarity > bestDuplicateByNote[pair.firstId]!.similarity {
        bestDuplicateByNote[pair.firstId] = pair
      }
      if bestDuplicateByNote[pair.secondId] == nil || pair.similarity > bestDuplicateByNote[pair.secondId]!.similarity {
        bestDuplicateByNote[pair.secondId] = pair
      }
    }

    var candidates: [QueueCandidate] = []
    for note in notes {
      if decisions[note.id] != nil { continue }
      if skippedIds.contains(note.id) { continue }
      if ignoredTypes.contains(note.objectType) { continue }
      if note.isCompletedTask { continue }

      let candidate = classify(note: note, dupPair: bestDuplicateByNote[note.id], today: today)
      if matches(candidate: candidate, filter: filter, today: today) {
        candidates.append(candidate)
      }
    }

    candidates.sort { lhs, rhs in
      if abs(lhs.priorityScore - rhs.priorityScore) > 0.01 {
        return lhs.priorityScore > rhs.priorityScore
      }
      return lhs.note.title.localizedCaseInsensitiveCompare(rhs.note.title) == .orderedAscending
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

    var dupIds = Set<String>()
    for p in duplicates {
      dupIds.insert(p.firstId)
      dupIds.insert(p.secondId)
    }

    for note in notes {
      if decisions[note.id] != nil { continue }
      if skippedIds.contains(note.id) { continue }
      if ignoredTypes.contains(note.objectType) { continue }
      if note.isCompletedTask { continue }

      let hasDup = dupIds.contains(note.id)
      let age = note.ageDays(on: today)

      if !note.isDailyNote {
        counts[.all, default: 0] += 1
      }
      if hasDup {
        counts[.duplicates, default: 0] += 1
      }
      if !note.isDailyNote && !note.isWeblink && age >= 365 {
        counts[.oldPages, default: 0] += 1
      }
      if note.isWeblink {
        counts[.weblinks, default: 0] += 1
      }
      if note.isShortNote {
        counts[.shortNotes, default: 0] += 1
      }
      if note.isDailyNote && (note.reviewed == false || age >= 365) {
        counts[.dailyNotes, default: 0] += 1
      }
    }

    return counts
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
    let custom = noteToKeep.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawBody = source.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackDesc = (source.descriptionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    var lines: [String] = ["### Merged from \(source.title) (\(day.isoString))"]

    if let url = source.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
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

  public static func formatAge(_ days: Int) -> String {
    if days < 30 { return "\(days)d old" }
    if days < 365 { return "\(max(1, days / 30)) mo old" }
    let years = Double(days) / 365.0
    if years < 1.2 { return "1 yr old" }
    return String(format: "%.1f yrs old", years)
  }

  // MARK: - Classification

  private static func classify(
    note: VaultNote,
    dupPair: DuplicatePair?,
    today: CalendarDay
  ) -> QueueCandidate {
    let age = note.ageDays(on: today)
    let ageBonus = min(15.0, Double(age) / 90.0)

    if let pair = dupPair {
      let partnerId = pair.firstId == note.id ? pair.secondId : pair.firstId
      let partnerTitle = pair.firstId == note.id ? pair.secondTitle : pair.firstTitle
      let pct = Int((pair.similarity * 100).rounded())
      let reason = pct >= 100
        ? "Same title as \"\(partnerTitle)\""
        : "\(pct)% overlap with \"\(partnerTitle)\""
      return QueueCandidate(
        note: note,
        flag: .duplicate,
        reason: reason,
        priorityScore: 100.0 + pair.similarity * 20.0 + ageBonus * 0.2,
        duplicatePartnerId: partnerId,
        duplicatePartnerTitle: partnerTitle,
        overlapPercent: pct
      )
    }

    if note.isShortNote {
      let agePart = age >= 60 ? " · \(formatAge(age))" : ""
      return QueueCandidate(
        note: note,
        flag: .shortNote,
        reason: "Only \(note.wordCount) words\(agePart)",
        priorityScore: 80.0 + ageBonus
      )
    }

    if note.isWeblink {
      let host = note.domain ?? "saved link"
      let agePart = age >= 30 ? " · \(formatAge(age))" : ""
      return QueueCandidate(
        note: note,
        flag: .oldBookmark,
        reason: "\(host)\(agePart)",
        priorityScore: 72.0 + ageBonus
      )
    }

    if note.isDailyNote {
      let agePart = age >= 30 ? " · \(formatAge(age))" : ""
      return QueueCandidate(
        note: note,
        flag: .unreviewedDaily,
        reason: "Unreviewed daily note\(agePart)",
        priorityScore: 50.0 + ageBonus
      )
    }

    if age >= 365 && (!note.hasLoadedBody || note.isUnlinked) {
      let linkPart = note.hasLoadedBody ? " · 0 links" : ""
      return QueueCandidate(
        note: note,
        flag: .oldUnlinked,
        reason: "Untouched \(formatAge(age))\(linkPart)",
        priorityScore: 60.0 + ageBonus
      )
    }

    var parts: [String] = []
    if age >= 30 { parts.append(formatAge(age)) }
    if note.hasLoadedBody { parts.append("\(note.wordCount) words") }
    if note.hasLoadedBody && note.isUnlinked { parts.append("0 links") }
    return QueueCandidate(
      note: note,
      flag: .review,
      reason: parts.isEmpty ? note.objectType : parts.joined(separator: " · "),
      priorityScore: 20.0 + ageBonus
    )
  }

  private static func matches(candidate: QueueCandidate, filter: QueueFilter, today: CalendarDay) -> Bool {
    let note = candidate.note
    let age = note.ageDays(on: today)

    switch filter {
    case .all:
      return !note.isDailyNote
    case .duplicates:
      return candidate.flag == .duplicate
    case .oldPages:
      return !note.isDailyNote && !note.isWeblink && age >= 365
    case .weblinks:
      return note.isWeblink
    case .shortNotes:
      return note.isShortNote
    case .dailyNotes:
      return note.isDailyNote && (note.reviewed == false || age >= 365)
    }
  }
}
