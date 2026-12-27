import SwiftUI
import OtusCore

/// Serene bookish Markdown renderer for reading notes comfortably inside the Daily Deck and Workbench.
struct MarkdownRenderView: View {
  let markdown: String
  var emptyPlaceholder: String = "This note has no body text yet."

  private var blocks: [MarkdownBlock] {
    MarkdownParser.parseBlocks(markdown)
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
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        Text("•")
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(OtusPalette.mossText)
        inlineText(text)
          .font(OtusType.readingBody)
          .lineSpacing(5)
          .foregroundStyle(.primary.opacity(0.92))
      }
      .padding(.leading, CGFloat(indent) * 16 + 4)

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
        ScrollView(.horizontal, showsIndicators: false) {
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

  private func inlineText(_ raw: String) -> Text {
    let cleaned = raw.replacingOccurrences(
      of: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"#,
      with: "**$1**",
      options: .regularExpression
    )
    if let attr = try? AttributedString(
      markdown: cleaned,
      options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
      return Text(attr)
    }
    return Text(cleaned)
  }
}
