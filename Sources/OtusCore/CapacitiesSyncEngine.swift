import Foundation

/// Coordinates syncing a Capacities space into `otus.sqlite`:
/// 1. Fast Index Sync (`GET /space`, `GET /space/structures`, paginated `GET /objects/structure`)
/// 2. Incremental Delta Sync (`GET /objects/time?mode=lastUpdated`)
/// 3. Lazy / Background Body + Backlink Hydration (`GET /object/markdown`, `GET /objects/backlinks`)
public enum CapacitiesSyncEngine {
  public struct IndexSyncSummary: Equatable, Sendable {
    public let space: CapacitiesSpace
    public let structureCount: Int
    public let syncedObjectCount: Int
    public let wasIncremental: Bool
  }

  private static let uuidRegex = try? NSRegularExpression(
    pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
  )

  /// Syncs space metadata, structures, and object index into local SQLite.
  public static func syncIndex(
    client: CapacitiesAPIClient,
    store: SQLiteStore,
    forceFull: Bool = false,
    onProgress: @Sendable (SyncProgress) -> Void = { _ in }
  ) async throws -> IndexSyncSummary {
    onProgress(SyncProgress(phase: "Connecting to Capacities space…"))
    let remoteSpace = try await client.fetchSpace()
    let existingSpace = try store.loadSpace()

    onProgress(SyncProgress(phase: "Loading object types…"))
    let structures = try await client.fetchStructures()

    let typeNameById = Dictionary(uniqueKeysWithValues: structures.map { ($0.id, $0.title) })
    let isoFormatter = ISO8601DateFormatter()
    let nowISO = isoFormatter.string(from: Date())

    let shouldDoIncremental = !forceFull
      && existingSpace?.id == remoteSpace.id
      && existingSpace?.lastFullSyncISO != nil
      && (existingSpace?.lastDeltaSyncISO ?? existingSpace?.lastFullSyncISO) != nil

    if shouldDoIncremental, let sinceISO = existingSpace?.lastDeltaSyncISO ?? existingSpace?.lastFullSyncISO {
      let queryFromISO: String
      if let sinceDate = parseISO8601Date(sinceISO) {
        queryFromISO = isoFormatter.string(from: sinceDate.addingTimeInterval(-60))
      } else {
        queryFromISO = sinceISO
      }

      onProgress(SyncProgress(phase: "Checking edits since last sync…"))
      var changed: [(summary: CapacitiesObjectSummary, objectType: String, collections: [String])] = []
      var cursor: String? = nil
      var seenCursors = Set<String>()

      repeat {
        try Task.checkCancellation()
        let page = try await client.listObjectsModifiedSince(
          fromISO: queryFromISO,
          mode: "lastUpdated",
          cursor: cursor,
          pageSize: 100
        )
        for item in page.results {
          let typeName = typeNameById[item.structureId] ?? friendlyBuiltInName(item.structureId)
          changed.append((item, typeName, []))
        }
        let next = page.hasMore ? page.nextCursor : nil
        if let next, !next.isEmpty, seenCursors.insert(next).inserted {
          cursor = next
        } else {
          cursor = nil
        }
        onProgress(SyncProgress(phase: "Syncing \(changed.count) updated objects…", completed: changed.count, total: changed.count))
      } while cursor != nil

      let updatedSpace = CapacitiesSpace(
        id: remoteSpace.id,
        title: remoteSpace.title,
        lastFullSyncISO: existingSpace?.lastFullSyncISO,
        lastDeltaSyncISO: nowISO
      )
      try store.inTransaction {
        try store.saveStructures(structures)
        if !changed.isEmpty {
          try store.upsertObjectSummaries(changed, invalidateBodies: true)
        }
        try store.saveSpace(updatedSpace)
      }

      return IndexSyncSummary(
        space: updatedSpace,
        structureCount: structures.count,
        syncedObjectCount: changed.count,
        wasIncremental: true
      )
    }

    // Full space index sync across all content structures.
    // Stage everything in memory first so a failed or cancelled sync never wipes the existing cache.
    let contentStructures = structures.filter { !$0.isSystemMetaStructure }
    var allEntries: [(summary: CapacitiesObjectSummary, objectType: String, collections: [String])] = []
    var seenIds = Set<String>()
    var collectionMembers: [String: Set<String>] = [:]
    var requestCount = 0

    for (idx, structure) in contentStructures.enumerated() {
      try Task.checkCancellation()
      onProgress(SyncProgress(
        phase: "Indexing \(structure.pluralName)…",
        completed: idx,
        total: contentStructures.count
      ))

      var cursor: String? = nil
      var seenCursors = Set<String>()
      repeat {
        try Task.checkCancellation()
        if requestCount > 0 && requestCount % 24 == 0 {
          try await Task.sleep(for: .milliseconds(350))
        }
        let page = try await client.listObjects(structureId: structure.id, cursor: cursor, pageSize: 100)
        requestCount += 1
        for item in page.results {
          seenIds.insert(item.id)
          allEntries.append((item, structure.title, []))
        }
        let next = page.hasMore ? page.nextCursor : nil
        if let next, !next.isEmpty, seenCursors.insert(next).inserted {
          cursor = next
        } else {
          cursor = nil
        }
      } while cursor != nil
    }

    // Best-effort collection membership pass for user collections (non-fatal if rate-limited)
    let allCollections = contentStructures.flatMap(\.collections)
    for col in allCollections.prefix(12) {
      if Task.isCancelled { break }
      if let page = try? await client.listObjectsInCollection(collectionId: col.id, pageSize: 100) {
        for obj in page.results {
          collectionMembers[obj.id, default: []].insert(col.title)
        }
      }
    }

    try Task.checkCancellation()

    let enriched = allEntries.map { entry in
      (entry.summary, entry.objectType, Array(collectionMembers[entry.summary.id] ?? []).sorted())
    }

    let updatedSpace = CapacitiesSpace(
      id: remoteSpace.id,
      title: remoteSpace.title,
      lastFullSyncISO: nowISO,
      lastDeltaSyncISO: nowISO
    )

    try store.inTransaction {
      if let existingSpace, existingSpace.id != remoteSpace.id {
        try store.clearCapacitiesCache()
      }
      try store.saveStructures(structures)
      try store.upsertObjectSummaries(enriched, invalidateBodies: false)
      // Avoid soft-deleting an entire non-empty cache if an API glitch returns 0 objects.
      if !seenIds.isEmpty {
        try store.tombstoneObjectsNotIn(ids: seenIds)
      }
      try store.saveSpace(updatedSpace)
    }

    onProgress(SyncProgress(
      phase: "Indexed \(enriched.count) objects",
      completed: contentStructures.count,
      total: contentStructures.count
    ))

    return IndexSyncSummary(
      space: updatedSpace,
      structureCount: contentStructures.count,
      syncedObjectCount: enriched.count,
      wasIncremental: false
    )
  }

  /// Hydrates a single Capacities object's Markdown body and live backlinks into `otus.sqlite`.
  public static func hydrateObject(
    note: VaultNote,
    client: CapacitiesAPIClient,
    store: SQLiteStore
  ) async throws -> VaultNote? {
    let mdResp = try await client.fetchObjectMarkdown(id: note.id)

    var backlinkIds: [String]? = nil
    do {
      var collected = Set<String>()
      var cursor: String? = nil
      var seenCursors = Set<String>()
      repeat {
        try Task.checkCancellation()
        let blResp = try await client.fetchBacklinks(id: note.id, cursor: cursor, pageSize: 100)
        for item in blResp.results {
          collected.insert(item.id)
        }
        let next = blResp.hasMore ? blResp.nextCursor : nil
        if let next, !next.isEmpty, seenCursors.insert(next).inserted {
          cursor = next
        } else {
          cursor = nil
        }
      } while cursor != nil
      backlinkIds = collected.sorted()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // Preserve previously cached inbound links and do not mark links_hydrated = 1 on transient failure.
      backlinkIds = nil
    }

    let outboundIds = extractCapacitiesUUIDLinks(from: mdResp.markdown, excluding: note.id)

    try store.saveHydratedObject(
      id: note.id,
      structureId: mdResp.structureId,
      objectType: note.objectType,
      fallbackTitle: note.title,
      rawMarkdown: mdResp.markdown,
      inboundLinkIds: backlinkIds,
      outboundLinkIds: outboundIds
    )

    return try store.loadCachedNote(id: note.id)
  }

  /// Rate-limit-polite background cache warmer (~27 req/min, strictly under Capacities' 30/min cap).
  /// Safe to cancel at any time; each hydrated note persists immediately to SQLite.
  public static func warmOfflineCache(
    notes: [VaultNote],
    client: CapacitiesAPIClient,
    store: SQLiteStore,
    pacingNanoseconds: UInt64 = 2_200_000_000,
    onProgress: @Sendable (SyncProgress) -> Void
  ) async throws -> Int {
    let pending = notes.filter { !$0.hasLoadedBody }
    guard !pending.isEmpty else { return 0 }

    var hydrated = 0
    for (idx, note) in pending.enumerated() {
      try Task.checkCancellation()
      onProgress(SyncProgress(
        phase: "Caching \(idx + 1) of \(pending.count) notes for offline reading…",
        completed: idx,
        total: pending.count
      ))

      do {
        let mdResp = try await client.fetchObjectMarkdown(id: note.id)
        let outbound = extractCapacitiesUUIDLinks(from: mdResp.markdown, excluding: note.id)
        // Pass nil for inboundLinkIds because warming skips /objects/backlinks.
        try store.saveHydratedObject(
          id: note.id,
          structureId: mdResp.structureId,
          objectType: note.objectType,
          fallbackTitle: note.title,
          rawMarkdown: mdResp.markdown,
          inboundLinkIds: nil,
          outboundLinkIds: outbound
        )
        hydrated += 1
      } catch CapacitiesAPIError.notFound {
        try? store.markCachedObjectDeleted(id: note.id)
      }

      if idx < pending.count - 1 && pacingNanoseconds > 0 {
        try await Task.sleep(nanoseconds: pacingNanoseconds)
      }
    }

    onProgress(SyncProgress(phase: "Cached \(hydrated) notes offline", completed: pending.count, total: pending.count))
    return hydrated
  }

  // MARK: - Helpers

  private static func parseISO8601Date(_ raw: String) -> Date? {
    let frac = ISO8601DateFormatter()
    frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = frac.date(from: raw) {
      return date
    }
    return ISO8601DateFormatter().date(from: raw)
  }

  public static func extractCapacitiesUUIDLinks(from markdown: String, excluding selfId: String) -> [String] {
    guard let regex = uuidRegex else {
      return []
    }
    let ns = markdown as NSString
    let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
    var ids = Set<String>()
    let selfLower = selfId.lowercased()
    for m in matches {
      let id = ns.substring(with: m.range).lowercased()
      if id != selfLower {
        ids.insert(id)
      }
    }
    return ids.sorted()
  }

  private static func friendlyBuiltInName(_ structureId: String) -> String {
    switch structureId {
    case "RootPage": return "Page"
    case "RootDailyNote": return "DailyNote"
    case "RootTask": return "Task"
    case "RootAIChat": return "AIChat"
    case "MediaWebResource": return "Weblink"
    case "MediaImage": return "Image"
    case "RootQuery": return "Query"
    default: return structureId
    }
  }
}
