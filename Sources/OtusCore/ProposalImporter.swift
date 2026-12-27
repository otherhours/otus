import CoreFoundation
import Foundation

/// Parses and validates external JSON proposal batches (for example produced by an AI agent from an
/// Otus mirror) against the active local vault mirror before any user review or Capacities write.
public enum ProposalImporter {
  public enum ProposalImportError: Error, LocalizedError {
    case fileReadFailed(String)
    case invalidJSON(String)
    case invalidRootShape
    case payloadTooLarge(bytes: Int, limitBytes: Int)
    case unsupportedProposalKind(index: Int, value: String)

    public var errorDescription: String? {
      switch self {
      case .fileReadFailed(let detail):
        return "Could not read proposal file: \(detail)"
      case .invalidJSON(let detail):
        return "Proposal JSON could not be parsed: \(detail)"
      case .invalidRootShape:
        return "Expected a JSON array of proposals or an object with a \"proposals\" array."
      case .payloadTooLarge(let bytes, let limitBytes):
        let mb = Double(bytes) / (1024 * 1024)
        let limitMB = limitBytes / (1024 * 1024)
        return String(format: "Proposal file is too large (%.1f MB; maximum is %d MB).", mb, limitMB)
      case .unsupportedProposalKind(let index, let value):
        return "Proposal #\(index + 1) has unsupported kind \"\(value)\"."
      }
    }
  }

  public static let maxImportBytes = 10 * 1024 * 1024
  private static let maxRecommendedMarkdownLength = 12_000
  private static let minQuoteAlphanumericCount = 4

  public static func importProposals(
    from fileURL: URL,
    notes: [VaultNote],
    structures: [CapacitiesStructure],
    decisions: [String: NoteDecision],
    existingIds: Set<String> = [],
    today: CalendarDay = .today()
  ) throws -> ProposalImportReport {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
       let fileSize = attrs[.size] as? NSNumber,
       fileSize.intValue > maxImportBytes {
      throw ProposalImportError.payloadTooLarge(bytes: fileSize.intValue, limitBytes: maxImportBytes)
    }

    let data: Data
    do {
      data = try Data(contentsOf: fileURL)
    } catch {
      throw ProposalImportError.fileReadFailed(error.localizedDescription)
    }
    return try importProposals(
      from: data,
      notes: notes,
      structures: structures,
      decisions: decisions,
      existingIds: existingIds,
      sourceFileName: fileURL.lastPathComponent,
      today: today
    )
  }

  public static func importProposals(
    from data: Data,
    notes: [VaultNote],
    structures: [CapacitiesStructure],
    decisions: [String: NoteDecision],
    existingIds: Set<String> = [],
    sourceFileName: String? = nil,
    today: CalendarDay = .today()
  ) throws -> ProposalImportReport {
    guard data.count <= maxImportBytes else {
      throw ProposalImportError.payloadTooLarge(bytes: data.count, limitBytes: maxImportBytes)
    }

    let envelope = try parseEnvelope(from: data)
    let defaultBatchId = stripNul(trimmedNonEmpty(envelope.batchId) ?? UUID().uuidString)

    let notesByLowerId = Dictionary(
      notes.map { ($0.id.lowercased(), $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let decisionsByLowerId = Dictionary(
      decisions.map { ($0.key.lowercased(), $0.value) },
      uniquingKeysWith: { first, _ in first }
    )
    let structuresById = Dictionary(uniqueKeysWithValues: structures.map { ($0.id, $0) })

    var seenLowerIds = Set(existingIds.map { $0.lowercased() })
    var imported: [ProposalRecord] = []
    var rejectedCount = 0
    var skippedDuplicateCount = 0
    var warningCount = 0

    for (index, item) in envelope.proposals.enumerated() {
      let rawProposalId = trimmedNonEmpty(item.id) ?? UUID().uuidString
      if !seenLowerIds.insert(rawProposalId.lowercased()).inserted {
        skippedDuplicateCount += 1
        continue
      }

      guard let kind = parseKind(item.kind) else {
        throw ProposalImportError.unsupportedProposalKind(index: index, value: item.kind ?? "")
      }

      var errors: [String] = []
      var warnings: [String] = []

      // Guardrail 0: Reject embedded NUL bytes before values reach C-string SQLite bindings.
      var nulFields: [String] = []
      if containsNul(item.id) { nulFields.append("id") }
      if containsNul(item.batchId) { nulFields.append("batchId") }
      if containsNul(item.title) { nulFields.append("title") }
      if containsNul(item.rationale) { nulFields.append("rationale") }
      if containsNul(item.markdown) { nulFields.append("markdown") }
      if containsNul(item.sourceNoteId) { nulFields.append("sourceNoteId") }
      if containsNul(item.targetNoteId) { nulFields.append("targetNoteId") }
      if containsNul(item.targetStructureId) { nulFields.append("targetStructureId") }
      if containsNul(item.targetObjectType) { nulFields.append("targetObjectType") }
      if containsNul(item.baseLastUpdatedISO) { nulFields.append("baseLastUpdatedISO") }
      if item.evidence.contains(where: { containsNul($0.noteId) }) { nulFields.append("evidence[].noteId") }
      if item.evidence.contains(where: { containsNul($0.quote) }) { nulFields.append("evidence[].quote") }
      if !nulFields.isEmpty {
        errors.append("Proposal contains invalid embedded NUL byte(s) in: \(nulFields.joined(separator: ", ")).")
      }

      let proposalId = containsNul(rawProposalId) ? "invalid-\(UUID().uuidString)" : rawProposalId
      let batchId = stripNul(trimmedNonEmpty(item.batchId) ?? defaultBatchId)
      let rawTitle = stripNul(trimmed(item.title))
      let title = rawTitle.isEmpty ? defaultTitle(for: kind) : rawTitle
      let rationale = stripNul(trimmed(item.rationale))
      let markdown = stripNul((item.markdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
      let includeTrash = item.includeTrash ?? false
      let baseLastUpdatedISO = trimmedNonEmpty(item.baseLastUpdatedISO).map(stripNul)

      var sourceNoteId = trimmedNonEmpty(item.sourceNoteId).map(stripNul)
      var targetNoteId = trimmedNonEmpty(item.targetNoteId).map(stripNul)
      var targetStructureId = trimmedNonEmpty(item.targetStructureId).map(stripNul)
      var targetObjectType = trimmedNonEmpty(item.targetObjectType).map(stripNul)

      // Guardrail 1: ID & type existence against active notes/structures (case-insensitive UUIDs).
      let sourceNote = sourceNoteId.flatMap { notesByLowerId[$0.lowercased()] }
      let targetNote = targetNoteId.flatMap { notesByLowerId[$0.lowercased()] }
      if let resolvedSource = sourceNote { sourceNoteId = resolvedSource.id }
      if let resolvedTarget = targetNote { targetNoteId = resolvedTarget.id }

      switch kind {
      case .mergeAppend:
        validateRequiredActiveNote(
          role: "source",
          id: sourceNoteId,
          note: sourceNote,
          decisionsByLowerId: decisionsByLowerId,
          errors: &errors
        )
        validateRequiredActiveNote(
          role: "target",
          id: targetNoteId,
          note: targetNote,
          decisionsByLowerId: decisionsByLowerId,
          errors: &errors
        )
        if let src = sourceNoteId, let dst = targetNoteId, src.lowercased() == dst.lowercased() {
          errors.append("Merge proposal cannot use the same note as both source and target.")
        }

      case .rework:
        validateRequiredActiveNote(
          role: "source",
          id: sourceNoteId,
          note: sourceNote,
          decisionsByLowerId: decisionsByLowerId,
          errors: &errors
        )

      case .appendSection:
        validateRequiredActiveNote(
          role: "target",
          id: targetNoteId,
          note: targetNote,
          decisionsByLowerId: decisionsByLowerId,
          errors: &errors
        )
        if let src = sourceNoteId {
          validateActiveNoteIfPresent(
            role: "source",
            id: src,
            note: sourceNote,
            decisionsByLowerId: decisionsByLowerId,
            errors: &errors
          )
        }

      case .createHub:
        if let resolved = resolveStructure(
          structureId: targetStructureId,
          objectType: targetObjectType,
          structures: structures,
          structuresById: structuresById
        ) {
          targetStructureId = resolved.id
          targetObjectType = resolved.title
        } else {
          let label = targetStructureId ?? targetObjectType ?? "(missing)"
          errors.append("Target structure \"\(label)\" could not be resolved to an existing Capacities type.")
        }
        if let src = sourceNoteId, sourceNote == nil {
          warnings.append("Optional source note ID \"\(src)\" did not resolve and was omitted.")
          sourceNoteId = nil
        }
        if let dst = targetNoteId, targetNote == nil {
          warnings.append("Optional target note ID \"\(dst)\" did not resolve and was omitted.")
          targetNoteId = nil
        }
      }

      // Guardrail 2: Evidence verification, required content, and hydration warnings.
      if item.malformedEvidenceCount > 0 {
        errors.append("Evidence list contains \(item.malformedEvidenceCount) malformed entr\(item.malformedEvidenceCount == 1 ? "y" : "ies"); each item must be a JSON object.")
      }

      var normalizedEvidence: [ProposalEvidence] = []
      for ev in item.evidence {
        let evNoteId = stripNul(trimmed(ev.noteId))
        let evQuote = stripNul(trimmed(ev.quote))

        guard let evNote = notesByLowerId[evNoteId.lowercased()] else {
          normalizedEvidence.append(ProposalEvidence(noteId: evNoteId, quote: evQuote))
          let label = evNoteId.isEmpty ? "(empty)" : evNoteId
          errors.append("Evidence references unknown note ID \"\(label)\".")
          continue
        }

        normalizedEvidence.append(ProposalEvidence(noteId: evNote.id, quote: evQuote))

        if evQuote.isEmpty {
          errors.append("Evidence quote for \"\(evNote.title)\" cannot be empty.")
          continue
        }
        if alphanumericCount(in: evQuote) < minQuoteAlphanumericCount {
          errors.append("Evidence quote for \"\(evNote.title)\" is too short (must contain at least \(minQuoteAlphanumericCount) letters or digits).")
          continue
        }
        guard evNote.hasLoadedBody else {
          errors.append("Evidence quote for \"\(evNote.title)\" cannot be verified because its body is not hydrated.")
          continue
        }
        if !matchesQuote(evQuote, in: evNote) {
          let preview = evQuote.count > 60 ? String(evQuote.prefix(60)) + "..." : evQuote
          errors.append("Evidence quote not found in \"\(evNote.title)\": \"\(preview)\".")
        }
      }

      switch kind {
      case .appendSection, .mergeAppend, .createHub:
        if markdown.isEmpty {
          errors.append("Proposal requires non-empty markdown content.")
        }
      case .rework:
        if rationale.isEmpty {
          errors.append("Rework proposal requires a non-empty rationale.")
        }
      }

      if let src = sourceNote, !src.hasLoadedBody {
        warnings.append("Source note \"\(src.title)\" is not hydrated locally.")
      }
      if let dst = targetNote, !dst.hasLoadedBody {
        warnings.append("Target note \"\(dst.title)\" is not hydrated locally.")
      }

      // Guardrail 3: Freshness & size warnings.
      let referenceNote: (role: String, note: VaultNote)?
      switch kind {
      case .appendSection:
        referenceNote = targetNote.map { ("target", $0) }
      case .mergeAppend, .rework:
        referenceNote = sourceNote.map { ("source", $0) }
      case .createHub:
        referenceNote = nil
      }

      if let ref = referenceNote {
        if let baseISO = baseLastUpdatedISO {
          let currentISO = trimmedNonEmpty(ref.note.lastUpdatedISO)
          if currentISO != baseISO {
            if let currentISO {
              warnings.append("Freshness mismatch on \(ref.role) note \"\(ref.note.title)\": mirror had \(baseISO), local store has \(currentISO).")
            } else {
              warnings.append("Freshness check uncertain on \(ref.role) note \"\(ref.note.title)\": mirror had \(baseISO), local store has no timestamp.")
            }
          }
        } else {
          warnings.append("Missing baseLastUpdatedISO on \(ref.role) note \"\(ref.note.title)\"; freshness could not be verified.")
        }
      }

      if markdown.count > maxRecommendedMarkdownLength {
        warnings.append("Markdown payload is large (\(markdown.count) characters; recommended limit is \(maxRecommendedMarkdownLength)).")
      }

      let validationError: String? = errors.isEmpty ? nil : errors.joined(separator: " ")
      let status: ProposalStatus = validationError == nil ? .pending : .rejected
      if status == .rejected {
        rejectedCount += 1
      }
      warningCount += warnings.count

      let resolvedObjectType: String?
      if kind == .rework {
        resolvedObjectType = targetObjectType ?? sourceNote?.objectType
      } else {
        resolvedObjectType = targetObjectType ?? targetNote?.objectType ?? sourceNote?.objectType
      }

      imported.append(ProposalRecord(
        id: proposalId,
        batchId: batchId,
        kind: kind,
        title: title,
        rationale: rationale,
        sourceNoteId: sourceNoteId,
        sourceNoteTitle: sourceNote?.title,
        targetNoteId: targetNoteId,
        targetNoteTitle: targetNote?.title,
        targetStructureId: targetStructureId,
        targetObjectType: resolvedObjectType,
        markdown: markdown,
        includeTrash: includeTrash,
        baseLastUpdatedISO: baseLastUpdatedISO,
        evidence: normalizedEvidence,
        warnings: warnings,
        validationError: validationError,
        status: status,
        createdDay: today,
        reviewedDay: nil,
        sourceFileName: sourceFileName
      ))
    }

    return ProposalImportReport(
      imported: imported,
      rejectedCount: rejectedCount,
      skippedDuplicateCount: skippedDuplicateCount,
      warningCount: warningCount
    )
  }

  // MARK: - Guardrail Helpers

  private static func isInactive(_ noteId: String, decisionsByLowerId: [String: NoteDecision]) -> NoteDecisionStatus? {
    guard let status = decisionsByLowerId[noteId.lowercased()]?.status, status == .trashed || status == .merged else {
      return nil
    }
    return status
  }

  private static func validateRequiredActiveNote(
    role: String,
    id: String?,
    note: VaultNote?,
    decisionsByLowerId: [String: NoteDecision],
    errors: inout [String]
  ) {
    guard let id else {
      errors.append("Missing required \(role) note ID.")
      return
    }
    validateActiveNoteIfPresent(role: role, id: id, note: note, decisionsByLowerId: decisionsByLowerId, errors: &errors)
  }

  private static func validateActiveNoteIfPresent(
    role: String,
    id: String,
    note: VaultNote?,
    decisionsByLowerId: [String: NoteDecision],
    errors: inout [String]
  ) {
    guard let note else {
      errors.append("\(role.capitalized) note ID \"\(id)\" does not exist in this mirror.")
      return
    }
    if let inactive = isInactive(note.id, decisionsByLowerId: decisionsByLowerId) {
      errors.append("\(role.capitalized) note \"\(note.title)\" is already \(inactive.label.lowercased()).")
    }
  }

  private static func resolveStructure(
    structureId: String?,
    objectType: String?,
    structures: [CapacitiesStructure],
    structuresById: [String: CapacitiesStructure]
  ) -> CapacitiesStructure? {
    if let id = structureId {
      if let exact = structuresById[id] { return exact }
      let needle = id.lowercased()
      if let match = structures.first(where: {
        $0.title.lowercased() == needle || $0.pluralName.lowercased() == needle
      }) {
        return match
      }
    }
    if let typeName = objectType {
      if let exact = structuresById[typeName] { return exact }
      let needle = typeName.lowercased()
      if let match = structures.first(where: {
        $0.title.lowercased() == needle || $0.pluralName.lowercased() == needle
      }) {
        return match
      }
    }
    return nil
  }

  private static func matchesQuote(_ quote: String, in note: VaultNote) -> Bool {
    let normalizedQuote = collapseWhitespaceAndLowercase(quote)
    guard !normalizedQuote.isEmpty else { return true }

    let fields = [note.bodyMarkdown, note.title, note.descriptionText ?? ""]
    return fields.contains { field in
      guard !field.isEmpty else { return false }
      return collapseWhitespaceAndLowercase(field).contains(normalizedQuote)
    }
  }

  private static func collapseWhitespaceAndLowercase(_ text: String) -> String {
    text
      .lowercased()
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  private static func parseKind(_ raw: String?) -> ProposalKind? {
    guard let cleaned = trimmedNonEmpty(raw)?.lowercased() else { return nil }
    if let direct = ProposalKind(rawValue: cleaned) { return direct }
    switch cleaned {
    case "appendsection": return .appendSection
    case "mergeappend": return .mergeAppend
    case "createhub": return .createHub
    default: return nil
    }
  }

  private static func defaultTitle(for kind: ProposalKind) -> String {
    switch kind {
    case .appendSection: return "Append section"
    case .mergeAppend: return "Merge note"
    case .createHub: return "Create hub"
    case .rework: return "Rework note"
    }
  }

  private static func alphanumericCount(in text: String) -> Int {
    text.unicodeScalars.reduce(0) { count, scalar in
      CharacterSet.alphanumerics.contains(scalar) ? count + 1 : count
    }
  }

  private static func containsNul(_ value: String?) -> Bool {
    value?.contains("\0") == true
  }

  private static func stripNul(_ value: String) -> String {
    value.replacingOccurrences(of: "\0", with: "")
  }

  private static func trimmed(_ value: String?) -> String {
    (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func trimmedNonEmpty(_ value: String?) -> String? {
    let t = trimmed(value)
    return t.isEmpty ? nil : t
  }

  // MARK: - Tolerant JSON Decoding

  private struct RawEnvelope {
    let batchId: String?
    let proposals: [RawProposal]
  }

  private struct RawEvidence {
    let noteId: String?
    let quote: String?
  }

  private struct RawProposal {
    let id: String?
    let batchId: String?
    let kind: String?
    let title: String?
    let rationale: String?
    let sourceNoteId: String?
    let targetNoteId: String?
    let targetStructureId: String?
    let targetObjectType: String?
    let markdown: String?
    let includeTrash: Bool?
    let baseLastUpdatedISO: String?
    let evidence: [RawEvidence]
    let malformedEvidenceCount: Int
  }

  private static func parseEnvelope(from data: Data) throws -> RawEnvelope {
    let root: Any
    do {
      root = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
      throw ProposalImportError.invalidJSON(error.localizedDescription)
    }

    if let array = root as? [[String: Any]] {
      return RawEnvelope(
        batchId: nil,
        proposals: array.map(parseProposalDict)
      )
    }

    if let dict = root as? [String: Any] {
      guard let rawProposals = dict["proposals"] as? [[String: Any]] else {
        // Distinguish empty/malformed envelope with clear message.
        if let anyList = dict["proposals"] as? [Any], !anyList.isEmpty {
          throw ProposalImportError.invalidJSON("Every entry in \"proposals\" must be a JSON object.")
        }
        throw ProposalImportError.invalidRootShape
      }
      let batchId = stringValue(dict, keys: ["batchId", "batch_id"])
      return RawEnvelope(
        batchId: batchId,
        proposals: rawProposals.map(parseProposalDict)
      )
    }

    throw ProposalImportError.invalidRootShape
  }

  private static func parseProposalDict(_ dict: [String: Any]) -> RawProposal {
    var evidence: [RawEvidence] = []
    var malformedEvidenceCount = 0
    if let rawEvidenceAny = dict["evidence"], !(rawEvidenceAny is NSNull) {
      if let rawList = rawEvidenceAny as? [Any] {
        for item in rawList {
          if let ev = item as? [String: Any] {
            evidence.append(RawEvidence(
              noteId: stringValue(ev, keys: ["noteId", "note_id"]),
              quote: stringValue(ev, keys: ["quote"])
            ))
          } else {
            malformedEvidenceCount += 1
          }
        }
      } else {
        malformedEvidenceCount = 1
      }
    }

    return RawProposal(
      id: stringValue(dict, keys: ["id"]),
      batchId: stringValue(dict, keys: ["batchId", "batch_id"]),
      kind: stringValue(dict, keys: ["kind", "type"]),
      title: stringValue(dict, keys: ["title"]),
      rationale: stringValue(dict, keys: ["rationale", "reason"]),
      sourceNoteId: stringValue(dict, keys: ["sourceNoteId", "source_note_id"]),
      targetNoteId: stringValue(dict, keys: ["targetNoteId", "target_note_id"]),
      targetStructureId: stringValue(dict, keys: ["targetStructureId", "target_structure_id"]),
      targetObjectType: stringValue(dict, keys: ["targetObjectType", "target_object_type"]),
      markdown: stringValue(dict, keys: ["markdown", "body"]),
      includeTrash: boolValue(dict, keys: ["includeTrash", "include_trash"]),
      baseLastUpdatedISO: stringValue(dict, keys: ["baseLastUpdatedISO", "base_last_updated_iso", "baseLastUpdatedIso"]),
      evidence: evidence,
      malformedEvidenceCount: malformedEvidenceCount
    )
  }

  private static func stringValue(_ dict: [String: Any], keys: [String]) -> String? {
    for key in keys {
      if let value = dict[key] as? String {
        return value
      }
    }
    return nil
  }

  private static func boolValue(_ dict: [String: Any], keys: [String]) -> Bool? {
    for key in keys {
      if let value = dict[key], CFGetTypeID(value as AnyObject) == CFBooleanGetTypeID(), let flag = value as? Bool {
        return flag
      }
    }
    return nil
  }
}
