import SwiftUI
import OtusCore

struct ContentView: View {
  @Bindable var state: AppState
  @State private var sidebarWidth: CGFloat = 206
  @State private var dragStartWidth: CGFloat? = nil
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 0) {
      if state.showSidebar {
        sidebar
          .frame(width: sidebarWidth)
          .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Sidebar navigation")

        Rectangle()
          .fill(OtusPalette.hairline)
          .frame(width: 1)
          .padding(.horizontal, 2)
          .contentShape(Rectangle())
          .pointerStyle(.columnResize)
          .gesture(
            DragGesture(minimumDistance: 1)
              .onChanged { value in
                let base = dragStartWidth ?? sidebarWidth
                if dragStartWidth == nil { dragStartWidth = sidebarWidth }
                sidebarWidth = min(260, max(186, base + value.translation.width))
              }
              .onEnded { _ in dragStartWidth = nil }
          )
          .ignoresSafeArea()
          .padding(.horizontal, -2)
      }

      VStack(spacing: 0) {
        topChromeBar

        if let dbWarning = state.databaseFallbackWarning {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 12.5))
              .foregroundStyle(OtusPalette.rustText)
            Text(dbWarning)
              .font(OtusType.metaStrong)
              .foregroundStyle(OtusPalette.rustText)
              .lineLimit(2)
            Spacer()
          }
          .padding(.horizontal, 22)
          .padding(.vertical, 9)
          .background(OtusPalette.rustSoft)
          .overlay(alignment: .bottom) { OtusRule(opacity: 0.6) }
        }

        ZStack(alignment: .topTrailing) {
          Group {
            if state.vaultSource == nil && !state.isSyncingIndex {
              CapacitiesOnboardingView(state: state)
            } else if state.vaultSource == nil && state.isSyncingIndex {
              VStack(spacing: 14) {
                ProgressView()
                  .controlSize(.regular)
                Text(state.syncProgress?.phase ?? "Loading notes from Capacities…")
                  .font(OtusType.rowTitle)
                  .foregroundStyle(.primary)
                if let prog = state.syncProgress, prog.total > 0 {
                  Text("\(prog.completed) of \(prog.total)")
                    .font(OtusType.meta.monospacedDigit())
                    .foregroundStyle(OtusPalette.mutedText)
                }
              }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              switch state.selectedSection {
              case .queue:
                QueueView(state: state)
              case .proposals:
                ProposalsView(state: state)
              case .pending:
                PendingChangesView(state: state)
              case .done:
                DoneView(state: state)
              }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)

          VStack(alignment: .trailing, spacing: 8) {
            if let toast = state.statusMessage {
              toastPill(message: toast)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            if let prog = state.activeProgress, state.vaultSource != nil {
              syncProgressPill(prog)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
          }
          .padding(.top, state.selectedSection == .queue ? 100 : 12)
          .padding(.trailing, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(OtusCanvas())
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .animation(otusMotion(.spring(duration: 0.24), reduceMotion: reduceMotion), value: state.statusMessage)
      .animation(otusMotion(.spring(duration: 0.24), reduceMotion: reduceMotion), value: state.activeProgress != nil)
    }
    .animation(otusMotion(.spring(duration: 0.22, bounce: 0.08), reduceMotion: reduceMotion), value: state.showSidebar)
    .ignoresSafeArea(.container, edges: .top)
    .sheet(isPresented: $state.showShortcutsSheet) {
      KeyboardShortcutsSheet()
    }
    .sheet(isPresented: $state.showConnectSheet) {
      ConnectCapacitiesSheet(state: state)
    }
    .sheet(isPresented: $state.showExportMirrorSheet) {
      ExportMirrorSheet(state: state)
    }
    .alert(
      "Sync \(state.pendingGroups.count) change\(state.pendingGroups.count == 1 ? "" : "s") to Capacities?",
      isPresented: $state.showSyncConfirmation
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Sync Now") {
        state.syncPendingToCapacities()
      }
    } message: {
      Text(state.syncConfirmationMessage)
    }
  }

  // MARK: - Minimal 4-Row Sidebar

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text("otus")
          .font(OtusType.wordmark)
          .tracking(-0.5)
          .foregroundStyle(.primary)
        Circle()
          .fill(OtusPalette.mossFill)
          .frame(width: 5.5, height: 5.5)
          .offset(y: -2)
          .accessibilityHidden(true)
      }
      .padding(.top, 42)
      .padding(.horizontal, 18)
      .padding(.bottom, 22)

      VStack(spacing: 3) {
        ForEach(OtusSection.allCases) { section in
          sidebarNavButton(section)
        }
      }
      .padding(.horizontal, 10)

      Spacer()

      VStack(alignment: .leading, spacing: 8) {
        OtusRule(opacity: 0.8)

        if let source = state.vaultSource {
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Circle()
                .fill(source.kind == .capacitiesAPI ? OtusPalette.mossFill : OtusPalette.ochreFill)
                .frame(width: 6.5, height: 6.5)
                .accessibilityHidden(true)
              Text(source.name)
                .font(OtusType.metaStrong)
                .lineLimit(1)
            }
            Text("\(source.noteCount.formatted()) notes · \(source.hydratedCount.formatted()) cached")
              .font(OtusType.meta.monospacedDigit())
              .foregroundStyle(OtusPalette.mutedText)
              .lineLimit(1)
          }
          .padding(.top, 4)
        }

        HStack(spacing: 6) {
          Image(systemName: "cylinder.split.1x2")
            .font(.system(size: 11))
            .foregroundStyle(OtusPalette.mossText)
          Text("Local SQLite cache")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 16)
    }
    .background(OtusPalette.sidebarBase)
  }

  private func sidebarNavButton(_ section: OtusSection) -> some View {
    let active = state.selectedSection == section
    return Button {
      state.selectedSection = section
    } label: {
      HStack(spacing: 9) {
        Image(systemName: section.icon)
          .font(.system(size: 13.5, weight: active ? .semibold : .regular))
          .foregroundStyle(active ? OtusPalette.mossText : OtusPalette.mutedText)
          .frame(width: 18)
        Text(section.title)
          .font(.system(size: 13.5, weight: active ? .semibold : .medium))
          .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.82))
        Spacer()
        sidebarBadge(for: section)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(active ? OtusPalette.elevatedSurface : .clear)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(active ? OtusPalette.hairline : .clear, lineWidth: 0.75)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(active ? [.isSelected] : [])
  }

  @ViewBuilder
  private func sidebarBadge(for section: OtusSection) -> some View {
    switch section {
    case .queue:
      let totalCount = state.filterCounts[.all] ?? state.queue.count
      if totalCount > 0 {
        Text("\(totalCount)")
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(OtusPalette.mutedText)
      }
    case .proposals:
      let count = state.pendingProposalCount
      if count > 0 {
        Text("\(count)")
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(OtusPalette.mossText)
          .padding(.horizontal, 6.5)
          .padding(.vertical, 2)
          .background(Capsule().fill(OtusPalette.mossSoft))
      }
    case .pending:
      let count = state.pendingGroups.count
      if count > 0 {
        Text("\(count)")
          .font(OtusType.metaStrong.monospacedDigit())
          .foregroundStyle(OtusPalette.ochreText)
          .padding(.horizontal, 6.5)
          .padding(.vertical, 2)
          .background(Capsule().fill(OtusPalette.ochreSoft))
      }
    case .done:
      if !state.decisions.isEmpty {
        Text("\(state.decisions.count)")
          .font(OtusType.meta.monospacedDigit())
          .foregroundStyle(OtusPalette.mutedText)
      }
    }
  }

  // MARK: - Top Bar

  private var topChromeBar: some View {
    HStack(spacing: 10) {
      if !state.showSidebar {
        Color.clear.frame(width: 66, height: 1)
      }

      Button {
        state.showSidebar.toggle()
      } label: {
        Image(systemName: "sidebar.leading")
          .font(.system(size: 13.5))
          .foregroundStyle(OtusPalette.mutedText)
          .frame(width: 30, height: 28)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(OtusPalette.subtleFill))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(state.showSidebar ? "Hide sidebar" : "Show sidebar")
      .help("Toggle Sidebar (⌃⌘S)")

      Text(state.selectedSection.title)
        .font(OtusType.sectionTitle)
        .foregroundStyle(.primary)

      Spacer()

      if state.canUndo {
        OtusActionPill(title: "Undo", icon: "arrow.uturn.backward") {
          state.undoLastAction()
        }
        .help("\(state.undoTitle) (⌘Z)")
      }

      if !state.pendingGroups.isEmpty && state.vaultSource?.kind == .capacitiesAPI {
        OtusActionPill(
          title: state.isSyncingPending ? "Syncing…" : "Sync (\(state.pendingGroups.count))",
          icon: "arrow.triangle.2.circlepath",
          tint: OtusPalette.mossFill,
          disabled: state.isSyncingPending
        ) {
          state.showSyncConfirmation = true
        }
        .help("Push pending changes to Capacities (⇧⌘S)")
      }

      if state.hasSavedToken {
        Menu {
          Button("Sync Space Updates (⌘R)") {
            state.syncCapacitiesIndex(forceFull: false)
          }
          .disabled(state.isSyncingIndex)

          Button("Full Resync") {
            state.syncCapacitiesIndex(forceFull: true)
          }
          .disabled(state.isSyncingIndex)

          Divider()

          if state.isWarmingCache {
            Button("Pause Background Caching") {
              state.cancelWarmCache()
            }
          } else {
            Button("Cache All Note Text in Background") {
              state.startWarmOfflineCache()
            }
          }

          Button("Load Note Text from Local Backup…") {
            state.presentSeedFromBackupPicker()
          }

          Divider()

          Button("API Token & Connection…") {
            state.showConnectSheet = true
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: state.isSyncingIndex ? "arrow.triangle.2.circlepath" : "icloud.and.arrow.down")
              .font(.system(size: 12, weight: .semibold))
            Text(state.isSyncingIndex ? "Syncing…" : "Capacities")
              .font(OtusType.control)
            Image(systemName: "chevron.down")
              .font(.system(size: 9, weight: .bold))
              .foregroundStyle(OtusPalette.mutedText)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 6.5)
          .background(Capsule().fill(OtusPalette.subtleFill))
          .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
      } else {
        OtusActionPill(title: "Connect Capacities…", icon: "key", tint: OtusPalette.mossFill) {
          state.showConnectSheet = true
        }
      }

      Button {
        state.showShortcutsSheet = true
      } label: {
        Image(systemName: "command")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(OtusPalette.mutedText)
          .frame(width: 30, height: 28)
          .background(Circle().fill(OtusPalette.subtleFill))
          .overlay(Circle().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Keyboard shortcuts")
      .help("Keyboard Shortcuts (⌘/)")
    }
    .padding(.horizontal, 22)
    .padding(.top, 14)
    .padding(.bottom, 10)
    .overlay(alignment: .bottom) {
      OtusRule(opacity: 0.75)
    }
  }

  private func syncProgressPill(_ prog: SyncProgress) -> some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text(prog.phase)
        .font(OtusType.metaStrong)
      if state.isWarmingCache {
        Button("Pause") {
          state.cancelWarmCache()
        }
        .buttonStyle(.plain)
        .font(OtusType.metaStrong)
        .foregroundStyle(OtusPalette.ochreText)
      } else if state.isSyncingPending {
        Button("Cancel") {
          state.cancelPendingSync()
        }
        .buttonStyle(.plain)
        .font(OtusType.metaStrong)
        .foregroundStyle(OtusPalette.rustText)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 9)
    .background(Capsule().fill(OtusPalette.elevatedSurface))
    .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
    .shadow(color: .black.opacity(0.20), radius: 12, y: 5)
  }

  private func toastPill(message: String) -> some View {
    HStack(spacing: 10) {
      Circle()
        .fill(state.statusAccentIsWarning ? OtusPalette.ochreFill : OtusPalette.mossFill)
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
      Text(message)
        .font(OtusType.body.weight(.medium))
        .foregroundStyle(.primary)
      if let label = state.toastActionLabel, let action = state.toastAction {
        Button(label) {
          state.dismissToast()
          action()
        }
        .buttonStyle(.plain)
        .font(OtusType.control)
        .foregroundStyle(OtusPalette.mossText)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(OtusPalette.mossSoft))
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(Capsule().fill(OtusPalette.elevatedSurface))
    .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Onboarding View

private struct CapacitiesOnboardingView: View {
  @Bindable var state: AppState
  @State private var tokenInput: String = ""
  @State private var showTokenEditor: Bool = false

  var body: some View {
    VStack(spacing: 0) {
      Spacer()

      VStack(alignment: .leading, spacing: 20) {
        Text("Clean up old, duplicate, and forgotten Capacities notes one at a time.")
          .font(.system(size: 28, weight: .medium, design: .serif))
          .tracking(-0.4)
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)

        Text("Otus caches your Capacities space locally in SQLite and flags possible duplicates, short fragments, old bookmarks, and unlinked notes. Keep what's good, rework in Capacities, merge into another note, or send to Trash.")
          .font(OtusType.readingBody)
          .lineSpacing(6)
          .foregroundStyle(OtusPalette.mutedText)
          .fixedSize(horizontal: false, vertical: true)

        OtusRule()

        if state.hasSavedToken && !showTokenEditor {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
              Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 13))
                .foregroundStyle(OtusPalette.mossText)
              Text("Capacities API token is already saved in macOS Keychain.")
                .font(OtusType.control)
            }
            Text("No local cache is loaded yet. Sync now to index your Capacities space, or replace your saved token.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)

            HStack(spacing: 10) {
              OtusActionPill(
                title: "Sync Space Now",
                icon: "arrow.triangle.2.circlepath",
                tint: OtusPalette.mossFill
              ) {
                state.syncCapacitiesIndex(forceFull: true)
              }

              OtusActionPill(title: "Use a Different Token…") {
                showTokenEditor = true
              }
            }
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            Text("Capacities Personal API Token")
              .font(OtusType.control)
            Text("In Capacities: Settings → Capacities API → Generate Token. Saved strictly in macOS Keychain.")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)

            HStack(spacing: 10) {
              SecureField("cap-api-…", text: $tokenInput)
                .textFieldStyle(.plain)
                .font(OtusType.mono)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
                .onSubmit {
                  if !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state.connectWithToken(tokenInput)
                  }
                }

              OtusActionPill(
                title: "Connect & Sync",
                icon: "arrow.triangle.2.circlepath",
                tint: OtusPalette.mossFill,
                disabled: tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              ) {
                state.connectWithToken(tokenInput)
              }
            }
          }
        }

        HStack(spacing: 12) {
          OtusActionPill(title: "Try Sample Notes", icon: "doc.text") {
            state.loadSampleVault()
          }
          Spacer()
          HStack(spacing: 5) {
            Image(systemName: "lock.shield")
              .font(.system(size: 11.5))
              .foregroundStyle(OtusPalette.mossText)
            Text("Talks only to api.capacities.io · Zero third-party deps")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          }
        }
        .padding(.top, 4)
      }
      .padding(34)
      .frame(maxWidth: 640, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(OtusPalette.elevatedSurface))
      .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))

      Spacer()
    }
    .padding(36)
  }
}

// MARK: - API Connection Sheet

struct ConnectCapacitiesSheet: View {
  @Bindable var state: AppState
  @State private var tokenInput: String = ""
  @State private var showDisconnectConfirm: Bool = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("Capacities API Connection")
          .font(.system(size: 18, weight: .semibold, design: .rounded))
        Spacer()
        OtusActionPill(title: "Done") { dismiss() }
      }

      OtusRule()

      if let space = state.connectedSpace {
        HStack(spacing: 10) {
          Circle().fill(OtusPalette.mossFill).frame(width: 8, height: 8)
          VStack(alignment: .leading, spacing: 2) {
            Text(space.title)
              .font(OtusType.rowTitle)
            Text("\(state.notes.count.formatted()) notes indexed · \(state.hydratedBodyCount.formatted()) bodies cached locally")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          }
          Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(OtusPalette.mossSoft))
      }

      VStack(alignment: .leading, spacing: 8) {
        Text(state.hasSavedToken ? "Replace Personal API Token" : "Personal API Token")
          .font(OtusType.control)
        Text("Capacities → Settings → Capacities API → Generate Token. Stored in your macOS Keychain.")
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)

        SecureField("cap-api-…", text: $tokenInput)
          .textFieldStyle(.plain)
          .font(OtusType.mono)
          .padding(.horizontal, 12)
          .padding(.vertical, 9)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.elevatedSurface))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
          .onSubmit {
            if !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              state.connectWithToken(tokenInput)
            }
          }
      }

      HStack(spacing: 10) {
        OtusActionPill(
          title: "Save & Sync Space",
          icon: "arrow.triangle.2.circlepath",
          tint: OtusPalette.mossFill,
          disabled: tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ) {
          state.connectWithToken(tokenInput)
        }

        Spacer()

        if state.hasSavedToken {
          OtusActionPill(
            title: "Disconnect…",
            softTint: OtusPalette.rustSoft,
            foreground: OtusPalette.rustText
          ) {
            showDisconnectConfirm = true
          }
        }
      }
    }
    .padding(24)
    .frame(width: 500)
    .background(OtusPalette.canvasBase)
    .confirmationDialog(
      "Disconnect from Capacities?",
      isPresented: $showDisconnectConfirm,
      titleVisibility: .visible
    ) {
      Button("Disconnect (Keep Local Cache)") {
        state.disconnectCapacities(clearCache: false)
        dismiss()
      }
      Button("Disconnect & Clear Cache", role: .destructive) {
        state.disconnectCapacities(clearCache: true)
        dismiss()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Removes your API token from macOS Keychain. You can keep the local SQLite cache for offline browsing or clear cached notes from this Mac.")
    }
  }
}
