import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum StorageError: Error, LocalizedError {
  case openFailed(String)
  case executeFailed(String)
  case prepareFailed(String)
  case stepFailed(String)

  public var errorDescription: String? {
    switch self {
    case .openFailed(let msg): return "Database open error: \(msg)"
    case .executeFailed(let msg): return "Database execution error: \(msg)"
    case .prepareFailed(let msg): return "Database prepare error: \(msg)"
    case .stepFailed(let msg): return "Database step error: \(msg)"
    }
  }
}

/// Zero-dependency SQLite3 persistence for Otus's local Capacities mirror,
/// note decisions (Kept / Needs Rework / Merged / Trashed), and Pending Changes.
public final class SQLiteStore {
  private var db: OpaquePointer?
  public let databaseURL: URL?

  public static func defaultDatabaseURL(appName: String = "Otus") throws -> URL {
    let fm = FileManager.default
    let base = try fm.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )
    let dir = base.appendingPathComponent(appName, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appendingPathComponent("otus.sqlite")

    if appName == "Otus" && !fm.fileExists(atPath: target.path) {
      let legacyDir = base.appendingPathComponent("Winnow", isDirectory: true)
      let legacyDB = legacyDir.appendingPathComponent("winnow.sqlite")
      if fm.fileExists(atPath: legacyDB.path) {
        try? fm.copyItem(at: legacyDB, to: target)
        for suffix in ["-wal", "-shm"] {
          let srcSidecar = legacyDir.appendingPathComponent("winnow.sqlite\(suffix)")
          let dstSidecar = dir.appendingPathComponent("otus.sqlite\(suffix)")
          if fm.fileExists(atPath: srcSidecar.path) && !fm.fileExists(atPath: dstSidecar.path) {
            try? fm.copyItem(at: srcSidecar, to: dstSidecar)
          }
        }
      }
    }

    return target
  }

  public init(url: URL?) throws {
    self.databaseURL = url
    let path = url?.path ?? ":memory:"
    var handle: OpaquePointer?
    let rc = sqlite3_open_v2(
      path,
      &handle,
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
      nil
    )
    guard rc == SQLITE_OK, let handle else {
      let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
      if let handle { sqlite3_close(handle) }
      throw StorageError.openFailed(msg)
    }
    self.db = handle
    try exec("PRAGMA foreign_keys = ON;")
    if url != nil {
      try exec("PRAGMA journal_mode = WAL;")
    }
    try migrate()
  }

  deinit {
    if let db {
      sqlite3_close(db)
    }
  }

  private func migrate() throws {
    try exec("""
    CREATE TABLE IF NOT EXISTS schema_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    -- Local Capacities SQLite Mirror (preserved across schema upgrades)
    CREATE TABLE IF NOT EXISTS capacities_space (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      last_full_sync_iso TEXT,
      last_delta_sync_iso TEXT
    );

    CREATE TABLE IF NOT EXISTS capacities_structures (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      plural_name TEXT NOT NULL,
      collections_json TEXT NOT NULL DEFAULT '[]'
    );

    CREATE TABLE IF NOT EXISTS capacities_objects (
      id TEXT PRIMARY KEY,
      structure_id TEXT NOT NULL,
      object_type TEXT NOT NULL,
      title TEXT NOT NULL,
      created_day TEXT,
      updated_day TEXT,
      last_updated_iso TEXT,
      tags_json TEXT NOT NULL DEFAULT '[]',
      collections_json TEXT NOT NULL DEFAULT '[]',
      external_url TEXT,
      domain TEXT,
      description_text TEXT,
      reviewed INTEGER,
      task_status TEXT,
      body_markdown TEXT NOT NULL DEFAULT '',
      body_hydrated INTEGER NOT NULL DEFAULT 0,
      outbound_links_json TEXT NOT NULL DEFAULT '[]',
      inbound_links_json TEXT NOT NULL DEFAULT '[]',
      word_count INTEGER NOT NULL DEFAULT 0,
      excerpt TEXT NOT NULL DEFAULT '',
      is_deleted INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX IF NOT EXISTS idx_cap_obj_type ON capacities_objects(object_type);
    CREATE INDEX IF NOT EXISTS idx_cap_obj_deleted ON capacities_objects(is_deleted);

    -- Simple Pruning Decisions
    CREATE TABLE IF NOT EXISTS note_decisions (
      note_id TEXT PRIMARY KEY,
      note_title TEXT NOT NULL,
      note_object_type TEXT NOT NULL,
      status TEXT NOT NULL,
      detail TEXT NOT NULL DEFAULT '',
      target_note_id TEXT,
      decided_day TEXT NOT NULL,
      updated_at TEXT NOT NULL
    );

    -- Pending Capacities Changes (Trash, Merge-Append + Trash pair, Append Section, Create Hub)
    CREATE TABLE IF NOT EXISTS pending_actions (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      pair_group_id TEXT,
      source_note_id TEXT NOT NULL,
      source_title TEXT NOT NULL,
      source_object_type TEXT NOT NULL,
      target_note_id TEXT,
      target_title TEXT,
      target_object_type TEXT,
      target_structure_id TEXT,
      append_markdown TEXT NOT NULL DEFAULT '',
      created_day TEXT NOT NULL,
      status TEXT NOT NULL,
      synced_day TEXT,
      last_error TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_pending_status ON pending_actions(status, created_day DESC);

    -- Cursor Proposals Staging Inbox
    CREATE TABLE IF NOT EXISTS cursor_proposals (
      id TEXT PRIMARY KEY,
      batch_id TEXT NOT NULL,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      rationale TEXT NOT NULL DEFAULT '',
      source_note_id TEXT,
      source_note_title TEXT,
      target_note_id TEXT,
      target_note_title TEXT,
      target_structure_id TEXT,
      target_object_type TEXT,
      markdown TEXT NOT NULL DEFAULT '',
      include_trash INTEGER NOT NULL DEFAULT 0,
      base_last_updated_iso TEXT,
      evidence_json TEXT NOT NULL DEFAULT '[]',
      warnings_json TEXT NOT NULL DEFAULT '[]',
      validation_error TEXT,
      status TEXT NOT NULL DEFAULT 'pending',
      created_day TEXT NOT NULL,
      reviewed_day TEXT,
      source_file_name TEXT,
      updated_at TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_proposals_status ON cursor_proposals(status, created_day DESC);
    """)

    var hasTargetStructureId = false
    try queryEach("PRAGMA table_info(pending_actions);") { stmt in
      if textCol(stmt, 1) == "target_structure_id" {
        hasTargetStructureId = true
      }
    }
    if !hasTargetStructureId {
      try exec("ALTER TABLE pending_actions ADD COLUMN target_structure_id TEXT;")
    }

    try setMeta(key: "schema_version", value: "5")
  }

  // MARK: - Capacities Local Mirror

  public func saveSpace(_ space: CapacitiesSpace) throws {
    try exec("DELETE FROM capacities_space;")
    try execute(
      "INSERT INTO capacities_space (id, title, last_full_sync_iso, last_delta_sync_iso) VALUES (?, ?, ?, ?);",
      bindings: [
        .text(space.id),
        .text(space.title),
        .optionalText(space.lastFullSyncISO),
        .optionalText(space.lastDeltaSyncISO),
      ]
    )
  }

  public func loadSpace() throws -> CapacitiesSpace? {
    var result: CapacitiesSpace? = nil
    try queryEach("SELECT id, title, last_full_sync_iso, last_delta_sync_iso FROM capacities_space LIMIT 1;") { stmt in
      result = CapacitiesSpace(
        id: textCol(stmt, 0) ?? "",
        title: textCol(stmt, 1) ?? "Capacities",
        lastFullSyncISO: textCol(stmt, 2),
        lastDeltaSyncISO: textCol(stmt, 3)
      )
    }
    return result
  }

  public func saveStructures(_ structures: [CapacitiesStructure]) throws {
    try exec("BEGIN TRANSACTION;")
    do {
      try exec("DELETE FROM capacities_structures;")
      for s in structures {
        let colJSON = (try? String(data: JSONEncoder().encode(s.collections), encoding: .utf8)) ?? "[]"
        try execute(
          "INSERT INTO capacities_structures (id, title, plural_name, collections_json) VALUES (?, ?, ?, ?);",
          bindings: [.text(s.id), .text(s.title), .text(s.pluralName), .text(colJSON)]
        )
      }
      try exec("COMMIT;")
    } catch {
      try? exec("ROLLBACK;")
      throw error
    }
  }

  public func loadStructures() throws -> [CapacitiesStructure] {
    var list: [CapacitiesStructure] = []
    try queryEach("SELECT id, title, plural_name, collections_json FROM capacities_structures;") { stmt in
      let id = textCol(stmt, 0) ?? ""
      let title = textCol(stmt, 1) ?? id
      let plural = textCol(stmt, 2) ?? title
      let colJSON = textCol(stmt, 3) ?? "[]"
      let cols = (colJSON.data(using: .utf8).flatMap { try? JSONDecoder().decode([CapacitiesCollectionRef].self, from: $0) }) ?? []
      list.append(CapacitiesStructure(id: id, title: title, pluralName: plural, collections: cols))
    }
    return list
  }

  public func upsertObjectSummaries(
    _ items: [(summary: CapacitiesObjectSummary, objectType: String, collections: [String])],
    invalidateBodies: Bool = false
  ) throws {
    try exec("BEGIN TRANSACTION;")
    do {
      let sql = """
      INSERT INTO capacities_objects (
        id, structure_id, object_type, title, collections_json, is_deleted
      ) VALUES (?, ?, ?, ?, ?, 0)
      ON CONFLICT(id) DO UPDATE SET
        structure_id = excluded.structure_id,
        object_type = excluded.object_type,
        title = excluded.title,
        collections_json = CASE
          WHEN excluded.collections_json != '[]' THEN excluded.collections_json
          ELSE capacities_objects.collections_json
        END,
        body_hydrated = CASE WHEN ? = 1 THEN 0 ELSE capacities_objects.body_hydrated END,
        is_deleted = 0;
      """
      for entry in items {
        let colJSON = (try? String(data: JSONEncoder().encode(entry.collections), encoding: .utf8)) ?? "[]"
        try execute(sql, bindings: [
          .text(entry.summary.id),
          .text(entry.summary.structureId),
          .text(entry.objectType),
          .text(entry.summary.title),
          .text(colJSON),
          .int(invalidateBodies ? 1 : 0),
        ])
      }
      try exec("COMMIT;")
    } catch {
      try? exec("ROLLBACK;")
      throw error
    }
  }

  public func saveHydratedObject(
    id: String,
    structureId: String,
    objectType: String,
    fallbackTitle: String,
    rawMarkdown: String,
    inboundLinkIds: [String],
    outboundLinkIds: [String]
  ) throws {
    let parsed = MarkdownParser.parse(rawMarkdown)
    let fm = parsed.frontmatter
    let title = (fm["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
      ?? fallbackTitle

    let createdDay = fm["createdAt"].flatMap(CalendarDay.init(isoString:))
      ?? fm["date"].flatMap(CalendarDay.init(isoString:))
      ?? fm["purchaseDate"].flatMap(CalendarDay.init(isoString:))
    let updatedISO = fm["lastUpdated"] ?? fm["lastReviewed"] ?? fm["completed"] ?? fm["createdAt"]
    let updatedDay = updatedISO.flatMap(CalendarDay.init(isoString:)) ?? createdDay

    let reviewedInt: Int64? = fm["reviewed"].flatMap { val -> Int64? in
      switch val.lowercased() {
      case "true": return 1
      case "false": return 0
      default: return nil
      }
    }

    let tagsJSON = (try? String(data: JSONEncoder().encode(parsed.tags), encoding: .utf8)) ?? "[]"
    let inJSON = (try? String(data: JSONEncoder().encode(inboundLinkIds), encoding: .utf8)) ?? "[]"
    let outJSON = (try? String(data: JSONEncoder().encode(outboundLinkIds), encoding: .utf8)) ?? "[]"

    let sql = """
    INSERT INTO capacities_objects (
      id, structure_id, object_type, title, created_day, updated_day, last_updated_iso,
      tags_json, external_url, domain, description_text, reviewed, task_status,
      body_markdown, body_hydrated, outbound_links_json, inbound_links_json,
      word_count, excerpt, is_deleted
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, 0)
    ON CONFLICT(id) DO UPDATE SET
      structure_id = excluded.structure_id,
      object_type = excluded.object_type,
      title = excluded.title,
      created_day = COALESCE(excluded.created_day, capacities_objects.created_day),
      updated_day = COALESCE(excluded.updated_day, capacities_objects.updated_day),
      last_updated_iso = COALESCE(excluded.last_updated_iso, capacities_objects.last_updated_iso),
      tags_json = excluded.tags_json,
      external_url = excluded.external_url,
      domain = excluded.domain,
      description_text = excluded.description_text,
      reviewed = excluded.reviewed,
      task_status = excluded.task_status,
      body_markdown = excluded.body_markdown,
      body_hydrated = 1,
      outbound_links_json = excluded.outbound_links_json,
      inbound_links_json = excluded.inbound_links_json,
      word_count = excluded.word_count,
      excerpt = excluded.excerpt,
      is_deleted = 0;
    """

    try execute(sql, bindings: [
      .text(id),
      .text(structureId),
      .text(objectType),
      .text(title),
      .optionalText(createdDay?.isoString),
      .optionalText(updatedDay?.isoString),
      .optionalText(updatedISO),
      .text(tagsJSON),
      .optionalText(fm["url"] ?? fm["link"]),
      .optionalText(fm["domain"]),
      .optionalText(fm["description"]),
      .optionalInt(reviewedInt),
      .optionalText(fm["status"]),
      .text(parsed.body),
      .text(outJSON),
      .text(inJSON),
      .int(Int64(parsed.wordCount)),
      .text(parsed.excerpt),
    ])
  }

  /// Fast offline accelerator: attaches Markdown bodies, dates, tags, links, and collections
  /// from a local Capacities backup folder/ZIP onto matching API-synced object UUIDs.
  @discardableResult
  public func seedBodiesFromBackupNotes(_ backupNotes: [VaultNote]) throws -> Int {
    let cached = try loadCachedNotes()
    guard !cached.isEmpty else { return 0 }

    var cachedByKey: [String: [VaultNote]] = [:]
    var cachedByTitle: [String: [VaultNote]] = [:]
    for n in cached {
      let normTitle = n.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      cachedByKey["\(n.objectType.lowercased())|\(normTitle)", default: []].append(n)
      cachedByTitle[normTitle, default: []].append(n)
    }

    // Build backup-ID -> Capacities-UUID map so backup link graphs carry over too!
    var matchedTargets: [(backup: VaultNote, uuid: String)] = []
    var backupIdToUUID: [String: String] = [:]

    for b in backupNotes {
      let normTitle = b.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let key = "\(b.objectType.lowercased())|\(normTitle)"
      let target: VaultNote?
      if let exact = cachedByKey[key], exact.count == 1 {
        target = exact[0]
      } else if let byTitle = cachedByTitle[normTitle], byTitle.count == 1 {
        target = byTitle[0]
      } else {
        target = nil
      }
      if let target {
        matchedTargets.append((b, target.id))
        backupIdToUUID[b.id] = target.id
      }
    }

    try exec("BEGIN TRANSACTION;")
    do {
      for pair in matchedTargets {
        let b = pair.backup
        let tagsJSON = (try? String(data: JSONEncoder().encode(b.tags), encoding: .utf8)) ?? "[]"
        let colsJSON = (try? String(data: JSONEncoder().encode(b.collections), encoding: .utf8)) ?? "[]"
        let outUUIDs = b.outboundLinks.compactMap { backupIdToUUID[$0] }.sorted()
        let inUUIDs = b.inboundLinks.compactMap { backupIdToUUID[$0] }.sorted()
        let outJSON = (try? String(data: JSONEncoder().encode(outUUIDs), encoding: .utf8)) ?? "[]"
        let inJSON = (try? String(data: JSONEncoder().encode(inUUIDs), encoding: .utf8)) ?? "[]"
        let reviewedInt: Int64? = b.reviewed.map { $0 ? 1 : 0 }

        try execute("""
          UPDATE capacities_objects SET
            created_day = COALESCE(?, created_day),
            updated_day = COALESCE(?, updated_day),
            tags_json = CASE WHEN ? != '[]' THEN ? ELSE tags_json END,
            collections_json = CASE WHEN ? != '[]' THEN ? ELSE collections_json END,
            external_url = COALESCE(?, external_url),
            domain = COALESCE(?, domain),
            description_text = COALESCE(?, description_text),
            reviewed = COALESCE(?, reviewed),
            task_status = COALESCE(?, task_status),
            body_markdown = ?,
            body_hydrated = 1,
            outbound_links_json = CASE WHEN ? != '[]' THEN ? ELSE outbound_links_json END,
            inbound_links_json = CASE WHEN ? != '[]' THEN ? ELSE inbound_links_json END,
            word_count = ?,
            excerpt = ?
          WHERE id = ? AND body_hydrated = 0;
        """, bindings: [
          .optionalText(b.createdDay?.isoString),
          .optionalText(b.updatedDay?.isoString),
          .text(tagsJSON),
          .text(tagsJSON),
          .text(colsJSON),
          .text(colsJSON),
          .optionalText(b.externalURL),
          .optionalText(b.domain),
          .optionalText(b.descriptionText),
          .optionalInt(reviewedInt),
          .optionalText(b.taskStatus),
          .text(b.bodyMarkdown),
          .text(outJSON),
          .text(outJSON),
          .text(inJSON),
          .text(inJSON),
          .int(Int64(b.wordCount)),
          .text(b.excerpt),
          .text(pair.uuid),
        ])
      }
      try exec("COMMIT;")
    } catch {
      try? exec("ROLLBACK;")
      throw error
    }
    return matchedTargets.count
  }

  public func markCachedObjectDeleted(id: String) throws {
    try execute("UPDATE capacities_objects SET is_deleted = 1 WHERE id = ?;", bindings: [.text(id)])
  }

  public func invalidateCachedBody(id: String) throws {
    try execute("UPDATE capacities_objects SET body_hydrated = 0 WHERE id = ?;", bindings: [.text(id)])
  }

  public func loadCachedNotes() throws -> [VaultNote] {
    let sql = """
    SELECT id, structure_id, object_type, title, created_day, updated_day, last_updated_iso,
           tags_json, collections_json, external_url, domain, description_text, reviewed,
           task_status, body_markdown, body_hydrated, outbound_links_json, inbound_links_json,
           word_count, excerpt
    FROM capacities_objects
    WHERE is_deleted = 0
    ORDER BY COALESCE(updated_day, created_day, '1970-01-01') ASC, title COLLATE NOCASE ASC;
    """
    var notes: [VaultNote] = []
    try queryEach(sql) { stmt in
      let id = textCol(stmt, 0) ?? ""
      let structureId = textCol(stmt, 1)
      let objectType = textCol(stmt, 2) ?? "Page"
      let title = textCol(stmt, 3) ?? "Untitled"
      let createdDay = textCol(stmt, 4).flatMap(CalendarDay.init(isoString:))
      let updatedDay = textCol(stmt, 5).flatMap(CalendarDay.init(isoString:))
      let lastUpdatedISO = textCol(stmt, 6)
      let tags = decodeStringArray(textCol(stmt, 7))
      let collections = decodeStringArray(textCol(stmt, 8))
      let extURL = textCol(stmt, 9)
      let domain = textCol(stmt, 10)
      let desc = textCol(stmt, 11)
      let reviewed: Bool? = sqlite3_column_type(stmt, 12) == SQLITE_NULL ? nil : (sqlite3_column_int(stmt, 12) != 0)
      let taskStatus = textCol(stmt, 13)
      let body = textCol(stmt, 14) ?? ""
      let hydrated = sqlite3_column_int(stmt, 15) != 0
      let outbound = decodeStringArray(textCol(stmt, 16))
      let inbound = decodeStringArray(textCol(stmt, 17))
      let wordCount = Int(sqlite3_column_int(stmt, 18))
      let excerpt = textCol(stmt, 19) ?? ""

      notes.append(VaultNote(
        id: id,
        structureId: structureId,
        relativePath: "\(objectType)/\(title)",
        absoluteURL: nil,
        title: title,
        objectType: objectType,
        bodyMarkdown: body,
        hasLoadedBody: hydrated,
        tags: tags,
        collections: collections,
        createdDay: createdDay,
        updatedDay: updatedDay,
        lastUpdatedISO: lastUpdatedISO,
        reviewed: reviewed,
        taskStatus: taskStatus,
        externalURL: extURL,
        domain: domain,
        descriptionText: desc,
        outboundLinks: outbound,
        inboundLinks: inbound,
        wordCount: wordCount,
        excerpt: excerpt
      ))
    }
    return notes
  }

  public func clearCapacitiesCache() throws {
    try exec("""
    DELETE FROM capacities_space;
    DELETE FROM capacities_structures;
    DELETE FROM capacities_objects;
    """)
  }

  // MARK: - Decisions (Kept / Needs Rework / Merged / Trashed)

  public func loadDecisions() throws -> [String: NoteDecision] {
    let sql = """
    SELECT note_id, note_title, note_object_type, status, detail, target_note_id, decided_day
    FROM note_decisions;
    """
    var map: [String: NoteDecision] = [:]
    try queryEach(sql) { stmt in
      let noteId = textCol(stmt, 0) ?? ""
      let status = NoteDecisionStatus(rawValue: textCol(stmt, 3) ?? "") ?? .kept
      map[noteId] = NoteDecision(
        noteId: noteId,
        noteTitle: textCol(stmt, 1) ?? "",
        noteObjectType: textCol(stmt, 2) ?? "Page",
        status: status,
        detail: textCol(stmt, 4) ?? "",
        targetNoteId: textCol(stmt, 5),
        decidedDay: textCol(stmt, 6).flatMap(CalendarDay.init(isoString:)) ?? .today()
      )
    }
    return map
  }

  public func saveDecision(_ decision: NoteDecision) throws {
    let sql = """
    INSERT INTO note_decisions (
      note_id, note_title, note_object_type, status, detail, target_note_id, decided_day, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(note_id) DO UPDATE SET
      note_title = excluded.note_title,
      note_object_type = excluded.note_object_type,
      status = excluded.status,
      detail = excluded.detail,
      target_note_id = excluded.target_note_id,
      decided_day = excluded.decided_day,
      updated_at = excluded.updated_at;
    """
    try execute(sql, bindings: [
      .text(decision.noteId),
      .text(decision.noteTitle),
      .text(decision.noteObjectType),
      .text(decision.status.rawValue),
      .text(decision.detail),
      .optionalText(decision.targetNoteId),
      .text(decision.decidedDay.isoString),
      .text(ISO8601DateFormatter().string(from: Date())),
    ])
  }

  public func deleteDecision(noteId: String) throws {
    try execute("DELETE FROM note_decisions WHERE note_id = ?;", bindings: [.text(noteId)])
  }

  public func restoreDecision(_ previous: NoteDecision?, for noteId: String) throws {
    if let previous {
      try saveDecision(previous)
    } else {
      try deleteDecision(noteId: noteId)
    }
  }

  // MARK: - Pending Changes (Merge, Append Section, Create Hub & Trash Queue)

  public func loadPendingActions() throws -> [PendingAction] {
    let sql = """
    SELECT id, kind, pair_group_id, source_note_id, source_title, source_object_type,
           target_note_id, target_title, target_object_type, append_markdown,
           created_day, status, synced_day, last_error, target_structure_id
    FROM pending_actions
    ORDER BY created_day DESC, rowid DESC;
    """
    var list: [PendingAction] = []
    try queryEach(sql) { stmt in
      let kind = PendingActionKind(rawValue: textCol(stmt, 1) ?? "") ?? .trash
      let status = PendingActionStatus(rawValue: textCol(stmt, 11) ?? "") ?? .pending
      list.append(PendingAction(
        id: textCol(stmt, 0) ?? UUID().uuidString,
        kind: kind,
        pairGroupId: textCol(stmt, 2),
        sourceNoteId: textCol(stmt, 3) ?? "",
        sourceTitle: textCol(stmt, 4) ?? "",
        sourceObjectType: textCol(stmt, 5) ?? "Page",
        targetNoteId: textCol(stmt, 6),
        targetTitle: textCol(stmt, 7),
        targetObjectType: textCol(stmt, 8),
        appendMarkdown: textCol(stmt, 9) ?? "",
        createdDay: textCol(stmt, 10).flatMap(CalendarDay.init(isoString:)) ?? .today(),
        status: status,
        syncedDay: textCol(stmt, 12).flatMap(CalendarDay.init(isoString:)),
        lastError: textCol(stmt, 13),
        targetStructureId: textCol(stmt, 14)
      ))
    }
    return list
  }

  public func savePendingAction(_ action: PendingAction) throws {
    let sql = """
    INSERT INTO pending_actions (
      id, kind, pair_group_id, source_note_id, source_title, source_object_type,
      target_note_id, target_title, target_object_type, append_markdown,
      created_day, status, synced_day, last_error, target_structure_id
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET
      append_markdown = excluded.append_markdown,
      status = excluded.status,
      synced_day = excluded.synced_day,
      last_error = excluded.last_error,
      target_structure_id = excluded.target_structure_id;
    """
    try execute(sql, bindings: [
      .text(action.id),
      .text(action.kind.rawValue),
      .optionalText(action.pairGroupId),
      .text(action.sourceNoteId),
      .text(action.sourceTitle),
      .text(action.sourceObjectType),
      .optionalText(action.targetNoteId),
      .optionalText(action.targetTitle),
      .optionalText(action.targetObjectType),
      .text(action.appendMarkdown),
      .text(action.createdDay.isoString),
      .text(action.status.rawValue),
      .optionalText(action.syncedDay?.isoString),
      .optionalText(action.lastError),
      .optionalText(action.targetStructureId),
    ])
  }

  public func markPendingActionSynced(id: String, on day: CalendarDay = .today()) throws {
    try execute(
      "UPDATE pending_actions SET status = 'synced', synced_day = ?, last_error = NULL WHERE id = ?;",
      bindings: [.text(day.isoString), .text(id)]
    )
  }

  public func setPendingActionError(id: String, error: String) throws {
    try execute(
      "UPDATE pending_actions SET last_error = ? WHERE id = ?;",
      bindings: [.text(error), .text(id)]
    )
  }

  public func deletePendingAction(id: String) throws {
    try execute("DELETE FROM pending_actions WHERE id = ?;", bindings: [.text(id)])
  }

  public func deletePendingActions(inPairGroup pairGroupId: String) throws {
    try execute("DELETE FROM pending_actions WHERE pair_group_id = ?;", bindings: [.text(pairGroupId)])
  }

  public func deletePendingActions(forSourceNote noteId: String) throws {
    try execute(
      "DELETE FROM pending_actions WHERE source_note_id = ? AND status = 'pending';",
      bindings: [.text(noteId)]
    )
  }

  // MARK: - Cursor Proposals Staging Inbox

  public func loadProposals() throws -> [ProposalRecord] {
    let sql = """
    SELECT id, batch_id, kind, title, rationale,
           source_note_id, source_note_title, target_note_id, target_note_title,
           target_structure_id, target_object_type, markdown, include_trash,
           base_last_updated_iso, evidence_json, warnings_json, validation_error,
           status, created_day, reviewed_day, source_file_name
    FROM cursor_proposals
    ORDER BY created_day DESC, rowid DESC;
    """
    var list: [ProposalRecord] = []
    try queryEach(sql) { stmt in
      let kind = ProposalKind(rawValue: textCol(stmt, 2) ?? "") ?? .rework
      let status = ProposalStatus(rawValue: textCol(stmt, 17) ?? "") ?? .pending
      let evidence = decodeJSON([ProposalEvidence].self, from: textCol(stmt, 14), fallback: [])
      let warnings = decodeStringArray(textCol(stmt, 15))
      list.append(ProposalRecord(
        id: textCol(stmt, 0) ?? UUID().uuidString,
        batchId: textCol(stmt, 1) ?? "",
        kind: kind,
        title: textCol(stmt, 3) ?? "",
        rationale: textCol(stmt, 4) ?? "",
        sourceNoteId: textCol(stmt, 5),
        sourceNoteTitle: textCol(stmt, 6),
        targetNoteId: textCol(stmt, 7),
        targetNoteTitle: textCol(stmt, 8),
        targetStructureId: textCol(stmt, 9),
        targetObjectType: textCol(stmt, 10),
        markdown: textCol(stmt, 11) ?? "",
        includeTrash: sqlite3_column_int(stmt, 12) != 0,
        baseLastUpdatedISO: textCol(stmt, 13),
        evidence: evidence,
        warnings: warnings,
        validationError: textCol(stmt, 16),
        status: status,
        createdDay: textCol(stmt, 18).flatMap(CalendarDay.init(isoString:)) ?? .today(),
        reviewedDay: textCol(stmt, 19).flatMap(CalendarDay.init(isoString:)),
        sourceFileName: textCol(stmt, 20)
      ))
    }
    return list
  }

  public func saveProposal(_ proposal: ProposalRecord) throws {
    let nowISO = ISO8601DateFormatter().string(from: Date())
    try upsertProposal(proposal, updatedAtISO: nowISO)
  }

  public func saveProposals(_ proposals: [ProposalRecord]) throws {
    guard !proposals.isEmpty else { return }
    let nowISO = ISO8601DateFormatter().string(from: Date())
    try exec("BEGIN TRANSACTION;")
    do {
      for proposal in proposals {
        try upsertProposal(proposal, updatedAtISO: nowISO)
      }
      try exec("COMMIT;")
    } catch {
      try? exec("ROLLBACK;")
      throw error
    }
  }

  private func upsertProposal(_ proposal: ProposalRecord, updatedAtISO: String) throws {
    let evidenceJSON = encodeJSON(proposal.evidence, fallback: "[]")
    let warningsJSON = encodeJSON(proposal.warnings, fallback: "[]")
    let sql = """
    INSERT INTO cursor_proposals (
      id, batch_id, kind, title, rationale,
      source_note_id, source_note_title, target_note_id, target_note_title,
      target_structure_id, target_object_type, markdown, include_trash,
      base_last_updated_iso, evidence_json, warnings_json, validation_error,
      status, created_day, reviewed_day, source_file_name, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET
      batch_id = excluded.batch_id,
      kind = excluded.kind,
      title = excluded.title,
      rationale = excluded.rationale,
      source_note_id = excluded.source_note_id,
      source_note_title = excluded.source_note_title,
      target_note_id = excluded.target_note_id,
      target_note_title = excluded.target_note_title,
      target_structure_id = excluded.target_structure_id,
      target_object_type = excluded.target_object_type,
      markdown = excluded.markdown,
      include_trash = excluded.include_trash,
      base_last_updated_iso = excluded.base_last_updated_iso,
      evidence_json = excluded.evidence_json,
      warnings_json = excluded.warnings_json,
      validation_error = excluded.validation_error,
      status = excluded.status,
      created_day = excluded.created_day,
      reviewed_day = excluded.reviewed_day,
      source_file_name = excluded.source_file_name,
      updated_at = excluded.updated_at;
    """
    try execute(sql, bindings: [
      .text(proposal.id),
      .text(proposal.batchId),
      .text(proposal.kind.rawValue),
      .text(proposal.title),
      .text(proposal.rationale),
      .optionalText(proposal.sourceNoteId),
      .optionalText(proposal.sourceNoteTitle),
      .optionalText(proposal.targetNoteId),
      .optionalText(proposal.targetNoteTitle),
      .optionalText(proposal.targetStructureId),
      .optionalText(proposal.targetObjectType),
      .text(proposal.markdown),
      .int(proposal.includeTrash ? 1 : 0),
      .optionalText(proposal.baseLastUpdatedISO),
      .text(evidenceJSON),
      .text(warningsJSON),
      .optionalText(proposal.validationError),
      .text(proposal.status.rawValue),
      .text(proposal.createdDay.isoString),
      .optionalText(proposal.reviewedDay?.isoString),
      .optionalText(proposal.sourceFileName),
      .text(updatedAtISO),
    ])
  }

  public func updateProposalStatus(id: String, status: ProposalStatus, reviewedDay: CalendarDay?) throws {
    try execute(
      "UPDATE cursor_proposals SET status = ?, reviewed_day = ?, updated_at = ? WHERE id = ?;",
      bindings: [
        .text(status.rawValue),
        .optionalText(reviewedDay?.isoString),
        .text(ISO8601DateFormatter().string(from: Date())),
        .text(id),
      ]
    )
  }

  /// Atomically approves a pending proposal, enqueues its pending sync actions, and optionally records a decision.
  public func approveProposalTransaction(
    proposalId: String,
    reviewedDay: CalendarDay,
    pendingActions: [PendingAction],
    decision: NoteDecision?
  ) throws {
    try exec("BEGIN TRANSACTION;")
    do {
      var currentStatus: String? = nil
      try queryEach(
        "SELECT status FROM cursor_proposals WHERE id = ? LIMIT 1;",
        bindings: [.text(proposalId)]
      ) { stmt in
        currentStatus = textCol(stmt, 0)
      }
      guard let currentStatus else {
        throw StorageError.executeFailed("Proposal not found: \(proposalId)")
      }
      guard currentStatus == ProposalStatus.pending.rawValue else {
        throw StorageError.executeFailed("Proposal is no longer pending (current status: \(currentStatus)).")
      }
      for action in pendingActions {
        try savePendingAction(action)
      }
      if let decision {
        try saveDecision(decision)
      }
      try updateProposalStatus(id: proposalId, status: .approved, reviewedDay: reviewedDay)
      try exec("COMMIT;")
    } catch {
      try? exec("ROLLBACK;")
      throw error
    }
  }

  public func deleteProposal(id: String) throws {
    try execute("DELETE FROM cursor_proposals WHERE id = ?;", bindings: [.text(id)])
  }

  public func deleteProposals(status: ProposalStatus) throws {
    try execute("DELETE FROM cursor_proposals WHERE status = ?;", bindings: [.text(status.rawValue)])
  }

  // MARK: - Low-Level SQLite Helpers

  private enum Binding {
    case text(String)
    case optionalText(String?)
    case int(Int64)
    case optionalInt(Int64?)
  }

  private func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String?, fallback: T) -> T {
    guard let raw, let data = raw.data(using: .utf8),
          let decoded = try? JSONDecoder().decode(T.self, from: data) else {
      return fallback
    }
    return decoded
  }

  private func encodeJSON<T: Encodable>(_ value: T, fallback: String) -> String {
    (try? String(data: JSONEncoder().encode(value), encoding: .utf8)) ?? fallback
  }

  private func decodeStringArray(_ raw: String?) -> [String] {
    decodeJSON([String].self, from: raw, fallback: [])
  }

  private func setMeta(key: String, value: String) throws {
    try execute(
      "INSERT INTO schema_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
      bindings: [.text(key), .text(value)]
    )
  }

  private func exec(_ sql: String) throws {
    guard let db else { throw StorageError.openFailed("Closed database") }
    var errMsg: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
    if rc != SQLITE_OK {
      let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
      if let errMsg { sqlite3_free(errMsg) }
      throw StorageError.executeFailed(msg)
    }
  }

  private func execute(_ sql: String, bindings: [Binding]) throws {
    guard let db else { throw StorageError.openFailed("Closed database") }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw StorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }
    bind(bindings, to: stmt)
    let rc = sqlite3_step(stmt)
    guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
      throw StorageError.stepFailed(String(cString: sqlite3_errmsg(db)))
    }
  }

  private func queryEach(
    _ sql: String,
    bindings: [Binding] = [],
    handler: (OpaquePointer) -> Void
  ) throws {
    guard let db else { throw StorageError.openFailed("Closed database") }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw StorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }
    bind(bindings, to: stmt)
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_ROW {
        handler(stmt)
      } else if rc == SQLITE_DONE {
        break
      } else {
        throw StorageError.stepFailed(String(cString: sqlite3_errmsg(db)))
      }
    }
  }

  private func bind(_ bindings: [Binding], to stmt: OpaquePointer) {
    for (idx, b) in bindings.enumerated() {
      let col = Int32(idx + 1)
      switch b {
      case .text(let s):
        sqlite3_bind_text(stmt, col, s, -1, SQLITE_TRANSIENT)
      case .optionalText(let s):
        if let s { sqlite3_bind_text(stmt, col, s, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, col) }
      case .int(let n):
        sqlite3_bind_int64(stmt, col, n)
      case .optionalInt(let n):
        if let n { sqlite3_bind_int64(stmt, col, n) } else { sqlite3_bind_null(stmt, col) }
      }
    }
  }

  private func textCol(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
    guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
          let ptr = sqlite3_column_text(stmt, idx) else {
      return nil
    }
    return String(cString: ptr)
  }
}
