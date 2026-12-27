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
    try store.saveStructures(structures)

    let typeNameById = Dictionary(uniqueKeysWithValues: structures.map { ($0.id, $0.title) })
    let nowISO = ISO8601DateFormatter().string(from: Date())

    let shouldDoIncremental = !forceFull
      && existingSpace?.id == remoteSpace.id
      && existingSpace?.lastFullSyncISO != nil
      && (existingSpace?.lastDeltaSyncISO ?? existingSpace?.lastFullSyncISO) != nil

    if shouldDoIncremental, let sinceISO = existingSpace?.lastDeltaSyncISO ?? existingSpace?.lastFullSyncISO {
      onProgress(SyncProgress(phase: "Checking edits since last sync…"))
      var changed: [(summary: CapacitiesObjectSummary, objectType: String, collections: [String])] = []
      var cursor: String? = nil

      repeat {
        let page = try await client.listObjectsModifiedSince(fromISO: sinceISO, mode: "lastUpdated", cursor: cursor, pageSize: 100)
        for item in page.results {
          let typeName = typeNameById[item.structureId] ?? friendlyBuiltInName(item.structureId)
          changed.append((item, typeName, []))
        }
        cursor = page.hasMore ? page.nextCursor : nil
        onProgress(SyncProgress(phase: "Syncing \(changed.count) updated objects…", completed: changed.count, total: changed.count))
      } while cursor != nil

      if !changed.isEmpty {
        try store.upsertObjectSummaries(changed, invalidateBodies: true)
      }

      let updatedSpace = CapacitiesSpace(
        id: remoteSpace.id,
        title: remoteSpace.title,
        lastFullSyncISO: existingSpace?.lastFullSyncISO,
        lastDeltaSyncISO: nowISO
      )
      try store.saveSpace(updatedSpace)

      return IndexSyncSummary(
        space: updatedSpace,
        structureCount: structures.count,
        syncedObjectCount: changed.count,
        wasIncremental: true
      )
    }

    // Full space index sync across all content structures
    if let existingSpace, existingSpace.id != remoteSpace.id {
      try store.clearCapacitiesCache()
    }

    let contentStructures = structures.filter { !$0.isSystemMetaStructure }
    var allEntries: [(summary: CapacitiesObjectSummary, objectType: String, collections: [String])] = []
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
      repeat {
        if requestCount > 0 && requestCount % 24 == 0 {
          try await Task.sleep(for: .milliseconds(350))
        }
        let page = try await client.listObjects(structureId: structure.id, cursor: cursor, pageSize: 100)
        requestCount += 1
        for item in page.results {
          allEntries.append((item, structure.title, []))
        }
        cursor = page.hasMore ? page.nextCursor : nil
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

    let enriched = allEntries.map { entry in
      (entry.summary, entry.objectType, Array(collectionMembers[entry.summary.id] ?? []).sorted())
    }

    try store.upsertObjectSummaries(enriched, invalidateBodies: false)

    let updatedSpace = CapacitiesSpace(
      id: remoteSpace.id,
      title: remoteSpace.title,
      lastFullSyncISO: nowISO,
      lastDeltaSyncISO: nowISO
    )
    try store.saveSpace(updatedSpace)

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

    var backlinkIds: [String] = []
    if let blResp = try? await client.fetchBacklinks(id: note.id, pageSize: 100) {
      backlinkIds = blResp.results.map(\.id)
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

    let all = try store.loadCachedNotes()
    return all.first { $0.id == note.id }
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

      let mdResp = try await client.fetchObjectMarkdown(id: note.id)
      let outbound = extractCapacitiesUUIDLinks(from: mdResp.markdown, excluding: note.id)
      try store.saveHydratedObject(
        id: note.id,
        structureId: mdResp.structureId,
        objectType: note.objectType,
        fallbackTitle: note.title,
        rawMarkdown: mdResp.markdown,
        inboundLinkIds: note.inboundLinks,
        outboundLinkIds: outbound
      )
      hydrated += 1

      if idx < pending.count - 1 && pacingNanoseconds > 0 {
        try await Task.sleep(nanoseconds: pacingNanoseconds)
      }
    }

    onProgress(SyncProgress(phase: "Cached \(hydrated) notes offline", completed: pending.count, total: pending.count))
    return hydrated
  }

  // MARK: - Helpers

  public static func extractCapacitiesUUIDLinks(from markdown: String, excluding selfId: String) -> [String] {
    guard let regex = try? NSRegularExpression(
      pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
    ) else {
      return []
    }
    let ns = markdown as NSString
    let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
    var ids = Set<String>()
    let selfLower = selfId.lowercased()
    for m in matches {
      let id = ns.substring(with: m.range)
      if id.lowercased() != selfLower {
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
