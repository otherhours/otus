import AppKit
import SwiftUI
import OtusCore

/// Single-note pruning queue ("Kerb for Capacities"):
/// Review potentially useless, duplicate, old, or unlinked notes one at a time.
/// Four honest actions: Keep (K), Rework (R), Merge into… (M), Trash (⌫) — plus Skip (Space).
struct QueueView: View {
  @Bindable var state: AppState
  @State private var activePanel: ActionPanel = .none
  @State private var reworkNoteText: String = ""
  @State private var mergeSearch: String = ""
  @State private var selectedTargetId: String? = nil
  @State private var mergeMarkdownDraft: String = ""
  @State private var mergeDraftAutoText: String = ""
  @State private var mergeDraftSourceId: String? = nil
  @State private var mergeTextEditedByUser: Bool = false
  @State private var cachedMergeTargets: [RelatedSuggestion] = []
  @State private var mergeSearchTask: Task<Void, Never>? = nil
  @State private var mergeWinnerId: String? = nil
  @State private var expandedCardIds: Set<String> = []
  @State private var showMergeTextEditor: Bool = false
  @State private var showTrashPicker: Bool = false
  @State private var showBulkTrashConfirm: Bool = false
  @FocusState private var searchFocused: Bool
  @Namespace private var modeNS
  @AppStorage("otus.hideBackupBodyHint") private var hideBackupBodyHint: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isEditingAnyPanel: Bool {
    activePanel != .none || showTrashPicker || mergeWinnerId != nil
  }

  private var mergeDraftSourceHydrated: Bool {
    guard let id = mergeDraftSourceId, let note = state.notesById[id] else { return false }
    return note.hasLoadedBody
  }

  enum ActionPanel: Equatable {
    case none
    case rework
    case merge
  }

  var body: some View {
    let displayed = state.displayedQueue
    return VStack(spacing: 0) {
      filterStrip
      OtusRule(opacity: 0.6)
      queueToolbar(displayedCount: displayed.count)
      OtusRule(opacity: 0.75)

      if state.showGoalMilestoneBanner {
        goalMilestoneBanner
        OtusRule(opacity: 0.6)
      }

      if state.queueViewMode == .overview {
        overviewSplitView(displayed: displayed)
      } else {
        focusModeContainer(displayed: displayed)
      }
    }
    .background {
      if !isEditingAnyPanel {
        Button("") { searchFocused = true }
          .keyboardShortcut("f", modifiers: [.command])
          .opacity(0)
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
      if state.queueViewMode == .overview && !searchFocused && !isEditingAnyPanel && !displayed.isEmpty {
        Button("") {
          state.selectedCandidateIds = Set(displayed.map(\.id))
        }
        .keyboardShortcut("a", modifiers: [.command])
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      }
    }
    .alert(
      "Move \(state.selectedCandidateIds.count) notes to Trash?",
      isPresented: $showBulkTrashConfirm
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Move Eligible to Trash", role: .destructive) {
        state.bulkTrash(state.selectedCandidateIds)
        resetPanels()
      }
    } message: {
      let summary = bulkSelectionStats(for: state.selectedCandidateIds)
      var parts: [String] = []
      if summary.inboundCount > 0 {
        parts.append("\(summary.inboundCount) note\(summary.inboundCount == 1 ? " has" : "s have") inbound links")
      }
      if summary.unhydratedCount > 0 {
        parts.append("\(summary.unhydratedCount) note\(summary.unhydratedCount == 1 ? " is" : "s are") not cached yet (links unchecked)")
      }
      if summary.blockedTrashCount > 0 {
        parts.append("\(summary.blockedTrashCount) active merge target\(summary.blockedTrashCount == 1 ? "" : "s") will be skipped")
      }
      Text(parts.isEmpty ? "Notes will move to recoverable Capacities Trash when you sync." : parts.joined(separator: ". ") + ". Notes move to recoverable Capacities Trash only when you sync.")
    }
    .onChange(of: state.currentCandidate?.id) { oldId, newId in
      if oldId != newId {
        resetPanels()
      }
    }
    .onChange(of: state.selectedCandidateIds) { _, newSelection in
      if newSelection.count == 1, let singleId = newSelection.first {
        if state.pinnedCandidateId != singleId {
          state.pinnedCandidateId = singleId
          state.hydrateUpcomingCandidates()
        }
      } else if newSelection.count > 1 {
        resetPanels()
        state.hydrateUpcomingCandidates()
      }
    }
    .onChange(of: state.queueSearchQuery) { _, _ in
      let visibleIds = Set(state.displayedQueue.map(\.id))
      let pruned = state.selectedCandidateIds.intersection(visibleIds)
      if pruned != state.selectedCandidateIds {
        state.selectedCandidateIds = pruned
      }
    }
    .onChange(of: state.selectedFilter) { _, _ in
      let visibleIds = Set(state.displayedQueue.map(\.id))
      let pruned = state.selectedCandidateIds.intersection(visibleIds)
      if pruned != state.selectedCandidateIds {
        state.selectedCandidateIds = pruned
      }
    }
    .onChange(of: isEditingAnyPanel) { _, editing in
      state.setEditingQueueDraft(editing)
    }
    .onChange(of: mergeMarkdownDraft) { _, newValue in
      if newValue != mergeDraftAutoText {
        mergeTextEditedByUser = true
      }
    }
    .onChange(of: mergeDraftSourceHydrated) { _, hydrated in
      guard hydrated,
            !mergeTextEditedByUser,
            let sourceId = mergeDraftSourceId,
            let liveSource = state.notesById[sourceId] else {
        return
      }
      let composed = PruningEngine.composeMergeMarkdown(source: liveSource, day: .today())
      mergeDraftAutoText = composed
      mergeMarkdownDraft = composed
    }
    .onChange(of: mergeSearch) { _, newQuery in
      guard activePanel == .merge, let candidate = state.currentCandidate else { return }
      let sourceLive = state.notesById[candidate.note.id] ?? candidate.note
      scheduleMergeTargetRefresh(
        for: sourceLive,
        duplicatePartnerId: candidate.duplicatePartnerId,
        query: newQuery,
        immediate: false
      )
    }
    .onAppear {
      state.setEditingQueueDraft(isEditingAnyPanel)
      state.hydrateUpcomingCandidates()
    }
    .onDisappear {
      mergeSearchTask?.cancel()
      mergeSearchTask = nil
      state.setEditingQueueDraft(false)
    }
  }

  // MARK: - Top Filter Pills

  private var filterStrip: some View {
    HStack(spacing: 10) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(QueueFilter.allCases) { filter in
            let active = state.selectedFilter == filter
            let count = state.filterCounts[filter] ?? 0
            Button {
              state.selectFilter(filter)
            } label: {
              HStack(spacing: 5) {
                Text(filter.label)
                  .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                  .font(.system(size: 12, weight: .regular).monospacedDigit())
                  .foregroundStyle(active ? Color.white.opacity(0.84) : OtusPalette.mutedText)
              }
              .foregroundStyle(active ? Color.white : Color.primary.opacity(0.86))
              .padding(.horizontal, 11)
              .padding(.vertical, 5.5)
              .background(Capsule().fill(active ? OtusPalette.mossFill : OtusPalette.subtleFill))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? [.isSelected] : [])
          }
        }
      }

      Spacer(minLength: 8)

      dailyProgressPill
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 10)
  }

  private var dailyProgressPill: some View {
    let done = state.todayReviewedCount
    let goal = state.dailyGoal
    let reached = done >= goal
    let progress = min(1.0, Double(done) / Double(max(1, goal)))

    return Button {
      state.showGoalMilestoneBanner.toggle()
    } label: {
      HStack(spacing: 8) {
        ZStack(alignment: .leading) {
          Capsule()
            .fill(reached ? OtusPalette.mossSoft : OtusPalette.subtleFill)
            .frame(width: 44, height: 6)
          Capsule()
            .fill(OtusPalette.mossFill)
            .frame(width: max(done > 0 ? 6 : 0, 44 * progress), height: 6)
        }
        .accessibilityHidden(true)

        Text(reached ? "\(done) done today" : "\(done)/\(goal) today")
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(reached ? OtusPalette.mossText : OtusPalette.mutedText)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4.5)
      .background(Capsule().fill(reached ? OtusPalette.mossSoft : OtusPalette.subtleFill))
    }
    .buttonStyle(.plain)
    .help("Calm daily target: \(goal) notes at a time (click for today's summary)")
  }

  // MARK: - Search, Sort & Overview/Focus Toolbar

  private func queueToolbar(displayedCount: Int) -> some View {
    let totalInFilter = state.queue.count
    let countText = state.queueSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "\(displayedCount) item\(displayedCount == 1 ? "" : "s")"
      : "\(displayedCount) of \(totalInFilter)"

    return HStack(spacing: 12) {
      OtusSearchField(
        placeholder: "Search queue…",
        text: $state.queueSearchQuery,
        focus: $searchFocused
      )
      .frame(minWidth: 180, maxWidth: 280)

      Menu {
        ForEach(QueueSortOrder.allCases) { order in
          Button {
            state.queueSort = order
          } label: {
            if state.queueSort == order {
              Label(order.label, systemImage: "checkmark")
            } else {
              Text(order.label)
            }
          }
        }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "arrow.up.arrow.down")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(OtusPalette.mutedText)
          Text(state.queueSort.label)
            .font(OtusType.controlRegular)
          Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(OtusPalette.mutedText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(Capsule().fill(OtusPalette.subtleFill))
        .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .help("Sort queue")

      Text(countText)
        .font(OtusType.meta.monospacedDigit())
        .foregroundStyle(OtusPalette.mutedText)
        .lineLimit(1)

      Spacer()

      OtusSlidingTabs(
        options: QueueViewMode.allCases,
        selection: $state.queueViewMode,
        label: { $0.label },
        namespace: modeNS,
        idPrefix: "queue-mode"
      )
      .help("Switch between Overview and Focus (⌘L)")
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 8)
  }

  // MARK: - Overview Split Pane (Left List + Right Detail / Bulk Card)

  private func overviewSplitView(displayed: [QueueCandidate]) -> some View {
    HSplitView {
      overviewListPane(displayed: displayed)
        .frame(minWidth: 240, idealWidth: 320, maxWidth: 440)

      overviewDetailPane(displayed: displayed)
        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func overviewListPane(displayed: [QueueCandidate]) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("\(displayed.count) item\(displayed.count == 1 ? "" : "s") · \(state.queueSort.label)")
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(OtusPalette.mutedText)
          .lineLimit(1)
        Spacer()
        if state.selectedCandidateIds.count > 1 {
          Button("Clear (\(state.selectedCandidateIds.count))") {
            state.selectedCandidateIds.removeAll()
          }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mossText)
        } else if !displayed.isEmpty {
          Button("Select All") {
            state.selectedCandidateIds = Set(displayed.map(\.id))
          }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
          .help("Select all visible notes (⌘A)")
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .overlay(alignment: .bottom) { OtusRule(opacity: 0.6) }

      if displayed.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            state.queueSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              ? "Nothing in \(state.selectedFilter.label)."
              : "No matching notes."
          )
          .font(OtusType.rowTitle)
          if !state.queueSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button("Clear Search") {
              state.queueSearchQuery = ""
            }
            .buttonStyle(.plain)
            .font(OtusType.metaStrong)
            .foregroundStyle(OtusPalette.mossText)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(18)
      } else {
        List(displayed, id: \.id, selection: $state.selectedCandidateIds) { candidate in
          overviewListRow(candidate)
            .tag(candidate.id)
            .listRowSeparator(.visible)
            .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
      }
    }
    .background(OtusPalette.sidebarBase.opacity(0.45))
  }

  private func overviewListRow(_ candidate: QueueCandidate) -> some View {
    let note = state.notesById[candidate.note.id] ?? candidate.note
    let isChecked = state.selectedCandidateIds.contains(candidate.id)
    let ageLabel = note.knownAgeDays(on: .today()).map(PruningEngine.formatAge)
    let trashBlocked = state.trashBlockReason(for: note.id)

    return HStack(alignment: .top, spacing: 9) {
      Button {
        if isChecked {
          state.selectedCandidateIds.remove(candidate.id)
        } else {
          state.selectedCandidateIds.insert(candidate.id)
        }
      } label: {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 14))
          .foregroundStyle(isChecked ? OtusPalette.mossText : OtusPalette.mutedText.opacity(0.65))
      }
      .buttonStyle(.plain)
      .padding(.top, 2)
      .accessibilityLabel(isChecked ? "Deselect \(note.title)" : "Select \(note.title)")

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          flagDot(candidate.flag)
          Text(note.title)
            .font(OtusType.rowTitle)
            .lineLimit(1)
            .foregroundStyle(.primary)
          Spacer(minLength: 4)
          if note.hasLoadedBody && note.hasLoadedLinks && !note.inboundLinks.isEmpty {
            HStack(spacing: 2) {
              Image(systemName: "link")
                .font(.system(size: 10, weight: .semibold))
              Text("\(note.inboundLinks.count)")
                .font(OtusType.metaStrong.monospacedDigit())
            }
            .foregroundStyle(OtusPalette.ochreText)
            .help("Linked by \(note.inboundLinks.count) note\(note.inboundLinks.count == 1 ? "" : "s")")
          }
        }

        HStack(spacing: 6) {
          Text(note.objectType)
            .font(OtusType.metaStrong)
            .foregroundStyle(OtusTypeChip.textColor(for: note.objectType))
            .lineLimit(1)

          Text("·").foregroundStyle(OtusPalette.mutedText.opacity(0.55))

          if let ageLabel {
            Text(ageLabel)
              .font(OtusType.meta.monospacedDigit())
              .foregroundStyle(OtusPalette.mutedText)
          }

          if note.hasLoadedBody {
            if !note.isWeblink {
              if ageLabel != nil {
                Text("·").foregroundStyle(OtusPalette.mutedText.opacity(0.55))
              }
              Text("\(note.wordCount)w")
                .font(OtusType.meta.monospacedDigit())
                .foregroundStyle(OtusPalette.mutedText)
            }
          } else {
            Text("Uncached")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.indigoText)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(Capsule().fill(OtusPalette.indigoSoft))
          }
        }
        .lineLimit(1)

        if let partnerTitle = candidate.duplicatePartnerTitle {
          Text("Dup: \(partnerTitle)")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.ochreText)
            .lineLimit(1)
        }
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) {
      state.selectCandidate(candidate.id)
      state.queueViewMode = .focus
    }
    .contextMenu {
      Button("Keep") { state.keepNote(note) }
      Button("Skip") { state.skipCandidate(note) }
      Button("Move to Trash") { state.queueTrash(note) }
        .disabled(trashBlocked != nil)
      Divider()
      Button("Open in Focus") {
        state.selectCandidate(candidate.id)
        state.queueViewMode = .focus
      }
      Button("Open in Capacities") {
        state.openInCapacities(note)
      }
    }
  }

  private func flagDot(_ flag: QueueFlag) -> some View {
    let color: Color = {
      switch flag {
      case .duplicate, .shortNote, .oldDaily: return OtusPalette.ochreFill
      case .oldBookmark: return OtusPalette.indigoText
      case .oldUnlinked: return OtusPalette.rustFill
      case .unreviewedDaily, .review: return OtusPalette.mutedText.opacity(0.6)
      }
    }()
    return Circle()
      .fill(color)
      .frame(width: 7, height: 7)
      .help(flag.label)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private func overviewDetailPane(displayed: [QueueCandidate]) -> some View {
    if state.selectedCandidateIds.count > 1 {
      bulkSelectionSummaryView(ids: state.selectedCandidateIds)
    } else if let candidate = state.currentCandidate {
      VStack(spacing: 0) {
        candidatePositionBar(candidate: candidate, displayed: displayed, isFocusMode: false)
        OtusRule(opacity: 0.55)
        candidateStage(candidate)
      }
    } else if !state.queueSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      searchEmptyView
    } else {
      emptyQueueView
    }
  }

  private func focusModeContainer(displayed: [QueueCandidate]) -> some View {
    VStack(spacing: 0) {
      if let candidate = state.currentCandidate {
        candidatePositionBar(candidate: candidate, displayed: displayed, isFocusMode: true)
        OtusRule(opacity: 0.6)
        candidateStage(candidate)
      } else if !state.queueSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        searchEmptyView
      } else {
        emptyQueueView
      }
    }
    .background {
      if !isEditingAnyPanel && !searchFocused {
        Group {
          Button("") { state.queueViewMode = .overview }
            .keyboardShortcut(.escape, modifiers: [])
          Button("") { state.stepCandidate(delta: -1) }
            .keyboardShortcut("[", modifiers: [])
          Button("") { state.stepCandidate(delta: 1) }
            .keyboardShortcut("]", modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      }
    }
  }

  private func candidatePositionBar(
    candidate: QueueCandidate,
    displayed: [QueueCandidate],
    isFocusMode: Bool
  ) -> some View {
    let idx = displayed.firstIndex(where: { $0.id == candidate.id })
    let positionText: String = {
      guard let idx, !displayed.isEmpty else { return "" }
      return "Item \(idx + 1) of \(displayed.count)"
    }()

    return HStack(spacing: 10) {
      if isFocusMode {
        OtusActionPill(title: "Back to List", icon: "list.bullet", keyHint: "Esc") {
          state.queueViewMode = .overview
        }
      }

      if !positionText.isEmpty {
        Text(positionText)
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(OtusPalette.mutedText)
      }

      Spacer()

      if isFocusMode && displayed.count > 1 {
        HStack(spacing: 4) {
          Button {
            state.stepCandidate(delta: -1)
          } label: {
            Image(systemName: "chevron.left")
              .font(.system(size: 12, weight: .semibold))
              .frame(width: 26, height: 24)
              .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(OtusPalette.subtleFill))
          }
          .buttonStyle(.plain)
          .disabled((idx ?? 0) == 0)
          .help("Previous note ([)")

          Button {
            state.stepCandidate(delta: 1)
          } label: {
            Image(systemName: "chevron.right")
              .font(.system(size: 12, weight: .semibold))
              .frame(width: 26, height: 24)
              .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(OtusPalette.subtleFill))
          }
          .buttonStyle(.plain)
          .disabled((idx ?? displayed.count - 1) >= displayed.count - 1)
          .help("Next note (])")
        }
      } else if !isFocusMode {
        OtusActionPill(title: "Open in Focus", icon: "arrow.up.left.and.arrow.down.right", keyHint: "⌘L") {
          state.queueViewMode = .focus
        }
      }
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 8)
    .background(OtusPalette.canvasBase.opacity(0.6))
  }

  @ViewBuilder
  private func candidateStage(_ candidate: QueueCandidate) -> some View {
    let note = state.notesById[candidate.note.id] ?? candidate.note
    if let partnerId = candidate.duplicatePartnerId,
       let partner = state.notesById[partnerId],
       !state.isNoteTrashedOrMerged(partnerId),
       !state.isPendingTrashSource(partnerId) {
      duplicateCompareStage(candidate: candidate, source: note, partner: partner)
    } else {
      noteStage(candidate)
    }
  }

  private struct BulkSelectionStats {
    let count: Int
    let flagCounts: [(label: String, count: Int)]
    let typeCounts: [(label: String, count: Int)]
    let inboundCount: Int
    let unhydratedCount: Int
    let blockedTrashCount: Int
  }

  private func bulkSelectionStats(for ids: Set<String>) -> BulkSelectionStats {
    var byFlag: [String: Int] = [:]
    var byType: [String: Int] = [:]
    var inbound = 0
    var unhydrated = 0
    var blocked = 0
    var count = 0

    for candidate in state.displayedQueue where ids.contains(candidate.id) {
      count += 1
      let note = state.notesById[candidate.note.id] ?? candidate.note
      byFlag[candidate.flag.label, default: 0] += 1
      byType[note.objectType, default: 0] += 1
      if !note.hasLoadedBody || !note.hasLoadedLinks {
        unhydrated += 1
      } else if !note.inboundLinks.isEmpty {
        inbound += 1
      }
      if state.trashBlockReason(for: note.id) != nil {
        blocked += 1
      }
    }

    return BulkSelectionStats(
      count: count,
      flagCounts: byFlag.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { ($0.key, $0.value) },
      typeCounts: byType.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { ($0.key, $0.value) },
      inboundCount: inbound,
      unhydratedCount: unhydrated,
      blockedTrashCount: blocked
    )
  }

  private func bulkSelectionSummaryView(ids: Set<String>) -> some View {
    let stats = bulkSelectionStats(for: ids)
    let needsTrashConfirm = stats.inboundCount > 0 || stats.unhydratedCount > 0 || stats.blockedTrashCount > 0

    return ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack(alignment: .firstTextBaseline) {
          Text("\(stats.count) notes selected")
            .font(OtusType.noteTitle)
            .tracking(-0.3)
          Spacer()
          Button("Clear Selection") {
            state.selectedCandidateIds.removeAll()
          }
          .buttonStyle(.plain)
          .font(OtusType.control)
          .foregroundStyle(OtusPalette.mutedText)
        }

        if !stats.flagCounts.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("By flag")
              .font(OtusType.metaStrong)
              .foregroundStyle(OtusPalette.mutedText)
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                ForEach(stats.flagCounts, id: \.label) { item in
                  Text("\(item.label) (\(item.count))")
                    .font(OtusType.metaStrong.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(OtusPalette.subtleFill))
                }
              }
            }
          }
        }

        if !stats.typeCounts.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("By type")
              .font(OtusType.metaStrong)
              .foregroundStyle(OtusPalette.mutedText)
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                ForEach(stats.typeCounts, id: \.label) { item in
                  Text("\(item.label) (\(item.count))")
                    .font(OtusType.metaStrong.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(OtusPalette.elevatedSurface))
                    .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
                }
              }
            }
          }
        }

        if stats.inboundCount > 0 || stats.unhydratedCount > 0 || stats.blockedTrashCount > 0 {
          VStack(alignment: .leading, spacing: 6) {
            if stats.inboundCount > 0 {
              Label("\(stats.inboundCount) selected note\(stats.inboundCount == 1 ? " has" : "s have") inbound links — check before trashing.", systemImage: "exclamationmark.triangle")
                .font(OtusType.metaStrong)
                .foregroundStyle(OtusPalette.ochreText)
            }
            if stats.unhydratedCount > 0 {
              Label("\(stats.unhydratedCount) selected note\(stats.unhydratedCount == 1 ? " is" : "s are") not cached yet — inbound links haven't been checked.", systemImage: "icloud.slash")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.ochreText)
            }
            if stats.blockedTrashCount > 0 {
              Label("\(stats.blockedTrashCount) active merge target\(stats.blockedTrashCount == 1 ? "" : "s") will be skipped if you Trash.", systemImage: "lock.fill")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.mutedText)
            }
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(OtusPalette.ochreSoft))
        }

        OtusRule()

        HStack(spacing: 10) {
          OtusActionPill(
            title: "Keep All (\(stats.count))",
            icon: "checkmark",
            softTint: OtusPalette.mossSoft,
            foreground: OtusPalette.mossText
          ) {
            state.bulkKeep(ids)
          }

          OtusActionPill(
            title: "Skip All (\(stats.count))",
            icon: "forward"
          ) {
            state.bulkSkip(ids)
          }

          Spacer()

          OtusActionPill(
            title: "Move All to Trash",
            icon: "trash",
            softTint: OtusPalette.rustSoft,
            foreground: OtusPalette.rustText
          ) {
            if needsTrashConfirm {
              showBulkTrashConfirm = true
            } else {
              state.bulkTrash(ids)
            }
          }
        }

        Text("Merging stays 1-by-1 — select a single note to inspect and merge it into another. All bulk actions can be undone with one ⌘Z.")
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
      }
      .padding(32)
      .frame(maxWidth: 680, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
  }

  private var searchEmptyView: some View {
    VStack(spacing: 12) {
      Spacer()
      Text("No notes match “\(state.queueSearchQuery)”")
        .font(OtusType.sectionTitle)
      Text("Try a shorter keyword or switch filters above.")
        .font(OtusType.body)
        .foregroundStyle(OtusPalette.mutedText)
      OtusActionPill(title: "Clear Search", icon: "xmark.circle") {
        state.queueSearchQuery = ""
      }
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Side-by-Side Duplicate Comparison Stage

  private func duplicateCompareStage(candidate: QueueCandidate, source: VaultNote, partner: VaultNote) -> some View {
    let matchLabel = PruningEngine.duplicateMatchLabel(
      duplicateReason: candidate.duplicateReason,
      overlapPercent: candidate.overlapPercent
    )
    let isExactTitle = matchLabel == "Exact title match"
    let headingText = isExactTitle
      ? "Two notes share “\(source.title)”"
      : (matchLabel == "Same link URL" ? "Two bookmarks save the same link" : "Possible duplicate pair")
    let sourceSummary = PruningEngine.summarizePreview(for: source)
    let partnerSummary = PruningEngine.summarizePreview(for: partner)
    let hasModalPanel = activePanel != .none || showTrashPicker || mergeWinnerId != nil

    return VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          // Comparison header
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
              HStack(spacing: 5) {
                Image(systemName: "square.on.square")
                  .font(.system(size: 11, weight: .semibold))
                Text(matchLabel)
                  .font(OtusType.metaStrong)
              }
              .foregroundStyle(OtusPalette.ochreText)
              .padding(.horizontal, 9)
              .padding(.vertical, 3.5)
              .background(Capsule().fill(OtusPalette.ochreSoft))

              OtusTypeChip(objectType: source.objectType)
              if partner.objectType.lowercased() != source.objectType.lowercased() {
                OtusTypeChip(objectType: partner.objectType)
              }
            }

            Text(headingText)
              .font(.system(size: 23, weight: .medium, design: .serif))
              .tracking(-0.3)
              .foregroundStyle(.primary)
              .fixedSize(horizontal: false, vertical: true)

            Text("Compare both notes side by side, open either one in Capacities, or pick which one to keep.")
              .font(OtusType.body)
              .foregroundStyle(OtusPalette.mutedText)
          }

          // Backup-body hint if space is mostly unhydrated
          if !hideBackupBodyHint
              && state.vaultSource?.kind == .capacitiesAPI
              && state.hydratedBodyCount < max(10, state.notes.count / 4)
              && (!source.hasLoadedBody || !partner.hasLoadedBody) {
            backupBodyHintBanner
          }

          // Two equal comparison cards
          HStack(alignment: .top, spacing: 14) {
            duplicateNoteCard(
              note: source,
              other: partner,
              summary: sourceSummary,
              otherSummary: partnerSummary,
              defaultRoleLabel: "In queue · A",
              shortcutKey: "1",
              mergeDirectionLabel: "Merges into B →",
              isLeft: true
            )
            duplicateNoteCard(
              note: partner,
              other: source,
              summary: partnerSummary,
              otherSummary: sourceSummary,
              defaultRoleLabel: "Match · B",
              shortcutKey: "2",
              mergeDirectionLabel: "← Merges into A",
              isLeft: false
            )
          }
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: 1020, alignment: .leading)
        .frame(maxWidth: .infinity)
      }

      // Docked footer area (never overlays or clips scrolled card text)
      VStack(spacing: 0) {
        OtusRule()

        if activePanel != .none {
          inlineDrawer(for: candidate, note: source)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: 1020)
            .frame(maxWidth: .infinity)
            .background(OtusPalette.elevatedSurface)
            .overlay(alignment: .bottom) { OtusRule(opacity: 0.7) }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        } else if showTrashPicker {
          duplicateTrashPickerDrawer(source: source, partner: partner)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .frame(maxWidth: 1020)
            .frame(maxWidth: .infinity)
            .background(OtusPalette.elevatedSurface)
            .overlay(alignment: .bottom) { OtusRule(opacity: 0.7) }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        } else if let winnerId = mergeWinnerId,
                  showMergeTextEditor,
                  let winner = winnerId == source.id ? source : (winnerId == partner.id ? partner : nil) {
          let loser = winner.id == source.id ? partner : source
          duplicateMergeEditorDrawer(winner: winner, loser: loser)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .frame(maxWidth: 1020)
            .frame(maxWidth: .infinity)
            .background(OtusPalette.elevatedSurface)
            .overlay(alignment: .bottom) { OtusRule(opacity: 0.7) }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }

        if let winnerId = mergeWinnerId,
           activePanel == .none,
           !showTrashPicker {
          let winner = winnerId == source.id ? source : partner
          let loser = winnerId == source.id ? partner : source
          duplicateMergeConfirmDock(winner: winner, loser: loser)
        } else {
          duplicateActionDock(for: candidate, source: source, partner: partner)
        }
      }
      .animation(otusMotion(.easeOut(duration: 0.18), reduceMotion: reduceMotion), value: activePanel)
      .animation(otusMotion(.easeOut(duration: 0.18), reduceMotion: reduceMotion), value: mergeWinnerId)
      .animation(otusMotion(.easeOut(duration: 0.18), reduceMotion: reduceMotion), value: showTrashPicker)
      .animation(otusMotion(.easeOut(duration: 0.18), reduceMotion: reduceMotion), value: showMergeTextEditor)
    }
    .background {
      if !hasModalPanel && !searchFocused {
        Group {
          Button("") { state.keepBoth(source, partner) }.keyboardShortcut("k", modifiers: [])
          Button("") { openRework() }.keyboardShortcut("r", modifiers: [])
          Button("") { openMerge(for: candidate, note: source, preselectedTarget: partner) }.keyboardShortcut("m", modifiers: [])
          Button("") { state.skipNote(source) }.keyboardShortcut(.space, modifiers: [])
          Button("") { showTrashPicker = true }.keyboardShortcut(.delete, modifiers: [])
          Button("") { state.openInCapacities(source) }.keyboardShortcut("1", modifiers: [])
          Button("") { state.openInCapacities(partner) }.keyboardShortcut("2", modifiers: [])
          Button("") { state.openInCapacities(source) }.keyboardShortcut("o", modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      } else if hasModalPanel {
        Button("") {
          activePanel = .none
          showTrashPicker = false
          showMergeTextEditor = false
          mergeWinnerId = nil
        }
        .keyboardShortcut(.escape, modifiers: [])
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      }
    }
  }

  private func duplicateNoteCard(
    note: VaultNote,
    other: VaultNote,
    summary: NotePreviewSummary,
    otherSummary: NotePreviewSummary,
    defaultRoleLabel: String,
    shortcutKey: String,
    mergeDirectionLabel: String,
    isLeft: Bool
  ) -> some View {
    let isWinner = mergeWinnerId == note.id
    let isLoser = mergeWinnerId != nil && mergeWinnerId != note.id
    let isExpanded = expandedCardIds.contains(note.id)
    let isHydrating = state.hydratingNoteIds.contains(note.id)
    let ageText = note.lastTouchedDay.map {
      let days = note.ageDays(on: .today())
      return days >= 365 ? "\(PruningEngine.formatAge(days)) (\($0.displayShort))" : PruningEngine.formatAge(days)
    }

    let roleLabel = isWinner ? "Keeping" : (isLoser ? mergeDirectionLabel : defaultRoleLabel)
    let roleBg: Color = isWinner ? OtusPalette.mossFill : (isLoser ? OtusPalette.ochreSoft : OtusPalette.subtleFill)
    let roleFg: Color = isWinner ? .white : (isLoser ? OtusPalette.ochreText : OtusPalette.mutedText)

    let cardBg: Color = isWinner ? OtusPalette.mossSoft.opacity(0.32) : (isLoser ? OtusPalette.subtleFill.opacity(0.6) : OtusPalette.elevatedSurface)
    let borderColor: Color = isWinner ? OtusPalette.mossFill : (isLoser ? OtusPalette.hairline.opacity(1.8) : OtusPalette.hairline)
    let borderStyle = isLoser ? StrokeStyle(lineWidth: 1.2, dash: [5, 4]) : StrokeStyle(lineWidth: isWinner ? 1.5 : 0.75)

    let signals = duplicateSignals(note: note, other: other, summary: summary, otherSummary: otherSummary)

    return VStack(alignment: .leading, spacing: 14) {
      // Top row: role chip + dedicated Open in Capacities button
      HStack(spacing: 8) {
        Text(roleLabel)
          .font(OtusType.metaStrong)
          .foregroundStyle(roleFg)
          .padding(.horizontal, 9)
          .padding(.vertical, 3.5)
          .background(Capsule().fill(roleBg))
          .lineLimit(1)

        Spacer(minLength: 6)

        OtusActionPill(
          title: "Open in Capacities",
          icon: "arrow.up.forward.app",
          keyHint: shortcutKey
        ) {
          state.openInCapacities(note)
        }
        .help("Open “\(note.title)” in Capacities (\(shortcutKey))")
      }

      // Title + symmetrical metadata + comparison signals
      VStack(alignment: .leading, spacing: 8) {
        Text(note.title)
          .font(.system(size: 20, weight: .medium, design: .serif))
          .tracking(-0.25)
          .foregroundStyle(.primary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 6) {
          Text(note.hasLoadedBody ? (note.isWeblink ? (note.domain ?? "Weblink") : "\(note.wordCount) words") : "Not cached yet")
            .font(OtusType.metaStrong.monospacedDigit())
            .foregroundStyle(note.hasLoadedBody ? Color.primary.opacity(0.86) : OtusPalette.mutedText)

          if let ageText {
            Text("·").foregroundStyle(OtusPalette.mutedText.opacity(0.6))
            Text(ageText)
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          }

          if summary.hasImageAttachment {
            Text("·").foregroundStyle(OtusPalette.mutedText.opacity(0.6))
            Text("1 image")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          } else if summary.totalLinkCount > 0 {
            Text("·").foregroundStyle(OtusPalette.mutedText.opacity(0.6))
            Text("\(summary.totalLinkCount) link\(summary.totalLinkCount == 1 ? "" : "s")")
              .font(OtusType.meta.monospacedDigit())
              .foregroundStyle(OtusPalette.mutedText)
          }
        }
        .lineLimit(1)

        if !signals.isEmpty || (note.hasLoadedBody && !note.inboundLinks.isEmpty) {
          HStack(spacing: 6) {
            ForEach(signals, id: \.label) { sig in
              Text(sig.label)
                .font(OtusType.metaStrong)
                .foregroundStyle(sig.foreground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(sig.background))
            }

            if note.hasLoadedBody && !note.inboundLinks.isEmpty {
              HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right")
                  .font(.system(size: 10.5, weight: .semibold))
                Text("Linked by \(note.inboundLinks.count)")
                  .font(OtusType.metaStrong.monospacedDigit())
              }
              .foregroundStyle(OtusPalette.ochreText)
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(OtusPalette.ochreSoft))
            }
          }
        }
      }

      // Cleaned preview box (summary / attachment / links / tags)
      duplicateContentPreview(note: note, summary: summary, isHydrating: isHydrating)

      // Expandable full text toggle
      if note.hasLoadedBody && (!note.bodyMarkdown.isEmpty || !(note.descriptionText ?? "").isEmpty) {
        Button {
          withAnimation(otusMotion(.easeOut(duration: 0.16), reduceMotion: reduceMotion)) {
            if isExpanded {
              expandedCardIds.remove(note.id)
            } else {
              expandedCardIds.insert(note.id)
              state.hydrateNoteIfNeeded(note.id)
            }
          }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 11, weight: .semibold))
            Text(isExpanded ? "Hide full text" : "Show full text")
              .font(OtusType.controlRegular)
          }
          .foregroundStyle(OtusPalette.mutedText)
          .padding(.horizontal, 9)
          .padding(.vertical, 4.5)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(OtusPalette.subtleFill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Hide full text for \(note.title)" : "Show full text for \(note.title)")

        if isExpanded {
          VStack(alignment: .leading, spacing: 10) {
            OtusRule(opacity: 0.7)
            MarkdownRenderView(
              markdown: note.bodyMarkdown.isEmpty ? (note.descriptionText ?? "") : note.bodyMarkdown
            )
          }
          .padding(.top, 2)
        }
      }

      Spacer(minLength: 0)

      // Card-level primary decision
      let mergeBlockReason = state.mergeBlockReason(source: other, target: note)
      Button {
        activePanel = .none
        showTrashPicker = false
        if isWinner {
          mergeWinnerId = nil
          showMergeTextEditor = false
          mergeDraftSourceId = nil
          mergeTextEditedByUser = false
          mergeDraftAutoText = ""
          mergeMarkdownDraft = ""
        } else {
          mergeWinnerId = note.id
          showMergeTextEditor = false
          prepareMergeDraft(for: other)
        }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: isWinner ? "checkmark.circle.fill" : (isLeft ? "arrow.left.to.line" : "arrow.right.to.line"))
            .font(.system(size: 12.5, weight: .semibold))
          Text(isWinner ? "Selected to keep" : (isLoser ? "Switch to keep this instead" : "Keep this · Merge other in"))
            .font(OtusType.control)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .foregroundStyle(isWinner ? .white : (mergeBlockReason != nil ? OtusPalette.mutedText : (isLoser ? OtusPalette.mutedText : OtusPalette.mossText)))
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isWinner ? OtusPalette.mossFill : (isLoser || mergeBlockReason != nil ? OtusPalette.elevatedSurface : OtusPalette.mossSoft))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(isWinner ? .clear : (isLoser || mergeBlockReason != nil ? OtusPalette.hairline : OtusPalette.mossFill.opacity(0.28)), lineWidth: 0.75)
        )
      }
      .buttonStyle(.plain)
      .disabled(mergeBlockReason != nil && !isWinner)
      .help(mergeBlockReason ?? "")
    }
    .padding(18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(cardBg))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(borderColor, style: borderStyle))
    .opacity(isLoser ? 0.84 : 1.0)
  }

  private func duplicateContentPreview(note: VaultNote, summary: NotePreviewSummary, isHydrating: Bool) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if isHydrating && !note.hasLoadedBody {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Fetching note preview from Capacities…")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        }
      } else if !note.hasLoadedBody {
        HStack(spacing: 10) {
          Text("Note text not cached yet.")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
          Spacer()
          OtusActionPill(title: "Fetch Now", icon: "icloud.and.arrow.down") {
            state.hydrateNoteIfNeeded(note.id, force: true)
          }
        }
      } else if summary.hasImageAttachment {
        HStack(alignment: .top, spacing: 11) {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(OtusPalette.ochreSoft)
            .frame(width: 48, height: 48)
            .overlay(
              Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(OtusPalette.ochreText)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(OtusPalette.ochreFill.opacity(0.25), lineWidth: 0.75)
            )
            .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: 4) {
            if let ocr = summary.ocrText {
              Text("OCR: “\(ocr)”")
                .font(OtusType.metaStrong)
                .foregroundStyle(.primary)
                .lineLimit(2)
            } else {
              Text("Image attachment")
                .font(OtusType.metaStrong)
                .foregroundStyle(.primary)
            }
            if !summary.summaryText.isEmpty {
              Text(summary.summaryText)
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.mutedText)
                .lineSpacing(3)
                .lineLimit(4)
            }
          }
        }
      } else {
        if let urlStr = note.externalURL, let url = URL(string: urlStr) {
          HStack(spacing: 8) {
            Image(systemName: "safari")
              .font(.system(size: 12))
              .foregroundStyle(OtusPalette.indigoText)
            Text(note.domain ?? urlStr)
              .font(OtusType.metaStrong)
              .foregroundStyle(OtusPalette.indigoText)
              .lineLimit(1)
            Spacer()
            Button("Open Link") { NSWorkspace.shared.open(url) }
              .buttonStyle(.plain)
              .font(OtusType.metaStrong)
              .foregroundStyle(OtusPalette.indigoText)
          }
        }

        if !summary.summaryText.isEmpty {
          Text(summary.summaryText)
            .font(OtusType.body)
            .foregroundStyle(Color.primary.opacity(0.86))
            .lineSpacing(3.5)
            .lineLimit(4)
        } else if note.externalURL == nil {
          Text("Empty note — safe to merge away or trash.")
            .font(OtusType.body.italic())
            .foregroundStyle(OtusPalette.mutedText)
        }

        if !summary.links.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(summary.links.prefix(3)) { link in
              if let url = URL(string: link.urlString) {
                Button {
                  NSWorkspace.shared.open(url)
                } label: {
                  HStack(spacing: 5) {
                    Image(systemName: "arrow.up.right")
                      .font(.system(size: 10.5, weight: .semibold))
                    Text(link.label)
                      .font(OtusType.meta)
                      .lineLimit(1)
                  }
                  .foregroundStyle(OtusPalette.indigoText)
                }
                .buttonStyle(.plain)
              }
            }
            if summary.totalLinkCount > 3 {
              Text("+\(summary.totalLinkCount - 3) more link\(summary.totalLinkCount - 3 == 1 ? "" : "s")")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.mutedText)
            }
          }
        }

        if !summary.metadataTags.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
              ForEach(summary.metadataTags, id: \.self) { tag in
                Text(tag)
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.mutedText)
                  .padding(.horizontal, 7)
                  .padding(.vertical, 2.5)
                  .background(Capsule().fill(OtusPalette.elevatedSurface))
                  .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
              }
            }
          }
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(OtusPalette.subtleFill))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(OtusPalette.hairline.opacity(0.8), lineWidth: 0.75))
  }

  private struct ComparisonSignal {
    let label: String
    let foreground: Color
    let background: Color
  }

  private func duplicateSignals(
    note: VaultNote,
    other: VaultNote,
    summary: NotePreviewSummary,
    otherSummary: NotePreviewSummary
  ) -> [ComparisonSignal] {
    var out: [ComparisonSignal] = []
    if note.hasLoadedBody && other.hasLoadedBody && !note.isWeblink && !other.isWeblink {
      let diff = note.wordCount - other.wordCount
      if diff >= 30 {
        out.append(ComparisonSignal(label: "Longer (+\(diff) words)", foreground: OtusPalette.mossText, background: OtusPalette.mossSoft))
      }
    }
    if summary.hasImageAttachment && !otherSummary.hasImageAttachment {
      out.append(ComparisonSignal(label: "Has image", foreground: OtusPalette.indigoText, background: OtusPalette.indigoSoft))
    }
    if let d1 = note.lastTouchedDay, let d2 = other.lastTouchedDay, d1 != d2 {
      if d1 > d2 {
        out.append(ComparisonSignal(label: "Newer", foreground: OtusPalette.mutedText, background: OtusPalette.subtleFill))
      } else {
        out.append(ComparisonSignal(label: "Older", foreground: OtusPalette.mutedText, background: OtusPalette.subtleFill))
      }
    }
    return out
  }

  private func duplicateActionDock(for candidate: QueueCandidate, source: VaultNote, partner: VaultNote) -> some View {
    HStack(spacing: 10) {
      OtusActionPill(
        title: "Keep both",
        icon: "checkmark",
        keyHint: "K",
        softTint: OtusPalette.mossSoft,
        foreground: OtusPalette.mossText
      ) {
        state.keepBoth(source, partner)
        resetPanels()
      }

      OtusActionPill(
        title: "Rework",
        icon: "pencil",
        keyHint: "R",
        tint: activePanel == .rework ? OtusPalette.mossFill : nil
      ) {
        showTrashPicker = false
        if activePanel == .rework {
          activePanel = .none
        } else {
          openRework()
        }
      }

      OtusActionPill(
        title: "Skip",
        icon: "forward",
        keyHint: "Space"
      ) {
        state.skipNote(source)
        resetPanels()
      }

      Spacer()

      OtusActionPill(
        title: "Trash…",
        icon: "trash",
        keyHint: "⌫",
        softTint: OtusPalette.rustSoft,
        foreground: OtusPalette.rustText
      ) {
        activePanel = .none
        showTrashPicker.toggle()
      }
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 14)
    .frame(maxWidth: 1020)
    .frame(maxWidth: .infinity)
    .background(OtusPalette.canvasBase.opacity(0.95))
  }

  private func duplicateMergeConfirmDock(winner: VaultNote, loser: VaultNote) -> some View {
    let winnerLive = state.notesById[winner.id] ?? winner
    let loserLive = state.notesById[loser.id] ?? loser
    let isHydratingLoser = state.hydratingNoteIds.contains(loserLive.id)
    let needsHydration = !loserLive.hasLoadedBody
    let blockReason = state.mergeBlockReason(source: loserLive, target: winnerLive)
    let mergeDisabled = needsHydration || blockReason != nil

    return HStack(spacing: 10) {
      OtusActionPill(title: "Cancel", keyHint: "Esc") {
        mergeWinnerId = nil
        showMergeTextEditor = false
        mergeDraftSourceId = nil
        mergeTextEditedByUser = false
        mergeDraftAutoText = ""
        mergeMarkdownDraft = ""
      }

      OtusActionPill(
        title: showMergeTextEditor ? "Hide text" : "Edit merged text",
        icon: "square.and.pencil",
        tint: showMergeTextEditor ? OtusPalette.mossFill : nil
      ) {
        showMergeTextEditor.toggle()
      }

      if needsHydration {
        if isHydratingLoser {
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Fetching source text…")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          }
        } else {
          OtusActionPill(title: "Fetch Source Text", icon: "icloud.and.arrow.down") {
            state.hydrateNoteIfNeeded(loserLive.id, force: true)
          }
        }
      } else if let blockReason {
        HStack(spacing: 5) {
          Image(systemName: "exclamationmark.octagon")
            .font(.system(size: 11.5))
          Text(blockReason)
            .font(OtusType.meta)
            .lineLimit(1)
        }
        .foregroundStyle(OtusPalette.rustText)
        .help(blockReason)
      } else if loserLive.hasLoadedBody && !loserLive.inboundLinks.isEmpty {
        HStack(spacing: 5) {
          Image(systemName: "exclamationmark.triangle")
            .font(.system(size: 11.5))
          Text("\(loserLive.inboundLinks.count) link\(loserLive.inboundLinks.count == 1 ? "" : "s") point to “\(shortLabel(loserLive.title))”")
            .font(OtusType.meta)
        }
        .foregroundStyle(OtusPalette.ochreText)
      }

      Spacer()

      OtusActionPill(
        title: "Merge “\(shortLabel(loserLive.title))” into “\(shortLabel(winnerLive.title))”",
        icon: "arrow.triangle.merge",
        keyHint: "⌘↩",
        tint: OtusPalette.mossFill,
        disabled: mergeDisabled
      ) {
        guard !mergeDisabled else { return }
        if state.queueMerge(source: loserLive, into: winnerLive, appendMarkdown: mergeMarkdownDraft) {
          resetPanels()
        }
      }
      .keyboardShortcut(.return, modifiers: [.command])
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 14)
    .frame(maxWidth: 1020)
    .frame(maxWidth: .infinity)
    .background(OtusPalette.canvasBase.opacity(0.95))
  }

  private func duplicateMergeEditorDrawer(winner: VaultNote, loser: VaultNote) -> some View {
    let loserLive = state.notesById[loser.id] ?? loser
    let isHydratingLoser = state.hydratingNoteIds.contains(loserLive.id)

    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Text appended to “\(winner.title)” (editable — “\(loserLive.title)” moves to Trash only if append succeeds):")
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
        Spacer()
        Button("Done") { showMergeTextEditor = false }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
      }
      if !loserLive.hasLoadedBody {
        HStack(spacing: 8) {
          if isHydratingLoser {
            ProgressView().controlSize(.small)
            Text("Fetching “\(loserLive.title)” from Capacities before merging…")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          } else {
            Image(systemName: "exclamationmark.triangle")
              .font(.system(size: 11.5))
              .foregroundStyle(OtusPalette.ochreText)
            Text("Source note text isn't cached yet — merge is paused until it loads.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.ochreText)
            Spacer()
            OtusActionPill(title: "Fetch Now", icon: "icloud.and.arrow.down") {
              state.hydrateNoteIfNeeded(loserLive.id, force: true)
            }
          }
        }
      }
      TextEditor(text: $mergeMarkdownDraft)
        .font(OtusType.mono)
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(height: 92)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
    }
  }

  private func duplicateTrashPickerDrawer(source: VaultNote, partner: VaultNote) -> some View {
    let sourceBlock = state.trashBlockReason(for: source.id)
    let partnerBlock = state.trashBlockReason(for: partner.id)

    return HStack(spacing: 12) {
      Text("Which note should move to recoverable Capacities Trash?")
        .font(OtusType.control)
      Spacer()
      OtusActionPill(
        title: "Trash “\(shortLabel(source.title))”",
        icon: "trash",
        softTint: OtusPalette.rustSoft,
        foreground: OtusPalette.rustText,
        disabled: sourceBlock != nil
      ) {
        if state.queueTrash(source) {
          resetPanels()
        }
      }
      .help(sourceBlock ?? "Move “\(source.title)” to recoverable Capacities Trash")
      OtusActionPill(
        title: "Trash “\(shortLabel(partner.title))”",
        icon: "trash",
        softTint: OtusPalette.rustSoft,
        foreground: OtusPalette.rustText,
        disabled: partnerBlock != nil
      ) {
        if state.queueTrash(partner) {
          resetPanels()
        }
      }
      .help(partnerBlock ?? "Move “\(partner.title)” to recoverable Capacities Trash")
      Button("Cancel") { showTrashPicker = false }
        .buttonStyle(.plain)
        .font(OtusType.metaStrong)
        .foregroundStyle(OtusPalette.mutedText)
    }
  }

  private var backupBodyHintBanner: some View {
    HStack(spacing: 10) {
      Image(systemName: "bolt.horizontal")
        .foregroundStyle(OtusPalette.indigoText)
      Text("Only \(state.hydratedBodyCount.formatted())/\(state.notes.count.formatted()) note bodies are cached locally. Load them once from your Capacities backup for instant browsing and better duplicate checks.")
        .font(OtusType.meta)
        .foregroundStyle(Color.primary.opacity(0.85))
      Spacer()
      OtusActionPill(title: "Load Backup…") {
        state.presentSeedFromBackupPicker()
      }
      Button {
        hideBackupBodyHint = true
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(OtusPalette.mutedText)
          .frame(width: 22, height: 22)
          .background(Circle().fill(OtusPalette.elevatedSurface.opacity(0.75)))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss backup hint")
      .help("Hide this hint")
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(OtusPalette.indigoSoft))
  }

  private func shortLabel(_ raw: String) -> String {
    raw.count > 24 ? String(raw.prefix(23)) + "…" : raw
  }

  // MARK: - One Note at a Time Reading Stage

  private func noteStage(_ candidate: QueueCandidate) -> some View {
    let note = state.notesById[candidate.note.id] ?? candidate.note
    let isHydrating = state.hydratingNoteIds.contains(note.id)

    return VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          // Title leads directly (no uppercase kicker above heading)
          VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
              Text(note.title)
                .font(OtusType.noteTitle)
                .tracking(-0.4)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

              Spacer(minLength: 8)

              OtusActionPill(title: "Open in Capacities", icon: "arrow.up.forward.app", keyHint: "O") {
                state.openInCapacities(note)
              }
              .help("Open directly in Capacities desktop (O)")
            }

            // Plain-English flag & metadata row
            HStack(spacing: 8) {
              flagBadge(candidate.flag)
              OtusTypeChip(objectType: note.objectType)

              Text(candidate.reason)
                .font(OtusType.metaStrong)
                .foregroundStyle(OtusPalette.mutedText)
                .lineLimit(1)
                .help(candidate.reason)

              if note.hasLoadedBody && !note.isWeblink {
                Text("·")
                  .foregroundStyle(OtusPalette.mutedText.opacity(0.6))
                Text("\(note.wordCount) words")
                  .font(OtusType.meta.monospacedDigit())
                  .foregroundStyle(OtusPalette.mutedText)
              }

              if note.hasLoadedBody && !note.inboundLinks.isEmpty {
                HStack(spacing: 4) {
                  Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 10.5, weight: .semibold))
                  Text("Linked by \(note.inboundLinks.count)")
                    .font(OtusType.metaStrong.monospacedDigit())
                }
                .foregroundStyle(OtusPalette.ochreText)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(OtusPalette.ochreSoft))
                .help("\(note.inboundLinks.count) other note\(note.inboundLinks.count == 1 ? "" : "s") link to this one — check before trashing.")
              }
            }
          }

          // Backup-body hint if user hasn't loaded note text yet
          if !hideBackupBodyHint
              && state.vaultSource?.kind == .capacitiesAPI
              && state.hydratedBodyCount < max(10, state.notes.count / 4)
              && !note.hasLoadedBody
              && !isHydrating {
            backupBodyHintBanner
          }

          // External link strip for Weblinks
          if let urlStr = note.externalURL, let url = URL(string: urlStr) {
            HStack(spacing: 10) {
              Image(systemName: "safari")
                .font(.system(size: 13))
                .foregroundStyle(OtusPalette.indigoText)
              Text(note.domain ?? urlStr)
                .font(OtusType.metaStrong)
                .foregroundStyle(OtusPalette.indigoText)
                .lineLimit(1)
              Spacer()
              Button("Open in Browser") {
                NSWorkspace.shared.open(url)
              }
              .buttonStyle(.plain)
              .font(OtusType.control)
              .foregroundStyle(OtusPalette.indigoText)
              .padding(.horizontal, 10)
              .padding(.vertical, 4)
              .background(Capsule().fill(OtusPalette.elevatedSurface))
              .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(OtusPalette.indigoSoft))
          }

          OtusRule()

          // Reading Body
          if isHydrating && !note.hasLoadedBody {
            HStack(spacing: 10) {
              ProgressView().controlSize(.small)
              Text("Fetching note text from Capacities…")
                .font(OtusType.body)
                .foregroundStyle(OtusPalette.mutedText)
            }
            .padding(.vertical, 18)
          } else if !note.hasLoadedBody {
            HStack(spacing: 12) {
              Text("Note text not cached yet.")
                .font(OtusType.body)
                .foregroundStyle(OtusPalette.mutedText)
              OtusActionPill(title: "Fetch Now", icon: "icloud.and.arrow.down") {
                state.hydrateNoteIfNeeded(note.id, force: true)
              }
            }
            .padding(.vertical, 12)
          } else {
            MarkdownRenderView(
              markdown: note.bodyMarkdown.isEmpty ? (note.descriptionText ?? "") : note.bodyMarkdown,
              emptyPlaceholder: "Empty note — safe to Trash or Merge."
            )
          }

          // Tags & link metadata footer
          if !note.tags.isEmpty || !note.collections.isEmpty || (note.hasLoadedBody && (!note.inboundLinks.isEmpty || !note.outboundLinks.isEmpty)) {
            HStack(spacing: 8) {
              if note.hasLoadedBody {
                let linkCount = note.inboundLinks.count + note.outboundLinks.count
                if linkCount > 0 {
                  Text("\(linkCount) link\(linkCount == 1 ? "" : "s")")
                    .font(OtusType.metaStrong)
                    .foregroundStyle(OtusPalette.indigoText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(OtusPalette.indigoSoft))
                }
              }
              ForEach(note.collections, id: \.self) { col in
                Text(col)
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.indigoText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3)
                  .background(Capsule().fill(OtusPalette.indigoSoft))
              }
              ForEach(note.tags.prefix(6), id: \.self) { tag in
                Text("#\(tag)")
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.mutedText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3)
                  .background(Capsule().fill(OtusPalette.subtleFill))
              }
              if note.tags.count > 6 {
                Text("+\(note.tags.count - 6) more")
                  .font(OtusType.metaStrong)
                  .foregroundStyle(OtusPalette.mutedText)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3)
                  .background(Capsule().fill(OtusPalette.subtleFill))
                  .help(note.tags.dropFirst(6).map { "#\($0)" }.joined(separator: " "))
              }
            }
            .padding(.top, 4)
          }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 28)
        .frame(maxWidth: 740, alignment: .leading)
        .frame(maxWidth: .infinity)
      }

      // Inline drawer + Bottom Action Dock
      VStack(spacing: 0) {
        OtusRule()

        if activePanel != .none {
          inlineDrawer(for: candidate, note: note)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .background(OtusPalette.elevatedSurface)
            .overlay(alignment: .bottom) { OtusRule(opacity: 0.7) }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }

        actionDock(for: candidate, note: note)
      }
      .animation(otusMotion(.easeOut(duration: 0.18), reduceMotion: reduceMotion), value: activePanel)
    }
    .background {
      if activePanel == .none && !searchFocused {
        Group {
          Button("") { state.keepNote(note) }.keyboardShortcut("k", modifiers: [])
          Button("") { openRework() }.keyboardShortcut("r", modifiers: [])
          Button("") { openMerge(for: candidate, note: note) }.keyboardShortcut("m", modifiers: [])
          Button("") { state.skipNote(note) }.keyboardShortcut(.space, modifiers: [])
          Button("") { state.queueTrash(note) }.keyboardShortcut(.delete, modifiers: [])
          Button("") { state.openInCapacities(note) }.keyboardShortcut("o", modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      } else if activePanel != .none {
        Button("") { activePanel = .none }
          .keyboardShortcut(.escape, modifiers: [])
          .opacity(0)
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
    }
  }

  private func flagBadge(_ flag: QueueFlag) -> some View {
    let icon: String
    let fg: Color
    let bg: Color
    switch flag {
    case .duplicate:
      icon = "square.on.square"
      fg = OtusPalette.ochreText
      bg = OtusPalette.ochreSoft
    case .shortNote:
      icon = "text.alignleft"
      fg = OtusPalette.ochreText
      bg = OtusPalette.ochreSoft
    case .oldBookmark:
      icon = "link"
      fg = OtusPalette.indigoText
      bg = OtusPalette.indigoSoft
    case .oldUnlinked:
      icon = "clock"
      fg = OtusPalette.rustText
      bg = OtusPalette.rustSoft
    case .unreviewedDaily:
      icon = "calendar"
      fg = OtusPalette.mutedText
      bg = OtusPalette.subtleFill
    case .oldDaily:
      icon = "calendar.badge.clock"
      fg = OtusPalette.ochreText
      bg = OtusPalette.ochreSoft
    case .review:
      icon = "doc.text"
      fg = OtusPalette.mutedText
      bg = OtusPalette.subtleFill
    }

    return HStack(spacing: 5) {
      Image(systemName: icon)
        .font(.system(size: 11, weight: .semibold))
      Text(flag.label)
        .font(OtusType.metaStrong)
    }
    .foregroundStyle(fg)
    .padding(.horizontal, 9)
    .padding(.vertical, 3.5)
    .background(Capsule().fill(bg))
  }

  // MARK: - Inline Drawers (Rework & Merge into…)

  @ViewBuilder
  private func inlineDrawer(for candidate: QueueCandidate, note: VaultNote) -> some View {
    switch activePanel {
    case .none:
      EmptyView()

    case .rework:
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Mark as Needs Rework")
            .font(OtusType.control)
          Spacer()
          Button("Cancel") { activePanel = .none }
            .buttonStyle(.plain)
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        }

        HStack(spacing: 10) {
          TextField("Optional note (what needs rewriting or cleaning up?)", text: $reworkNoteText)
            .textFieldStyle(.plain)
            .font(OtusType.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
            .onSubmit {
              state.markRework(note, note: reworkNoteText, openInCapacitiesAfter: true)
              resetPanels()
            }

          OtusActionPill(title: "Save Only") {
            state.markRework(note, note: reworkNoteText, openInCapacitiesAfter: false)
            resetPanels()
          }

          OtusActionPill(title: "Open in Capacities & Mark", icon: "arrow.up.forward.app", tint: OtusPalette.mossFill) {
            state.markRework(note, note: reworkNoteText, openInCapacitiesAfter: true)
            resetPanels()
          }
        }
      }

    case .merge:
      let sourceLive = state.notesById[note.id] ?? note
      let isHydratingSource = state.hydratingNoteIds.contains(sourceLive.id)
      let needsHydration = !sourceLive.hasLoadedBody
      let targets = cachedMergeTargets.filter { t in
        guard let targetNote = state.notesById[t.noteId] else { return false }
        return state.mergeBlockReason(source: sourceLive, target: targetNote) == nil
      }
      let chosenTarget = selectedTargetId.flatMap { state.notesById[$0] }
      let mergeBlockReason = chosenTarget.flatMap { state.mergeBlockReason(source: sourceLive, target: $0) }
      let mergeDisabled = needsHydration || mergeBlockReason != nil

      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Merge into another note (appends text first, then queues this note for Trash)")
            .font(OtusType.control)
          Spacer()
          Button("Cancel") { activePanel = .none }
            .buttonStyle(.plain)
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        }

        // Target search
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 12))
            .foregroundStyle(OtusPalette.mutedText)
          TextField("Search Capacities notes to merge into…", text: $mergeSearch)
            .textFieldStyle(.plain)
            .font(OtusType.body)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))

        // Suggested targets strip
        if targets.isEmpty {
          Text("No matching target notes found.")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
              ForEach(targets) { t in
                let isSelected = selectedTargetId == t.noteId
                Button {
                  selectedTargetId = t.noteId
                } label: {
                  HStack(spacing: 5) {
                    Text(t.title)
                      .font(OtusType.metaStrong)
                      .lineLimit(1)
                    Text("· \(t.reason)")
                      .font(OtusType.meta)
                      .foregroundStyle(isSelected ? Color.white.opacity(0.84) : OtusPalette.mutedText)
                  }
                  .foregroundStyle(isSelected ? Color.white : Color.primary)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
                  .background(Capsule().fill(isSelected ? OtusPalette.mossFill : OtusPalette.subtleFill))
                }
                .buttonStyle(.plain)
              }
            }
          }
        }

        if let target = chosenTarget {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
              Text("Text appended to \"\(target.title)\" (editable):")
                .font(OtusType.metaStrong)
                .foregroundStyle(OtusPalette.mutedText)
              Spacer()
              Text(target.hasLoadedBody ? "\(target.wordCount) words in target" : "Target not cached")
                .font(OtusType.meta.monospacedDigit())
                .foregroundStyle(OtusPalette.mutedText)
            }
            TextEditor(text: $mergeMarkdownDraft)
              .font(OtusType.mono)
              .scrollContentBackground(.hidden)
              .padding(8)
              .frame(height: 92)
              .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
              .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
          }

          if needsHydration {
            HStack(spacing: 8) {
              if isHydratingSource {
                ProgressView().controlSize(.small)
                Text("Fetching “\(sourceLive.title)” from Capacities before merging…")
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.mutedText)
              } else {
                Image(systemName: "exclamationmark.triangle")
                  .font(.system(size: 11.5))
                  .foregroundStyle(OtusPalette.ochreText)
                Text("Source note text isn't cached yet — merge is paused until it loads.")
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.ochreText)
                Spacer()
                OtusActionPill(title: "Fetch Now", icon: "icloud.and.arrow.down") {
                  state.hydrateNoteIfNeeded(sourceLive.id, force: true)
                }
              }
            }
          }

          HStack {
            if let mergeBlockReason {
              HStack(spacing: 5) {
                Image(systemName: "exclamationmark.octagon")
                  .font(.system(size: 11.5))
                Text(mergeBlockReason)
                  .font(OtusType.meta)
                  .lineLimit(1)
              }
              .foregroundStyle(OtusPalette.rustText)
              .help(mergeBlockReason)
            } else if sourceLive.hasLoadedBody && !sourceLive.inboundLinks.isEmpty {
              HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle")
                  .font(.system(size: 11.5))
                Text("\(sourceLive.inboundLinks.count) note\(sourceLive.inboundLinks.count == 1 ? "" : "s") link to the old note")
                  .font(OtusType.meta)
              }
              .foregroundStyle(OtusPalette.ochreText)
            }
            Spacer()
            OtusActionPill(
              title: "Queue Merge & Trash",
              icon: "arrow.triangle.merge",
              keyHint: "⌘↩",
              tint: OtusPalette.mossFill,
              disabled: mergeDisabled
            ) {
              guard !mergeDisabled else { return }
              if state.queueMerge(source: sourceLive, into: target, appendMarkdown: mergeMarkdownDraft) {
                resetPanels()
              }
            }
            .keyboardShortcut(.return, modifiers: [.command])
          }
        }
      }
    }
  }

  // MARK: - Bottom Action Dock (4 Primary Buttons + Skip)

  private func actionDock(for candidate: QueueCandidate, note: VaultNote) -> some View {
    HStack(spacing: 10) {
      OtusActionPill(
        title: "Keep",
        icon: "checkmark",
        keyHint: "K",
        softTint: OtusPalette.mossSoft,
        foreground: OtusPalette.mossText
      ) {
        state.keepNote(note)
        resetPanels()
      }

      OtusActionPill(
        title: "Rework",
        icon: "pencil",
        keyHint: "R",
        tint: activePanel == .rework ? OtusPalette.mossFill : nil
      ) {
        if activePanel == .rework {
          activePanel = .none
        } else {
          openRework()
        }
      }

      OtusActionPill(
        title: "Merge into…",
        icon: "arrow.triangle.merge",
        keyHint: "M",
        tint: activePanel == .merge ? OtusPalette.mossFill : nil
      ) {
        if activePanel == .merge {
          activePanel = .none
        } else {
          openMerge(for: candidate, note: note)
        }
      }

      OtusActionPill(
        title: "Skip",
        icon: "forward",
        keyHint: "Space"
      ) {
        state.skipNote(note)
        resetPanels()
      }

      Spacer()

      let trashBlock = state.trashBlockReason(for: note.id)
      OtusActionPill(
        title: "Trash",
        icon: "trash",
        keyHint: "⌫",
        softTint: OtusPalette.rustSoft,
        foreground: OtusPalette.rustText,
        disabled: trashBlock != nil
      ) {
        if state.queueTrash(note) {
          resetPanels()
        }
      }
      .help(trashBlock ?? "Queue note for recoverable Capacities Trash (⌫)")
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 14)
    .frame(maxWidth: 740)
    .frame(maxWidth: .infinity)
    .background(OtusPalette.canvasBase.opacity(0.95))
  }

  // MARK: - Non-Blocking Daily Goal Milestone Banner

  private var goalMilestoneBanner: some View {
    let today = CalendarDay.today()
    let todays = state.decisions.values.filter { $0.decidedDay == today && $0.status != .skipped }
    let kept = todays.filter { $0.status == .kept }.count
    let rework = todays.filter { $0.status == .rework }.count
    let merged = todays.filter { $0.status == .merged }.count
    let trashed = todays.filter { $0.status == .trashed }.count

    var parts: [String] = []
    if kept > 0 { parts.append("\(kept) kept") }
    if rework > 0 { parts.append("\(rework) to rework") }
    if merged > 0 { parts.append("\(merged) merged") }
    if trashed > 0 { parts.append("\(trashed) queued for Trash") }

    return HStack(spacing: 12) {
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: 16))
        .foregroundStyle(OtusPalette.mossText)
      VStack(alignment: .leading, spacing: 1) {
        Text("That's \(state.todayReviewedCount) notes today.")
          .font(OtusType.control)
        Text(parts.isEmpty ? "Nice stopping point — or keep browsing below." : parts.joined(separator: " · "))
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
      }
      Spacer()
      if !state.pendingGroups.isEmpty {
        OtusActionPill(
          title: "Review Pending (\(state.pendingGroups.count))",
          icon: "arrow.triangle.2.circlepath",
          tint: OtusPalette.mossFill
        ) {
          state.continuePastDailyGoal()
          state.selectedSection = .pending
        }
      }
      OtusActionPill(title: "Do 10 More") {
        state.continuePastDailyGoal()
      }
      Button {
        state.dismissGoalMilestoneBanner()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(OtusPalette.mutedText)
          .frame(width: 22, height: 22)
          .background(Circle().fill(OtusPalette.elevatedSurface.opacity(0.8)))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss daily milestone banner")
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 10)
    .background(OtusPalette.mossSoft.opacity(0.85))
  }

  // MARK: - Empty Queue

  private var emptyQueueView: some View {
    let totalSkipped = state.skippedDecisionCount + state.skippedIds.count
    return VStack(spacing: 0) {
      Spacer()
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 24))
            .foregroundStyle(OtusPalette.mossText)
          Text("Nothing left in \(state.selectedFilter.label).")
            .font(.system(size: 24, weight: .medium, design: .serif))
        }

        Text(
          state.pendingGroups.isEmpty
            ? "Pick another filter above, or come back after your next Capacities sync."
            : "You have \(state.pendingGroups.count) pending change\(state.pendingGroups.count == 1 ? "" : "s") ready to review and sync to Capacities."
        )
        .font(OtusType.readingBody)
        .foregroundStyle(OtusPalette.mutedText)

        HStack(spacing: 10) {
          if !state.pendingGroups.isEmpty {
            OtusActionPill(title: "Review Pending (\(state.pendingGroups.count))", icon: "arrow.triangle.2.circlepath", tint: OtusPalette.mossFill) {
              state.selectedSection = .pending
            }
          }
          if totalSkipped > 0 {
            OtusActionPill(title: "Bring Back \(totalSkipped) Skipped") {
              state.resetSkipped()
            }
          }
          if state.selectedFilter != .all {
            OtusActionPill(title: "Show All") {
              state.selectFilter(.all)
            }
          }
        }
      }
      .padding(32)
      .frame(maxWidth: 560, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(OtusPalette.elevatedSurface))
      .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
      Spacer()
    }
    .padding(36)
  }

  // MARK: - Helpers

  private func openRework() {
    activePanel = .rework
    reworkNoteText = ""
  }

  private func prepareMergeDraft(for source: VaultNote) {
    let liveSource = state.notesById[source.id] ?? source
    mergeDraftSourceId = liveSource.id
    mergeTextEditedByUser = false
    if liveSource.hasLoadedBody {
      let composed = PruningEngine.composeMergeMarkdown(source: liveSource, day: .today())
      mergeDraftAutoText = composed
      mergeMarkdownDraft = composed
    } else {
      mergeDraftAutoText = ""
      mergeMarkdownDraft = ""
      state.hydrateNoteIfNeeded(liveSource.id, force: true)
    }
  }

  private func scheduleMergeTargetRefresh(
    for source: VaultNote,
    duplicatePartnerId: String?,
    query: String,
    immediate: Bool
  ) {
    mergeSearchTask?.cancel()
    let snapshotNotes = state.notes
    let snapshotDecisions = state.decisions
    let snapshotSource = source
    let partnerId = duplicatePartnerId

    if immediate {
      let computed = PruningEngine.suggestedMergeTargets(
        for: snapshotSource,
        duplicatePartnerId: partnerId,
        in: snapshotNotes,
        decisions: snapshotDecisions,
        searchQuery: query,
        limit: 8
      )
      cachedMergeTargets = computed
      return
    }

    mergeSearchTask = Task {
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled else { return }
      let computed = await Task.detached(priority: .userInitiated) {
        PruningEngine.suggestedMergeTargets(
          for: snapshotSource,
          duplicatePartnerId: partnerId,
          in: snapshotNotes,
          decisions: snapshotDecisions,
          searchQuery: query,
          limit: 8
        )
      }.value
      guard !Task.isCancelled else { return }
      cachedMergeTargets = computed
    }
  }

  private func openMerge(for candidate: QueueCandidate, note: VaultNote, preselectedTarget: VaultNote? = nil) {
    let sourceLive = state.notesById[note.id] ?? note
    activePanel = .merge
    mergeSearch = ""
    prepareMergeDraft(for: sourceLive)
    scheduleMergeTargetRefresh(
      for: sourceLive,
      duplicatePartnerId: candidate.duplicatePartnerId,
      query: "",
      immediate: true
    )

    if let preselectedTarget,
       state.mergeBlockReason(source: sourceLive, target: preselectedTarget) == nil {
      selectedTargetId = preselectedTarget.id
    } else if let dupId = candidate.duplicatePartnerId,
              let dupNote = state.notesById[dupId],
              state.mergeBlockReason(source: sourceLive, target: dupNote) == nil {
      selectedTargetId = dupId
    } else {
      let first = cachedMergeTargets.first { t in
        guard let targetNote = state.notesById[t.noteId] else { return false }
        return state.mergeBlockReason(source: sourceLive, target: targetNote) == nil
      }
      selectedTargetId = first?.noteId
    }
  }

  private func resetPanels() {
    mergeSearchTask?.cancel()
    mergeSearchTask = nil
    cachedMergeTargets = []
    activePanel = .none
    reworkNoteText = ""
    mergeSearch = ""
    selectedTargetId = nil
    mergeMarkdownDraft = ""
    mergeDraftAutoText = ""
    mergeDraftSourceId = nil
    mergeTextEditedByUser = false
    mergeWinnerId = nil
    expandedCardIds = []
    showMergeTextEditor = false
    showTrashPicker = false
  }
}
