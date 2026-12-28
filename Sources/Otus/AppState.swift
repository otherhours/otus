import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import OtusCore

enum OtusSection: String, CaseIterable, Identifiable {
  case queue
  case proposals
  case pending
  case done

  var id: String { rawValue }

  var title: String {
    switch self {
    case .queue: return "Queue"
    case .proposals: return "Proposals"
    case .pending: return "Pending"
    case .done: return "Done"
    }
  }

  var icon: String {
    switch self {
    case .queue: return "tray"
    case .proposals: return "sparkles"
    case .pending: return "arrow.triangle.2.circlepath"
    case .done: return "checkmark.circle"
    }
  }
}

struct UndoEntry {
  let noteId: String
  let previousDecision: NoteDecision?
  var createdActionIds: [String] = []
  var recreatePendingActions: [PendingAction] = []
}

struct UndoSnapshot {
  let label: String
  let entries: [UndoEntry]
  var decrementsSessionCount: Int = 1

  init(
    label: String,
    entries: [UndoEntry],
    decrementsSessionCount: Int = 1
  ) {
    self.label = label
    self.entries = entries
    self.decrementsSessionCount = decrementsSessionCount
  }

  init(
    label: String,
    noteId: String,
    previousDecision: NoteDecision?,
    createdActionIds: [String] = [],
    restoredAsSkippedRemoved: Bool = true,
    extraDecisions: [(noteId: String, previousDecision: NoteDecision?)] = [],
    recreatePendingActions: [PendingAction] = [],
    decrementsSessionCount: Bool = true
  ) {
    var list = [UndoEntry(
      noteId: noteId,
      previousDecision: previousDecision,
      createdActionIds: createdActionIds,
      recreatePendingActions: recreatePendingActions
    )]
    for extra in extraDecisions {
      list.append(UndoEntry(noteId: extra.noteId, previousDecision: extra.previousDecision))
    }
    self.label = label
    self.entries = list
    self.decrementsSessionCount = decrementsSessionCount ? 1 : 0
  }
}

@Observable
@MainActor
final class AppState {
  private let persistentStore: SQLiteStore
  private var store: SQLiteStore
  private var isSampleMode: Bool = false
  private var storeContextGeneration = UUID()
  private var warmCacheTask: Task<Void, Never>? = nil
  private var warmCacheGeneration: UUID? = nil
  private var duplicateRefreshTask: Task<Void, Never>? = nil
  private var selectionHydrationTask: Task<Void, Never>? = nil
  private var pendingSyncTask: Task<Void, Never>? = nil

  // Persistent DB Warning (shown as a non-dismissible banner when disk SQLite fails to open)
  var databaseFallbackWarning: String? = nil

  // Navigation & Sheets
  var selectedSection: OtusSection = .queue
  var showSidebar: Bool = true
  var showShortcutsSheet: Bool = false
  var showConnectSheet: Bool = false
  var showExportMirrorSheet: Bool = false
  var showSyncConfirmation: Bool = false

  // Capacities Connection & Sync State
  var hasSavedToken: Bool = false
  var connectedSpace: CapacitiesSpace? = nil
  var isSyncingIndex: Bool = false
  var isSyncingPending: Bool = false
  var isWarmingCache: Bool = false
  var isExportingMirror: Bool = false
  var syncProgress: SyncProgress? = nil
  var warmCacheProgress: SyncProgress? = nil
  var activeProgress: SyncProgress? { syncProgress ?? warmCacheProgress }
  var hydratingNoteIds: Set<String> = []

  var currentSpaceId: String? {
    connectedSpace?.id ?? vaultSource?.spaceId
  }

  // Local SQLite Mirror
  var vaultSource: VaultSource? = nil
  var notes: [VaultNote] = []
  var notesById: [String: VaultNote] = [:]
  var structures: [CapacitiesStructure] = []
  var duplicates: [DuplicatePair] = []
  var lastMirrorExportResult: MirrorExportResult? = nil
  var lastMirrorExportURL: URL? = nil

  // Queue, Decisions, Proposals & Pending Sync Actions
  let dailyGoal: Int = 10
  var queueViewMode: QueueViewMode = .overview
  var queueSearchQuery: String = ""
  var queueSort: QueueSortOrder = .priority
  var selectedFilter: QueueFilter = .all
  var decisions: [String: NoteDecision] = [:]
  var skippedIds: Set<String> = []
  var allActions: [PendingAction] = []
  var proposals: [ProposalRecord] = []
  var queue: [QueueCandidate] = []
  var filterCounts: [QueueFilter: Int] = [:]
  var pinnedCandidateId: String? = nil
  var selectedCandidateIds: Set<String> = []
  var isEditingQueueDraft: Bool = false
  var hasPendingQueueResort: Bool = false
  var sessionReviewedCount: Int = 0
  var nextGoalThreshold: Int = 10
  var showGoalMilestoneBanner: Bool = false

  var selectedCandidateId: String? {
    get { pinnedCandidateId }
    set { pinnedCandidateId = newValue }
  }

  var displayedQueue: [QueueCandidate] {
    PruningEngine.filterAndSortQueue(
      queue,
      query: queueSearchQuery,
      sort: queueSort,
      notesById: notesById,
      today: .today()
    )
  }

  var todayReviewedCount: Int {
    let today = CalendarDay.today()
    return decisions.values.filter { $0.decidedDay == today && $0.status != .skipped }.count
  }

  var skippedDecisionCount: Int {
    decisions.values.filter { $0.status == .skipped }.count
  }

  var reworkCount: Int {
    decisions.values.filter { $0.status == .rework }.count
  }

  // Undo & Toast
  var undoStack: [UndoSnapshot] = []
  var statusMessage: String? = nil
  var statusAccentIsWarning: Bool = false
  var toastActionLabel: String? = nil
  var toastAction: (() -> Void)? = nil
  private var toastClearTask: Task<Void, Never>? = nil

  var canUndo: Bool { !undoStack.isEmpty }
  var undoTitle: String {
    if let last = undoStack.last { return "Undo \(last.label)" }
    return "Undo"
  }

  var pendingActions: [PendingAction] {
    allActions.filter { $0.status == .pending }
  }

  var syncedActions: [PendingAction] {
    allActions.filter { $0.status == .synced }
  }

  private var allActionGroups: [PendingActionGroup] {
    PendingSyncEngine.groupActions(allActions)
  }

  var pendingGroups: [PendingActionGroup] {
    allActionGroups.filter { !$0.isSynced }
  }

  var syncedGroups: [PendingActionGroup] {
    allActionGroups.filter(\.isSynced)
  }

  var syncConfirmationMessage: String {
    var mergeWithTrash = 0
    var halfSyncedMerge = 0
    var mergeAppendOnly = 0
    var appendCount = 0
    var createHubCount = 0
    var trashOnlyCount = 0

    for group in pendingGroups {
      switch group.kind {
      case .mergeAppend:
        if group.appendSynced && !group.isSynced {
          halfSyncedMerge += 1
        } else if group.actions.contains(where: { $0.kind == .trash }) {
          mergeWithTrash += 1
        } else {
          mergeAppendOnly += 1
        }
      case .appendSection:
        appendCount += 1
      case .createHub:
        createHubCount += 1
      case .trash:
        trashOnlyCount += 1
      }
    }

    var parts: [String] = []
    if createHubCount > 0 {
      parts.append("\(createHubCount) new hub page\(createHubCount == 1 ? "" : "s") will be created")
    }
    if appendCount > 0 {
      parts.append("\(appendCount) section\(appendCount == 1 ? "" : "s") will be appended to existing notes")
    }
    if mergeAppendOnly > 0 {
      parts.append("\(mergeAppendOnly) merge\(mergeAppendOnly == 1 ? "" : "s") will append text without trashing the source")
    }
    if mergeWithTrash > 0 {
      parts.append("\(mergeWithTrash) merge\(mergeWithTrash == 1 ? "" : "s") will append text first, then move the old note to recoverable Capacities Trash")
    }
    if halfSyncedMerge > 0 {
      parts.append("\(halfSyncedMerge) already-merged note\(halfSyncedMerge == 1 ? "" : "s") will finish moving to recoverable Capacities Trash (text was already appended)")
    }
    if trashOnlyCount > 0 {
      parts.append("\(trashOnlyCount) standalone note\(trashOnlyCount == 1 ? "" : "s") will move to recoverable Capacities Trash")
    }
    return parts.isEmpty ? "No pending changes to sync." : parts.joined(separator: ". ") + "."
  }

  var pendingProposals: [ProposalRecord] {
    proposals.filter { $0.status == .pending }
  }

  var reviewedProposals: [ProposalRecord] {
    proposals.filter { $0.status == .approved || $0.status == .skipped }
  }

  var rejectedProposals: [ProposalRecord] {
    proposals.filter { $0.status == .rejected }
  }

  var pendingProposalCount: Int {
    pendingProposals.count
  }

  private var effectiveStructures: [CapacitiesStructure] {
    if !structures.isEmpty { return structures }
    var seen = Set<String>()
    var derived: [CapacitiesStructure] = []
    for note in notes {
      guard let structureId = note.structureId, !structureId.isEmpty else { continue }
      guard seen.insert(structureId).inserted else { continue }
      derived.append(CapacitiesStructure(
        id: structureId,
        title: note.objectType,
        pluralName: note.objectType
      ))
    }
    return derived
  }

  var currentCandidate: QueueCandidate? {
    let visible = displayedQueue
    if let pinnedCandidateId,
       let pinned = visible.first(where: { $0.id == pinnedCandidateId }) {
      return pinned
    }
    if isEditingQueueDraft,
       let pinnedCandidateId,
       let pinned = queue.first(where: { $0.id == pinnedCandidateId }) {
      return pinned
    }
    return visible.first
  }

  func toggleQueueViewMode() {
    queueViewMode = queueViewMode == .overview ? .focus : .overview
  }

  func selectCandidate(_ id: String?) {
    pinnedCandidateId = id
    if let id {
      selectedCandidateIds = [id]
    } else {
      selectedCandidateIds.removeAll()
    }
    hydrateUpcomingCandidates()
  }

  func stepCandidate(delta: Int) {
    let visible = displayedQueue
    guard !visible.isEmpty else { return }
    let currentIdx = currentCandidate.flatMap { cur in visible.firstIndex(where: { $0.id == cur.id }) } ?? 0
    let targetIdx = max(0, min(visible.count - 1, currentIdx + delta))
    selectCandidate(visible[targetIdx].id)
  }

  var hydratedBodyCount: Int {
    notes.filter(\.hasLoadedBody).count
  }

  init() {
    var dbFallbackWarning: String? = nil
    let initialStore: SQLiteStore
    do {
      let dbURL = try SQLiteStore.defaultDatabaseURL(appName: "Otus")
      initialStore = try SQLiteStore(url: dbURL)
    } catch {
      dbFallbackWarning = "Could not open local database — changes won't persist: \(error.localizedDescription)"
      initialStore = try! SQLiteStore(url: nil)
    }
    self.persistentStore = initialStore
    self.store = initialStore
    self.databaseFallbackWarning = dbFallbackWarning

    hasSavedToken = (KeychainTokenStore.loadToken() != nil)
    connectedSpace = try? store.loadSpace()
    reloadState()
    resetGoalThresholdForCurrentCount()
    loadFromLocalSQLiteCache()
    if let dbFallbackWarning {
      showToast(dbFallbackWarning, warning: true)
    }
  }

  // MARK: - Load & Rebuild

  func reloadState() {
    do {
      let spaceId = isSampleMode ? nil : currentSpaceId
      decisions = try store.loadDecisions(forSpaceId: spaceId)
      allActions = try store.loadPendingActions(forSpaceId: spaceId)
      proposals = try store.loadProposals()
      rebuildQueue()
    } catch {
      showToast("Database error: \(error.localizedDescription)", warning: true)
    }
  }

  func loadFromLocalSQLiteCache(
    preserveOrder: Bool = false,
    reloadDecisionsAndActions: Bool = false,
    recomputeDuplicates: Bool = true
  ) {
    guard !isSampleMode else { return }
    do {
      connectedSpace = try store.loadSpace()
      structures = try store.loadStructures()
      if reloadDecisionsAndActions {
        let spaceId = currentSpaceId
        decisions = try store.loadDecisions(forSpaceId: spaceId)
        allActions = try store.loadPendingActions(forSpaceId: spaceId)
        proposals = try store.loadProposals()
      }
      let cached = try store.loadCachedNotes()
      guard let space = connectedSpace, !cached.isEmpty else {
        if reloadDecisionsAndActions {
          rebuildQueue(preserveOrder: preserveOrder)
        }
        return
      }

      vaultSource = VaultSource(
        name: space.title,
        kind: .capacitiesAPI,
        spaceId: space.id,
        loadedAt: Date(),
        noteCount: cached.count,
        hydratedCount: cached.filter(\.hasLoadedBody).count,
        lastSyncISO: space.lastDeltaSyncISO ?? space.lastFullSyncISO
      )
      notes = cached
      notesById = Dictionary(uniqueKeysWithValues: cached.map { ($0.id, $0) })
      if recomputeDuplicates {
        duplicates = VaultLoader.detectLikelyDuplicates(in: cached)
      }
      rebuildQueue(preserveOrder: preserveOrder)
      if recomputeDuplicates == false {
        scheduleDuplicateRefresh(delayMs: 400)
      }
      hydrateUpcomingCandidates()
    } catch {
      showToast("Cache load error: \(error.localizedDescription)", warning: true)
    }
  }

  func selectFilter(_ filter: QueueFilter) {
    selectedFilter = filter
    pinnedCandidateId = nil
    selectedCandidateIds.removeAll()
    rebuildQueue(preserveOrder: false)
    hydrateUpcomingCandidates()
  }

  func setEditingQueueDraft(_ editing: Bool) {
    let wasEditing = isEditingQueueDraft
    isEditingQueueDraft = editing
    if wasEditing && !editing {
      let pinnedNoLongerEligible = pinnedCandidateId.map {
        decisions[$0] != nil || skippedIds.contains($0)
      } ?? false
      if hasPendingQueueResort || pinnedNoLongerEligible {
        rebuildQueue(preserveOrder: false)
      }
    }
  }

  func rebuildQueue(preserveOrder: Bool = false) {
    filterCounts = PruningEngine.filterCounts(
      notes: notes,
      duplicates: duplicates,
      decisions: decisions,
      skippedIds: skippedIds,
      today: .today()
    )
    let freshQueue = PruningEngine.buildQueue(
      notes: notes,
      duplicates: duplicates,
      decisions: decisions,
      skippedIds: skippedIds,
      filter: selectedFilter,
      today: .today()
    )

    if (preserveOrder || isEditingQueueDraft) && !queue.isEmpty {
      let freshById = Dictionary(uniqueKeysWithValues: freshQueue.map { ($0.id, $0) })
      var updatedOrder: [QueueCandidate] = []
      var seen = Set<String>()
      for existing in queue {
        if let updated = freshById[existing.id] {
          updatedOrder.append(updated)
          seen.insert(existing.id)
        } else if isEditingQueueDraft
                    && existing.id == pinnedCandidateId
                    && decisions[existing.id] == nil
                    && !skippedIds.contains(existing.id) {
          // Keep the actively-edited candidate pinned only while it remains undecided/unskipped.
          let refreshedNote = notesById[existing.note.id] ?? existing.note
          updatedOrder.append(QueueCandidate(
            note: refreshedNote,
            flag: existing.flag,
            reason: existing.reason,
            priorityScore: existing.priorityScore,
            duplicatePartnerId: existing.duplicatePartnerId,
            duplicatePartnerTitle: existing.duplicatePartnerTitle,
            duplicateReason: existing.duplicateReason,
            overlapPercent: existing.overlapPercent
          ))
          seen.insert(existing.id)
        }
      }
      for item in freshQueue where !seen.contains(item.id) {
        updatedOrder.append(item)
      }
      hasPendingQueueResort = updatedOrder.map(\.id) != freshQueue.map(\.id)
      queue = updatedOrder
    } else {
      hasPendingQueueResort = false
      queue = freshQueue
    }

    let visibleIds = Set(displayedQueue.map(\.id))
    selectedCandidateIds = selectedCandidateIds.intersection(visibleIds)

    if let pinned = pinnedCandidateId, queue.contains(where: { $0.id == pinned }) {
      // keep existing pin
    } else {
      pinnedCandidateId = displayedQueue.first?.id ?? queue.first?.id
    }
    if selectedCandidateIds.isEmpty, let pinned = pinnedCandidateId, visibleIds.contains(pinned) {
      selectedCandidateIds = [pinned]
    }
  }

  func resetSkipped() {
    let skippedNotes = decisions.values.filter { $0.status == .skipped }.map(\.noteId)
    do {
      if !skippedNotes.isEmpty {
        try store.inTransaction {
          for noteId in skippedNotes {
            try store.deleteDecision(noteId: noteId)
          }
        }
        for noteId in skippedNotes {
          decisions.removeValue(forKey: noteId)
        }
      }
      skippedIds = []
      rebuildQueue()
      hydrateUpcomingCandidates()
      showToast("Brought skipped notes back into the queue")
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func dismissGoalMilestoneBanner() {
    showGoalMilestoneBanner = false
  }

  func continuePastDailyGoal() {
    nextGoalThreshold = todayReviewedCount + dailyGoal
    showGoalMilestoneBanner = false
    hydrateUpcomingCandidates()
  }

  private func resetGoalThresholdForCurrentCount() {
    let done = todayReviewedCount
    nextGoalThreshold = ((done / dailyGoal) + 1) * dailyGoal
    showGoalMilestoneBanner = false
  }

  private func checkDailyGoalMilestone() {
    if todayReviewedCount >= nextGoalThreshold {
      showGoalMilestoneBanner = true
    }
  }

  // MARK: - Core 4 Decisions (+ Skip & Restore)

  func keepNote(_ note: VaultNote) {
    let today = CalendarDay.today()
    let prev = decisions[note.id]
    let decision = NoteDecision(
      noteId: note.id,
      noteTitle: note.title,
      noteObjectType: note.objectType,
      status: .kept,
      detail: "Worth keeping as-is",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.saveDecision(decision)
      decisions[note.id] = decision
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Keep",
        noteId: note.id,
        previousDecision: prev,
        createdActionIds: [],
        restoredAsSkippedRemoved: true
      ))
      showToast("Kept \"\(shortTitle(note.title))\"", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func keepBoth(_ first: VaultNote, _ second: VaultNote) {
    let today = CalendarDay.today()
    let prevFirst = decisions[first.id]
    let prevSecond = decisions[second.id]
    let firstDecision = NoteDecision(
      noteId: first.id,
      noteTitle: first.title,
      noteObjectType: first.objectType,
      status: .kept,
      detail: "Kept both (not a duplicate of \"\(second.title)\")",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    let secondDecision = NoteDecision(
      noteId: second.id,
      noteTitle: second.title,
      noteObjectType: second.objectType,
      status: .kept,
      detail: "Kept both (not a duplicate of \"\(first.title)\")",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.inTransaction {
        try store.saveDecision(firstDecision)
        try store.saveDecision(secondDecision)
      }
      decisions[first.id] = firstDecision
      decisions[second.id] = secondDecision
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Keep Both",
        noteId: first.id,
        previousDecision: prevFirst,
        createdActionIds: [],
        restoredAsSkippedRemoved: true,
        extraDecisions: [(noteId: second.id, previousDecision: prevSecond)]
      ))
      showToast("Kept both notes", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func markRework(_ note: VaultNote, note reworkText: String, openInCapacitiesAfter: Bool) {
    let today = CalendarDay.today()
    let prev = decisions[note.id]
    let clean = reworkText.trimmingCharacters(in: .whitespacesAndNewlines)
    let decision = NoteDecision(
      noteId: note.id,
      noteTitle: note.title,
      noteObjectType: note.objectType,
      status: .rework,
      detail: clean.isEmpty ? "Opened in Capacities to rework" : clean,
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.saveDecision(decision)
      decisions[note.id] = decision
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      if openInCapacitiesAfter {
        openInCapacities(note)
      }

      pushUndo(UndoSnapshot(
        label: "Rework",
        noteId: note.id,
        previousDecision: prev,
        createdActionIds: [],
        restoredAsSkippedRemoved: true
      ))
      showToast("Moved to Needs Rework", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  @discardableResult
  func queueMerge(
    source: VaultNote,
    into target: VaultNote,
    appendMarkdown: String,
    allowUnhydrated: Bool = false
  ) -> Bool {
    if let reason = mergeBlockReason(source: source, target: target) {
      showToast(reason, warning: true)
      return false
    }

    let liveSource = notesById[source.id] ?? source
    let liveTarget = notesById[target.id] ?? target

    if !liveSource.hasLoadedBody && !allowUnhydrated {
      hydrateNoteIfNeeded(liveSource.id, force: true)
      showToast("Cannot merge until \"\(shortTitle(liveSource.title))\" text finishes loading.", warning: true)
      return false
    }

    let today = CalendarDay.today()
    let pairId = UUID().uuidString
    let cleanBody = appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let finalMarkdown: String
    if cleanBody.isEmpty {
      do {
        finalMarkdown = try PruningEngine.composeMergeMarkdownChecked(
          source: liveSource,
          noteToKeep: "",
          day: today,
          allowUnhydrated: allowUnhydrated
        )
      } catch {
        showToast(error.localizedDescription, warning: true)
        return false
      }
    } else {
      finalMarkdown = cleanBody
    }

    let mergeAction = PendingAction(
      kind: .mergeAppend,
      pairGroupId: pairId,
      sourceNoteId: liveSource.id,
      sourceTitle: liveSource.title,
      sourceObjectType: liveSource.objectType,
      targetNoteId: liveTarget.id,
      targetTitle: liveTarget.title,
      targetObjectType: liveTarget.objectType,
      appendMarkdown: finalMarkdown,
      createdDay: today,
      spaceId: currentSpaceId
    )
    let trashAction = PendingAction(
      kind: .trash,
      pairGroupId: pairId,
      sourceNoteId: liveSource.id,
      sourceTitle: liveSource.title,
      sourceObjectType: liveSource.objectType,
      targetNoteId: liveTarget.id,
      targetTitle: liveTarget.title,
      targetObjectType: liveTarget.objectType,
      createdDay: today,
      spaceId: currentSpaceId
    )

    let prev = decisions[liveSource.id]
    let decision = NoteDecision(
      noteId: liveSource.id,
      noteTitle: liveSource.title,
      noteObjectType: liveSource.objectType,
      status: .merged,
      detail: "Merged into \"\(liveTarget.title)\"",
      targetNoteId: liveTarget.id,
      decidedDay: today,
      spaceId: currentSpaceId
    )

    do {
      try store.commitMerge(
        decision: decision,
        mergeAction: mergeAction,
        trashAction: trashAction
      )
      decisions[liveSource.id] = decision
      allActions = try store.loadPendingActions(forSpaceId: isSampleMode ? nil : currentSpaceId)
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Merge",
        noteId: liveSource.id,
        previousDecision: prev,
        createdActionIds: [mergeAction.id, trashAction.id],
        restoredAsSkippedRemoved: true
      ))
      showToast("Queued merge into \"\(shortTitle(liveTarget.title))\"", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
      return true
    } catch {
      showToast(error.localizedDescription, warning: true)
      return false
    }
  }

  @discardableResult
  func queueTrash(_ note: VaultNote) -> Bool {
    if let reason = trashBlockReason(for: note.id) {
      showToast(reason, warning: true)
      return false
    }

    let today = CalendarDay.today()
    let trashAction = PendingAction(
      kind: .trash,
      sourceNoteId: note.id,
      sourceTitle: note.title,
      sourceObjectType: note.objectType,
      createdDay: today,
      spaceId: currentSpaceId
    )
    let prev = decisions[note.id]
    let decision = NoteDecision(
      noteId: note.id,
      noteTitle: note.title,
      noteObjectType: note.objectType,
      status: .trashed,
      detail: "Queued for Capacities Trash",
      decidedDay: today,
      spaceId: currentSpaceId
    )

    do {
      try store.commitTrash(decision: decision, trashAction: trashAction)
      decisions[note.id] = decision
      allActions = try store.loadPendingActions(forSpaceId: isSampleMode ? nil : currentSpaceId)
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Trash",
        noteId: note.id,
        previousDecision: prev,
        createdActionIds: [trashAction.id],
        restoredAsSkippedRemoved: true
      ))
      showToast("Queued \"\(shortTitle(note.title))\" for Trash", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
      return true
    } catch {
      showToast(error.localizedDescription, warning: true)
      return false
    }
  }

  func skipNote(_ note: VaultNote) {
    skipCandidate(note)
  }

  func skipCandidate(_ note: VaultNote) {
    let today = CalendarDay.today()
    let prev = decisions[note.id]
    let decision = NoteDecision(
      noteId: note.id,
      noteTitle: note.title,
      noteObjectType: note.objectType,
      status: .skipped,
      detail: "Skipped for later",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.saveDecision(decision)
      decisions[note.id] = decision
      skippedIds.remove(note.id)
      selectedCandidateIds.remove(note.id)
      rebuildQueue()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Skip",
        noteId: note.id,
        previousDecision: prev,
        decrementsSessionCount: false
      ))
      showToast("Skipped \"\(shortTitle(note.title))\"", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  // MARK: - Bulk Actions (Overview Multi-Select)

  @discardableResult
  func bulkKeep(_ ids: Set<String>) -> Int {
    let targets = displayedQueue.compactMap { candidate -> VaultNote? in
      guard ids.contains(candidate.id), decisions[candidate.id] == nil else { return nil }
      return notesById[candidate.id] ?? candidate.note
    }
    guard !targets.isEmpty else { return 0 }

    let today = CalendarDay.today()
    var newDecisions: [NoteDecision] = []
    var entries: [UndoEntry] = []
    newDecisions.reserveCapacity(targets.count)
    entries.reserveCapacity(targets.count)

    for note in targets {
      entries.append(UndoEntry(noteId: note.id, previousDecision: decisions[note.id]))
      newDecisions.append(NoteDecision(
        noteId: note.id,
        noteTitle: note.title,
        noteObjectType: note.objectType,
        status: .kept,
        detail: "Kept (bulk action)",
        decidedDay: today,
        spaceId: currentSpaceId
      ))
    }

    do {
      try store.commitBulkDecisions(newDecisions)
      for d in newDecisions {
        decisions[d.noteId] = d
        selectedCandidateIds.remove(d.noteId)
      }
      sessionReviewedCount += newDecisions.count
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Keep \(newDecisions.count) Notes",
        entries: entries,
        decrementsSessionCount: newDecisions.count
      ))
      showToast("Kept \(newDecisions.count) note\(newDecisions.count == 1 ? "" : "s")", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
      return newDecisions.count
    } catch {
      showToast(error.localizedDescription, warning: true)
      return 0
    }
  }

  @discardableResult
  func bulkSkip(_ ids: Set<String>) -> Int {
    let targets = displayedQueue.compactMap { candidate -> VaultNote? in
      guard ids.contains(candidate.id), decisions[candidate.id] == nil else { return nil }
      return notesById[candidate.id] ?? candidate.note
    }
    guard !targets.isEmpty else { return 0 }

    let today = CalendarDay.today()
    var newDecisions: [NoteDecision] = []
    var entries: [UndoEntry] = []
    newDecisions.reserveCapacity(targets.count)
    entries.reserveCapacity(targets.count)

    for note in targets {
      entries.append(UndoEntry(noteId: note.id, previousDecision: decisions[note.id]))
      newDecisions.append(NoteDecision(
        noteId: note.id,
        noteTitle: note.title,
        noteObjectType: note.objectType,
        status: .skipped,
        detail: "Skipped for later (bulk action)",
        decidedDay: today,
        spaceId: currentSpaceId
      ))
    }

    do {
      try store.commitBulkDecisions(newDecisions)
      for d in newDecisions {
        decisions[d.noteId] = d
        skippedIds.remove(d.noteId)
        selectedCandidateIds.remove(d.noteId)
      }
      rebuildQueue()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Skip \(newDecisions.count) Notes",
        entries: entries,
        decrementsSessionCount: 0
      ))
      showToast("Skipped \(newDecisions.count) note\(newDecisions.count == 1 ? "" : "s")", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
      return newDecisions.count
    } catch {
      showToast(error.localizedDescription, warning: true)
      return 0
    }
  }

  @discardableResult
  func bulkTrash(_ ids: Set<String>) -> (queued: Int, blocked: Int) {
    let targets = displayedQueue.compactMap { candidate -> VaultNote? in
      guard ids.contains(candidate.id), decisions[candidate.id] == nil else { return nil }
      return notesById[candidate.id] ?? candidate.note
    }
    guard !targets.isEmpty else { return (0, 0) }

    let today = CalendarDay.today()
    var newDecisions: [NoteDecision] = []
    var newActions: [PendingAction] = []
    var entries: [UndoEntry] = []
    var blocked = 0

    for note in targets {
      if trashBlockReason(for: note.id) != nil {
        blocked += 1
        continue
      }
      let action = PendingAction(
        kind: .trash,
        sourceNoteId: note.id,
        sourceTitle: note.title,
        sourceObjectType: note.objectType,
        createdDay: today,
        spaceId: currentSpaceId
      )
      newActions.append(action)
      entries.append(UndoEntry(
        noteId: note.id,
        previousDecision: decisions[note.id],
        createdActionIds: [action.id]
      ))
      newDecisions.append(NoteDecision(
        noteId: note.id,
        noteTitle: note.title,
        noteObjectType: note.objectType,
        status: .trashed,
        detail: "Queued for Capacities Trash (bulk action)",
        decidedDay: today,
        spaceId: currentSpaceId
      ))
    }

    guard !newDecisions.isEmpty else {
      showToast("All \(blocked) selected note\(blocked == 1 ? "" : "s") are blocked from Trash (active merge target or already queued).", warning: true)
      return (0, blocked)
    }

    do {
      try store.commitBulkTrash(decisions: newDecisions, trashActions: newActions)
      for d in newDecisions {
        decisions[d.noteId] = d
        selectedCandidateIds.remove(d.noteId)
      }
      allActions = try store.loadPendingActions(forSpaceId: isSampleMode ? nil : currentSpaceId)
      sessionReviewedCount += newDecisions.count
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Trash \(newDecisions.count) Notes",
        entries: entries,
        decrementsSessionCount: newDecisions.count
      ))
      let msg = blocked > 0
        ? "Queued \(newDecisions.count) for Trash (\(blocked) blocked merge target\(blocked == 1 ? "" : "s") skipped)"
        : "Queued \(newDecisions.count) note\(newDecisions.count == 1 ? "" : "s") for Trash"
      showToast(msg, actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
      return (newDecisions.count, blocked)
    } catch {
      showToast(error.localizedDescription, warning: true)
      return (0, blocked)
    }
  }

  func restoreDecisionToQueue(_ decision: NoteDecision) {
    let hasSyncedTrash = allActions.contains {
      $0.status == .synced
        && $0.kind == .trash
        && $0.sourceNoteId.caseInsensitiveCompare(decision.noteId) == .orderedSame
    }
    let hasSyncedMerge = allActions.contains {
      $0.status == .synced
        && $0.kind == .mergeAppend
        && $0.sourceNoteId.caseInsensitiveCompare(decision.noteId) == .orderedSame
    }
    if hasSyncedTrash {
      showToast("This note has already been synced to Trash in Capacities.", warning: true)
      return
    }
    if hasSyncedMerge {
      showToast("Cannot return \"\(shortTitle(decision.noteTitle))\" to Queue — its text was already merged into the target note.", warning: true)
      return
    }

    let pendingDeleteIds = allActions
      .filter {
        $0.status == .pending
          && $0.sourceNoteId.caseInsensitiveCompare(decision.noteId) == .orderedSame
      }
      .map(\.id)

    do {
      try store.restoreDecisionAndClearPending(
        sourceNoteId: decision.noteId,
        deletePendingIds: pendingDeleteIds
      )
      skippedIds.remove(decision.noteId)
      reloadState()
      hydrateNoteIfNeeded(decision.noteId)
      showToast("Put \"\(shortTitle(decision.noteTitle))\" back in Queue")
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func markReworkDone(_ decision: NoteDecision) {
    let today = CalendarDay.today()
    let prev = decisions[decision.noteId]
    let updated = NoteDecision(
      noteId: decision.noteId,
      noteTitle: decision.noteTitle,
      noteObjectType: decision.noteObjectType,
      status: .kept,
      detail: "Reworked and kept",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.saveDecision(updated)
      decisions[decision.noteId] = updated
      rebuildQueue()
      pushUndo(UndoSnapshot(
        label: "Rework Done",
        noteId: decision.noteId,
        previousDecision: prev,
        createdActionIds: [],
        restoredAsSkippedRemoved: false,
        decrementsSessionCount: false
      ))
      showToast("Marked \"\(shortTitle(decision.noteTitle))\" as Kept", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func trashFromRework(_ decision: NoteDecision) {
    if let reason = trashBlockReason(for: decision.noteId) {
      showToast(reason, warning: true)
      return
    }

    let today = CalendarDay.today()
    let prev = decisions[decision.noteId]
    let trashAction = PendingAction(
      kind: .trash,
      sourceNoteId: decision.noteId,
      sourceTitle: decision.noteTitle,
      sourceObjectType: decision.noteObjectType,
      createdDay: today,
      spaceId: currentSpaceId
    )
    let updated = NoteDecision(
      noteId: decision.noteId,
      noteTitle: decision.noteTitle,
      noteObjectType: decision.noteObjectType,
      status: .trashed,
      detail: "Queued for Capacities Trash",
      decidedDay: today,
      spaceId: currentSpaceId
    )
    do {
      try store.commitTrash(decision: updated, trashAction: trashAction)
      decisions[decision.noteId] = updated
      allActions = try store.loadPendingActions(forSpaceId: isSampleMode ? nil : currentSpaceId)
      rebuildQueue()
      pushUndo(UndoSnapshot(
        label: "Trash",
        noteId: decision.noteId,
        previousDecision: prev,
        createdActionIds: [trashAction.id],
        restoredAsSkippedRemoved: false,
        decrementsSessionCount: false
      ))
      showToast("Queued \"\(shortTitle(decision.noteTitle))\" for Trash", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func discardPendingGroup(_ group: PendingActionGroup) {
    if group.appendSynced && !group.isSynced {
      showToast("Cannot cancel — text was already appended to the target note. Retry Sync to finish Trash.", warning: true)
      return
    }

    do {
      let proposalIds = Set(group.actions.compactMap { Self.proposalId(from: $0.id) })
      let actionIds = group.actions.filter { $0.status == .pending }.map(\.id)
      // Only restore the decision when this group actually trashes the source note,
      // so discarding a merge-without-trash, appendSection, or createHub never wipes
      // an unrelated decision.
      let restoresDecision = group.kind == .trash
        || group.actions.contains(where: { $0.kind == .trash })
      var didRestore = false
      var didResetProposal = false

      try store.inTransaction {
        let shouldClearDecision: String?
        if restoresDecision,
           let d = decisions[group.sourceNoteId],
           d.status == .trashed || d.status == .merged {
          shouldClearDecision = group.sourceNoteId
          didRestore = true
        } else {
          shouldClearDecision = nil
        }

        try store.discardPendingActions(
          actionIds: actionIds,
          clearDecisionForSourceNoteId: shouldClearDecision
        )

        if !proposalIds.isEmpty {
          let spaceId = isSampleMode ? nil : currentSpaceId
          let remainingPending = try store.loadPendingActions(forSpaceId: spaceId)
            .filter { $0.status == .pending }
          for pid in proposalIds {
            let stillHasPending = remainingPending.contains { Self.proposalId(from: $0.id) == pid }
            if !stillHasPending {
              try store.updateProposalStatus(id: pid, status: .pending, reviewedDay: nil)
              didResetProposal = true
            }
          }
        }
      }

      reloadState()
      if didRestore {
        showToast("Cancelled change and returned note to Queue")
      } else if didResetProposal {
        showToast("Removed pending change and returned proposal to Review")
      } else {
        showToast("Removed pending change.")
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  private static func proposalId(from actionId: String) -> String? {
    guard actionId.hasPrefix("proposal-") else { return nil }
    let rest = actionId.dropFirst("proposal-".count)
    for suffix in ["-append", "-hub", "-merge", "-trash"] {
      if rest.hasSuffix(suffix) {
        let base = String(rest.dropLast(suffix.count))
        return base.isEmpty ? nil : base
      }
    }
    return nil
  }

  func isNoteTrashedOrMerged(_ noteId: String) -> Bool {
    let status = decisions[noteId]?.status
      ?? decisions.first(where: { $0.key.caseInsensitiveCompare(noteId) == .orderedSame })?.value.status
    return status == .trashed || status == .merged
  }

  func isPendingTrashSource(_ noteId: String) -> Bool {
    allActions.contains {
      $0.status == .pending
        && $0.kind == .trash
        && $0.sourceNoteId.caseInsensitiveCompare(noteId) == .orderedSame
    }
  }

  func isActiveMergeTarget(_ noteId: String) -> Bool {
    allActions.contains {
      $0.status == .pending
        && ($0.kind == .mergeAppend || $0.kind == .appendSection)
        && ($0.targetNoteId?.caseInsensitiveCompare(noteId) == .orderedSame)
    }
  }

  func isActiveMergeSource(_ noteId: String) -> Bool {
    let hasPendingMerge = allActions.contains {
      $0.status == .pending
        && $0.kind == .mergeAppend
        && $0.sourceNoteId.caseInsensitiveCompare(noteId) == .orderedSame
    }
    if hasPendingMerge { return true }
    let status = decisions[noteId]?.status
      ?? decisions.first(where: { $0.key.caseInsensitiveCompare(noteId) == .orderedSame })?.value.status
    return status == .merged
  }

  func mergeBlockReason(source: VaultNote, target: VaultNote) -> String? {
    if source.id.caseInsensitiveCompare(target.id) == .orderedSame {
      return "A note cannot be merged into itself."
    }
    if isNoteTrashedOrMerged(target.id) || isPendingTrashSource(target.id) {
      return "Cannot merge into \"\(shortTitle(target.title))\" — it is already queued for Trash or Merge."
    }
    if isNoteTrashedOrMerged(source.id) || isPendingTrashSource(source.id) {
      return "\"\(shortTitle(source.title))\" is already queued for Trash or Merge."
    }
    if isActiveMergeSource(target.id) {
      return "Chained merges aren't supported — \"\(shortTitle(target.title))\" is already merging into another note."
    }
    if isActiveMergeTarget(source.id) {
      return "Chained merges aren't supported — another pending change already targets \"\(shortTitle(source.title))\"."
    }
    return nil
  }

  func trashBlockReason(for noteId: String) -> String? {
    if isActiveMergeTarget(noteId) {
      return "Cannot Trash this note because another pending Merge or Append targets it. Cancel that pending change first."
    }
    if isPendingTrashSource(noteId) {
      return "This note is already queued for Trash."
    }
    return nil
  }

  // MARK: - Mirror & Proposals

  func revealMirrorFolder() {
    guard let url = lastMirrorExportURL else { return }
    NSWorkspace.shared.open(url)
  }

  func exportCursorMirror(options: MirrorExportOptions) {
    guard !isExportingMirror else { return }
    guard !notes.isEmpty else {
      showToast("Load notes or connect Capacities before exporting a mirror.", warning: true)
      return
    }

    let panel = NSOpenPanel()
    panel.title = "Export Mirror Workspace"
    panel.message = "Choose a folder for the read-only Markdown mirror, graph index, rules, and prompts."
    panel.prompt = "Export Mirror"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false

    guard panel.runModal() == .OK, let folderURL = panel.url else { return }

    let snapshotNotes = notes
    let snapshotStructures = effectiveStructures
    let snapshotDuplicates = duplicates
    let snapshotDecisions = decisions
    let snapshotSpace = connectedSpace
    let today = CalendarDay.today()

    isExportingMirror = true
    showExportMirrorSheet = false
    syncProgress = SyncProgress(phase: "Exporting mirror…")

    Task { [weak self] in
      guard let self else { return }
      let result: Result<MirrorExportResult, Error> = await Task.detached(priority: .userInitiated) {
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }
        do {
          let exported = try MirrorExporter.exportMirror(
            notes: snapshotNotes,
            structures: snapshotStructures,
            duplicates: snapshotDuplicates,
            decisions: snapshotDecisions,
            space: snapshotSpace,
            options: options,
            to: folderURL,
            today: today
          )
          return .success(exported)
        } catch {
          return .failure(error)
        }
      }.value

      self.isExportingMirror = false
      self.syncProgress = nil
      switch result {
      case .success(let exported):
        self.lastMirrorExportResult = exported
        self.lastMirrorExportURL = exported.outputURL
        let folderName = exported.outputURL.lastPathComponent
        self.showToast(
          "Exported \(exported.exportedNoteCount.formatted()) notes to \(folderName)",
          actionLabel: "Reveal"
        ) {
          NSWorkspace.shared.open(exported.outputURL)
        }
      case .failure(let error):
        self.showToast("Mirror export failed: \(error.localizedDescription)", warning: true)
      }
    }
  }

  func importProposalsJSON() {
    guard !notes.isEmpty else {
      showToast("Load notes or connect Capacities before importing proposals.", warning: true)
      return
    }

    let panel = NSOpenPanel()
    panel.title = "Import Proposals JSON"
    panel.message = "Pick proposals.json generated inside your exported mirror workspace."
    panel.prompt = "Import"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.json]
    panel.directoryURL = lastMirrorExportURL?.appendingPathComponent("proposals")

    guard panel.runModal() == .OK, let fileURL = panel.url else { return }

    let scoped = fileURL.startAccessingSecurityScopedResource()
    defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }

    do {
      let existingIds = Set(proposals.map(\.id))
      let report = try ProposalImporter.importProposals(
        from: fileURL,
        notes: notes,
        structures: effectiveStructures,
        decisions: decisions,
        existingIds: existingIds,
        today: .today()
      )
      if !report.imported.isEmpty {
        try store.saveProposals(report.imported)
      }
      proposals = try store.loadProposals()
      selectedSection = .proposals

      var parts: [String] = []
      let validCount = report.imported.filter { $0.validationError == nil }.count
      parts.append("Imported \(validCount) proposal\(validCount == 1 ? "" : "s")")
      if report.warningCount > 0 {
        parts.append("\(report.warningCount) warning\(report.warningCount == 1 ? "" : "s")")
      }
      if report.rejectedCount > 0 {
        parts.append("\(report.rejectedCount) rejected")
      }
      if report.skippedDuplicateCount > 0 {
        parts.append("\(report.skippedDuplicateCount) duplicate\(report.skippedDuplicateCount == 1 ? "" : "s") skipped")
      }
      let hasWarning = report.rejectedCount > 0 && validCount == 0
      showToast(parts.joined(separator: " · "), warning: hasWarning)
    } catch {
      showToast("Import failed: \(error.localizedDescription)", warning: true)
    }
  }

  func approveProposal(_ proposal: ProposalRecord, includeTrash: Bool? = nil) {
    guard proposal.status == .pending else {
      showToast("This proposal has already been reviewed.", warning: true)
      return
    }
    guard proposal.validationError == nil else {
      showToast("Cannot approve a proposal with a validation error.", warning: true)
      return
    }
    let today = CalendarDay.today()

    do {
      switch proposal.kind {
      case .appendSection:
        guard let targetId = proposal.targetNoteId, !targetId.isEmpty else {
          showToast("Append proposal is missing a target note.", warning: true)
          return
        }
        if isNoteTrashedOrMerged(targetId) || isPendingTrashSource(targetId) {
          showToast("Target note is already trashed or merged in Otus.", warning: true)
          return
        }
        if let sourceId = proposal.sourceNoteId, !sourceId.isEmpty,
           (isNoteTrashedOrMerged(sourceId) || isPendingTrashSource(sourceId)) {
          showToast("Source note is already trashed or merged in Otus.", warning: true)
          return
        }
        let targetNote = notesById[targetId]
        let sourceNote = proposal.sourceNoteId.flatMap { notesById[$0] }
        let targetType = targetNote?.objectType ?? proposal.targetObjectType ?? "Page"
        let action = PendingAction(
          id: "proposal-\(proposal.id)-append",
          kind: .appendSection,
          sourceNoteId: proposal.sourceNoteId ?? targetId,
          sourceTitle: proposal.sourceNoteTitle ?? sourceNote?.title ?? proposal.targetNoteTitle ?? targetNote?.title ?? proposal.title,
          sourceObjectType: sourceNote?.objectType ?? targetType,
          targetNoteId: targetId,
          targetTitle: proposal.targetNoteTitle ?? targetNote?.title ?? proposal.title,
          targetObjectType: targetType,
          appendMarkdown: proposal.markdown,
          createdDay: today,
          spaceId: currentSpaceId
        )
        try store.approveProposalTransaction(
          proposalId: proposal.id,
          reviewedDay: today,
          pendingActions: [action],
          decision: nil
        )
        reloadState()
        showToast(
          "Queued append to \"\(shortTitle(action.targetTitle ?? proposal.title))\"",
          actionLabel: "Pending"
        ) { [weak self] in
          self?.selectedSection = .pending
        }

      case .createHub:
        guard let structureId = proposal.targetStructureId, !structureId.isEmpty else {
          showToast("Hub proposal is missing a target structure.", warning: true)
          return
        }
        let objectType = proposal.targetObjectType ?? "Page"
        let action = PendingAction(
          id: "proposal-\(proposal.id)-hub",
          kind: .createHub,
          sourceNoteId: proposal.id,
          sourceTitle: proposal.title,
          sourceObjectType: objectType,
          targetNoteId: nil,
          targetTitle: proposal.title,
          targetObjectType: objectType,
          appendMarkdown: proposal.markdown,
          createdDay: today,
          targetStructureId: structureId,
          spaceId: currentSpaceId
        )
        try store.approveProposalTransaction(
          proposalId: proposal.id,
          reviewedDay: today,
          pendingActions: [action],
          decision: nil
        )
        reloadState()
        showToast(
          "Queued new hub \"\(shortTitle(proposal.title))\"",
          actionLabel: "Pending"
        ) { [weak self] in
          self?.selectedSection = .pending
        }

      case .mergeAppend:
        guard let sourceId = proposal.sourceNoteId, !sourceId.isEmpty,
              let targetId = proposal.targetNoteId, !targetId.isEmpty else {
          showToast("Merge proposal needs both a source and target note.", warning: true)
          return
        }
        let shouldTrash = includeTrash ?? proposal.includeTrash
        if sourceId.caseInsensitiveCompare(targetId) == .orderedSame {
          showToast("A note cannot be merged into itself.", warning: true)
          return
        }
        if isNoteTrashedOrMerged(sourceId) || isPendingTrashSource(sourceId) {
          showToast("Source note is already trashed or merged in Otus.", warning: true)
          return
        }
        if isNoteTrashedOrMerged(targetId) || isPendingTrashSource(targetId) {
          showToast("Target note is already trashed or merged in Otus.", warning: true)
          return
        }
        if isActiveMergeSource(targetId) {
          showToast("Chained merges aren't supported — target note is already merging into another note.", warning: true)
          return
        }
        if shouldTrash && isActiveMergeTarget(sourceId) {
          showToast("Cannot Trash source note — another pending Merge or Append targets it.", warning: true)
          return
        }
        let sourceNote = notesById[sourceId]
        let targetNote = notesById[targetId]
        let sourceTitle = proposal.sourceNoteTitle ?? sourceNote?.title ?? proposal.title
        let sourceType = sourceNote?.objectType ?? proposal.targetObjectType ?? "Page"
        let targetTitle = proposal.targetNoteTitle ?? targetNote?.title ?? targetId
        let targetType = targetNote?.objectType ?? proposal.targetObjectType ?? "Page"
        let pairId = UUID().uuidString

        let mergeAction = PendingAction(
          id: "proposal-\(proposal.id)-merge",
          kind: .mergeAppend,
          pairGroupId: pairId,
          sourceNoteId: sourceId,
          sourceTitle: sourceTitle,
          sourceObjectType: sourceType,
          targetNoteId: targetId,
          targetTitle: targetTitle,
          targetObjectType: targetType,
          appendMarkdown: proposal.markdown,
          createdDay: today,
          spaceId: currentSpaceId
        )
        var pendingActions = [mergeAction]
        var decision: NoteDecision? = nil

        if shouldTrash {
          let trashAction = PendingAction(
            id: "proposal-\(proposal.id)-trash",
            kind: .trash,
            pairGroupId: pairId,
            sourceNoteId: sourceId,
            sourceTitle: sourceTitle,
            sourceObjectType: sourceType,
            targetNoteId: targetId,
            targetTitle: targetTitle,
            targetObjectType: targetType,
            createdDay: today,
            spaceId: currentSpaceId
          )
          pendingActions.append(trashAction)

          decision = NoteDecision(
            noteId: sourceId,
            noteTitle: sourceTitle,
            noteObjectType: sourceType,
            status: .merged,
            detail: "Merged into \"\(targetTitle)\" (from proposal)",
            targetNoteId: targetId,
            decidedDay: today,
            spaceId: currentSpaceId
          )
        }

        try store.approveProposalTransaction(
          proposalId: proposal.id,
          reviewedDay: today,
          pendingActions: pendingActions,
          decision: decision
        )
        reloadState()
        let toastMsg = shouldTrash
          ? "Queued merge + Trash into \"\(shortTitle(targetTitle))\""
          : "Queued merge append into \"\(shortTitle(targetTitle))\""
        showToast(toastMsg, actionLabel: "Pending") { [weak self] in
          self?.selectedSection = .pending
        }

      case .rework:
        guard let noteId = proposal.sourceNoteId ?? proposal.targetNoteId, !noteId.isEmpty else {
          showToast("Rework proposal is missing a note ID.", warning: true)
          return
        }
        if isNoteTrashedOrMerged(noteId) {
          showToast("Note is already trashed or merged in Otus.", warning: true)
          return
        }
        let note = notesById[noteId]
        let noteTitle = note?.title ?? proposal.sourceNoteTitle ?? proposal.targetNoteTitle ?? proposal.title
        let noteType = note?.objectType ?? proposal.targetObjectType ?? "Page"
        let trimmedRationale = proposal.rationale.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMarkdown = proposal.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail: String
        if trimmedMarkdown.isEmpty {
          detail = trimmedRationale.isEmpty ? proposal.title : trimmedRationale
        } else {
          let preview = trimmedMarkdown.count > 400
            ? String(trimmedMarkdown.prefix(399)) + "…"
            : trimmedMarkdown
          detail = trimmedRationale.isEmpty ? preview : "\(trimmedRationale)\n\n\(preview)"
        }
        let decision = NoteDecision(
          noteId: noteId,
          noteTitle: noteTitle,
          noteObjectType: noteType,
          status: .rework,
          detail: detail,
          decidedDay: today,
          spaceId: currentSpaceId
        )
        try store.approveProposalTransaction(
          proposalId: proposal.id,
          reviewedDay: today,
          pendingActions: [],
          decision: decision
        )
        reloadState()
        showToast("Moved \"\(shortTitle(noteTitle))\" to Needs Rework", actionLabel: "Done") { [weak self] in
          self?.selectedSection = .done
        }
      }
    } catch {
      reloadState()
      showToast(error.localizedDescription, warning: true)
    }
  }

  func skipProposal(_ proposal: ProposalRecord) {
    do {
      try store.updateProposalStatus(id: proposal.id, status: .skipped, reviewedDay: .today())
      proposals = try store.loadProposals()
      showToast("Skipped proposal")
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func clearProposals(status: ProposalStatus) {
    do {
      try store.deleteProposals(status: status)
      proposals = try store.loadProposals()
      showToast("Cleared \(status.label.lowercased()) proposals")
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func canOpenInCapacities(noteId: String) -> Bool {
    guard let spaceId = vaultSource?.spaceId ?? connectedSpace?.id,
          !spaceId.isEmpty,
          UUID(uuidString: noteId) != nil else {
      return false
    }
    return true
  }

  func openNoteInCapacities(noteId: String) {
    if let note = notesById[noteId] {
      openInCapacities(note)
      return
    }
    if let spaceId = vaultSource?.spaceId ?? connectedSpace?.id,
       !spaceId.isEmpty,
       UUID(uuidString: noteId) != nil,
       let deepURL = URL(string: "capacities://\(spaceId)/\(noteId)") {
      if NSWorkspace.shared.open(deepURL) {
        return
      }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(noteId, forType: .string)
      showToast("Couldn't open Capacities desktop (is it installed?) — copied note ID instead", warning: true)
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(noteId, forType: .string)
    showToast("Copied note ID — search in Capacities to open it")
  }

  // MARK: - Undo

  func undoLastAction() {
    guard let snap = undoStack.popLast() else { return }
    let batchEntries = snap.entries.map {
      (
        noteId: $0.noteId,
        previousDecision: $0.previousDecision,
        deletePendingIds: $0.createdActionIds,
        recreatePendingActions: $0.recreatePendingActions
      )
    }
    do {
      try store.applyBatchUndo(batchEntries)
      for entry in snap.entries {
        skippedIds.remove(entry.noteId)
      }
      sessionReviewedCount = max(0, sessionReviewedCount - snap.decrementsSessionCount)
      if let firstId = snap.entries.first?.noteId {
        pinnedCandidateId = firstId
        selectedCandidateIds = Set(snap.entries.map(\.noteId))
      }
      reloadState()
      hydrateUpcomingCandidates()
      if todayReviewedCount < nextGoalThreshold {
        showGoalMilestoneBanner = false
      }
      showToast("Undid \(snap.label)")
    } catch {
      showToast("Undo failed: \(error.localizedDescription)", warning: true)
    }
  }

  private func pushUndo(_ snapshot: UndoSnapshot) {
    undoStack.append(snapshot)
    if undoStack.count > 30 {
      undoStack.removeFirst()
    }
  }

  // MARK: - Capacities API Sync

  func connectWithToken(_ rawToken: String) {
    let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      showToast("Paste your Capacities API token first.", warning: true)
      return
    }
    do {
      try KeychainTokenStore.saveToken(trimmed)
      if isSampleMode {
        storeContextGeneration = UUID()
        store = persistentStore
        isSampleMode = false
        resetTransientStateForSpaceChange()
      }
      hasSavedToken = true
      showConnectSheet = false
      syncCapacitiesIndex(forceFull: true)
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func disconnectCapacities(clearCache: Bool) {
    cancelWarmCache()
    let wasSampleMode = isSampleMode
    storeContextGeneration = UUID()
    KeychainTokenStore.deleteToken()
    hasSavedToken = false
    store = persistentStore
    isSampleMode = false
    if clearCache {
      try? store.clearCapacitiesCache()
      connectedSpace = nil
      vaultSource = nil
      notes = []
      notesById = [:]
      structures = []
      duplicates = []
      queue = []
      filterCounts = [:]
      decisions = [:]
      allActions = []
      proposals = []
      resetTransientStateForSpaceChange()
    } else if wasSampleMode {
      resetTransientStateForSpaceChange()
      vaultSource = nil
      notes = []
      notesById = [:]
      structures = []
      duplicates = []
      queue = []
      filterCounts = [:]
      decisions = [:]
      allActions = []
      proposals = []
      connectedSpace = try? store.loadSpace()
      loadFromLocalSQLiteCache(reloadDecisionsAndActions: true)
      resetGoalThresholdForCurrentCount()
    }
    showToast(clearCache ? "Disconnected and cleared local cache" : "Removed token from Keychain (local cache kept)")
  }

  private func resetTransientStateForSpaceChange() {
    duplicateRefreshTask?.cancel()
    duplicateRefreshTask = nil
    selectionHydrationTask?.cancel()
    selectionHydrationTask = nil
    pendingSyncTask?.cancel()
    pendingSyncTask = nil
    undoStack.removeAll()
    skippedIds.removeAll()
    hydratingNoteIds.removeAll()
    isSyncingIndex = false
    isSyncingPending = false
    syncProgress = nil
    warmCacheProgress = nil
    pinnedCandidateId = nil
    selectedCandidateIds.removeAll()
    queueSearchQuery = ""
    hasPendingQueueResort = false
    isEditingQueueDraft = false
    showSyncConfirmation = false
    showGoalMilestoneBanner = false
    lastMirrorExportResult = nil
    lastMirrorExportURL = nil
    sessionReviewedCount = 0
  }

  func syncCapacitiesIndex(forceFull: Bool = false) {
    guard !isSyncingIndex else { return }
    guard let token = KeychainTokenStore.loadToken() else {
      showConnectSheet = true
      return
    }

    cancelWarmCache()
    if isSampleMode {
      storeContextGeneration = UUID()
      store = persistentStore
      isSampleMode = false
      resetTransientStateForSpaceChange()
    }

    let previousSpaceId = connectedSpace?.id
    let contextGen = storeContextGeneration
    isSyncingIndex = true
    syncProgress = SyncProgress(phase: "Connecting to Capacities…")
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    Task { [weak self] in
      guard let self else { return }
      do {
        let summary = try await CapacitiesSyncEngine.syncIndex(
          client: client,
          store: localStore,
          forceFull: forceFull
        ) { progress in
          Task { @MainActor [weak self] in
            guard let self, self.storeContextGeneration == contextGen else { return }
            self.syncProgress = progress
          }
        }
        guard self.storeContextGeneration == contextGen else { return }
        self.isSyncingIndex = false
        self.syncProgress = nil

        let switchedSpace = previousSpaceId != nil && previousSpaceId != summary.space.id
        var previousSpacePendingCount = 0
        if switchedSpace, let prevId = previousSpaceId {
          self.storeContextGeneration = UUID()
          previousSpacePendingCount = (try? localStore.loadPendingActions(forSpaceId: prevId)
            .filter { $0.status == .pending }.count) ?? 0
          self.resetTransientStateForSpaceChange()
        }

        self.loadFromLocalSQLiteCache(reloadDecisionsAndActions: true)
        self.resetGoalThresholdForCurrentCount()

        if switchedSpace && previousSpacePendingCount > 0 {
          self.showToast(
            "Switched to \(summary.space.title). Previous space still has \(previousSpacePendingCount) unsynced pending change\(previousSpacePendingCount == 1 ? "" : "s").",
            warning: true
          )
        } else if summary.wasIncremental {
          let msg = summary.syncedObjectCount == 0
            ? "Up to date with \(summary.space.title)"
            : "Synced \(summary.syncedObjectCount) updated note\(summary.syncedObjectCount == 1 ? "" : "s")"
          self.showToast(msg)
        } else {
          self.showToast("Loaded \(summary.syncedObjectCount.formatted()) objects from \(summary.space.title)")
        }
      } catch {
        guard self.storeContextGeneration == contextGen else { return }
        self.isSyncingIndex = false
        self.syncProgress = nil
        self.showToast(error.localizedDescription, warning: true)
      }
    }
  }

  func syncPendingToCapacities() {
    runPendingSync(actions: pendingActions)
  }

  func retryFailedPending() {
    let pending = pendingActions
    let failedPairIds = Set(
      pending
        .filter { !($0.lastError ?? "").isEmpty }
        .compactMap(\.pairGroupId)
    )
    let retryTargets = pending.filter {
      !($0.lastError ?? "").isEmpty
        || ($0.pairGroupId.map { failedPairIds.contains($0) } ?? false)
    }
    guard !retryTargets.isEmpty else {
      showToast("No failed changes to retry.")
      return
    }
    runPendingSync(actions: retryTargets)
  }

  func clearSyncedPendingActions() {
    do {
      try store.clearSyncedPendingActions(forSpaceId: isSampleMode ? nil : currentSpaceId)
      reloadState()
      showToast("Cleared synced history")
    } catch {
      showToast("Could not clear synced history: \(error.localizedDescription)", warning: true)
    }
  }

  func cancelPendingSync() {
    pendingSyncTask?.cancel()
    pendingSyncTask = nil
  }

  private func runPendingSync(actions pending: [PendingAction]) {
    guard !isSyncingPending else { return }
    guard !pending.isEmpty else { return }

    guard vaultSource?.kind == .capacitiesAPI,
          !isSampleMode,
          let token = KeychainTokenStore.loadToken() else {
      showToast("Connect your Capacities API token to sync changes.", warning: true)
      showConnectSheet = true
      return
    }

    cancelWarmCache()
    let contextGen = storeContextGeneration
    isSyncingPending = true
    syncProgress = SyncProgress(
      phase: "Syncing \(pending.count) change\(pending.count == 1 ? "" : "s")…",
      completed: 0,
      total: pending.count
    )
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    pendingSyncTask = Task { [weak self] in
      guard let self else { return }
      let report = await PendingSyncEngine.syncPending(
        actions: pending,
        client: client,
        store: localStore,
        pacingDelayNs: 2_200_000_000,
        onProgress: { progress in
          Task { @MainActor [weak self] in
            guard let self, self.storeContextGeneration == contextGen else { return }
            self.syncProgress = progress
          }
        }
      )
      guard self.storeContextGeneration == contextGen else { return }
      self.pendingSyncTask = nil
      self.isSyncingPending = false
      self.syncProgress = nil
      self.loadFromLocalSQLiteCache(reloadDecisionsAndActions: true)

      if report.failedItems.isEmpty {
        let createdHub = pending.contains { $0.kind == .createHub }
        self.showToast(
          createdHub
            ? "Synced changes to Capacities — run ⌘R to index new hub pages"
            : "Synced changes to Capacities"
        )
      } else if report.syncedIds.isEmpty {
        self.showToast("Sync failed: \(report.failedItems[0].reason)", warning: true)
      } else {
        self.showToast(
          "Some changes failed (\(report.failedItems.count)) — check Pending",
          warning: true
        )
      }
    }
  }

  func hydrateNoteIfNeeded(_ noteId: String, force: Bool = false) {
    guard vaultSource?.kind == .capacitiesAPI,
          !isSampleMode,
          let token = KeychainTokenStore.loadToken(),
          let note = notesById[noteId],
          (force || !note.hasLoadedBody),
          !hydratingNoteIds.contains(noteId) else {
      return
    }

    let contextGen = storeContextGeneration
    hydratingNoteIds.insert(noteId)
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    Task { [weak self] in
      guard let self else { return }
      defer {
        if self.storeContextGeneration == contextGen {
          self.hydratingNoteIds.remove(noteId)
        }
      }
      do {
        if let updated = try await CapacitiesSyncEngine.hydrateObject(note: note, client: client, store: localStore) {
          guard self.storeContextGeneration == contextGen else { return }
          self.replaceCachedNoteInMemory(updated)
        }
      } catch {
        guard self.storeContextGeneration == contextGen else { return }
        if force {
          self.showToast(error.localizedDescription, warning: true)
        }
      }
    }
  }

  func hydrateUpcomingCandidates() {
    // API budget gate: hydrate ONLY the currently selected candidate (+ its eligible duplicate partner),
    // debounced so rapid arrow-key stepping across 41+ rows never bursts API requests.
    selectionHydrationTask?.cancel()
    guard selectedCandidateIds.count <= 1, let candidate = currentCandidate else { return }
    let noteId = candidate.note.id
    let partnerId: String? = {
      guard let pid = candidate.duplicatePartnerId,
            !isNoteTrashedOrMerged(pid),
            !isPendingTrashSource(pid) else {
        return nil
      }
      return pid
    }()
    let contextGen = storeContextGeneration
    selectionHydrationTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled, let self, self.storeContextGeneration == contextGen else { return }
      self.hydrateNoteIfNeeded(noteId)
      if let partnerId {
        self.hydrateNoteIfNeeded(partnerId)
      }
    }
  }

  func startWarmOfflineCache() {
    guard !isWarmingCache, !isSyncingIndex, !isSyncingPending, !isSampleMode else { return }
    guard vaultSource?.kind == .capacitiesAPI,
          let token = KeychainTokenStore.loadToken() else {
      showToast("Connect your Capacities token first.", warning: true)
      return
    }

    let unhydrated = notes.filter { !$0.hasLoadedBody && !$0.isDailyNote }
    guard !unhydrated.isEmpty else {
      showToast("All notes are already cached locally.")
      return
    }

    let gen = UUID()
    warmCacheGeneration = gen
    isWarmingCache = true
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    warmCacheTask = Task { [weak self] in
      guard let self else { return }
      do {
        let count = try await CapacitiesSyncEngine.warmOfflineCache(
          notes: unhydrated,
          client: client,
          store: localStore
        ) { progress in
          Task { @MainActor [weak self] in
            guard let self, self.warmCacheGeneration == gen else { return }
            self.warmCacheProgress = progress
            if progress.completed > 0 && progress.completed % 10 == 0
                && !self.isSampleMode && !self.isSyncingIndex && !self.isSyncingPending {
              self.loadFromLocalSQLiteCache(preserveOrder: true, recomputeDuplicates: false)
            }
          }
        }
        guard self.warmCacheGeneration == gen else { return }
        self.warmCacheGeneration = nil
        self.isWarmingCache = false
        self.warmCacheProgress = nil
        if !self.isSampleMode && !self.isSyncingIndex && !self.isSyncingPending {
          self.loadFromLocalSQLiteCache(preserveOrder: true, recomputeDuplicates: false)
          self.scheduleDuplicateRefresh(delayMs: 250)
        }
        self.showToast("Cached \(count) notes locally for instant reading")
      } catch is CancellationError {
        guard self.warmCacheGeneration == gen else { return }
        self.warmCacheGeneration = nil
        self.isWarmingCache = false
        self.warmCacheProgress = nil
        if !self.isSampleMode && !self.isSyncingIndex && !self.isSyncingPending {
          self.loadFromLocalSQLiteCache(preserveOrder: true, recomputeDuplicates: false)
          self.scheduleDuplicateRefresh(delayMs: 250)
        }
        self.showToast("Paused background caching")
      } catch {
        guard self.warmCacheGeneration == gen else { return }
        self.warmCacheGeneration = nil
        self.isWarmingCache = false
        self.warmCacheProgress = nil
        if !self.isSampleMode && !self.isSyncingIndex && !self.isSyncingPending {
          self.loadFromLocalSQLiteCache(preserveOrder: true, recomputeDuplicates: false)
          self.scheduleDuplicateRefresh(delayMs: 250)
        }
        self.showToast(error.localizedDescription, warning: true)
      }
    }
  }

  func cancelWarmCache() {
    warmCacheGeneration = nil
    warmCacheTask?.cancel()
    warmCacheTask = nil
    isWarmingCache = false
    warmCacheProgress = nil
  }

  func presentSeedFromBackupPicker() {
    guard vaultSource?.kind == .capacitiesAPI, !isSampleMode else {
      showToast("Connect your Capacities token first so bodies match real object IDs.", warning: true)
      return
    }
    let panel = NSOpenPanel()
    panel.title = "Fill Note Text from Local Capacities Backup"
    panel.message = "Pick ~/Capacities, ~/Capacities/Current, or a Capacities .zip backup to load note text, dates, and links in <1 second."
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.folder, .zip]

    guard panel.runModal() == .OK, let url = panel.url else { return }

    cancelWarmCache()
    let contextGen = storeContextGeneration
    isSyncingIndex = true
    syncProgress = SyncProgress(phase: "Reading local Capacities backup…")
    let localStore = store

    Task { [weak self] in
      guard let self else { return }
      let result: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let backup = try VaultLoader.loadLocalCapacitiesBackup(url: url)
          return .success(try localStore.seedBodiesFromBackupNotes(backup.notes))
        } catch {
          return .failure(error)
        }
      }.value

      guard self.storeContextGeneration == contextGen else { return }
      self.isSyncingIndex = false
      self.syncProgress = nil
      switch result {
      case .success(let matched):
        self.loadFromLocalSQLiteCache()
        self.showToast("Loaded \(matched.formatted()) note bodies into local cache")
      case .failure(let error):
        self.showToast(error.localizedDescription, warning: true)
      }
    }
  }

  func loadSampleVault() {
    cancelWarmCache()
    storeContextGeneration = UUID()
    resetTransientStateForSpaceChange()
    connectedSpace = nil
    decisions = [:]
    allActions = []
    proposals = []
    isSampleMode = true
    store = (try? SQLiteStore(url: nil)) ?? persistentStore
    nextGoalThreshold = dailyGoal

    let sample = SampleVault.make()
    vaultSource = sample.source
    notes = sample.notes
    notesById = Dictionary(uniqueKeysWithValues: sample.notes.map { ($0.id, $0) })
    structures = []
    duplicates = sample.duplicates
    selectedFilter = .all
    selectedSection = .queue
    rebuildQueue(preserveOrder: false)
    showToast("Loaded sample notes (isolated in memory)")
  }

  private func scheduleDuplicateRefresh(delayMs: Int = 500) {
    duplicateRefreshTask?.cancel()
    let contextGen = storeContextGeneration
    duplicateRefreshTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(delayMs))
      guard !Task.isCancelled, let self else { return }
      guard self.storeContextGeneration == contextGen, !self.isSampleMode else { return }
      let snapshotNotes = self.notes
      let updated = await Task.detached(priority: .utility) {
        VaultLoader.detectLikelyDuplicates(in: snapshotNotes)
      }.value
      guard !Task.isCancelled,
            self.storeContextGeneration == contextGen,
            !self.isSampleMode,
            self.notes.count == snapshotNotes.count else {
        return
      }
      self.duplicates = updated
      self.rebuildQueue(preserveOrder: true)
    }
  }

  private func replaceCachedNoteInMemory(_ updated: VaultNote) {
    notesById[updated.id] = updated
    if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
      notes[idx] = updated
    }
    if let source = vaultSource {
      vaultSource = VaultSource(
        name: source.name,
        kind: source.kind,
        spaceId: source.spaceId,
        rootURL: source.rootURL,
        loadedAt: source.loadedAt,
        noteCount: notes.count,
        hydratedCount: notes.filter(\.hasLoadedBody).count,
        lastSyncISO: source.lastSyncISO
      )
    }
    rebuildQueue(preserveOrder: true)
    scheduleDuplicateRefresh(delayMs: 750)
  }

  // MARK: - Helpers

  func openInCapacities(_ note: VaultNote) {
    if let deepURL = note.capacitiesDeepLink(spaceId: vaultSource?.spaceId) {
      if NSWorkspace.shared.open(deepURL) {
        return
      }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(note.title, forType: .string)
      showToast("Couldn't open Capacities desktop (is it installed?) — copied title instead", warning: true)
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(note.title, forType: .string)
    showToast("Copied title — press ⌘P in Capacities to jump to it")
  }

  func revealDataFolder() {
    if let url = store.databaseURL?.deletingLastPathComponent() {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }

  func showToast(
    _ message: String,
    warning: Bool = false,
    actionLabel: String? = nil,
    action: (() -> Void)? = nil
  ) {
    toastClearTask?.cancel()
    statusMessage = message
    statusAccentIsWarning = warning
    toastActionLabel = actionLabel
    toastAction = action

    toastClearTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4.2))
      guard !Task.isCancelled else { return }
      self?.dismissToast()
    }
  }

  func dismissToast() {
    toastClearTask?.cancel()
    toastClearTask = nil
    statusMessage = nil
    statusAccentIsWarning = false
    toastActionLabel = nil
    toastAction = nil
  }

  private func shortTitle(_ raw: String) -> String {
    raw.count > 34 ? String(raw.prefix(33)) + "…" : raw
  }
}
