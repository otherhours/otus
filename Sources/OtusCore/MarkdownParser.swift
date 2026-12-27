import Foundation

// MARK: - Parsed Markdown Document

public struct ParsedMarkdown: Sendable {
  public let frontmatter: [String: String]
  public let frontmatterArrays: [String: [String]]
  public let body: String
  public let tags: [String]
  public let relativeMarkdownLinks: [String]
  public let wikilinks: [String]
  public let wordCount: Int
  public let excerpt: String
}

// MARK: - Structured Editorial Blocks (for calm native SwiftUI rendering)

public enum MarkdownBlock: Identifiable, Hashable, Sendable {
  case heading(id: Int, level: Int, text: String)
  case paragraph(id: Int, text: String)
  case bullet(id: Int, text: String, indent: Int)
  case task(id: Int, text: String, isDone: Bool)
  case quote(id: Int, text: String)
  case code(id: Int, language: String?, content: String)
  case divider(id: Int)

  public var id: Int {
    switch self {
    case .heading(let id, _, _),
         .paragraph(let id, _),
         .bullet(let id, _, _),
         .task(let id, _, _),
         .quote(let id, _),
         .code(let id, _, _),
         .divider(let id):
      return id
    }
  }
}

public enum MarkdownParser {
  // MARK: - Frontmatter & Link Extraction

  public static func parse(_ rawText: String) -> ParsedMarkdown {
    let normalized = rawText
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))

    var frontmatter: [String: String] = [:]
    var frontmatterArrays: [String: [String]] = [:]
    var body = normalized

    let lines = normalized.components(separatedBy: "\n")
    if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
      if let closingIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
        let fmLines = Array(lines[1..<closingIdx])
        (frontmatter, frontmatterArrays) = parseYAMLFrontmatter(fmLines)
        let remaining = lines.dropFirst(closingIdx + 1)
        body = remaining.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }

    var tags = Set<String>()
    if let fmTags = frontmatterArrays["tags"] {
      for t in fmTags where !t.isEmpty { tags.insert(cleanTag(t)) }
    } else if let fmTagStr = frontmatter["tags"], !fmTagStr.isEmpty {
      for t in splitInlineList(fmTagStr) { tags.insert(cleanTag(t)) }
    }

    for inlineTag in extractInlineTags(from: body) {
      tags.insert(inlineTag)
    }

    let relLinks = extractRelativeMarkdownLinks(from: body)
    let wikis = extractWikilinks(from: body)
    let words = countWords(in: body)
    let excerpt = makeExcerpt(from: body)

    return ParsedMarkdown(
      frontmatter: frontmatter,
      frontmatterArrays: frontmatterArrays,
      body: body,
      tags: tags.filter { !$0.isEmpty }.sorted(),
      relativeMarkdownLinks: relLinks,
      wikilinks: wikis,
      wordCount: words,
      excerpt: excerpt
    )
  }

  /// Parses Capacities semicolon-delimited Collection `.csv` files.
  /// Returns referenced `.md` relative paths (URL-decoded).
  public static func parseCapacitiesCollectionCSV(_ rawText: String) -> [String] {
    let lines = rawText
      .replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

    guard let headerLine = lines.first else { return [] }
    let headers = headerLine.split(separator: ";", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    guard let refIdx = headers.firstIndex(of: "reference") else { return [] }

    var refs: [String] = []
    for line in lines.dropFirst() {
      let cols = line.split(separator: ";", omittingEmptySubsequences: false)
      guard refIdx < cols.count else { continue }
      let rawRef = cols[refIdx].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawRef.isEmpty else { continue }
      let decoded = rawRef.removingPercentEncoding ?? rawRef
      refs.append(decoded)
    }
    return refs
  }

  /// Converts Markdown body text into lightweight editorial blocks for SwiftUI display.
  public static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
    let lines = markdown
      .replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n")

    var blocks: [MarkdownBlock] = []
    var nextId = 0
    var i = 0

    func makeId() -> Int {
      defer { nextId += 1 }
      return nextId
    }

    while i < lines.count {
      let raw = lines[i]
      let trimmed = raw.trimmingCharacters(in: .whitespaces)

      if trimmed.isEmpty {
        i += 1
        continue
      }

      // Fenced code block
      if trimmed.hasPrefix("```") {
        let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var codeLines: [String] = []
        i += 1
        while i < lines.count {
          if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            i += 1
            break
          }
          codeLines.append(lines[i])
          i += 1
        }
        blocks.append(.code(id: makeId(), language: lang.isEmpty ? nil : lang, content: codeLines.joined(separator: "\n")))
        continue
      }

      // Horizontal rule
      if trimmed == "---" || trimmed == "***" || trimmed == "___" {
        blocks.append(.divider(id: makeId()))
        i += 1
        continue
      }

      // Heading
      if trimmed.hasPrefix("#") {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        let level = min(4, hashes.count)
        let after = trimmed.dropFirst(hashes.count)
        if after.first == " " {
          let headingText = after.trimmingCharacters(in: .whitespaces)
          blocks.append(.heading(id: makeId(), level: level, text: headingText))
          i += 1
          continue
        }
      }

      // Blockquote
      if trimmed.hasPrefix(">") {
        var quoteLines: [String] = []
        while i < lines.count {
          let qt = lines[i].trimmingCharacters(in: .whitespaces)
          guard qt.hasPrefix(">") else { break }
          let stripped = String(qt.dropFirst()).trimmingCharacters(in: .whitespaces)
          quoteLines.append(stripped)
          i += 1
        }
        blocks.append(.quote(id: makeId(), text: quoteLines.joined(separator: "\n")))
        continue
      }

      // Task list item
      if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
        || trimmed.hasPrefix("* [ ] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
        let isDone = trimmed.dropFirst(3).first == "x" || trimmed.dropFirst(3).first == "X"
        let text = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        blocks.append(.task(id: makeId(), text: text, isDone: isDone))
        i += 1
        continue
      }

      // Unordered bullet
      if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
        let leadingSpaces = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
        let indent = min(3, leadingSpaces / 2)
        let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        blocks.append(.bullet(id: makeId(), text: text, indent: indent))
        i += 1
        continue
      }

      // Ordered list line rendered cleanly as bullet with number preserved
      if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
        let text = String(trimmed[dotRange.lowerBound...])
        blocks.append(.bullet(id: makeId(), text: text, indent: 0))
        i += 1
        continue
      }

      // Paragraph accumulation
      var paraLines: [String] = [trimmed]
      i += 1
      while i < lines.count {
        let next = lines[i].trimmingCharacters(in: .whitespaces)
        if next.isEmpty
          || next.hasPrefix("#")
          || next.hasPrefix(">")
          || next.hasPrefix("```")
          || next.hasPrefix("- ")
          || next.hasPrefix("* ")
          || next == "---"
          || next == "***" {
          break
        }
        paraLines.append(next)
        i += 1
      }
      blocks.append(.paragraph(id: makeId(), text: paraLines.joined(separator: " ")))
    }

    return blocks
  }

  // MARK: - YAML Frontmatter Helpers

  private static func parseYAMLFrontmatter(_ lines: [String]) -> ([String: String], [String: [String]]) {
    var scalars: [String: String] = [:]
    var arrays: [String: [String]] = [:]
    var currentArrayKey: String? = nil

    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

      if let key = currentArrayKey, trimmed.hasPrefix("- ") {
        let item = unquote(String(trimmed.dropFirst(2)))
        if !item.isEmpty {
          arrays[key, default: []].append(item)
        }
        continue
      }

      currentArrayKey = nil
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespaces)
      guard !key.isEmpty else { continue }
      let rawVal = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

      if rawVal.isEmpty {
        currentArrayKey = key
        arrays[key] = arrays[key] ?? []
      } else if rawVal.hasPrefix("[") && rawVal.hasSuffix("]") {
        let items = splitInlineList(rawVal)
        arrays[key] = items
        scalars[key] = items.joined(separator: ", ")
      } else {
        let val = unquote(rawVal)
        if val.lowercased() != "null" && val != "~" {
          scalars[key] = val
        }
      }
    }

    return (scalars, arrays)
  }

  private static func unquote(_ raw: String) -> String {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if (t.hasPrefix("'") && t.hasSuffix("'") && t.count >= 2)
      || (t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2) {
      return String(t.dropFirst().dropLast())
    }
    return t
  }

  private static func splitInlineList(_ raw: String) -> [String] {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("[") && s.hasSuffix("]") {
      s = String(s.dropFirst().dropLast())
    }
    if s.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
    return s.split(separator: ",").map { unquote(String($0)) }.filter { !$0.isEmpty }
  }

  private static func cleanTag(_ raw: String) -> String {
    var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.hasPrefix("#") { t = String(t.dropFirst()) }
    return t
  }

  private static func extractInlineTags(from body: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #"(?:^|\s)#([A-Za-z][A-Za-z0-9_/-]{1,40})"#) else {
      return []
    }
    let ns = body as NSString
    let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
    return matches.compactMap { m in
      guard m.numberOfRanges > 1 else { return nil }
      return ns.substring(with: m.range(at: 1))
    }
  }

  private static func extractRelativeMarkdownLinks(from body: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #"!?\[[^\]]*\]\(([^)\s]+)\)"#) else {
      return []
    }
    let ns = body as NSString
    let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
    var links: [String] = []
    for m in matches {
      guard m.numberOfRanges > 1 else { continue }
      let target = ns.substring(with: m.range(at: 1))
      if target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("mailto:") || target.hasPrefix("#") {
        continue
      }
      let withoutAnchor = target.split(separator: "#").first.map(String.init) ?? target
      let decoded = withoutAnchor.removingPercentEncoding ?? withoutAnchor
      if decoded.lowercased().hasSuffix(".md") {
        links.append(decoded)
      }
    }
    return links
  }

  private static func extractWikilinks(from body: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #"\[\[([^\]]+)\]\]"#) else {
      return []
    }
    let ns = body as NSString
    let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
    return matches.compactMap { m in
      guard m.numberOfRanges > 1 else { return nil }
      let inner = ns.substring(with: m.range(at: 1))
      let target = inner.split(separator: "|").first.map(String.init) ?? inner
      let cleaned = target.split(separator: "#").first.map(String.init) ?? target
      let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
  }

  private static func countWords(in body: String) -> Int {
    let stripped = body
      .replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"[#*`>_~\[\]()]"#, with: " ", options: .regularExpression)
    return stripped.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
  }

  private static func makeExcerpt(from body: String) -> String {
    let lines = body.components(separatedBy: "\n")
    var pieces: [String] = []
    for line in lines {
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.isEmpty || t.hasPrefix("```") || t == "---" || t.hasPrefix("![") { continue }
      let clean = t
        .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"^[-*•>]\s+"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: "**", with: "")
        .replacingOccurrences(of: "__", with: "")
      if !clean.isEmpty {
        pieces.append(clean)
      }
      if pieces.joined(separator: " ").count >= 210 { break }
    }
    let joined = pieces.joined(separator: " ")
    if joined.count <= 220 { return joined }
    return String(joined.prefix(217)) + "…"
  }
}
