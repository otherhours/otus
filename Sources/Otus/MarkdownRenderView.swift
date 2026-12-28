import Foundation
import SwiftUI
import OtusCore

private final class CachedMarkdownBlocks: NSObject {
  let blocks: [MarkdownBlock]
  init(_ blocks: [MarkdownBlock]) {
    self.blocks = blocks
  }
}

/// Serene bookish Markdown renderer for reading notes comfortably inside the Daily Deck and Workbench.
struct MarkdownRenderView: View {
  let markdown: String
  var emptyPlaceholder: String = "This note has no body text yet."

  private static let blockCache: NSCache<NSString, CachedMarkdownBlocks> = {
    let cache = NSCache<NSString, CachedMarkdownBlocks>()
    cache.countLimit = 64
    return cache
  }()

  private static let wikilinkRegex = try? NSRegularExpression(
    pattern: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#
  )

  private static let orderedListRegex = try? NSRegularExpression(
    pattern: #"^(\d+[.)])\s+(.*)$"#,
    options: [.dotMatchesLineSeparators]
  )

  private var blocks: [MarkdownBlock] {
    let key = markdown as NSString
    if let cached = Self.blockCache.object(forKey: key) {
      return cached.blocks
    }
    let parsed = MarkdownParser.parseBlocks(markdown)
    Self.blockCache.setObject(CachedMarkdownBlocks(parsed), forKey: key)
    return parsed
  }

  var body: some View {
    if blocks.isEmpty {
      Text(emptyPlaceholder)
        .font(OtusType.readingBody.italic())
        .foregroundStyle(OtusPalette.mutedText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    } else {
      VStack(alignment: .leading, spacing: 13) {
        ForEach(blocks) { block in
          render(block)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private func render(_ block: MarkdownBlock) -> some View {
    switch block {
    case .heading(_, let level, let text):
      inlineText(text)
        .font(headingFont(level))
        .foregroundStyle(.primary)
        .padding(.top, level <= 2 ? 12 : 6)

    case .paragraph(_, let text):
      inlineText(text)
        .font(OtusType.readingBody)
        .lineSpacing(6)
        .foregroundStyle(.primary.opacity(0.93))

    case .bullet(_, let text, let indent):
      let ordered = splitOrderedPrefix(text)
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        if let marker = ordered?.marker {
          Text(marker)
            .font(.system(size: 14, weight: .semibold).monospacedDigit())
            .foregroundStyle(OtusPalette.mossText)
        } else {
          Text("•")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(OtusPalette.mossText)
        }
        inlineText(ordered?.body ?? text)
          .font(OtusType.readingBody)
          .lineSpacing(5)
          .foregroundStyle(.primary.opacity(0.92))
      }
      .padding(.leading, CGFloat(min(indent, 6)) * 16 + 4)

    case .task(_, let text, let isDone):
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 13.5))
          .foregroundStyle(isDone ? OtusPalette.mossText : OtusPalette.mutedText)
        inlineText(text)
          .font(OtusType.readingBody)
          .lineSpacing(5)
          .strikethrough(isDone, color: OtusPalette.mutedText)
          .foregroundStyle(isDone ? OtusPalette.mutedText : Color.primary.opacity(0.92))
      }
      .padding(.leading, 4)

    case .quote(_, let text):
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "quote.opening")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(OtusPalette.mossText)
          .padding(.top, 3)
        inlineText(text)
          .font(OtusType.readingQuote.italic())
          .lineSpacing(5.5)
          .foregroundStyle(.primary.opacity(0.86))
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(OtusPalette.subtleFill)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(OtusPalette.hairline, lineWidth: 0.75)
      )

    case .code(_, let lang, let content):
      VStack(alignment: .leading, spacing: 6) {
        if let lang, !lang.isEmpty {
          Text(lang)
            .font(OtusType.mono)
            .foregroundStyle(OtusPalette.mutedText)
        }
        ScrollView(.horizontal, showsIndicators: true) {
          Text(content)
            .font(OtusType.mono)
            .foregroundStyle(.primary.opacity(0.92))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(OtusPalette.subtleFill)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(OtusPalette.hairline, lineWidth: 0.75)
      )

    case .divider:
      OtusRule(opacity: 0.85)
        .padding(.vertical, 6)
    }
  }

  private func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: return .system(size: 22, weight: .semibold, design: .serif)
    case 2: return .system(size: 18.5, weight: .semibold, design: .serif)
    case 3: return .system(size: 16, weight: .semibold)
    default: return .system(size: 14.5, weight: .semibold)
    }
  }

  private func splitOrderedPrefix(_ text: String) -> (marker: String, body: String)? {
    guard let regex = Self.orderedListRegex else { return nil }
    let ns = text as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = regex.firstMatch(in: text, range: full),
          match.numberOfRanges >= 3 else {
      return nil
    }
    let marker = ns.substring(with: match.range(at: 1))
    let body = ns.substring(with: match.range(at: 2))
    return (marker, body)
  }

  private func replaceWikilinks(_ raw: String) -> String {
    guard let regex = Self.wikilinkRegex else { return raw }
    let ns = raw as NSString
    let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return raw }

    let result = NSMutableString(string: raw)
    for match in matches.reversed() {
      let aliasRange = match.range(at: 2)
      let hasAlias = aliasRange.location != NSNotFound && aliasRange.length > 0
      let displayRange = hasAlias ? aliasRange : match.range(at: 1)
      let display = ns.substring(with: displayRange)
      result.replaceCharacters(in: match.range, with: "**\(display)**")
    }
    return result as String
  }

  private func inlineText(_ raw: String) -> Text {
    let cleaned = replaceWikilinks(raw)
    if let attr = try? AttributedString(
      markdown: cleaned,
      options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
      return Text(attr)
    }
    return Text(cleaned)
  }
}
