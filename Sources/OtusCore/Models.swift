import Foundation

// MARK: - Timezone-Independent Calendar Day (YYYY-MM-DD)

public struct CalendarDay: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int

  public init?(year: Int, month: Int, day: Int) {
    guard year >= 1900, year <= 9999, month >= 1, month <= 12, day >= 1, day <= 31 else {
      return nil
    }
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone(secondsFromGMT: 0)
    comps.year = year
    comps.month = month
    comps.day = day
    guard let date = comps.date else { return nil }
    let verified = comps.calendar!.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: date)
    guard verified.year == year, verified.month == month, verified.day == day else { return nil }
    self.year = year
    self.month = month
    self.day = day
  }

  private static let isoDayRegex = try? NSRegularExpression(
    pattern: #"^(\d{4})-(\d{2})-(\d{2})(?:[T ](?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?)?$"#
  )

  public init?(isoString: String) {
    let trimmed = isoString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 10, let regex = Self.isoDayRegex else { return nil }
    let ns = trimmed as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    guard let match = regex.firstMatch(in: trimmed, range: fullRange),
          match.numberOfRanges >= 4,
          let y = Int(ns.substring(with: match.range(at: 1))),
          let m = Int(ns.substring(with: match.range(at: 2))),
          let d = Int(ns.substring(with: match.range(at: 3))) else {
      return nil
    }
    self.init(year: y, month: m, day: d)
  }

  public static func today(calendar: Calendar = .current) -> CalendarDay {
    let comps = calendar.dateComponents([.year, .month, .day], from: Date())
    return CalendarDay(
      year: comps.year ?? 2026,
      month: comps.month ?? 1,
      day: comps.day ?? 1
    )!
  }

  public static func from(date: Date, calendar: Calendar = .current) -> CalendarDay {
    let comps = calendar.dateComponents([.year, .month, .day], from: date)
    return CalendarDay(
      year: comps.year ?? 2026,
      month: comps.month ?? 1,
      day: comps.day ?? 1
    )!
  }

  public var isoString: String {
    String(format: "%04d-%02d-%02d", year, month, day)
  }

  public var utcMidnightISO: String {
    "\(isoString)T00:00:00.000Z"
  }

  public var description: String { isoString }

  public var utcDate: Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone(secondsFromGMT: 0)
    comps.year = year
    comps.month = month
    comps.day = day
    return comps.date ?? Date(timeIntervalSince1970: 0)
  }

  public func adding(days: Int) -> CalendarDay {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let shifted = cal.date(byAdding: .day, value: days, to: utcDate) ?? utcDate
    let comps = cal.dateComponents([.year, .month, .day], from: shifted)
    return CalendarDay(
      year: comps.year ?? year,
      month: comps.month ?? month,
      day: comps.day ?? day
    )!
  }

  public func days(since earlier: CalendarDay) -> Int {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    return cal.dateComponents([.day], from: earlier.utcDate, to: utcDate).day ?? 0
  }

  public var displayShort: String {
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let m = (month >= 1 && month <= 12) ? months[month - 1] : "\(month)"
    return "\(m) \(day), \(year)"
  }

  public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
    if lhs.year != rhs.year { return lhs.year < rhs.year }
    if lhs.month != rhs.month { return lhs.month < rhs.month }
    return lhs.day < rhs.day
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    guard let parsed = CalendarDay(isoString: raw) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid CalendarDay: \(raw)")
    }
    self = parsed
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(isoString)
  }
}

// MARK: - Vault & Note Models (Capacities API + Local SQLite Mirror)

public enum VaultKind: String, Codable, CaseIterable, Sendable {
  case capacitiesAPI
  case capacitiesBackup
  case capacitiesZip
  case sample

  public var displayName: String {
    switch self {
    case .capacitiesAPI: return "Capacities Space"
    case .capacitiesBackup: return "Capacities Backup"
    case .capacitiesZip: return "Capacities ZIP"
    case .sample: return "Sample Notes"
    }
  }

  public var isLiveAPI: Bool { self == .capacitiesAPI }
}

public struct VaultSource: Equatable, Sendable {
  public let name: String
  public let kind: VaultKind
  public let spaceId: String?
  public let rootURL: URL?
  public let loadedAt: Date
  public let noteCount: Int
  public let hydratedCount: Int
  public let lastSyncISO: String?

  public init(
    name: String,
    kind: VaultKind,
    spaceId: String? = nil,
    rootURL: URL? = nil,
    loadedAt: Date = Date(),
    noteCount: Int = 0,
    hydratedCount: Int = 0,
    lastSyncISO: String? = nil
  ) {
    self.name = name
    self.kind = kind
    self.spaceId = spaceId
    self.rootURL = rootURL
    self.loadedAt = loadedAt
    self.noteCount = noteCount
    self.hydratedCount = hydratedCount
    self.lastSyncISO = lastSyncISO
  }
}

public struct VaultNote: Identifiable, Hashable, Sendable {
  /// Live Capacities object UUID (when synced from API) or canonical path (sample/backup).
  public let id: String
  public let structureId: String?
  public let relativePath: String
  public let absoluteURL: URL?
  public let title: String
  public let objectType: String
  public let bodyMarkdown: String
  public let hasLoadedBody: Bool
  public var hasLoadedLinks: Bool
  public let frontmatter: [String: String]
  public let tags: [String]
  public let collections: [String]
  public let createdDay: CalendarDay?
  public let updatedDay: CalendarDay?
  public let lastUpdatedISO: String?
  public let reviewed: Bool?
  public let taskStatus: String?
  public let externalURL: String?
  public let domain: String?
  public let descriptionText: String?
  public let outboundLinks: [String]
  public let inboundLinks: [String]
  public let wordCount: Int
  public let excerpt: String

  public init(
    id: String,
    structureId: String? = nil,
    relativePath: String = "",
    absoluteURL: URL? = nil,
    title: String,
    objectType: String,
    bodyMarkdown: String = "",
    hasLoadedBody: Bool = true,
    frontmatter: [String: String] = [:],
    tags: [String] = [],
    collections: [String] = [],
    createdDay: CalendarDay? = nil,
    updatedDay: CalendarDay? = nil,
    lastUpdatedISO: String? = nil,
    reviewed: Bool? = nil,
    taskStatus: String? = nil,
    externalURL: String? = nil,
    domain: String? = nil,
    descriptionText: String? = nil,
    outboundLinks: [String] = [],
    inboundLinks: [String] = [],
    wordCount: Int = 0,
    excerpt: String = "",
    hasLoadedLinks: Bool = true
  ) {
    self.id = id
    self.structureId = structureId
    self.relativePath = relativePath
    self.absoluteURL = absoluteURL
    self.title = title
    self.objectType = objectType
    self.bodyMarkdown = bodyMarkdown
    self.hasLoadedBody = hasLoadedBody
    self.hasLoadedLinks = hasLoadedLinks
    self.frontmatter = frontmatter
    self.tags = tags
    self.collections = collections
    self.createdDay = createdDay
    self.updatedDay = updatedDay
    self.lastUpdatedISO = lastUpdatedISO
    self.reviewed = reviewed
    self.taskStatus = taskStatus
    self.externalURL = externalURL
    self.domain = domain
    self.descriptionText = descriptionText
    self.outboundLinks = outboundLinks
    self.inboundLinks = inboundLinks
    self.wordCount = wordCount
    self.excerpt = excerpt
  }

  /// Native `capacities://{spaceId}/{objectId}` deep link for opening directly in Capacities.app.
  public func capacitiesDeepLink(spaceId: String?) -> URL? {
    guard let spaceId, !spaceId.isEmpty, UUID(uuidString: id) != nil else { return nil }
    return URL(string: "capacities://\(spaceId)/\(id)")
  }

  public var isUnlinked: Bool {
    hasLoadedBody && hasLoadedLinks && inboundLinks.isEmpty && outboundLinks.isEmpty
  }

  public var isShortNote: Bool {
    hasLoadedBody && !isWeblink && !isDailyNote && wordCount < 30
  }

  static func classifyWeblink(objectType: String, structureId: String?, externalURL: String?) -> Bool {
    let lower = objectType.lowercased()
    if lower.contains("weblink") || lower.contains("bookmark") || lower == "url" || structureId == "MediaWebResource" {
      return true
    }
    let nonBookmarkTypes: Set<String> = [
      "page", "book", "meeting", "task", "dailynote", "daily note",
      "person", "project", "image", "pdf", "video", "audio", "tweet",
      "aichat", "ai chat", "query", "zettel", "note",
    ]
    let nonBookmarkStructures: Set<String> = [
      "RootPage", "RootTask", "RootDailyNote", "RootAIChat",
      "RootQuery", "MediaImage", "MediaPDF", "MediaVideo", "MediaAudio",
    ]
    if nonBookmarkTypes.contains(lower) || (structureId.map(nonBookmarkStructures.contains) ?? false) {
      return false
    }
    let trimmedURL = externalURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return !trimmedURL.isEmpty
  }

  static func classifyDailyNote(objectType: String, structureId: String?) -> Bool {
    objectType.lowercased().contains("daily") || structureId == "RootDailyNote"
  }

  public var isWeblink: Bool {
    Self.classifyWeblink(objectType: objectType, structureId: structureId, externalURL: externalURL)
  }

  public var isDailyNote: Bool {
    Self.classifyDailyNote(objectType: objectType, structureId: structureId)
  }

  public var isUnreviewedDaily: Bool {
    isDailyNote && reviewed == false
  }

  public var isCompletedTask: Bool {
    guard objectType.lowercased() == "task" || structureId == "RootTask" else { return false }
    let s = (taskStatus ?? "").lowercased()
    return s == "done" || s == "completed" || s == "archived"
  }

  public var lastTouchedDay: CalendarDay? {
    updatedDay ?? createdDay
  }

  public func knownAgeDays(on today: CalendarDay = .today()) -> Int? {
    guard let day = lastTouchedDay else { return nil }
    return max(0, today.days(since: day))
  }

  public func ageDays(on today: CalendarDay) -> Int {
    knownAgeDays(on: today) ?? 0
  }

  public func withLinks(outbound: [String], inbound: [String], collections: [String]) -> VaultNote {
    VaultNote(
      id: id,
      structureId: structureId,
      relativePath: relativePath,
      absoluteURL: absoluteURL,
      title: title,
      objectType: objectType,
      bodyMarkdown: bodyMarkdown,
      hasLoadedBody: hasLoadedBody,
      frontmatter: frontmatter,
      tags: tags,
      collections: collections,
      createdDay: createdDay,
      updatedDay: updatedDay,
      lastUpdatedISO: lastUpdatedISO,
      reviewed: reviewed,
      taskStatus: taskStatus,
      externalURL: externalURL,
      domain: domain,
      descriptionText: descriptionText,
      outboundLinks: outbound,
      inboundLinks: inbound,
      wordCount: wordCount,
      excerpt: excerpt,
      hasLoadedLinks: true
    )
  }
}

public struct NoteSummary: Identifiable, Hashable, Sendable {
  public let id: String
  public let objectType: String
  public let title: String
  public let createdDay: CalendarDay?
  public let updatedDay: CalendarDay?
  public let externalURL: String?
  public let domain: String?
  public let reviewed: Bool?
  public let taskStatus: String?
  public let hasLoadedBody: Bool
  public let hasLoadedLinks: Bool
  public let wordCount: Int
  public let excerpt: String
  public let inboundLinkCount: Int
  public let outboundLinkCount: Int
  public let tags: [String]
  public let collections: [String]
  public let structureId: String?

  public init(
    id: String,
    objectType: String,
    title: String,
    createdDay: CalendarDay? = nil,
    updatedDay: CalendarDay? = nil,
    externalURL: String? = nil,
    domain: String? = nil,
    reviewed: Bool? = nil,
    taskStatus: String? = nil,
    hasLoadedBody: Bool = false,
    hasLoadedLinks: Bool = false,
    wordCount: Int = 0,
    excerpt: String = "",
    inboundLinkCount: Int = 0,
    outboundLinkCount: Int = 0,
    tags: [String] = [],
    collections: [String] = [],
    structureId: String? = nil
  ) {
    self.id = id
    self.objectType = objectType
    self.title = title
    self.createdDay = createdDay
    self.updatedDay = updatedDay
    self.externalURL = externalURL
    self.domain = domain
    self.reviewed = reviewed
    self.taskStatus = taskStatus
    self.hasLoadedBody = hasLoadedBody
    self.hasLoadedLinks = hasLoadedLinks
    self.wordCount = wordCount
    self.excerpt = excerpt
    self.inboundLinkCount = inboundLinkCount
    self.outboundLinkCount = outboundLinkCount
    self.tags = tags
    self.collections = collections
    self.structureId = structureId
  }

  public var isDailyNote: Bool {
    VaultNote.classifyDailyNote(objectType: objectType, structureId: structureId)
  }

  public var isWeblink: Bool {
    VaultNote.classifyWeblink(objectType: objectType, structureId: structureId, externalURL: externalURL)
  }

  public var isUnlinked: Bool {
    hasLoadedBody && hasLoadedLinks && inboundLinkCount == 0 && outboundLinkCount == 0
  }

  public var lastTouchedDay: CalendarDay? {
    updatedDay ?? createdDay
  }

  public func knownAgeDays(on today: CalendarDay = .today()) -> Int? {
    guard let day = lastTouchedDay else { return nil }
    return max(0, today.days(since: day))
  }
}

// MARK: - Pruning Queue, Decisions & Pending Sync Actions

public enum QueueFilter: String, CaseIterable, Identifiable, Sendable {
  case all
  case duplicates
  case oldPages
  case weblinks
  case shortNotes
  case dailyNotes

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .all: return "All"
    case .duplicates: return "Duplicates"
    case .oldPages: return "Old Pages"
    case .weblinks: return "Weblinks"
    case .shortNotes: return "Short Notes"
    case .dailyNotes: return "Daily Notes"
    }
  }
}

public enum QueueFlag: String, Codable, Sendable {
  case duplicate
  case shortNote
  case oldBookmark
  case oldUnlinked
  case unreviewedDaily
  case oldDaily
  case review

  public var label: String {
    switch self {
    case .duplicate: return "Possible duplicate"
    case .shortNote: return "Short note"
    case .oldBookmark: return "Old bookmark"
    case .oldUnlinked: return "Old & unlinked"
    case .unreviewedDaily: return "Unreviewed daily note"
    case .oldDaily: return "Old daily note"
    case .review: return "Worth checking"
    }
  }
}

public struct QueueCandidate: Identifiable, Hashable, Sendable {
  public var id: String { note.id }
  public let note: VaultNote
  public let flag: QueueFlag
  public let flags: [QueueFlag]
  public let reason: String
  public let priorityScore: Double
  public let duplicatePartnerId: String?
  public let duplicatePartnerTitle: String?
  public let duplicateReason: String?
  public let overlapPercent: Int?

  public init(
    note: VaultNote,
    flag: QueueFlag,
    reason: String,
    priorityScore: Double,
    duplicatePartnerId: String? = nil,
    duplicatePartnerTitle: String? = nil,
    duplicateReason: String? = nil,
    overlapPercent: Int? = nil,
    flags: [QueueFlag]? = nil
  ) {
    self.note = note
    self.flag = flag
    self.flags = flags ?? [flag]
    self.reason = reason
    self.priorityScore = priorityScore
    self.duplicatePartnerId = duplicatePartnerId
    self.duplicatePartnerTitle = duplicatePartnerTitle
    self.duplicateReason = duplicateReason
    self.overlapPercent = overlapPercent
  }
}

public enum QueueViewMode: String, CaseIterable, Identifiable, Sendable {
  case overview
  case focus

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .overview: return "Overview"
    case .focus: return "Focus"
    }
  }
}

public enum QueueSortOrder: String, CaseIterable, Identifiable, Sendable {
  case priority
  case oldest
  case newest
  case fewestWords
  case title
  case flag
  case type

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .priority: return "Priority"
    case .oldest: return "Oldest first"
    case .newest: return "Newest first"
    case .fewestWords: return "Fewest words"
    case .title: return "Title"
    case .flag: return "Flag"
    case .type: return "Type"
    }
  }
}

public enum NoteDecisionStatus: String, Codable, CaseIterable, Identifiable, Sendable {
  case kept
  case rework
  case skipped
  case merged
  case trashed

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .kept: return "Kept"
    case .rework: return "Needs Rework"
    case .skipped: return "Skipped"
    case .merged: return "Merged"
    case .trashed: return "Trashed"
    }
  }
}

public struct NoteDecision: Identifiable, Equatable, Hashable, Codable, Sendable {
  public var id: String { noteId }
  public let noteId: String
  public let noteTitle: String
  public let noteObjectType: String
  public var status: NoteDecisionStatus
  public var detail: String
  public var targetNoteId: String?
  public let decidedDay: CalendarDay
  public var spaceId: String?
  public var updatedAtISO: String?

  public init(
    noteId: String,
    noteTitle: String,
    noteObjectType: String,
    status: NoteDecisionStatus,
    detail: String = "",
    targetNoteId: String? = nil,
    decidedDay: CalendarDay,
    spaceId: String? = nil,
    updatedAtISO: String? = nil
  ) {
    self.noteId = noteId
    self.noteTitle = noteTitle
    self.noteObjectType = noteObjectType
    self.status = status
    self.detail = detail
    self.targetNoteId = targetNoteId
    self.decidedDay = decidedDay
    self.spaceId = spaceId
    self.updatedAtISO = updatedAtISO
  }
}

public enum PendingActionKind: String, Codable, CaseIterable, Sendable {
  case mergeAppend = "merge_append"
  case appendSection = "append_section"
  case createHub = "create_hub"
  case trash = "trash"

  public var label: String {
    switch self {
    case .mergeAppend: return "Merge into note"
    case .appendSection: return "Append section"
    case .createHub: return "Create hub page"
    case .trash: return "Move to Trash"
    }
  }
}

public enum PendingActionStatus: String, Codable, CaseIterable, Sendable {
  case pending
  case synced
}

public struct PendingAction: Identifiable, Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let kind: PendingActionKind
  /// Shared ID linking a `mergeAppend` action and its paired `trash` action so sync applies append FIRST.
  public let pairGroupId: String?
  public let sourceNoteId: String
  public let sourceTitle: String
  public let sourceObjectType: String
  public let targetNoteId: String?
  public let targetTitle: String?
  public let targetObjectType: String?
  public var appendMarkdown: String
  public let createdDay: CalendarDay
  public var status: PendingActionStatus
  public var syncedDay: CalendarDay?
  public var lastError: String?
  public let targetStructureId: String?
  public var spaceId: String?

  public init(
    id: String = UUID().uuidString,
    kind: PendingActionKind,
    pairGroupId: String? = nil,
    sourceNoteId: String,
    sourceTitle: String,
    sourceObjectType: String,
    targetNoteId: String? = nil,
    targetTitle: String? = nil,
    targetObjectType: String? = nil,
    appendMarkdown: String = "",
    createdDay: CalendarDay,
    status: PendingActionStatus = .pending,
    syncedDay: CalendarDay? = nil,
    lastError: String? = nil,
    targetStructureId: String? = nil,
    spaceId: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.pairGroupId = pairGroupId
    self.sourceNoteId = sourceNoteId
    self.sourceTitle = sourceTitle
    self.sourceObjectType = sourceObjectType
    self.targetNoteId = targetNoteId
    self.targetTitle = targetTitle
    self.targetObjectType = targetObjectType
    self.appendMarkdown = appendMarkdown
    self.createdDay = createdDay
    self.status = status
    self.syncedDay = syncedDay
    self.lastError = lastError
    self.targetStructureId = targetStructureId
    self.spaceId = spaceId
  }
}

public struct PendingActionGroup: Identifiable, Equatable, Sendable {
  public var id: String
  public let kind: PendingActionKind
  public let isMerge: Bool
  public let sourceNoteId: String
  public let sourceTitle: String
  public let sourceObjectType: String
  public let targetNoteId: String?
  public let targetTitle: String?
  public let targetObjectType: String?
  public let targetStructureId: String?
  public let appendMarkdown: String
  public let createdDay: CalendarDay
  public let syncedDay: CalendarDay?
  public let isSynced: Bool
  public let lastError: String?
  public let actions: [PendingAction]
  public let appendSynced: Bool

  public init(
    id: String,
    kind: PendingActionKind,
    isMerge: Bool,
    sourceNoteId: String,
    sourceTitle: String,
    sourceObjectType: String,
    targetNoteId: String? = nil,
    targetTitle: String? = nil,
    targetObjectType: String? = nil,
    targetStructureId: String? = nil,
    appendMarkdown: String = "",
    createdDay: CalendarDay,
    syncedDay: CalendarDay? = nil,
    isSynced: Bool,
    lastError: String? = nil,
    actions: [PendingAction],
    appendSynced: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.isMerge = isMerge
    self.sourceNoteId = sourceNoteId
    self.sourceTitle = sourceTitle
    self.sourceObjectType = sourceObjectType
    self.targetNoteId = targetNoteId
    self.targetTitle = targetTitle
    self.targetObjectType = targetObjectType
    self.targetStructureId = targetStructureId
    self.appendMarkdown = appendMarkdown
    self.createdDay = createdDay
    self.syncedDay = syncedDay
    self.isSynced = isSynced
    self.lastError = lastError
    self.actions = actions
    self.appendSynced = appendSynced
  }
}

// MARK: - Proposals & Mirror Export Models

public enum ProposalKind: String, Codable, CaseIterable, Sendable {
  case appendSection = "append_section"
  case mergeAppend = "merge_append"
  case createHub = "create_hub"
  case rework = "rework"

  public var label: String {
    switch self {
    case .appendSection: return "Append section"
    case .mergeAppend: return "Merge notes"
    case .createHub: return "Create hub page"
    case .rework: return "Needs rework"
    }
  }
}

public enum ProposalStatus: String, Codable, CaseIterable, Sendable {
  case pending
  case approved
  case skipped
  case rejected

  public var label: String {
    switch self {
    case .pending: return "Pending"
    case .approved: return "Approved"
    case .skipped: return "Skipped"
    case .rejected: return "Rejected"
    }
  }
}

public struct ProposalEvidence: Codable, Hashable, Sendable {
  public let noteId: String
  public let quote: String

  public init(noteId: String, quote: String) {
    self.noteId = noteId
    self.quote = quote
  }
}

public struct ProposalRecord: Identifiable, Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let batchId: String
  public let kind: ProposalKind
  public let title: String
  public let rationale: String
  public let sourceNoteId: String?
  public let sourceNoteTitle: String?
  public let targetNoteId: String?
  public let targetNoteTitle: String?
  public let targetStructureId: String?
  public let targetObjectType: String?
  public let markdown: String
  public let includeTrash: Bool
  public let baseLastUpdatedISO: String?
  public let evidence: [ProposalEvidence]
  public let warnings: [String]
  public let validationError: String?
  public var status: ProposalStatus
  public let createdDay: CalendarDay
  public var reviewedDay: CalendarDay?
  public let sourceFileName: String?

  public init(
    id: String = UUID().uuidString,
    batchId: String = UUID().uuidString,
    kind: ProposalKind,
    title: String,
    rationale: String = "",
    sourceNoteId: String? = nil,
    sourceNoteTitle: String? = nil,
    targetNoteId: String? = nil,
    targetNoteTitle: String? = nil,
    targetStructureId: String? = nil,
    targetObjectType: String? = nil,
    markdown: String = "",
    includeTrash: Bool = false,
    baseLastUpdatedISO: String? = nil,
    evidence: [ProposalEvidence] = [],
    warnings: [String] = [],
    validationError: String? = nil,
    status: ProposalStatus = .pending,
    createdDay: CalendarDay = .today(),
    reviewedDay: CalendarDay? = nil,
    sourceFileName: String? = nil
  ) {
    self.id = id
    self.batchId = batchId
    self.kind = kind
    self.title = title
    self.rationale = rationale
    self.sourceNoteId = sourceNoteId
    self.sourceNoteTitle = sourceNoteTitle
    self.targetNoteId = targetNoteId
    self.targetNoteTitle = targetNoteTitle
    self.targetStructureId = targetStructureId
    self.targetObjectType = targetObjectType
    self.markdown = markdown
    self.includeTrash = includeTrash
    self.baseLastUpdatedISO = baseLastUpdatedISO
    self.evidence = evidence
    self.warnings = warnings
    self.validationError = validationError
    self.status = status
    self.createdDay = createdDay
    self.reviewedDay = reviewedDay
    self.sourceFileName = sourceFileName
  }
}

public struct MirrorExportOptions: Equatable, Sendable {
  public var includeDailyNotes: Bool
  public var includeWeblinkBodies: Bool
  public var excludeUnhydrated: Bool
  public var excludedTags: Set<String>

  public init(
    includeDailyNotes: Bool = false,
    includeWeblinkBodies: Bool = false,
    excludeUnhydrated: Bool = true,
    excludedTags: Set<String> = []
  ) {
    self.includeDailyNotes = includeDailyNotes
    self.includeWeblinkBodies = includeWeblinkBodies
    self.excludeUnhydrated = excludeUnhydrated
    self.excludedTags = excludedTags
  }
}

public struct MirrorExportResult: Equatable, Sendable {
  public let outputURL: URL
  public let exportedNoteCount: Int
  public let skippedNoteCount: Int
  public let unhydratedSkippedCount: Int
  public let weblinkBodiesRedactedCount: Int
  public let hubCount: Int
  public let orphanCount: Int
  public let duplicatePairCount: Int

  public init(
    outputURL: URL,
    exportedNoteCount: Int,
    skippedNoteCount: Int,
    unhydratedSkippedCount: Int,
    weblinkBodiesRedactedCount: Int,
    hubCount: Int,
    orphanCount: Int,
    duplicatePairCount: Int
  ) {
    self.outputURL = outputURL
    self.exportedNoteCount = exportedNoteCount
    self.skippedNoteCount = skippedNoteCount
    self.unhydratedSkippedCount = unhydratedSkippedCount
    self.weblinkBodiesRedactedCount = weblinkBodiesRedactedCount
    self.hubCount = hubCount
    self.orphanCount = orphanCount
    self.duplicatePairCount = duplicatePairCount
  }
}

public struct ProposalImportReport: Equatable, Sendable {
  public let imported: [ProposalRecord]
  public let rejectedCount: Int
  public let skippedDuplicateCount: Int
  public let warningCount: Int

  public init(
    imported: [ProposalRecord],
    rejectedCount: Int,
    skippedDuplicateCount: Int,
    warningCount: Int
  ) {
    self.imported = imported
    self.rejectedCount = rejectedCount
    self.skippedDuplicateCount = skippedDuplicateCount
    self.warningCount = warningCount
  }
}

// MARK: - Discovery & Sync Models

public struct DuplicatePair: Identifiable, Hashable, Sendable {
  public var id: String { "\(firstId)|\(secondId)" }
  public let firstId: String
  public let secondId: String
  public let firstTitle: String
  public let secondTitle: String
  public let similarity: Double
  public let reason: String

  public init(
    firstId: String,
    secondId: String,
    firstTitle: String,
    secondTitle: String,
    similarity: Double,
    reason: String
  ) {
    self.firstId = firstId
    self.secondId = secondId
    self.firstTitle = firstTitle
    self.secondTitle = secondTitle
    self.similarity = similarity
    self.reason = reason
  }
}

public struct RelatedSuggestion: Identifiable, Hashable, Sendable {
  public var id: String { noteId }
  public let noteId: String
  public let title: String
  public let objectType: String
  public let reason: String
  public let score: Double

  public init(noteId: String, title: String, objectType: String, reason: String, score: Double) {
    self.noteId = noteId
    self.title = title
    self.objectType = objectType
    self.reason = reason
    self.score = score
  }
}

public struct VaultLoadResult: Sendable {
  public let source: VaultSource
  public let notes: [VaultNote]
  public let objectTypeCounts: [String: Int]
  public let duplicates: [DuplicatePair]

  public init(
    source: VaultSource,
    notes: [VaultNote],
    objectTypeCounts: [String: Int],
    duplicates: [DuplicatePair]
  ) {
    self.source = source
    self.notes = notes
    self.objectTypeCounts = objectTypeCounts
    self.duplicates = duplicates
  }
}

public struct SyncProgress: Equatable, Sendable {
  public let phase: String
  public let completed: Int
  public let total: Int

  public init(phase: String, completed: Int = 0, total: Int = 0) {
    self.phase = phase
    self.completed = completed
    self.total = total
  }
}

public struct PendingSyncReport: Equatable, Sendable {
  public let syncedIds: [String]
  public let failedItems: [(id: String, reason: String)]

  public static func == (lhs: PendingSyncReport, rhs: PendingSyncReport) -> Bool {
    guard lhs.syncedIds == rhs.syncedIds,
          lhs.failedItems.count == rhs.failedItems.count else {
      return false
    }
    return zip(lhs.failedItems, rhs.failedItems).allSatisfy { left, right in
      left.id == right.id && left.reason == right.reason
    }
  }

  public init(syncedIds: [String], failedItems: [(id: String, reason: String)]) {
    self.syncedIds = syncedIds
    self.failedItems = failedItems
  }
}

public enum OtusError: Error, LocalizedError {
  case invalidZip(String)
  case vaultNotFound(String)

  public var errorDescription: String? {
    switch self {
    case .invalidZip(let detail):
      return "Could not read ZIP archive: \(detail)"
    case .vaultNotFound(let detail):
      return "Backup could not be opened: \(detail)"
    }
  }
}
