import SwiftUI
import OtusCore

struct PendingChangesView: View {
  @Bindable var state: AppState
  @State private var selectedTab: PendingTab = .pending
  @State private var expandedGroupIds: Set<String> = []
  @Namespace private var tabNS

  enum PendingTab: String, CaseIterable, Identifiable {
    case pending = "Pending"
    case synced = "Synced"
    var id: String { rawValue }
  }

  private var groups: [PendingActionGroup] {
    selectedTab == .pending ? state.pendingGroups : state.syncedGroups
  }

  private var failedPendingCount: Int {
    state.pendingGroups.filter { !($0.lastError ?? "").isEmpty }.count
  }

  private var waitingPendingCount: Int {
    max(0, state.pendingGroups.count - failedPendingCount)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack(alignment: .top, spacing: 16) {
          VStack(alignment: .leading, spacing: 6) {
            Text("Pending Changes")
              .font(.system(size: 24, weight: .medium, design: .serif))
            Text("Nothing changes in Capacities until you click Sync. Merges always append to the target note first—the old note is only moved to Trash if the append succeeds.")
              .font(OtusType.body)
              .foregroundStyle(OtusPalette.mutedText)
              .fixedSize(horizontal: false, vertical: true)
          }

          Spacer()

          OtusSlidingTabs(
            options: PendingTab.allCases,
            selection: $selectedTab,
            label: { tab in
              tab == .pending
                ? "Pending (\(state.pendingGroups.count))"
                : "Synced (\(state.syncedGroups.count))"
            },
            namespace: tabNS,
            idPrefix: "pending"
          )
        }

        if selectedTab == .pending && !state.pendingGroups.isEmpty {
          HStack(spacing: 12) {
            OtusActionPill(
              title: state.isSyncingPending
                ? "Syncing to Capacities…"
                : "Sync \(state.pendingGroups.count) Change\(state.pendingGroups.count == 1 ? "" : "s") to Capacities",
              icon: "arrow.triangle.2.circlepath",
              keyHint: "⇧⌘S",
              tint: OtusPalette.mossFill,
              disabled: state.isSyncingPending || state.vaultSource?.kind != .capacitiesAPI
            ) {
              state.showSyncConfirmation = true
            }

            if failedPendingCount > 0 {
              OtusActionPill(
                title: "Retry Failed (\(failedPendingCount))",
                icon: "arrow.clockwise",
                softTint: OtusPalette.rustSoft,
                foreground: OtusPalette.rustText,
                disabled: state.isSyncingPending || state.vaultSource?.kind != .capacitiesAPI
              ) {
                state.retryFailedPending()
              }

              Text("\(failedPendingCount) failed · \(waitingPendingCount) waiting")
                .font(OtusType.metaStrong.monospacedDigit())
                .foregroundStyle(OtusPalette.ochreText)
            }

            if state.vaultSource?.kind != .capacitiesAPI {
              Text("Connect your Capacities API token to sync live changes.")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.ochreText)
            }

            Spacer()
          }
        } else if selectedTab == .synced && !state.syncedGroups.isEmpty {
          HStack(spacing: 12) {
            Text("\(state.syncedGroups.count) synced change\(state.syncedGroups.count == 1 ? "" : "s") recorded locally.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
            Spacer()
            OtusActionPill(
              title: "Clear Synced",
              icon: "trash"
            ) {
              state.clearSyncedPendingActions()
            }
          }
        }

        OtusRule()

        if groups.isEmpty {
          emptyState
        } else {
          LazyVStack(spacing: 10) {
            ForEach(groups) { group in
              groupCard(group)
            }
          }
        }
      }
      .padding(32)
      .frame(maxWidth: 960, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
  }

  private func groupCard(_ group: PendingActionGroup) -> some View {
    let isExpanded = expandedGroupIds.contains(group.id)
    let hasPairedTrash = group.actions.contains(where: { $0.kind == .trash })
    let isHalfSyncedMerge = group.appendSynced && !group.isSynced
    let style = badgeStyle(
      for: group.kind,
      hasPairedTrash: hasPairedTrash,
      isHalfSyncedMerge: isHalfSyncedMerge
    )

    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        HStack(spacing: 5) {
          Image(systemName: style.icon)
            .font(.system(size: 11.5, weight: .semibold))
          Text(style.label)
            .font(OtusType.metaStrong)
        }
        .foregroundStyle(style.fg)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(style.bg))

        VStack(alignment: .leading, spacing: 2) {
          switch group.kind {
          case .mergeAppend:
            Text("\"\(group.sourceTitle)\"  →  \"\(group.targetTitle ?? "Target")\"")
              .font(OtusType.rowTitle)
              .lineLimit(1)
            Text(
              isHalfSyncedMerge
                ? "Text is already appended to \"\(group.targetTitle ?? "target")\". Retry Sync to finish moving the source note to Trash."
                : (hasPairedTrash
                  ? "Appends content to \(group.targetObjectType ?? "note"), then moves source to Trash."
                  : "Appends content to \(group.targetObjectType ?? "note") and keeps the source note.")
            )
            .font(OtusType.meta)
            .foregroundStyle(isHalfSyncedMerge ? OtusPalette.ochreText : OtusPalette.mutedText)
          case .appendSection:
            Text(group.targetTitle ?? group.sourceTitle)
              .font(OtusType.rowTitle)
              .lineLimit(1)
            Text("Appends Markdown section to \(group.targetObjectType ?? "note").")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          case .createHub:
            Text(group.targetTitle ?? group.sourceTitle)
              .font(OtusType.rowTitle)
              .lineLimit(1)
            Text("Creates a new \(group.targetObjectType ?? "Page") object in Capacities.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          case .trash:
            Text(group.sourceTitle)
              .font(OtusType.rowTitle)
              .lineLimit(1)
          }
        }

        OtusTypeChip(objectType: group.kind == .appendSection || group.kind == .createHub ? (group.targetObjectType ?? group.sourceObjectType) : group.sourceObjectType)

        Spacer()

        Text(group.syncedDay.map { "Synced \($0.displayShort)" } ?? group.createdDay.displayShort)
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)

        if !group.appendMarkdown.isEmpty {
          Button(isExpanded ? "Hide" : "Preview") {
            if isExpanded {
              expandedGroupIds.remove(group.id)
            } else {
              expandedGroupIds.insert(group.id)
            }
          }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
        }

        if !group.isSynced {
          if isHalfSyncedMerge {
            Image(systemName: "lock.fill")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(OtusPalette.ochreText)
              .frame(width: 24, height: 24)
              .background(Circle().fill(OtusPalette.ochreSoft))
              .accessibilityLabel("Cannot cancel half-synced merge")
              .help("Content was already appended to the target note. Retry Sync to finish Trash.")
          } else {
            Button {
              state.discardPendingGroup(group)
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OtusPalette.mutedText)
                .frame(width: 24, height: 24)
                .background(Circle().fill(OtusPalette.subtleFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel pending change")
            .help("Cancel and return note to Queue")
          }
        }
      }

      if let err = group.lastError, !err.isEmpty {
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.circle")
            .font(.system(size: 12))
          Text(err)
            .font(OtusType.meta)
        }
        .foregroundStyle(OtusPalette.rustText)
      }

      if isExpanded && !group.appendMarkdown.isEmpty {
        Text(group.appendMarkdown)
          .font(OtusType.mono)
          .foregroundStyle(Color.primary.opacity(0.9))
          .textSelection(.enabled)
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
      }
    }
    .padding(15)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(OtusPalette.elevatedSurface))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
  }

  private func badgeStyle(
    for kind: PendingActionKind,
    hasPairedTrash: Bool,
    isHalfSyncedMerge: Bool
  ) -> (label: String, icon: String, fg: Color, bg: Color) {
    if isHalfSyncedMerge {
      return (
        "Merged — Trash failed",
        "exclamationmark.triangle",
        OtusPalette.ochreText,
        OtusPalette.ochreSoft
      )
    }
    switch kind {
    case .mergeAppend:
      return (
        hasPairedTrash ? "Merge + Trash" : "Merge Append",
        "arrow.triangle.merge",
        OtusPalette.mossText,
        OtusPalette.mossSoft
      )
    case .appendSection:
      return (
        "Append Section",
        "text.append",
        OtusPalette.indigoText,
        OtusPalette.indigoSoft
      )
    case .createHub:
      return (
        "Create Hub",
        "doc.badge.plus",
        OtusPalette.ochreText,
        OtusPalette.ochreSoft
      )
    case .trash:
      return (
        "Move to Trash",
        "trash",
        OtusPalette.rustText,
        OtusPalette.rustSoft
      )
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(selectedTab == .pending ? "No pending changes." : "Nothing synced yet.")
        .font(OtusType.sectionTitle)
      Text(
        selectedTab == .pending
          ? "Press Merge (M) or Trash (⌫) on a note in Queue and it will wait here safely until you sync."
          : "Once you push changes to Capacities, they'll show up here."
      )
      .font(OtusType.body)
      .foregroundStyle(OtusPalette.mutedText)
    }
    .padding(.vertical, 24)
  }
}
