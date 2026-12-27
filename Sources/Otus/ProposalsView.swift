import AppKit
import SwiftUI
import OtusCore

struct ProposalsView: View {
  @Bindable var state: AppState
  @State private var selectedTab: ProposalsTab = .review
  @Namespace private var tabNS

  enum ProposalsTab: String, CaseIterable, Identifiable {
    case review
    case reviewed
    case rejected
    var id: String { rawValue }
  }

  private var visibleProposals: [ProposalRecord] {
    switch selectedTab {
    case .review: return state.pendingProposals
    case .reviewed: return state.reviewedProposals
    case .rejected: return state.rejectedProposals
    }
  }

  private var hasApproved: Bool {
    state.reviewedProposals.contains { $0.status == .approved }
  }

  private var hasSkipped: Bool {
    state.reviewedProposals.contains { $0.status == .skipped }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        headerRow
        tabRow
        OtusRule()

        if visibleProposals.isEmpty {
          emptyState
        } else {
          VStack(spacing: 12) {
            ForEach(visibleProposals) { proposal in
              ProposalCardView(state: state, proposal: proposal)
            }
            if selectedTab == .review {
              StarterPromptCardView(
                mirrorFolderName: state.lastMirrorExportURL?.lastPathComponent,
                initiallyExpanded: false
              )
              .padding(.top, 8)
            }
          }
        }
      }
      .padding(32)
      .frame(maxWidth: 960, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
  }

  private var headerRow: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Proposals")
          .font(.system(size: 24, weight: .medium, design: .serif))
        Text("Air-gap review gate. Export a read-only Markdown mirror for any AI agent, run the starter prompt below, then import proposals.json here. Nothing touches Pending Changes or Capacities until you approve each item.")
          .font(OtusType.body)
          .foregroundStyle(OtusPalette.mutedText)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer(minLength: 16)

      HStack(spacing: 8) {
        OtusActionPill(
          title: state.isExportingMirror ? "Exporting…" : "Export Mirror…",
          icon: "square.and.arrow.up",
          keyHint: "⇧⌘E",
          disabled: state.notes.isEmpty || state.isExportingMirror
        ) {
          state.showExportMirrorSheet = true
        }

        OtusActionPill(
          title: "Import JSON…",
          icon: "square.and.arrow.down",
          keyHint: "⇧⌘I",
          tint: OtusPalette.mossFill,
          disabled: state.notes.isEmpty
        ) {
          state.importProposalsJSON()
        }
      }
    }
  }

  private var tabRow: some View {
    HStack(spacing: 12) {
      OtusSlidingTabs(
        options: ProposalsTab.allCases,
        selection: $selectedTab,
        label: { tab in
          switch tab {
          case .review: return "Review (\(state.pendingProposalCount))"
          case .reviewed: return "Approved / Skipped (\(state.reviewedProposals.count))"
          case .rejected: return "Rejected (\(state.rejectedProposals.count))"
          }
        },
        namespace: tabNS,
        idPrefix: "proposals"
      )

      Spacer()

      if state.lastMirrorExportURL != nil {
        OtusActionPill(
          title: "Reveal Mirror",
          icon: "folder"
        ) {
          state.revealMirrorFolder()
        }
      }

      if selectedTab == .reviewed {
        if hasApproved {
          Button("Clear Approved") {
            state.clearProposals(status: .approved)
          }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
        }
        if hasSkipped {
          Button("Clear Skipped") {
            state.clearProposals(status: .skipped)
          }
          .buttonStyle(.plain)
          .font(OtusType.metaStrong)
          .foregroundStyle(OtusPalette.mutedText)
        }
      } else if selectedTab == .rejected && !state.rejectedProposals.isEmpty {
        Button("Clear Rejected") {
          state.clearProposals(status: .rejected)
        }
        .buttonStyle(.plain)
        .font(OtusType.metaStrong)
        .foregroundStyle(OtusPalette.mutedText)
      }
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch selectedTab {
      case .review:
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 8) {
            Text("No proposals waiting for review.")
              .font(OtusType.sectionTitle)
            Text("Export a read-only mirror folder, open it in any AI agent with the starter prompt below, then import proposals/proposals.json back here.")
              .font(OtusType.body)
              .foregroundStyle(OtusPalette.mutedText)
              .fixedSize(horizontal: false, vertical: true)
          }

          StarterPromptCardView(
            mirrorFolderName: state.lastMirrorExportURL?.lastPathComponent,
            initiallyExpanded: true
          )
        }
      case .reviewed:
        Text("No approved or skipped proposals yet.")
          .font(OtusType.sectionTitle)
        Text("Reviewed proposals stay here as a short log until you clear them.")
          .font(OtusType.body)
          .foregroundStyle(OtusPalette.mutedText)
      case .rejected:
        Text("No rejected proposals.")
          .font(OtusType.sectionTitle)
        Text("Imported proposals that fail ID, hydration, or quote validation appear here so you can see why they were blocked.")
          .font(OtusType.body)
          .foregroundStyle(OtusPalette.mutedText)
      }
    }
    .padding(.vertical, 24)
  }
}

// MARK: - Jump-Start Prompt Card

private struct StarterPromptCardView: View {
  let mirrorFolderName: String?
  @State private var selectedTemplate: MirrorPromptTemplate = .commonThreads
  @State private var isExpanded: Bool
  @State private var didCopy: Bool = false
  @State private var resetTask: Task<Void, Never>?
  @Namespace private var promptNS

  init(mirrorFolderName: String?, initiallyExpanded: Bool) {
    self.mirrorFolderName = mirrorFolderName
    self._isExpanded = State(initialValue: initiallyExpanded)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .center, spacing: 12) {
        Button {
          withAnimation(.easeInOut(duration: 0.16)) {
            isExpanded.toggle()
          }
        } label: {
          HStack(spacing: 8) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(OtusPalette.mutedText)
              .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 8) {
                Text("Jump-start prompt")
                  .font(OtusType.rowTitle)
                  .foregroundStyle(.primary)
                if let mirrorFolderName, !mirrorFolderName.isEmpty {
                  Text(mirrorFolderName)
                    .font(OtusType.metaStrong)
                    .foregroundStyle(OtusPalette.mossText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(OtusPalette.mossSoft))
                }
              }
              Text("Open your exported mirror folder in any AI agent and paste this prompt.")
                .font(OtusType.meta)
                .foregroundStyle(OtusPalette.mutedText)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Spacer(minLength: 12)

        OtusActionPill(
          title: didCopy ? "Copied" : "Copy Prompt",
          icon: didCopy ? "checkmark" : "doc.on.doc",
          tint: didCopy ? OtusPalette.mossFill : nil
        ) {
          copyPrompt()
        }
      }

      if isExpanded {
        OtusSlidingTabs(
          options: MirrorPromptTemplate.allCases,
          selection: $selectedTemplate,
          label: { $0.label },
          namespace: promptNS,
          idPrefix: "starter-prompt"
        )

        Text(selectedTemplate.summary)
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
          .fixedSize(horizontal: false, vertical: true)

        Text(selectedTemplate.starterPrompt)
          .font(OtusType.mono)
          .foregroundStyle(.primary)
          .textSelection(.enabled)
          .lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true)
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(OtusPalette.subtleFill)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .strokeBorder(OtusPalette.hairline, lineWidth: 0.75)
          )

        Text("Also saved in your mirror as \(selectedTemplate.relativePath) with full rules in AGENTS.md.")
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(OtusPalette.elevatedSurface)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(OtusPalette.hairline, lineWidth: 0.75)
    )
    .onDisappear {
      resetTask?.cancel()
    }
  }

  private func copyPrompt() {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(selectedTemplate.starterPrompt, forType: .string)

    didCopy = true
    resetTask?.cancel()
    resetTask = Task {
      try? await Task.sleep(for: .seconds(1.8))
      guard !Task.isCancelled else { return }
      await MainActor.run {
        didCopy = false
      }
    }
  }
}

// MARK: - Proposal Card

private struct ProposalCardView: View {
  @Bindable var state: AppState
  let proposal: ProposalRecord

  @State private var includeTrash: Bool
  @State private var showMarkdown: Bool
  @State private var showEvidence: Bool

  init(state: AppState, proposal: ProposalRecord) {
    self.state = state
    self.proposal = proposal
    self._includeTrash = State(initialValue: proposal.includeTrash)
    self._showMarkdown = State(initialValue: proposal.markdown.count <= 360)
    self._showEvidence = State(initialValue: proposal.evidence.count <= 2 && proposal.evidence.reduce(0) { $0 + $1.quote.count } <= 260)
  }

  private var primaryNoteId: String? {
    switch proposal.kind {
    case .appendSection:
      return proposal.targetNoteId ?? proposal.sourceNoteId
    case .mergeAppend:
      return proposal.sourceNoteId ?? proposal.targetNoteId
    case .rework:
      return proposal.sourceNoteId ?? proposal.targetNoteId
    case .createHub:
      return nil
    }
  }

  private var badgeStyle: (label: String, icon: String, fg: Color, bg: Color) {
    switch proposal.kind {
    case .appendSection:
      return ("Append Section", "text.append", OtusPalette.indigoText, OtusPalette.indigoSoft)
    case .mergeAppend:
      let label = includeTrash ? "Merge + Trash" : "Merge Append"
      return (label, "arrow.triangle.merge", OtusPalette.mossText, OtusPalette.mossSoft)
    case .createHub:
      return ("Create Hub", "doc.badge.plus", OtusPalette.ochreText, OtusPalette.ochreSoft)
    case .rework:
      return ("Needs Rework", "pencil.and.outline", OtusPalette.ochreText, OtusPalette.ochreSoft)
    }
  }

  private var relationSummary: String? {
    switch proposal.kind {
    case .mergeAppend:
      let src = proposal.sourceNoteTitle ?? proposal.sourceNoteId ?? "Source"
      let dst = proposal.targetNoteTitle ?? proposal.targetNoteId ?? "Target"
      return "\"\(src)\"  →  \"\(dst)\""
    case .appendSection:
      let dst = proposal.targetNoteTitle ?? proposal.targetNoteId ?? "Target note"
      return "Target: \"\(dst)\""
    case .createHub:
      let type = proposal.targetObjectType ?? "Page"
      return "New \(type) hub in Capacities"
    case .rework:
      let src = proposal.sourceNoteTitle ?? proposal.targetNoteTitle ?? proposal.sourceNoteId ?? proposal.targetNoteId
      return src.map { "Note: \"\($0)\"" }
    }
  }

  var body: some View {
    let style = badgeStyle

    VStack(alignment: .leading, spacing: 12) {
      topMetadataRow(style: style)

      VStack(alignment: .leading, spacing: 4) {
        Text(proposal.title)
          .font(OtusType.sectionTitle)
          .foregroundStyle(.primary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)

        if let relationSummary {
          Text(relationSummary)
            .font(OtusType.metaStrong)
            .foregroundStyle(OtusPalette.mutedText)
            .lineLimit(2)
        }
      }

      if !proposal.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(proposal.rationale)
          .font(OtusType.body)
          .foregroundStyle(Color.primary.opacity(0.9))
          .fixedSize(horizontal: false, vertical: true)
      }

      if let validationError = proposal.validationError, !validationError.isEmpty {
        banner(
          icon: "exclamationmark.octagon",
          text: validationError,
          fg: OtusPalette.rustText,
          bg: OtusPalette.rustSoft
        )
      }

      if !proposal.warnings.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(proposal.warnings.enumerated()), id: \.offset) { _, warning in
            HStack(alignment: .top, spacing: 6) {
              Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11.5))
                .padding(.top, 1)
              Text(warning)
                .font(OtusType.meta)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .foregroundStyle(OtusPalette.ochreText)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(OtusPalette.ochreSoft))
      }

      if !proposal.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        markdownSection
      }

      if !proposal.evidence.isEmpty {
        evidenceSection
      }

      actionFooter
    }
    .padding(18)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(OtusPalette.elevatedSurface))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(
          proposal.validationError != nil ? OtusPalette.rustFill.opacity(0.45) : OtusPalette.hairline,
          lineWidth: 0.75
        )
    )
  }

  private func topMetadataRow(style: (label: String, icon: String, fg: Color, bg: Color)) -> some View {
    HStack(spacing: 8) {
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

      if proposal.status != .pending {
        Text(proposal.status.label)
          .font(OtusType.metaStrong)
          .foregroundStyle(statusForeground(proposal.status))
          .padding(.horizontal, 8.5)
          .padding(.vertical, 3)
          .background(Capsule().fill(statusBackground(proposal.status)))
      }

      if let objectType = proposal.targetObjectType, !objectType.isEmpty {
        OtusTypeChip(objectType: objectType)
      }

      Spacer()

      if let sourceFileName = proposal.sourceFileName, !sourceFileName.isEmpty {
        Text(sourceFileName)
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
          .lineLimit(1)
      }

      Text((proposal.reviewedDay ?? proposal.createdDay).displayShort)
        .font(OtusType.meta.monospacedDigit())
        .foregroundStyle(OtusPalette.mutedText)
    }
  }

  private var markdownSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        showMarkdown.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: showMarkdown ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .semibold))
          Text(showMarkdown ? "Hide Markdown Preview" : "Show Markdown Preview (\(proposal.markdown.count.formatted()) chars)")
            .font(OtusType.metaStrong)
        }
        .foregroundStyle(OtusPalette.mutedText)
      }
      .buttonStyle(.plain)

      if showMarkdown {
        Text(proposal.markdown)
          .font(OtusType.mono)
          .foregroundStyle(Color.primary.opacity(0.92))
          .textSelection(.enabled)
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.canvasBase))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
      }
    }
  }

  private var evidenceSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        showEvidence.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: showEvidence ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .semibold))
          Text("Evidence (\(proposal.evidence.count))")
            .font(OtusType.metaStrong)
        }
        .foregroundStyle(OtusPalette.mutedText)
      }
      .buttonStyle(.plain)

      if showEvidence {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(proposal.evidence.enumerated()), id: \.offset) { _, ev in
            let noteTitle = state.notesById[ev.noteId]?.title ?? String(ev.noteId.prefix(8))
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 8) {
                Text(noteTitle)
                  .font(OtusType.metaStrong)
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                if state.canOpenInCapacities(noteId: ev.noteId) {
                  Button("Open") {
                    state.openNoteInCapacities(noteId: ev.noteId)
                  }
                  .buttonStyle(.plain)
                  .font(OtusType.meta)
                  .foregroundStyle(OtusPalette.mossText)
                }
              }
              if !ev.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("“\(ev.quote)”")
                  .font(OtusType.readingQuote)
                  .foregroundStyle(OtusPalette.mutedText)
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
              Rectangle()
                .fill(OtusPalette.hairline)
                .frame(width: 2)
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private var actionFooter: some View {
    let canOpenSource = proposal.sourceNoteId.map { state.canOpenInCapacities(noteId: $0) } ?? false
    let canOpenTarget = proposal.targetNoteId.map { state.canOpenInCapacities(noteId: $0) } ?? false
    let hasBothMergeLinks = proposal.kind == .mergeAppend && canOpenSource && canOpenTarget
    let canOpenPrimary = primaryNoteId.map { state.canOpenInCapacities(noteId: $0) } ?? false
    if proposal.status == .pending || hasBothMergeLinks || canOpenPrimary {
      OtusRule(opacity: 0.6)
      HStack(spacing: 10) {
        if proposal.status == .pending && proposal.kind == .mergeAppend {
          Toggle("Also move source to Trash after append", isOn: $includeTrash)
            .toggleStyle(.checkbox)
            .font(OtusType.metaStrong)
            .foregroundStyle(OtusPalette.mutedText)
        }

        Spacer()

        if hasBothMergeLinks, let sourceId = proposal.sourceNoteId, let targetId = proposal.targetNoteId {
          OtusActionPill(
            title: "Open Source",
            icon: "arrow.up.right.square"
          ) {
            state.openNoteInCapacities(noteId: sourceId)
          }
          OtusActionPill(
            title: "Open Target",
            icon: "arrow.up.right.square"
          ) {
            state.openNoteInCapacities(noteId: targetId)
          }
        } else if let primaryNoteId, canOpenPrimary {
          OtusActionPill(
            title: "Open in Capacities",
            icon: "arrow.up.right.square"
          ) {
            state.openNoteInCapacities(noteId: primaryNoteId)
          }
        }

        if proposal.status == .pending {
          OtusActionPill(title: "Skip") {
            state.skipProposal(proposal)
          }

          OtusActionPill(
            title: "Approve",
            icon: "checkmark",
            tint: OtusPalette.mossFill,
            disabled: proposal.validationError != nil
          ) {
            state.approveProposal(
              proposal,
              includeTrash: proposal.kind == .mergeAppend ? includeTrash : nil
            )
          }
        }
      }
    }
  }

  private func banner(icon: String, text: String, fg: Color, bg: Color) -> some View {
    HStack(alignment: .top, spacing: 7) {
      Image(systemName: icon)
        .font(.system(size: 12, weight: .semibold))
        .padding(.top, 1)
      Text(text)
        .font(OtusType.metaStrong)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(fg)
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bg))
  }

  private func statusForeground(_ status: ProposalStatus) -> Color {
    switch status {
    case .pending: return OtusPalette.ochreText
    case .approved: return OtusPalette.mossText
    case .skipped: return OtusPalette.mutedText
    case .rejected: return OtusPalette.rustText
    }
  }

  private func statusBackground(_ status: ProposalStatus) -> Color {
    switch status {
    case .pending: return OtusPalette.ochreSoft
    case .approved: return OtusPalette.mossSoft
    case .skipped: return OtusPalette.subtleFill
    case .rejected: return OtusPalette.rustSoft
    }
  }
}

// MARK: - Export Mirror Sheet

struct ExportMirrorSheet: View {
  @Bindable var state: AppState
  @Environment(\.dismiss) private var dismiss

  @State private var includeDailyNotes: Bool = false
  @State private var includeWeblinkBodies: Bool = false
  @State private var excludeUnhydrated: Bool = true
  @State private var excludedTagsText: String = ""

  private var parsedExcludedTags: Set<String> {
    let items = excludedTagsText
      .split(separator: ",")
      .map { MirrorExporter.normalizeTag(String($0)) }
      .filter { !$0.isEmpty }
    return Set(items)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("Export Mirror")
          .font(.system(size: 18, weight: .semibold, design: .rounded))
        Spacer()
        OtusActionPill(title: "Cancel") { dismiss() }
      }

      Text("Writes a disposable, read-only Markdown folder with _index.md, _graph.json, AGENTS.md, and prompt templates. Open that folder in any AI agent to generate proposals safely.")
        .font(OtusType.body)
        .foregroundStyle(OtusPalette.mutedText)
        .fixedSize(horizontal: false, vertical: true)

      OtusRule()

      VStack(alignment: .leading, spacing: 14) {
        toggleRow(
          title: "Include Daily Notes",
          subtitle: "Daily logs are off by default so analysis focuses on evergreen notes.",
          isOn: $includeDailyNotes
        )

        toggleRow(
          title: "Exclude Unhydrated Notes",
          subtitle: "Skip metadata-only stubs whose note body has not been cached locally yet.",
          isOn: $excludeUnhydrated
        )

        VStack(alignment: .leading, spacing: 6) {
          toggleRow(
            title: "Include Weblink Bodies",
            subtitle: "Exports saved web-article Markdown instead of just title, URL, and description.",
            isOn: $includeWeblinkBodies
          )
          HStack(alignment: .top, spacing: 6) {
            Image(systemName: "shield.lefthalf.filled")
              .font(.system(size: 11.5))
              .padding(.top, 1)
            Text("Saved webpages can contain untrusted instructions (prompt injection). Leave off unless you explicitly need clipped text.")
              .font(OtusType.meta)
              .fixedSize(horizontal: false, vertical: true)
          }
          .foregroundStyle(includeWeblinkBodies ? OtusPalette.ochreText : OtusPalette.mutedText)
          .padding(9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(includeWeblinkBodies ? OtusPalette.ochreSoft : OtusPalette.subtleFill)
          )
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("Excluded Tags")
            .font(OtusType.control)
          Text("Comma-separated tags to omit from the exported folder (case-insensitive).")
            .font(OtusType.meta)
            .foregroundStyle(OtusPalette.mutedText)
          TextField("e.g. private, journal, health", text: $excludedTagsText)
            .textFieldStyle(.plain)
            .font(OtusType.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 8.5)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OtusPalette.elevatedSurface))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
        }
      }

      OtusRule()

      HStack(spacing: 12) {
        Text("\(state.notes.count.formatted()) notes indexed · \(state.hydratedBodyCount.formatted()) hydrated")
          .font(OtusType.meta.monospacedDigit())
          .foregroundStyle(OtusPalette.mutedText)

        Spacer()

        OtusActionPill(
          title: "Choose Folder & Export…",
          icon: "folder.badge.plus",
          tint: OtusPalette.mossFill,
          disabled: state.notes.isEmpty
        ) {
          let options = MirrorExportOptions(
            includeDailyNotes: includeDailyNotes,
            includeWeblinkBodies: includeWeblinkBodies,
            excludeUnhydrated: excludeUnhydrated,
            excludedTags: parsedExcludedTags
          )
          state.exportCursorMirror(options: options)
        }
      }
    }
    .padding(24)
    .frame(width: 520)
    .background(OtusPalette.canvasBase)
  }

  private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(OtusType.control)
          .foregroundStyle(.primary)
        Text(subtitle)
          .font(OtusType.meta)
          .foregroundStyle(OtusPalette.mutedText)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .toggleStyle(.checkbox)
  }
}
