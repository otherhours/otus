import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import OtusCore

enum OtusSection: String, CaseIterable, Identifiable {
  case queue
  case pending
  case done

  var id: String { rawValue }

  var title: String {
    switch self {
    case .queue: return "Queue"
    case .pending: return "Pending"
    case .done: return "Done"
    }
  }

  var icon: String {
    switch self {
    case .queue: return "tray"
    case .pending: return "arrow.triangle.2.circlepath"
    case .done: return "checkmark.circle"
    }
  }
}

struct UndoSnapshot {
  let label: String
  let noteId: String
  let previousDecision: NoteDecision?
  let createdActionIds: [String]
  let restoredAsSkippedRemoved: Bool
  var extraDecisions: [(noteId: String, previousDecision: NoteDecision?)] = []
}

@Observable
@MainActor
final class AppState {
  private let store: SQLiteStore
  private var warmCacheTask: Task<Void, Never>? = nil

  // Navigation & Sheets
  var selectedSection: OtusSection = .queue
  var showSidebar: Bool = true
  var showShortcutsSheet: Bool = false
  var showConnectSheet: Bool = false

  // Capacities Connection & Sync State
  var hasSavedToken: Bool = false
  var connectedSpace: CapacitiesSpace? = nil
  var isSyncingIndex: Bool = false
  var isSyncingPending: Bool = false
  var isWarmingCache: Bool = false
  var syncProgress: SyncProgress? = nil
  var hydratingNoteIds: Set<String> = []

  // Local SQLite Mirror
  var vaultSource: VaultSource? = nil
  var notes: [VaultNote] = []
  var notesById: [String: VaultNote] = [:]
  var duplicates: [DuplicatePair] = []

  // Queue, Decisions & Pending Sync Actions
  let dailyGoal: Int = 10
  var selectedFilter: QueueFilter = .all
  var decisions: [String: NoteDecision] = [:]
  var skippedIds: Set<String> = []
  var allActions: [PendingAction] = []
  var queue: [QueueCandidate] = []
  var filterCounts: [QueueFilter: Int] = [:]
  var sessionReviewedCount: Int = 0
  var nextGoalThreshold: Int = 10
  var showSessionCompleteCard: Bool = false

  var todayReviewedCount: Int {
    let today = CalendarDay.today()
    return decisions.values.filter { $0.decidedDay == today }.count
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

  var pendingGroups: [PendingActionGroup] {
    PendingSyncEngine.groupActions(pendingActions)
  }

  var syncedGroups: [PendingActionGroup] {
    PendingSyncEngine.groupActions(syncedActions)
  }

  var currentCandidate: QueueCandidate? {
    queue.first
  }

  var hydratedBodyCount: Int {
    notes.filter(\.hasLoadedBody).count
  }

  init() {
    var dbFallbackWarning: String? = nil
    do {
      let dbURL = try SQLiteStore.defaultDatabaseURL(appName: "Otus")
      self.store = try SQLiteStore(url: dbURL)
    } catch {
      dbFallbackWarning = "Could not open local database — changes won't persist: \(error.localizedDescription)"
      self.store = try! SQLiteStore(url: nil)
    }

    hasSavedToken = (KeychainTokenStore.loadToken() != nil)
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
      decisions = try store.loadDecisions()
      allActions = try store.loadPendingActions()
      rebuildQueue()
    } catch {
      showToast("Database error: \(error.localizedDescription)", warning: true)
    }
  }

  func loadFromLocalSQLiteCache() {
    do {
      connectedSpace = try store.loadSpace()
      let cached = try store.loadCachedNotes()
      guard let space = connectedSpace, !cached.isEmpty else {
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
      duplicates = VaultLoader.detectLikelyDuplicates(in: cached)
      rebuildQueue()
      hydrateUpcomingCandidates()
    } catch {
      showToast("Cache load error: \(error.localizedDescription)", warning: true)
    }
  }

  func selectFilter(_ filter: QueueFilter) {
    selectedFilter = filter
    rebuildQueue()
    hydrateUpcomingCandidates()
  }

  func rebuildQueue() {
    filterCounts = PruningEngine.filterCounts(
      notes: notes,
      duplicates: duplicates,
      decisions: decisions,
      skippedIds: skippedIds,
      today: .today()
    )
    queue = PruningEngine.buildQueue(
      notes: notes,
      duplicates: duplicates,
      decisions: decisions,
      skippedIds: skippedIds,
      filter: selectedFilter,
      today: .today()
    )
  }

  func resetSkipped() {
    skippedIds = []
    rebuildQueue()
    hydrateUpcomingCandidates()
    showToast("Brought skipped notes back into the queue")
  }

  func continuePastDailyGoal() {
    nextGoalThreshold = todayReviewedCount + dailyGoal
    showSessionCompleteCard = false
    hydrateUpcomingCandidates()
  }

  private func resetGoalThresholdForCurrentCount() {
    let done = todayReviewedCount
    nextGoalThreshold = ((done / dailyGoal) + 1) * dailyGoal
    showSessionCompleteCard = false
  }

  private func checkDailyGoalMilestone() {
    if todayReviewedCount >= nextGoalThreshold {
      showSessionCompleteCard = true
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
      decidedDay: today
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
      decidedDay: today
    )
    let secondDecision = NoteDecision(
      noteId: second.id,
      noteTitle: second.title,
      noteObjectType: second.objectType,
      status: .kept,
      detail: "Kept both (not a duplicate of \"\(first.title)\")",
      decidedDay: today
    )
    do {
      try store.saveDecision(firstDecision)
      try store.saveDecision(secondDecision)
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
      decidedDay: today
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

  func queueMerge(source: VaultNote, into target: VaultNote, appendMarkdown: String) {
    let today = CalendarDay.today()
    let pairId = UUID().uuidString
    let cleanBody = appendMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let finalMarkdown = cleanBody.isEmpty
      ? PruningEngine.composeMergeMarkdown(source: source, day: today)
      : cleanBody

    let mergeAction = PendingAction(
      kind: .mergeAppend,
      pairGroupId: pairId,
      sourceNoteId: source.id,
      sourceTitle: source.title,
      sourceObjectType: source.objectType,
      targetNoteId: target.id,
      targetTitle: target.title,
      targetObjectType: target.objectType,
      appendMarkdown: finalMarkdown,
      createdDay: today
    )
    let trashAction = PendingAction(
      kind: .trash,
      pairGroupId: pairId,
      sourceNoteId: source.id,
      sourceTitle: source.title,
      sourceObjectType: source.objectType,
      targetNoteId: target.id,
      targetTitle: target.title,
      targetObjectType: target.objectType,
      createdDay: today
    )

    let prev = decisions[source.id]
    let decision = NoteDecision(
      noteId: source.id,
      noteTitle: source.title,
      noteObjectType: source.objectType,
      status: .merged,
      detail: "Merged into \"\(target.title)\"",
      targetNoteId: target.id,
      decidedDay: today
    )

    do {
      try store.savePendingAction(mergeAction)
      try store.savePendingAction(trashAction)
      try store.saveDecision(decision)
      decisions[source.id] = decision
      allActions = try store.loadPendingActions()
      sessionReviewedCount += 1
      rebuildQueue()
      checkDailyGoalMilestone()
      hydrateUpcomingCandidates()

      pushUndo(UndoSnapshot(
        label: "Merge",
        noteId: source.id,
        previousDecision: prev,
        createdActionIds: [mergeAction.id, trashAction.id],
        restoredAsSkippedRemoved: true
      ))
      showToast("Queued merge into \"\(shortTitle(target.title))\"", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func queueTrash(_ note: VaultNote) {
    let today = CalendarDay.today()
    let trashAction = PendingAction(
      kind: .trash,
      sourceNoteId: note.id,
      sourceTitle: note.title,
      sourceObjectType: note.objectType,
      createdDay: today
    )
    let prev = decisions[note.id]
    let decision = NoteDecision(
      noteId: note.id,
      noteTitle: note.title,
      noteObjectType: note.objectType,
      status: .trashed,
      detail: "Queued for Capacities Trash",
      decidedDay: today
    )

    do {
      try store.savePendingAction(trashAction)
      try store.saveDecision(decision)
      decisions[note.id] = decision
      allActions = try store.loadPendingActions()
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
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func skipNote(_ note: VaultNote) {
    skippedIds.insert(note.id)
    rebuildQueue()
    hydrateUpcomingCandidates()
  }

  func restoreDecisionToQueue(_ decision: NoteDecision) {
    do {
      try store.deleteDecision(noteId: decision.noteId)
      try store.deletePendingActions(forSourceNote: decision.noteId)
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
      decidedDay: today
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
        restoredAsSkippedRemoved: false
      ))
      showToast("Marked \"\(shortTitle(decision.noteTitle))\" as Kept", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func trashFromRework(_ decision: NoteDecision) {
    let today = CalendarDay.today()
    let prev = decisions[decision.noteId]
    let trashAction = PendingAction(
      kind: .trash,
      sourceNoteId: decision.noteId,
      sourceTitle: decision.noteTitle,
      sourceObjectType: decision.noteObjectType,
      createdDay: today
    )
    let updated = NoteDecision(
      noteId: decision.noteId,
      noteTitle: decision.noteTitle,
      noteObjectType: decision.noteObjectType,
      status: .trashed,
      detail: "Queued for Capacities Trash",
      decidedDay: today
    )
    do {
      try store.savePendingAction(trashAction)
      try store.saveDecision(updated)
      decisions[decision.noteId] = updated
      allActions = try store.loadPendingActions()
      rebuildQueue()
      pushUndo(UndoSnapshot(
        label: "Trash",
        noteId: decision.noteId,
        previousDecision: prev,
        createdActionIds: [trashAction.id],
        restoredAsSkippedRemoved: false
      ))
      showToast("Queued \"\(shortTitle(decision.noteTitle))\" for Trash", actionLabel: "Undo") { [weak self] in
        self?.undoLastAction()
      }
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func discardPendingGroup(_ group: PendingActionGroup) {
    do {
      for action in group.actions {
        try store.deletePendingAction(id: action.id)
      }
      // Also restore the decision so the note goes cleanly back to Queue
      if let d = decisions[group.sourceNoteId], d.status == .trashed || d.status == .merged {
        try store.deleteDecision(noteId: group.sourceNoteId)
      }
      reloadState()
      showToast("Cancelled change and returned note to Queue")
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  // MARK: - Undo

  func undoLastAction() {
    guard let snap = undoStack.popLast() else { return }
    do {
      try store.restoreDecision(snap.previousDecision, for: snap.noteId)
      for extra in snap.extraDecisions {
        try store.restoreDecision(extra.previousDecision, for: extra.noteId)
        if snap.restoredAsSkippedRemoved {
          skippedIds.remove(extra.noteId)
        }
      }
      for actionId in snap.createdActionIds {
        try store.deletePendingAction(id: actionId)
      }
      if snap.restoredAsSkippedRemoved {
        skippedIds.remove(snap.noteId)
      }
      sessionReviewedCount = max(0, sessionReviewedCount - 1)
      reloadState()
      if todayReviewedCount < nextGoalThreshold {
        showSessionCompleteCard = false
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
      hasSavedToken = true
      showConnectSheet = false
      syncCapacitiesIndex(forceFull: true)
    } catch {
      showToast(error.localizedDescription, warning: true)
    }
  }

  func disconnectCapacities(clearCache: Bool) {
    cancelWarmCache()
    KeychainTokenStore.deleteToken()
    hasSavedToken = false
    if clearCache {
      try? store.clearCapacitiesCache()
      connectedSpace = nil
      vaultSource = nil
      notes = []
      notesById = [:]
      duplicates = []
      queue = []
      filterCounts = [:]
    }
    showToast(clearCache ? "Disconnected and cleared local cache" : "Removed token from Keychain (local cache kept)")
  }

  func syncCapacitiesIndex(forceFull: Bool = false) {
    guard !isSyncingIndex else { return }
    guard let token = KeychainTokenStore.loadToken() else {
      showConnectSheet = true
      return
    }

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
            self?.syncProgress = progress
          }
        }
        self.isSyncingIndex = false
        self.syncProgress = nil
        self.loadFromLocalSQLiteCache()
        if summary.wasIncremental {
          let msg = summary.syncedObjectCount == 0
            ? "Up to date with \(summary.space.title)"
            : "Synced \(summary.syncedObjectCount) updated note\(summary.syncedObjectCount == 1 ? "" : "s")"
          self.showToast(msg)
        } else {
          self.showToast("Loaded \(summary.syncedObjectCount.formatted()) objects from \(summary.space.title)")
        }
      } catch {
        self.isSyncingIndex = false
        self.syncProgress = nil
        self.showToast(error.localizedDescription, warning: true)
      }
    }
  }

  func syncPendingToCapacities() {
    guard !isSyncingPending else { return }
    let pending = pendingActions
    guard !pending.isEmpty else { return }

    guard vaultSource?.kind == .capacitiesAPI,
          let token = KeychainTokenStore.loadToken() else {
      showToast("Connect your Capacities API token to sync changes.", warning: true)
      showConnectSheet = true
      return
    }

    isSyncingPending = true
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    Task { [weak self] in
      guard let self else { return }
      let report = await PendingSyncEngine.syncPending(
        actions: pending,
        client: client,
        store: localStore
      )
      self.isSyncingPending = false
      self.reloadState()
      self.loadFromLocalSQLiteCache()

      if report.failedItems.isEmpty {
        self.showToast("Synced changes to Capacities")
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
          let token = KeychainTokenStore.loadToken(),
          let note = notesById[noteId],
          (force || !note.hasLoadedBody),
          !hydratingNoteIds.contains(noteId) else {
      return
    }

    hydratingNoteIds.insert(noteId)
    let client = CapacitiesAPIClient(token: token)
    let localStore = store

    Task { [weak self] in
      guard let self else { return }
      defer { self.hydratingNoteIds.remove(noteId) }
      do {
        if let updated = try await CapacitiesSyncEngine.hydrateObject(note: note, client: client, store: localStore) {
          self.replaceCachedNoteInMemory(updated)
        }
      } catch {
        if force {
          self.showToast(error.localizedDescription, warning: true)
        }
      }
    }
  }

  func hydrateUpcomingCandidates() {
    for candidate in queue.prefix(2) {
      hydrateNoteIfNeeded(candidate.note.id)
      if let partnerId = candidate.duplicatePartnerId {
        hydrateNoteIfNeeded(partnerId)
      }
    }
  }

  func startWarmOfflineCache() {
    guard !isWarmingCache else { return }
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
            self?.syncProgress = progress
            if progress.completed > 0 && progress.completed % 5 == 0 {
              self?.loadFromLocalSQLiteCache()
            }
          }
        }
        self.isWarmingCache = false
        self.syncProgress = nil
        self.loadFromLocalSQLiteCache()
        self.showToast("Cached \(count) notes locally for instant reading")
      } catch is CancellationError {
        self.isWarmingCache = false
        self.syncProgress = nil
        self.loadFromLocalSQLiteCache()
        self.showToast("Paused background caching")
      } catch {
        self.isWarmingCache = false
        self.syncProgress = nil
        self.loadFromLocalSQLiteCache()
        self.showToast(error.localizedDescription, warning: true)
      }
    }
  }

  func cancelWarmCache() {
    warmCacheTask?.cancel()
    warmCacheTask = nil
  }

  func presentSeedFromBackupPicker() {
    guard vaultSource?.kind == .capacitiesAPI else {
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
    let sample = SampleVault.make()
    vaultSource = sample.source
    notes = sample.notes
    notesById = Dictionary(uniqueKeysWithValues: sample.notes.map { ($0.id, $0) })
    duplicates = sample.duplicates
    skippedIds = []
    sessionReviewedCount = 0
    selectedFilter = .all
    selectedSection = .queue
    rebuildQueue()
    showToast("Loaded sample notes")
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
    rebuildQueue()
  }

  // MARK: - Helpers

  func openInCapacities(_ note: VaultNote) {
    if let deepURL = note.capacitiesDeepLink(spaceId: vaultSource?.spaceId) {
      NSWorkspace.shared.open(deepURL)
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
    statusMessage = nil
    toastActionLabel = nil
    toastAction = nil
  }

  private func shortTitle(_ raw: String) -> String {
    raw.count > 34 ? String(raw.prefix(33)) + "…" : raw
  }
}
