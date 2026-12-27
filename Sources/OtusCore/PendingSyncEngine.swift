import Foundation

/// Applies queued Create Hub, Append Section, Merge, and Trash changes to Capacities API 2.0
/// by exact UUID.
/// Safety invariant: for any Merge pair (`mergeAppend` + `trash`), the append to the target note
/// ALWAYS runs first — the source note is NEVER moved to Trash if the append failed.
public enum PendingSyncEngine {
  private enum SyncValidationError: Error, LocalizedError {
    case missingTargetStructureId
    case missingTargetNoteId
    case emptyMarkdown(PendingActionKind)

    var errorDescription: String? {
      switch self {
      case .missingTargetStructureId:
        return "Missing target structure ID for hub creation."
      case .missingTargetNoteId:
        return "Missing target note ID for append."
      case .emptyMarkdown(let kind):
        return "Markdown content is empty for \(kind.label.lowercased())."
      }
    }
  }

  public static func groupActions(_ actions: [PendingAction]) -> [PendingActionGroup] {
    var result: [PendingActionGroup] = []
    var seenPairs = Set<String>()

    for action in actions {
      if let pairId = action.pairGroupId {
        guard seenPairs.insert(pairId).inserted else { continue }
        let members = actions.filter { $0.pairGroupId == pairId }
        let mergePart = members.first { $0.kind == .mergeAppend }
        let trashPart = members.first { $0.kind == .trash }
        let lead = mergePart ?? action
        let isSynced = members.allSatisfy { $0.status == .synced }
        let err = mergePart?.lastError ?? trashPart?.lastError
        let syncedDay = members.compactMap(\.syncedDay).max()

        result.append(PendingActionGroup(
          id: pairId,
          kind: lead.kind,
          isMerge: lead.kind == .mergeAppend,
          sourceNoteId: lead.sourceNoteId,
          sourceTitle: lead.sourceTitle,
          sourceObjectType: lead.sourceObjectType,
          targetNoteId: lead.targetNoteId,
          targetTitle: lead.targetTitle,
          targetObjectType: lead.targetObjectType,
          targetStructureId: lead.targetStructureId,
          appendMarkdown: mergePart?.appendMarkdown ?? lead.appendMarkdown,
          createdDay: lead.createdDay,
          syncedDay: syncedDay,
          isSynced: isSynced,
          lastError: err,
          actions: members
        ))
      } else {
        result.append(PendingActionGroup(
          id: action.id,
          kind: action.kind,
          isMerge: action.kind == .mergeAppend,
          sourceNoteId: action.sourceNoteId,
          sourceTitle: action.sourceTitle,
          sourceObjectType: action.sourceObjectType,
          targetNoteId: action.targetNoteId,
          targetTitle: action.targetTitle,
          targetObjectType: action.targetObjectType,
          targetStructureId: action.targetStructureId,
          appendMarkdown: action.appendMarkdown,
          createdDay: action.createdDay,
          syncedDay: action.syncedDay,
          isSynced: action.status == .synced,
          lastError: action.lastError,
          actions: [action]
        ))
      }
    }

    return result
  }

  public static func syncPending(
    actions: [PendingAction],
    client: CapacitiesAPIClient,
    store: SQLiteStore,
    today: CalendarDay = .today()
  ) async -> PendingSyncReport {
    let pending = actions.filter { $0.status == .pending }
    var syncedIds: [String] = []
    var failedItems: [(id: String, reason: String)] = []
    var failedPairGroups = Set<String>()

    // 1. Run hub creations first
    let hubs = pending.filter { $0.kind == .createHub }
    for action in hubs {
      let idempotencyKey = "otus-hub-\(action.id)"
      do {
        guard let structureId = action.targetStructureId, !structureId.isEmpty else {
          throw SyncValidationError.missingTargetStructureId
        }
        let body = action.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.createHub)
        }
        _ = try await client.createObjectMarkdown(
          structureId: structureId,
          markdown: body,
          idempotencyKey: idempotencyKey
        )
        try store.markPendingActionSynced(id: action.id, on: today)
        syncedIds.append(action.id)
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: action.id, error: msg)
        failedItems.append((action.id, msg))
      }
    }

    // 2. Run section appends
    let appends = pending.filter { $0.kind == .appendSection }
    for action in appends {
      let idempotencyKey = "otus-append-\(action.id)"
      do {
        guard let targetId = action.targetNoteId, !targetId.isEmpty else {
          throw SyncValidationError.missingTargetNoteId
        }
        let body = action.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.appendSection)
        }
        try await client.appendBlocksMarkdown(
          objectId: targetId,
          markdown: "\n\n\(body)",
          idempotencyKey: idempotencyKey
        )
        try store.invalidateCachedBody(id: targetId)
        try store.markPendingActionSynced(id: action.id, on: today)
        syncedIds.append(action.id)
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: action.id, error: msg)
        failedItems.append((action.id, msg))
      }
    }

    // 3. Run all merge appends BEFORE any trash action
    let merges = pending.filter { $0.kind == .mergeAppend }
    for action in merges {
      let idempotencyKey = "otus-merge-\(action.id)"
      do {
        guard let targetId = action.targetNoteId, !targetId.isEmpty else {
          throw SyncValidationError.missingTargetNoteId
        }
        let body = action.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.mergeAppend)
        }
        try await client.appendBlocksMarkdown(
          objectId: targetId,
          markdown: "\n\n\(body)",
          idempotencyKey: idempotencyKey
        )
        try store.invalidateCachedBody(id: targetId)
        try store.markPendingActionSynced(id: action.id, on: today)
        syncedIds.append(action.id)
      } catch {
        let msg = error.localizedDescription
        if let pairId = action.pairGroupId {
          failedPairGroups.insert(pairId)
        }
        try? store.setPendingActionError(id: action.id, error: msg)
        failedItems.append((action.id, msg))
      }
    }

    // 4. Run trash actions (skipping any whose paired merge append failed!)
    let trashes = pending.filter { $0.kind == .trash }
    for action in trashes {
      if let pairId = action.pairGroupId, failedPairGroups.contains(pairId) {
        let msg = "Skipped Trash because merging into target failed."
        try? store.setPendingActionError(id: action.id, error: msg)
        failedItems.append((action.id, msg))
        continue
      }

      do {
        do {
          try await client.deleteObject(id: action.sourceNoteId, hardDelete: false)
        } catch CapacitiesAPIError.notFound {
          // Already deleted in Capacities — mark synced cleanly
        }
        try store.markCachedObjectDeleted(id: action.sourceNoteId)
        try store.markPendingActionSynced(id: action.id, on: today)
        syncedIds.append(action.id)
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: action.id, error: msg)
        failedItems.append((action.id, msg))
      }
    }

    return PendingSyncReport(syncedIds: syncedIds, failedItems: failedItems)
  }
}
