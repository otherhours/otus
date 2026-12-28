import AppKit
import SwiftUI
import OtusCore

// MARK: - Editorial Typography Scale (12pt minimum floor per DESIGN.md)

enum OtusType {
  static let noteTitle = Font.system(size: 27, weight: .medium, design: .serif)
  static let readingBody = Font.system(size: 15.5, weight: .regular, design: .serif)
  static let readingQuote = Font.system(size: 15, weight: .regular, design: .serif)
  static let heroStat = Font.system(size: 38, weight: .semibold, design: .rounded)
  static let wordmark = Font.system(size: 22, weight: .black, design: .rounded)
  static let sectionTitle = Font.system(size: 16.5, weight: .semibold)
  static let rowTitle = Font.system(size: 14.5, weight: .medium)
  static let body = Font.system(size: 13.5, weight: .regular)
  static let control = Font.system(size: 12.5, weight: .semibold)
  static let controlRegular = Font.system(size: 12.5, weight: .medium)
  static let meta = Font.system(size: 12, weight: .regular)
  static let metaStrong = Font.system(size: 12, weight: .semibold)
  static let mono = Font.system(size: 12, design: .monospaced)
}

func otusMotion(_ animation: Animation, reduceMotion: Bool) -> Animation? {
  reduceMotion ? nil : animation
}

// MARK: - Dynamic Palette (Warm Archival Paper / Deep Study Ink)

enum OtusPalette {
  static let canvasBase = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.071, green: 0.075, blue: 0.067, alpha: 1.0) // #121311
      : NSColor(srgbRed: 0.969, green: 0.961, blue: 0.937, alpha: 1.0) // #F7F5EF
  })

  static let sidebarBase = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.055, green: 0.059, blue: 0.055, alpha: 1.0) // #0E0F0E
      : NSColor(srgbRed: 0.933, green: 0.922, blue: 0.890, alpha: 1.0) // #EEEBE3
  })

  static let elevatedSurface = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.106, green: 0.114, blue: 0.102, alpha: 1.0) // #1B1D1A
      : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.96)
  })

  static let subtleFill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 1.0, alpha: 0.055)
      : NSColor(white: 0.0, alpha: 0.045)
  })

  static let hoverFill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 1.0, alpha: 0.095)
      : NSColor(white: 0.0, alpha: 0.075)
  })

  static let hairline = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 1.0, alpha: 0.095)
      : NSColor(white: 0.0, alpha: 0.095)
  })

  static let mutedText = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.722, green: 0.714, blue: 0.682, alpha: 1.0) // #B8B6AE
      : NSColor(srgbRed: 0.349, green: 0.341, blue: 0.314, alpha: 1.0) // #595750
  })

  // Botanical Moss (Workbench, Tending, Primary Commit)
  static let mossFill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.149, green: 0.392, blue: 0.275, alpha: 1.0) // #266446 (AA >= 7:1 w/ white)
      : NSColor(srgbRed: 0.153, green: 0.365, blue: 0.259, alpha: 1.0) // #275D42
  })

  static let mossText = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.45, green: 0.80, blue: 0.61, alpha: 1.0)
      : NSColor(srgbRed: 0.12, green: 0.33, blue: 0.22, alpha: 1.0)
  })

  static let mossSoft = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.14, green: 0.25, blue: 0.19, alpha: 1.0)
      : NSColor(srgbRed: 0.89, green: 0.94, blue: 0.91, alpha: 1.0)
  })

  // Warm Ochre (Snooze Decay, Stall, Pending Outbox)
  static let ochreFill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.78, green: 0.53, blue: 0.24, alpha: 1.0)
      : NSColor(srgbRed: 0.651, green: 0.388, blue: 0.129, alpha: 1.0) // #A66321
  })

  static let ochreText = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.92, green: 0.69, blue: 0.40, alpha: 1.0)
      : NSColor(srgbRed: 0.54, green: 0.31, blue: 0.08, alpha: 1.0)
  })

  static let ochreSoft = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.25, green: 0.19, blue: 0.12, alpha: 1.0)
      : NSColor(srgbRed: 0.97, green: 0.93, blue: 0.86, alpha: 1.0)
  })

  // Burnished Rust (Compost, Prune, Orphans)
  static let rustFill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.76, green: 0.36, blue: 0.24, alpha: 1.0)
      : NSColor(srgbRed: 0.659, green: 0.267, blue: 0.149, alpha: 1.0) // #A84426
  })

  static let rustText = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.92, green: 0.53, blue: 0.41, alpha: 1.0)
      : NSColor(srgbRed: 0.57, green: 0.21, blue: 0.11, alpha: 1.0)
  })

  static let rustSoft = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.25, green: 0.15, blue: 0.13, alpha: 1.0)
      : NSColor(srgbRed: 0.96, green: 0.90, blue: 0.87, alpha: 1.0)
  })

  // Indigo Slate (Links, Collections, Weblinks)
  static let indigoText = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.56, green: 0.71, blue: 0.89, alpha: 1.0)
      : NSColor(srgbRed: 0.21, green: 0.33, blue: 0.48, alpha: 1.0)
  })

  static let indigoSoft = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0.14, green: 0.18, blue: 0.23, alpha: 1.0)
      : NSColor(srgbRed: 0.90, green: 0.93, blue: 0.96, alpha: 1.0)
  })
}

// MARK: - Ambient Canvas & Hairline

struct OtusCanvas: View {
  var primaryGlow: Color = OtusPalette.mossFill
  var secondaryGlow: Color = OtusPalette.ochreFill
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ZStack {
      OtusPalette.canvasBase
      RadialGradient(
        colors: [primaryGlow.opacity(colorScheme == .dark ? 0.11 : 0.055), .clear],
        center: UnitPoint(x: 0.25, y: 0.04),
        startRadius: 20,
        endRadius: 540
      )
      RadialGradient(
        colors: [secondaryGlow.opacity(colorScheme == .dark ? 0.08 : 0.04), .clear],
        center: UnitPoint(x: 0.85, y: 0.16),
        startRadius: 30,
        endRadius: 480
      )
    }
    .ignoresSafeArea()
  }
}

struct OtusRule: View {
  var opacity: Double = 1.0

  var body: some View {
    Rectangle()
      .fill(OtusPalette.hairline.opacity(opacity))
      .frame(height: 0.75)
  }
}

// MARK: - Controls

struct OtusActionPill: View {
  let title: String
  var icon: String? = nil
  var keyHint: String? = nil
  var tint: Color? = nil
  var softTint: Color? = nil
  var foreground: Color? = nil
  var disabled: Bool = false
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon {
          Image(systemName: icon)
            .font(.system(size: 12, weight: .semibold))
        }
        Text(title)
          .font(OtusType.control)
        if let keyHint {
          Text(keyHint)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
              RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint != nil ? Color.white.opacity(0.18) : OtusPalette.subtleFill)
            )
        }
      }
      .foregroundStyle(resolvedForeground)
      .padding(.horizontal, 13)
      .padding(.vertical, 7)
      .background(Capsule().fill(resolvedBackground))
      .overlay(
        Capsule().strokeBorder(
          (tint == nil || disabled) ? OtusPalette.hairline : .clear,
          lineWidth: 0.75
        )
      )
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .onHover { isHovered = $0 }
  }

  private var resolvedForeground: Color {
    if disabled { return OtusPalette.mutedText }
    if let foreground { return foreground }
    if tint != nil { return .white }
    return .primary
  }

  private var resolvedBackground: Color {
    if disabled { return OtusPalette.subtleFill }
    if let tint { return isHovered ? tint.opacity(0.9) : tint }
    if let softTint { return isHovered ? softTint.opacity(0.85) : softTint }
    return isHovered ? OtusPalette.hoverFill : OtusPalette.subtleFill
  }
}

struct OtusSlidingTabs<T: Identifiable & Hashable>: View {
  let options: [T]
  @Binding var selection: T
  let label: (T) -> String
  let namespace: Namespace.ID
  let idPrefix: String
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 2) {
      ForEach(options) { option in
        let active = selection == option
        Button {
          withAnimation(otusMotion(.spring(duration: 0.24, bounce: 0.14), reduceMotion: reduceMotion)) {
            selection = option
          }
        } label: {
          Text(label(option))
            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? .primary : OtusPalette.mutedText)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background {
              if active {
                Capsule()
                  .fill(OtusPalette.elevatedSurface)
                  .overlay(Capsule().strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
                  .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 3, y: 1)
                  .matchedGeometryEffect(id: "\(idPrefix)_pill", in: namespace)
              }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected] : [])
      }
    }
    .padding(3)
    .background(Capsule().fill(OtusPalette.subtleFill))
  }
}

struct OtusSearchField: View {
  let placeholder: String
  @Binding var text: String
  var focus: FocusState<Bool>.Binding

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12.5))
        .foregroundStyle(OtusPalette.mutedText)
        .accessibilityHidden(true)
      TextField(placeholder, text: $text)
        .textFieldStyle(.plain)
        .font(OtusType.body)
        .focused(focus)
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(OtusPalette.mutedText)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(Capsule().fill(OtusPalette.subtleFill))
    .overlay(
      Capsule().strokeBorder(
        focus.wrappedValue ? OtusPalette.mossFill.opacity(0.7) : OtusPalette.hairline,
        lineWidth: focus.wrappedValue ? 1.2 : 0.75
      )
    )
  }
}

struct OtusTypeChip: View {
  let objectType: String

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: Self.symbol(for: objectType))
        .font(.system(size: 11, weight: .medium))
      Text(objectType)
        .font(OtusType.metaStrong)
    }
    .foregroundStyle(Self.textColor(for: objectType))
    .padding(.horizontal, 9)
    .padding(.vertical, 3.5)
    .background(Capsule().fill(Self.bgColor(for: objectType)))
  }

  static func symbol(for type: String) -> String {
    switch type.lowercased() {
    case "page", "note", "concept", "zettel": return "doc.text"
    case "weblink": return "link"
    case "dailynote": return "calendar"
    case "task": return "checkmark.square"
    case "aichat": return "sparkles"
    case "meeting": return "person.2"
    case "book": return "book"
    case "service": return "square.grid.2x2"
    case "person": return "person"
    case "purchase": return "bag"
    case "application": return "app"
    case "query": return "line.3.horizontal.decrease.circle"
    case "image": return "photo"
    default: return "doc"
    }
  }

  static func textColor(for type: String) -> Color {
    switch type.lowercased() {
    case "weblink": return OtusPalette.indigoText
    case "task", "concept", "zettel": return OtusPalette.mossText
    case "dailynote", "aichat": return OtusPalette.ochreText
    default: return OtusPalette.mutedText
    }
  }

  static func bgColor(for type: String) -> Color {
    switch type.lowercased() {
    case "weblink": return OtusPalette.indigoSoft
    case "task", "concept", "zettel": return OtusPalette.mossSoft
    case "dailynote", "aichat": return OtusPalette.ochreSoft
    default: return OtusPalette.subtleFill
    }
  }
}

// MARK: - Keyboard Shortcuts Sheet

struct KeyboardShortcutsSheet: View {
  @Environment(\.dismiss) private var dismiss

  private let shortcuts: [(keys: String, action: String)] = [
    ("K", "Keep note as-is (hide from Queue)"),
    ("R", "Mark Needs Rework (optional note + open in Capacities)"),
    ("M", "Merge note into another existing note"),
    ("⌘↩", "Confirm Merge & Trash"),
    ("Space", "Skip note for later"),
    ("⌫", "Queue note for recoverable Capacities Trash"),
    ("O", "Open current note directly in Capacities desktop"),
    ("1 / 2", "Open note A or B in Capacities (duplicate comparison)"),
    ("⌘Z", "Undo last decision (or text edit inside inputs)"),
    ("⌘1 – ⌘4", "Switch between Queue, Proposals, Pending, and Done"),
    ("⌘L", "Toggle Queue Overview / Focus mode"),
    ("[ / ]", "Previous / next note in Focus mode"),
    ("⌘A", "Select all visible notes in Queue Overview"),
    ("⇧⌘E", "Export Mirror"),
    ("⇧⌘I", "Import Proposals JSON"),
    ("⌘R", "Sync incremental updates from Capacities"),
    ("⇧⌘S", "Push pending changes to Capacities"),
    ("⇧⌘K", "Connect or replace Capacities API token"),
    ("⇧⌘D", "Reveal Local SQLite Folder"),
    ("⌘F", "Search inside Queue or Done"),
    ("⌃⌘S", "Show or hide sidebar"),
    ("⌘/", "Keyboard Shortcuts"),
    ("Esc", "Close open Rework or Merge panel"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("Keyboard Shortcuts")
          .font(.system(size: 18, weight: .semibold, design: .rounded))
        Spacer()
        OtusActionPill(title: "Done") { dismiss() }
      }

      OtusRule()

      VStack(spacing: 0) {
        ForEach(Array(shortcuts.enumerated()), id: \.offset) { idx, item in
          HStack {
            Text(item.action)
              .font(OtusType.body)
            Spacer()
            Text(item.keys)
              .font(.system(size: 12, weight: .semibold, design: .monospaced))
              .foregroundStyle(OtusPalette.mutedText)
              .padding(.horizontal, 9)
              .padding(.vertical, 3.5)
              .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(OtusPalette.subtleFill))
              .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(OtusPalette.hairline, lineWidth: 0.75))
          }
          .padding(.vertical, 8.5)
          if idx < shortcuts.count - 1 {
            OtusRule(opacity: 0.45)
          }
        }
      }
    }
    .padding(24)
    .frame(width: 480)
    .background(OtusPalette.canvasBase)
  }
}
