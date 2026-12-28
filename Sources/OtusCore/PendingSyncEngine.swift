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
    case selfMerge
    case chainedMerge
    case trashedTarget

    var errorDescription: String? {
      switch self {
      case .missingTargetStructureId:
        return "Missing target structure ID for hub creation."
      case .missingTargetNoteId:
        return "Missing target note ID for append."
      case .emptyMarkdown(let kind):
        return "Markdown content is empty for \(kind.label.lowercased())."
      case .selfMerge:
        return "Cannot merge a note into itself."
      case .chainedMerge:
        return "Cannot merge into a note that is itself queued to merge elsewhere."
      case .trashedTarget:
        return "Cannot append or merge into a note that is queued for Trash."
      }
    }
  }

  public static func groupActions(_ actions: [PendingAction]) -> [PendingActionGroup] {
    var membersByPairId: [String: [PendingAction]] = [:]
    for action in actions {
      if let pairId = action.pairGroupId {
        membersByPairId[pairId, default: []].append(action)
      }
    }

    var result: [PendingActionGroup] = []
    var seenPairs = Set<String>()

    for action in actions {
      if let pairId = action.pairGroupId {
        guard seenPairs.insert(pairId).inserted else { continue }
        let members = membersByPairId[pairId] ?? [action]
        let mergePart = members.first { $0.kind == .mergeAppend }
        let trashPart = members.first { $0.kind == .trash }
        let lead = mergePart ?? action
        let isSynced = members.allSatisfy { $0.status == .synced }
        let appendSynced = (mergePart?.status == .synced)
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
          actions: members,
          appendSynced: appendSynced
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
          actions: [action],
          appendSynced: action.kind == .mergeAppend && action.status == .synced
        ))
      }
    }

    return result
  }

  public static func syncPending(
    actions: [PendingAction],
    client: CapacitiesAPIClient,
    store: SQLiteStore,
    today: CalendarDay = .today(),
    pacingDelayNs: UInt64 = 0,
    onProgress: (@Sendable (SyncProgress) -> Void)? = nil
  ) async -> PendingSyncReport {
    let pending = actions
      .enumerated()
      .filter { $0.element.status == .pending }
      .sorted { lhs, rhs in
        if lhs.element.createdDay != rhs.element.createdDay {
          return lhs.element.createdDay < rhs.element.createdDay
        }
        return lhs.offset < rhs.offset
      }
      .map(\.element)

    let totalCount = pending.count
    var processedCount = 0
    var syncedIds: [String] = []
    var failedItems: [(id: String, reason: String)] = []
    var failedPairGroups = Set<String>()
    var succeededAppendTargetIds = Set<String>()
    var hasAttemptedRemote = false

    func emitProgress(_ phase: String) {
      onProgress?(SyncProgress(phase: phase, completed: processedCount, total: totalCount))
    }

    func waitForPacingIfNeeded() async throws {
      try Task.checkCancellation()
      if hasAttemptedRemote && pacingDelayNs > 0 {
        try await Task.sleep(nanoseconds: pacingDelayNs)
        try Task.checkCancellation()
      }
      hasAttemptedRemote = true
    }

    func activePendingSnapshot(forSpaceId spaceId: String?) -> [PendingAction] {
      let scope = (spaceId?.isEmpty == false) ? spaceId : nil
      let live = (try? store.loadPendingActions(forSpaceId: scope))?.filter { $0.status == .pending } ?? []
      return live
    }

    func liveActionIfStillPending(_ action: PendingAction) -> PendingAction? {
      guard let live = try? store.loadPendingAction(id: action.id) else {
        return nil
      }
      guard live.status == .pending else {
        return nil
      }
      return live
    }

    // 1. Run hub creations first
    let hubs = pending.filter { $0.kind == .createHub }
    for action in hubs {
      if Task.isCancelled { break }
      guard let current = liveActionIfStillPending(action) else {
        processedCount += 1
        continue
      }
      emitProgress("Syncing \(processedCount + 1) of \(totalCount): \(current.kind.label)…")
      let idempotencyKey = "otus-hub-\(current.id)"
      do {
        guard let structureId = current.targetStructureId, !structureId.isEmpty else {
          throw SyncValidationError.missingTargetStructureId
        }
        let body = current.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.createHub)
        }
        try await waitForPacingIfNeeded()
        _ = try await client.createObjectMarkdown(
          structureId: structureId,
          markdown: body,
          idempotencyKey: idempotencyKey
        )
        try store.markPendingActionSynced(id: current.id, on: today)
        syncedIds.append(current.id)
      } catch is CancellationError {
        break
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
      }
      processedCount += 1
      emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
    }

    // 2. Run section appends
    let appends = pending.filter { $0.kind == .appendSection }
    for action in appends {
      if Task.isCancelled { break }
      guard let current = liveActionIfStillPending(action) else {
        processedCount += 1
        continue
      }
      emitProgress("Syncing \(processedCount + 1) of \(totalCount): \(current.kind.label)…")
      let idempotencyKey = "otus-append-\(current.id)"
      do {
        guard let targetId = current.targetNoteId, !targetId.isEmpty else {
          throw SyncValidationError.missingTargetNoteId
        }
        let livePending = activePendingSnapshot(forSpaceId: current.spaceId)
        let activeTrashTargets = Set(livePending.filter { $0.kind == .trash }.map(\.sourceNoteId))
        let activeMergeSources = Set(livePending.filter { $0.kind == .mergeAppend }.map(\.sourceNoteId))
        if activeTrashTargets.contains(targetId) || activeMergeSources.contains(targetId) {
          throw SyncValidationError.trashedTarget
        }
        let body = current.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.appendSection)
        }
        try await waitForPacingIfNeeded()
        try await client.appendBlocksMarkdown(
          objectId: targetId,
          markdown: "\n\n\(body)",
          idempotencyKey: idempotencyKey
        )
        succeededAppendTargetIds.insert(targetId)
        try store.markPendingActionSynced(id: current.id, on: today)
        syncedIds.append(current.id)
        try? store.invalidateCachedBody(id: targetId)
      } catch is CancellationError {
        break
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
      }
      processedCount += 1
      emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
    }

    // 3. Run all merge appends BEFORE any trash action
    let merges = pending.filter { $0.kind == .mergeAppend }
    for action in merges {
      if Task.isCancelled { break }
      guard let current = liveActionIfStillPending(action) else {
        processedCount += 1
        continue
      }
      emitProgress("Syncing \(processedCount + 1) of \(totalCount): \(current.kind.label)…")
      let idempotencyKey = "otus-merge-\(current.id)"
      do {
        guard let targetId = current.targetNoteId, !targetId.isEmpty else {
          throw SyncValidationError.missingTargetNoteId
        }
        if targetId == current.sourceNoteId {
          throw SyncValidationError.selfMerge
        }
        let livePending = activePendingSnapshot(forSpaceId: current.spaceId)
        let activeMergeSources = Set(livePending.filter { $0.kind == .mergeAppend }.map(\.sourceNoteId))
        let activeTrashSources = Set(livePending.filter { $0.kind == .trash }.map(\.sourceNoteId))
        if activeMergeSources.contains(targetId) {
          throw SyncValidationError.chainedMerge
        }
        if activeTrashSources.contains(targetId) {
          throw SyncValidationError.trashedTarget
        }
        let body = current.appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
          throw SyncValidationError.emptyMarkdown(.mergeAppend)
        }
        try await waitForPacingIfNeeded()
        try await client.appendBlocksMarkdown(
          objectId: targetId,
          markdown: "\n\n\(body)",
          idempotencyKey: idempotencyKey
        )
        succeededAppendTargetIds.insert(targetId)
        try store.markPendingActionSynced(id: current.id, on: today)
        syncedIds.append(current.id)
        try? store.invalidateCachedBody(id: targetId)
      } catch is CancellationError {
        if let pairId = current.pairGroupId {
          failedPairGroups.insert(pairId)
        }
        break
      } catch {
        let msg = error.localizedDescription
        if let pairId = current.pairGroupId {
          failedPairGroups.insert(pairId)
        }
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
      }
      processedCount += 1
      emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
    }

    // 4. Run trash actions (skipping any whose paired merge append failed OR that are targeted by an append/merge!)
    let trashes = pending.filter { $0.kind == .trash }
    for action in trashes {
      if Task.isCancelled { break }
      guard let current = liveActionIfStillPending(action) else {
        processedCount += 1
        continue
      }
      emitProgress("Syncing \(processedCount + 1) of \(totalCount): \(current.kind.label)…")
      if let pairId = current.pairGroupId, failedPairGroups.contains(pairId) {
        let msg = "Skipped Trash because merging into target failed."
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
        processedCount += 1
        emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
        continue
      }

      let livePending = activePendingSnapshot(forSpaceId: current.spaceId)
      let activeAppendTargets = Set(
        livePending
          .filter { $0.kind == .mergeAppend || $0.kind == .appendSection }
          .compactMap(\.targetNoteId)
      )
      if activeAppendTargets.contains(current.sourceNoteId) || succeededAppendTargetIds.contains(current.sourceNoteId) {
        let msg = "Skipped Trash because a pending merge or section append targets this note."
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
        processedCount += 1
        emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
        continue
      }

      do {
        try await waitForPacingIfNeeded()
        do {
          try await client.deleteObject(id: current.sourceNoteId, hardDelete: false)
        } catch CapacitiesAPIError.notFound {
          // Already deleted in Capacities — mark synced cleanly
        }
        try store.markPendingActionSynced(id: current.id, on: today)
        syncedIds.append(current.id)
        try? store.markCachedObjectDeleted(id: current.sourceNoteId)
      } catch is CancellationError {
        break
      } catch {
        let msg = error.localizedDescription
        try? store.setPendingActionError(id: current.id, error: msg)
        failedItems.append((current.id, msg))
      }
      processedCount += 1
      emitProgress("Synced \(syncedIds.count) of \(totalCount)…")
    }

    if !Task.isCancelled && totalCount > 0 {
      emitProgress(
        failedItems.isEmpty
          ? "Synced \(syncedIds.count) changes"
          : "Finished with \(failedItems.count) issue\(failedItems.count == 1 ? "" : "s")"
      )
    }

    return PendingSyncReport(syncedIds: syncedIds, failedItems: failedItems)
  }
}
