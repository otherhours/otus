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
  // MARK: - Cached Regular Expressions

  private static let inlineTagRegex = try? NSRegularExpression(pattern: #"(?:^|\s)#([A-Za-z][A-Za-z0-9_/-]{1,40})"#)
  private static let relativeLinkRegex = try? NSRegularExpression(pattern: #"!?\[[^\]]*\]\(([^)\s]+)\)"#)
  private static let wikilinkRegex = try? NSRegularExpression(pattern: #"\[\[([^\]]+)\]\]"#)
  private static let orderedListRegex = try? NSRegularExpression(pattern: #"^\d+\.\s+"#)
  private static let yamlKeyRegex = try? NSRegularExpression(pattern: #"^(?:[A-Za-z_][A-Za-z0-9_-]*|['"][^'"]+['"])\s*:"#)
  private static let inlineCodeRegex = try? NSRegularExpression(pattern: #"`[^`\n]+`"#)
  private static let urlStripRegex = try? NSRegularExpression(pattern: #"https?://\S+"#)
  private static let punctStripRegex = try? NSRegularExpression(pattern: #"[#*`>_~\[\]()]"#)
  private static let headingPrefixRegex = try? NSRegularExpression(pattern: #"^#{1,6}\s+"#)
  private static let listPrefixRegex = try? NSRegularExpression(pattern: #"^[-*•+>]\s+"#)
  private static let mdLinkTextRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#)
  private static let wikilinkDisplayRegex = try? NSRegularExpression(pattern: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#)

  private static let knownScalarFrontmatterKeys: Set<String> = [
    "title", "type", "id", "createdat", "lastupdated", "lastreviewed",
    "date", "purchasedate", "completed", "reviewed", "status",
    "url", "link", "domain", "description",
  ]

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
        if looksLikeYAMLFrontmatter(fmLines) {
          (frontmatter, frontmatterArrays) = parseYAMLFrontmatter(fmLines)
          let remaining = lines.dropFirst(closingIdx + 1)
          body = remaining.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
    }

    var tags = Set<String>()
    if let fmTags = frontmatterArrays["tags"] {
      for t in fmTags where !t.isEmpty { tags.insert(cleanTag(t)) }
    } else if let fmTagStr = frontmatter["tags"], !fmTagStr.isEmpty {
      for t in splitInlineList(fmTagStr) { tags.insert(cleanTag(t)) }
    }

    let searchableBody = stripCodeForExtraction(body)
    for inlineTag in extractInlineTags(from: searchableBody) {
      tags.insert(inlineTag)
    }

    let relLinks = extractRelativeMarkdownLinks(from: searchableBody)
    let wikis = extractWikilinks(from: searchableBody)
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
    let normalized = rawText
      .replacingOccurrences(of: "\u{FEFF}", with: "")
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let lines = normalized
      .components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

    guard let headerLine = lines.first else { return [] }
    let headers = parseCSVLine(headerLine, delimiter: ";")
      .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    guard let refIdx = headers.firstIndex(of: "reference") else { return [] }

    var refs: [String] = []
    for line in lines.dropFirst() {
      let cols = parseCSVLine(line, delimiter: ";")
      guard refIdx < cols.count else { continue }
      let rawRef = cols[refIdx].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawRef.isEmpty else { continue }
      let decoded = rawRef.removingPercentEncoding ?? rawRef
      refs.append(decoded)
    }
    return refs
  }

  private static func parseCSVLine(_ line: String, delimiter: Character) -> [String] {
    var fields: [String] = []
    var current = ""
    var inQuotes = false
    var i = line.startIndex

    while i < line.endIndex {
      let ch = line[i]
      if inQuotes {
        if ch == "\"" {
          let next = line.index(after: i)
          if next < line.endIndex && line[next] == "\"" {
            current.append("\"")
            i = line.index(after: next)
            continue
          }
          inQuotes = false
        } else {
          current.append(ch)
        }
      } else if ch == "\"" && current.trimmingCharacters(in: .whitespaces).isEmpty {
        current = ""
        inQuotes = true
      } else if ch == delimiter {
        fields.append(current)
        current = ""
      } else {
        current.append(ch)
      }
      i = line.index(after: i)
    }
    fields.append(current)
    return fields
  }

  /// Converts Markdown body text into lightweight editorial blocks for SwiftUI display.
  public static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
    let lines = markdown
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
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

      // Fenced code block (``` or ~~~, 3+ characters)
      if let fence = parseFenceOpen(trimmed) {
        var codeLines: [String] = []
        i += 1
        while i < lines.count {
          let candidate = lines[i].trimmingCharacters(in: .whitespaces)
          if isFenceClose(candidate, char: fence.char, minLength: fence.length) {
            i += 1
            break
          }
          codeLines.append(lines[i])
          i += 1
        }
        blocks.append(.code(id: makeId(), language: fence.language, content: codeLines.joined(separator: "\n")))
        continue
      }

      // Horizontal rule
      if trimmed == "---" || trimmed == "***" || trimmed == "___" {
        blocks.append(.divider(id: makeId()))
        i += 1
        continue
      }

      // Heading
      if isHeadingLine(trimmed) {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        let level = min(4, hashes.count)
        let headingText = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
        blocks.append(.heading(id: makeId(), level: level, text: headingText))
        i += 1
        continue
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
        || trimmed.hasPrefix("* [ ] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")
        || trimmed.hasPrefix("+ [ ] ") || trimmed.hasPrefix("+ [x] ") || trimmed.hasPrefix("+ [X] ") {
        let isDone = trimmed.dropFirst(3).first == "x" || trimmed.dropFirst(3).first == "X"
        let text = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        blocks.append(.task(id: makeId(), text: text, isDone: isDone))
        i += 1
        continue
      }

      // Unordered bullet
      if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") || trimmed.hasPrefix("• ") {
        let indent = leadingIndentLevel(raw)
        let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        blocks.append(.bullet(id: makeId(), text: text, indent: indent))
        i += 1
        continue
      }

      // Ordered list line (preserve number; UI renders without extra bullet dot)
      if let regex = orderedListRegex,
         let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
         match.range.location == 0 {
        blocks.append(.bullet(id: makeId(), text: trimmed, indent: leadingIndentLevel(raw)))
        i += 1
        continue
      }

      // Paragraph accumulation
      var paraLines: [String] = [trimmed]
      i += 1
      while i < lines.count {
        let next = lines[i].trimmingCharacters(in: .whitespaces)
        if isParagraphBoundary(next) {
          break
        }
        paraLines.append(next)
        i += 1
      }
      blocks.append(.paragraph(id: makeId(), text: paraLines.joined(separator: " ")))
    }

    return blocks
  }

  // MARK: - Block & Fence Helpers

  private static func parseFenceOpen(_ trimmed: String) -> (char: Character, length: Int, language: String?)? {
    guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
    let prefix = trimmed.prefix(while: { $0 == first })
    guard prefix.count >= 3 else { return nil }
    let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    return (first, prefix.count, rest.isEmpty ? nil : rest)
  }

  private static func isFenceClose(_ trimmed: String, char: Character, minLength: Int) -> Bool {
    guard trimmed.first == char else { return false }
    let prefix = trimmed.prefix(while: { $0 == char })
    guard prefix.count >= minLength else { return false }
    return trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces).isEmpty
  }

  private static func isHeadingLine(_ trimmed: String) -> Bool {
    guard trimmed.hasPrefix("#") else { return false }
    let hashes = trimmed.prefix(while: { $0 == "#" })
    guard hashes.count >= 1 && hashes.count <= 6 else { return false }
    return trimmed.dropFirst(hashes.count).first == " "
  }

  private static func isParagraphBoundary(_ next: String) -> Bool {
    if next.isEmpty
      || next.hasPrefix(">")
      || parseFenceOpen(next) != nil
      || next.hasPrefix("- ")
      || next.hasPrefix("* ")
      || next.hasPrefix("+ ")
      || next.hasPrefix("• ")
      || next == "---"
      || next == "***"
      || next == "___"
      || isHeadingLine(next) {
      return true
    }
    if let regex = orderedListRegex,
       let match = regex.firstMatch(in: next, range: NSRange(location: 0, length: (next as NSString).length)),
       match.range.location == 0 {
      return true
    }
    return false
  }

  private static func leadingIndentLevel(_ raw: String) -> Int {
    var width = 0
    for ch in raw {
      if ch == " " {
        width += 1
      } else if ch == "\t" {
        width += 2
      } else {
        break
      }
    }
    return min(3, width / 2)
  }

  private static func stripCodeForExtraction(_ body: String) -> String {
    let lines = body.components(separatedBy: "\n")
    var kept: [String] = []
    var activeFence: (char: Character, length: Int)? = nil

    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let fence = activeFence {
        if isFenceClose(trimmed, char: fence.char, minLength: fence.length) {
          activeFence = nil
        }
        continue
      }
      if let open = parseFenceOpen(trimmed) {
        activeFence = (open.char, open.length)
        continue
      }
      kept.append(line)
    }

    let withoutFences = kept.joined(separator: "\n")
    guard let regex = inlineCodeRegex else { return withoutFences }
    return regex.stringByReplacingMatches(
      in: withoutFences,
      range: NSRange(location: 0, length: (withoutFences as NSString).length),
      withTemplate: " "
    )
  }

  // MARK: - YAML Frontmatter Helpers

  private static func looksLikeYAMLFrontmatter(_ lines: [String]) -> Bool {
    var sawKey = false
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
      let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
      if let regex = yamlKeyRegex,
         regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil {
        if !isIndented { sawKey = true }
        continue
      }
      if sawKey && (trimmed.hasPrefix("- ") || isIndented) {
        continue
      }
      return false
    }
    return sawKey
  }

  private static func isFlowArray(_ rawVal: String) -> Bool {
    guard rawVal.hasPrefix("[") && rawVal.hasSuffix("]") else { return false }
    var depth = 0
    var inSingle = false
    var inDouble = false
    let chars = Array(rawVal)
    for (idx, ch) in chars.enumerated() {
      if ch == "'" && !inDouble {
        inSingle.toggle()
      } else if ch == "\"" && !inSingle {
        inDouble.toggle()
      } else if !inSingle && !inDouble {
        if ch == "[" {
          depth += 1
        } else if ch == "]" {
          depth -= 1
          if depth == 0 && idx < chars.count - 1 {
            return false
          }
        }
      }
    }
    return depth == 0
  }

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
      } else if !knownScalarFrontmatterKeys.contains(key.lowercased()) && isFlowArray(rawVal) {
        let items = splitInlineList(rawVal)
        arrays[key] = items
        scalars[key] = items.joined(separator: ", ")
      } else {
        let wasQuoted = (rawVal.hasPrefix("'") && rawVal.hasSuffix("'") && rawVal.count >= 2)
          || (rawVal.hasPrefix("\"") && rawVal.hasSuffix("\"") && rawVal.count >= 2)
        let val = unquote(rawVal)
        if wasQuoted || (val.lowercased() != "null" && val != "~") {
          scalars[key] = val
        }
      }
    }

    return (scalars, arrays)
  }

  private static func unquote(_ raw: String) -> String {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.hasPrefix("'") && t.hasSuffix("'") && t.count >= 2 {
      return String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
    }
    if t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2 {
      return String(t.dropFirst().dropLast())
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\\\", with: "\\")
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
    guard let regex = inlineTagRegex else { return [] }
    let ns = body as NSString
    let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
    return matches.compactMap { m in
      guard m.numberOfRanges > 1 else { return nil }
      return ns.substring(with: m.range(at: 1))
    }
  }

  private static func extractRelativeMarkdownLinks(from body: String) -> [String] {
    guard let regex = relativeLinkRegex else { return [] }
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
    guard let regex = wikilinkRegex else { return [] }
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
    var stripped = body
    if let urlRegex = urlStripRegex {
      stripped = urlRegex.stringByReplacingMatches(
        in: stripped,
        range: NSRange(location: 0, length: (stripped as NSString).length),
        withTemplate: " "
      )
    }
    if let punctRegex = punctStripRegex {
      stripped = punctRegex.stringByReplacingMatches(
        in: stripped,
        range: NSRange(location: 0, length: (stripped as NSString).length),
        withTemplate: " "
      )
    }
    return stripped.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
  }

  private static func replaceWikilinksWithDisplayText(_ text: String) -> String {
    guard let regex = wikilinkDisplayRegex else { return text }
    let ns = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return text }
    let mutable = NSMutableString(string: text)
    for match in matches.reversed() {
      let replacement: String
      if match.numberOfRanges > 2 && match.range(at: 2).location != NSNotFound && match.range(at: 2).length > 0 {
        replacement = ns.substring(with: match.range(at: 2))
      } else {
        replacement = ns.substring(with: match.range(at: 1))
      }
      mutable.replaceCharacters(in: match.range, with: replacement)
    }
    return mutable as String
  }

  private static func replaceFirst(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
    guard let regex else { return text }
    return regex.stringByReplacingMatches(
      in: text,
      range: NSRange(location: 0, length: (text as NSString).length),
      withTemplate: template
    )
  }

  private static func makeExcerpt(from body: String) -> String {
    let lines = body.components(separatedBy: "\n")
    var pieces: [String] = []
    var totalLen = 0
    var activeFence: (char: Character, length: Int)? = nil

    for line in lines {
      let t = line.trimmingCharacters(in: .whitespaces)
      if let fence = activeFence {
        if isFenceClose(t, char: fence.char, minLength: fence.length) {
          activeFence = nil
        }
        continue
      }
      if let open = parseFenceOpen(t) {
        activeFence = (open.char, open.length)
        continue
      }
      if t.isEmpty || t == "---" || t == "***" || t == "___" || t.hasPrefix("![") { continue }
      var clean = replaceFirst(headingPrefixRegex, in: t, with: "")
      clean = replaceFirst(listPrefixRegex, in: clean, with: "")
      clean = replaceFirst(mdLinkTextRegex, in: clean, with: "$1")
      clean = replaceWikilinksWithDisplayText(clean)
      clean = clean
        .replacingOccurrences(of: "**", with: "")
        .replacingOccurrences(of: "__", with: "")
        .trimmingCharacters(in: .whitespaces)
      if !clean.isEmpty {
        pieces.append(clean)
        totalLen += clean.count + (pieces.count > 1 ? 1 : 0)
      }
      if totalLen >= 210 { break }
    }
    let joined = pieces.joined(separator: " ")
    if joined.count <= 220 { return joined }
    return String(joined.prefix(217)) + "…"
  }
}
