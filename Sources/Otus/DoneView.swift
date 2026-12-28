import SwiftUI
import OtusCore

struct DoneView: View {
  @Bindable var state: AppState
  @State private var selectedStatus: NoteDecisionStatus = .kept
  @State private var searchQuery: String = ""
  @FocusState private var searchFocused: Bool
  @Namespace private var tabNS

  private func count(for status: NoteDecisionStatus) -> Int {
    state.decisions.values.filter { $0.status == status }.count
  }

  private var visibleDecisions: [NoteDecision] {
    let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return state.decisions.values
      .filter { $0.status == selectedStatus }
      .filter { d in
        q.isEmpty
          || d.noteTitle.lowercased().contains(q)
          || d.detail.lowercased().contains(q)
          || d.noteObjectType.lowercased().contains(q)
      }
      .sorted {
        if $0.decidedDay != $1.decidedDay { return $0.decidedDay > $1.decidedDay }
        return $0.noteTitle.localizedCaseInsensitiveCompare($1.noteTitle) == .orderedAscending
      }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        OtusSlidingTabs(
          options: NoteDecisionStatus.allCases,
          selection: $selectedStatus,
          label: { status in "\(status.label) (\(count(for: status)))" },
          namespace: tabNS,
          idPrefix: "done"
        )

        Spacer()

        OtusSearchField(placeholder: "Filter notes…", text: $searchQuery, focus: $searchFocused)
          .frame(width: 220)
      }
      .padding(.horizontal, 28)
      .padding(.vertical, 14)
      .overlay(alignment: .bottom) { OtusRule(opacity: 0.75) }

      if selectedStatus == .rework && count(for: .rework) >= 5 {
        HStack(spacing: 8) {
          Image(systemName: "clock.badge.exclamationmark")
            .font(.system(size: 13))
            .foregroundStyle(OtusPalette.ochreText)
          Text("\(count(for: .rework)) notes are waiting in Needs Rework. Open one to finish it, or mark it Done / Trash so this list doesn't pile up.")
            .font(OtusType.meta)
            .foregroundStyle(Color.primary.opacity(0.86))
          Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .background(OtusPalette.ochreSoft.opacity(0.7))
        .overlay(alignment: .bottom) { OtusRule(opacity: 0.5) }
      }

      ScrollView {
        if visibleDecisions.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("No \(selectedStatus.label.lowercased()) notes yet.")
              .font(OtusType.sectionTitle)
            Text(
              selectedStatus == .skipped
                ? "Skipped notes stay out of Queue across restarts until you put them back."
                : "Review notes in Queue to build this list."
            )
            .font(OtusType.body)
            .foregroundStyle(OtusPalette.mutedText)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(32)
        } else {
          let today = CalendarDay.today()
          let syncedTrashIds = Set(
            state.syncedActions
              .filter { $0.kind == .trash }
              .map { $0.sourceNoteId.lowercased() }
          )
          let syncedMergeIds = Set(
            state.syncedActions
              .filter { $0.kind == .mergeAppend }
              .map { $0.sourceNoteId.lowercased() }
          )
          LazyVStack(spacing: 0) {
            ForEach(visibleDecisions) { decision in
              decisionRow(
                decision,
                syncedTrashIds: syncedTrashIds,
                syncedMergeIds: syncedMergeIds,
                today: today
              )
              OtusRule(opacity: 0.45)
                .padding(.horizontal, 28)
            }
          }
          .padding(.vertical, 8)
        }
      }
    }
    .background {
      Button("") { searchFocused = true }
        .keyboardShortcut("f", modifiers: [.command])
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
  }

  private func decisionRow(
    _ decision: NoteDecision,
    syncedTrashIds: Set<String>,
    syncedMergeIds: Set<String>,
    today: CalendarDay
  ) -> some View {
    let sourceNote = state.notesById[decision.noteId]
    let normId = decision.noteId.lowercased()
    let alreadySyncedTrash = syncedTrashIds.contains(normId)
    let hasSyncedMerge = syncedMergeIds.contains(normId)
    let waitingDays = max(0, today.days(since: decision.decidedDay))
    let dateLabel: String = {
      if decision.status == .rework {
        if waitingDays == 0 { return "Added today" }
        if waitingDays == 1 { return "Waiting 1d" }
        return "Waiting \(waitingDays)d"
      }
      return decision.decidedDay.displayShort
    }()

    return HStack(spacing: 12) {
      if decision.status == .skipped {
        Image(systemName: "forward.circle")
          .font(.system(size: 13))
          .foregroundStyle(OtusPalette.mutedText)
          .accessibilityHidden(true)
      }

      OtusTypeChip(objectType: decision.noteObjectType)

      VStack(alignment: .leading, spacing: 2) {
        Text(decision.noteTitle)
          .font(OtusType.rowTitle)
          .lineLimit(1)
        if !decision.detail.isEmpty {
          Text(decision.detail)
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
            .lineLimit(1)
        }
      }

      Spacer()

      Text(dateLabel)
        .font(OtusType.meta.monospacedDigit())
        .foregroundStyle(decision.status == .rework && waitingDays >= 7 ? OtusPalette.ochreText : OtusPalette.mutedText)

      if let sourceNote, decision.status != .trashed && decision.status != .merged {
        OtusActionPill(
          title: decision.status == .rework ? "Open" : "Open in Capacities",
          icon: "arrow.up.forward.app"
        ) {
          state.openInCapacities(sourceNote)
        }
        .help("Open directly in Capacities")
      }

      if decision.status == .rework {
        OtusActionPill(
          title: "Done",
          icon: "checkmark",
          softTint: OtusPalette.mossSoft,
          foreground: OtusPalette.mossText
        ) {
          state.markReworkDone(decision)
        }
        .help("Mark as reworked and kept")

        OtusActionPill(
          title: "Trash",
          icon: "trash",
          softTint: OtusPalette.rustSoft,
          foreground: OtusPalette.rustText
        ) {
          state.trashFromRework(decision)
        }
        .help("Queue for recoverable Capacities Trash")
      }

      if alreadySyncedTrash {
        Text("Synced")
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
      } else if hasSyncedMerge {
        Text("Merged")
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.ochreText)
          .help("Text was already appended to the target note in Capacities — review in Pending instead of returning to Queue.")
      } else {
        OtusActionPill(title: "Put Back") {
          state.restoreDecisionToQueue(decision)
        }
      }
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 11)
  }
}
