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
  @State private var showDuplicateFull: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  enum ActionPanel: Equatable {
    case none
    case rework
    case merge
  }

  var body: some View {
    VStack(spacing: 0) {
      filterStrip
      OtusRule(opacity: 0.75)

      if state.showSessionCompleteCard {
        sessionCompleteView
      } else if let candidate = state.currentCandidate {
        noteStage(candidate)
      } else {
        emptyQueueView
      }
    }
    .onChange(of: state.currentCandidate?.id) { _, _ in
      resetPanels()
    }
    .onAppear {
      state.hydrateUpcomingCandidates()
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

    return HStack(spacing: 8) {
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
    .help("Calm daily target: \(goal) notes at a time")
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

          // Duplicate partner comparison box
          if let partnerId = candidate.duplicatePartnerId,
             let partner = state.notesById[partnerId] {
            duplicateComparisonBox(candidate: candidate, source: note, partner: partner, overlapPercent: candidate.overlapPercent)
          }

          // Backup-body hint if user hasn't loaded note text yet
          if state.vaultSource?.kind == .capacitiesAPI && state.hydratedBodyCount < max(10, state.notes.count / 4) && !note.hasLoadedBody && !isHydrating {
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
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(OtusPalette.indigoSoft))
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
      if activePanel == .none {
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
      } else {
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

  private func duplicateComparisonBox(candidate: QueueCandidate, source: VaultNote, partner: VaultNote, overlapPercent: Int?) -> some View {
    let ageLabel = partner.lastTouchedDay != nil
      ? PruningEngine.formatAge(partner.ageDays(on: .today()))
      : ""
    var metaParts: [String] = []
    if let overlapPercent {
      metaParts.append("\(overlapPercent)% match")
    }
    metaParts.append(partner.hasLoadedBody ? "\(partner.wordCount) words" : "Not cached yet")
    if !ageLabel.isEmpty {
      metaParts.append(ageLabel)
    }
    let metaText = metaParts.joined(separator: " · ")

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Image(systemName: "square.on.square")
          .font(.system(size: 13))
          .foregroundStyle(OtusPalette.ochreText)
        VStack(alignment: .leading, spacing: 2) {
          Text(partner.title)
            .font(OtusType.rowTitle)
            .lineLimit(1)
          Text(metaText)
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
        }
        Spacer()
        Button(showDuplicateFull ? "Hide" : "Peek") {
          showDuplicateFull.toggle()
          if showDuplicateFull {
            state.hydrateNoteIfNeeded(partner.id)
          }
        }
        .buttonStyle(.plain)
        .font(OtusType.metaStrong)
        .foregroundStyle(OtusPalette.mutedText)

        OtusActionPill(
          title: "Merge into This",
          icon: "arrow.triangle.merge",
          softTint: OtusPalette.mossSoft,
          foreground: OtusPalette.mossText
        ) {
          openMerge(for: candidate, note: source, preselectedTarget: partner)
        }
      }

      if showDuplicateFull {
        OtusRule(opacity: 0.6)
        if state.hydratingNoteIds.contains(partner.id) && !partner.hasLoadedBody {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Fetching note text from Capacities…")
              .font(OtusType.meta)
              .foregroundStyle(OtusPalette.mutedText)
          }
        } else {
          MarkdownRenderView(
            markdown: String((partner.bodyMarkdown.isEmpty ? (partner.descriptionText ?? "") : partner.bodyMarkdown).prefix(900))
          )
        }
      } else if !partner.excerpt.isEmpty {
        Text(partner.excerpt)
          .font(OtusType.body)
          .foregroundStyle(Color.primary.opacity(0.8))
          .lineLimit(2)
      }
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(OtusPalette.ochreSoft.opacity(0.75)))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(OtusPalette.ochreFill.opacity(0.28), lineWidth: 0.75))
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
      let targets = PruningEngine.suggestedMergeTargets(
        for: note,
        duplicatePartnerId: candidate.duplicatePartnerId,
        in: state.notes,
        decisions: state.decisions,
        searchQuery: mergeSearch,
        limit: 8
      )
      let chosenTarget = selectedTargetId.flatMap { state.notesById[$0] }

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

          HStack {
            if note.hasLoadedBody && !note.inboundLinks.isEmpty {
              HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle")
                  .font(.system(size: 11.5))
                Text("\(note.inboundLinks.count) note\(note.inboundLinks.count == 1 ? "" : "s") link to the old note")
                  .font(OtusType.meta)
              }
              .foregroundStyle(OtusPalette.ochreText)
            }
            Spacer()
            OtusActionPill(
              title: "Queue Merge & Trash",
              icon: "arrow.triangle.merge",
              keyHint: "⌘↩",
              tint: OtusPalette.mossFill
            ) {
              state.queueMerge(source: note, into: target, appendMarkdown: mergeMarkdownDraft)
              resetPanels()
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

      OtusActionPill(
        title: "Trash",
        icon: "trash",
        keyHint: "⌫",
        softTint: OtusPalette.rustSoft,
        foreground: OtusPalette.rustText
      ) {
        state.queueTrash(note)
        resetPanels()
      }
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 14)
    .frame(maxWidth: 740)
    .frame(maxWidth: .infinity)
    .background(OtusPalette.canvasBase.opacity(0.95))
  }

  // MARK: - Daily Session Complete

  private var sessionCompleteView: some View {
    let today = CalendarDay.today()
    let todays = state.decisions.values.filter { $0.decidedDay == today }
    let kept = todays.filter { $0.status == .kept }.count
    let rework = todays.filter { $0.status == .rework }.count
    let merged = todays.filter { $0.status == .merged }.count
    let trashed = todays.filter { $0.status == .trashed }.count

    var parts: [String] = []
    if kept > 0 { parts.append("\(kept) kept") }
    if rework > 0 { parts.append("\(rework) to rework") }
    if merged > 0 { parts.append("\(merged) merged") }
    if trashed > 0 { parts.append("\(trashed) queued for Trash") }

    return VStack(spacing: 0) {
      Spacer()
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 26))
            .foregroundStyle(OtusPalette.mossText)
          Text("That's \(state.todayReviewedCount) notes today.")
            .font(.system(size: 24, weight: .medium, design: .serif))
        }

        Text(parts.isEmpty ? "Nice stopping point for today." : parts.joined(separator: " · "))
          .font(OtusType.readingBody)
          .foregroundStyle(OtusPalette.mutedText)

        Text(
          state.pendingGroups.isEmpty
            ? "Easy place to stop for the day—your queue will pick up right where you left off."
            : "Good moment to review your \(state.pendingGroups.count) pending change\(state.pendingGroups.count == 1 ? "" : "s") and sync them to Capacities, or keep going for 10 more."
        )
        .font(OtusType.body)
        .foregroundStyle(Color.primary.opacity(0.84))
        .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 10) {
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
          OtusActionPill(
            title: "Do 10 More",
            icon: "arrow.right",
            tint: state.pendingGroups.isEmpty ? OtusPalette.mossFill : nil
          ) {
            state.continuePastDailyGoal()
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

  // MARK: - Empty Queue

  private var emptyQueueView: some View {
    VStack(spacing: 0) {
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
          if !state.skippedIds.isEmpty {
            OtusActionPill(title: "Bring Back \(state.skippedIds.count) Skipped") {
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

  private func openMerge(for candidate: QueueCandidate, note: VaultNote, preselectedTarget: VaultNote? = nil) {
    activePanel = .merge
    mergeSearch = ""
    mergeMarkdownDraft = PruningEngine.composeMergeMarkdown(source: note, day: .today())
    if let preselectedTarget {
      selectedTargetId = preselectedTarget.id
    } else if let dupId = candidate.duplicatePartnerId {
      selectedTargetId = dupId
    } else {
      let first = PruningEngine.suggestedMergeTargets(
        for: note,
        duplicatePartnerId: candidate.duplicatePartnerId,
        in: state.notes,
        decisions: state.decisions,
        limit: 1
      ).first
      selectedTargetId = first?.noteId
    }
  }

  private func resetPanels() {
    activePanel = .none
    reworkNoteText = ""
    mergeSearch = ""
    selectedTargetId = nil
    mergeMarkdownDraft = ""
    showDuplicateFull = false
  }
}
