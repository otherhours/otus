import SwiftUI
import OtusCore

struct PendingChangesView: View {
  @Bindable var state: AppState
  @State private var selectedTab: PendingTab = .pending
  @State private var expandedGroupIds: Set<String> = []
  @State private var confirmSync: Bool = false
  @Namespace private var tabNS

  enum PendingTab: String, CaseIterable, Identifiable {
    case pending = "Pending"
    case synced = "Synced"
    var id: String { rawValue }
  }

  private var groups: [PendingActionGroup] {
    selectedTab == .pending ? state.pendingGroups : state.syncedGroups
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
              disabled: state.isSyncingPending
            ) {
              confirmSync = true
            }

            if state.vaultSource?.kind != .capacitiesAPI {
              Text("Connect your Capacities API token to sync live changes.")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.ochreText)
            }

            Spacer()
          }
        }

        OtusRule()

        if groups.isEmpty {
          emptyState
        } else {
          VStack(spacing: 10) {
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
    .alert("Sync \(state.pendingGroups.count) change\(state.pendingGroups.count == 1 ? "" : "s") to Capacities?", isPresented: $confirmSync) {
      Button("Cancel", role: .cancel) {}
      Button("Sync Now") {
        state.syncPendingToCapacities()
      }
    } message: {
      let mergeCount = state.pendingGroups.filter(\.isMerge).count
      let trashOnly = state.pendingGroups.count - mergeCount
      Text(
        mergeCount > 0
          ? "\(mergeCount) merge\(mergeCount == 1 ? "" : "s") will append text to the target note first, then move the old note to recoverable Capacities Trash. \(trashOnly) standalone note\(trashOnly == 1 ? "" : "s") will move to recoverable Trash."
          : "\(trashOnly) note\(trashOnly == 1 ? "" : "s") will move to recoverable Capacities Trash."
      )
    }
  }

  private func groupCard(_ group: PendingActionGroup) -> some View {
    let isExpanded = expandedGroupIds.contains(group.id)
    let badgeFG = group.isMerge ? OtusPalette.mossText : OtusPalette.rustText
    let badgeBG = group.isMerge ? OtusPalette.mossSoft : OtusPalette.rustSoft

    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        HStack(spacing: 5) {
          Image(systemName: group.isMerge ? "arrow.triangle.merge" : "trash")
            .font(.system(size: 11.5, weight: .semibold))
          Text(group.isMerge ? "Merge + Trash" : "Move to Trash")
            .font(OtusType.metaStrong)
        }
        .foregroundStyle(badgeFG)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(badgeBG))

        VStack(alignment: .leading, spacing: 2) {
          if group.isMerge, let target = group.targetTitle {
            Text("\"\(group.sourceTitle)\"  →  \"\(target)\"")
              .font(OtusType.rowTitle)
              .lineLimit(1)
            Text("Appends content to \(group.targetObjectType ?? "note"), then moves source to Trash.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          } else {
            Text(group.sourceTitle)
              .font(OtusType.rowTitle)
              .lineLimit(1)
          }
        }

        OtusTypeChip(objectType: group.sourceObjectType)

        Spacer()

        Text(group.syncedDay.map { "Synced \($0.displayShort)" } ?? group.createdDay.displayShort)
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)

        if group.isMerge && !group.appendMarkdown.isEmpty {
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
