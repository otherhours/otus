import Foundation

/// Small fictional Capacities sample space showing duplicates, old unlinked pages,
/// old bookmarks, short notes, and an unreviewed daily note.
public enum SampleVault {
  public static func make(today: CalendarDay = .today()) -> VaultLoadResult {
    let notes: [VaultNote] = [
      VaultNote(
        id: "11111111-1111-4111-8111-111111111105",
        structureId: "RootPage",
        relativePath: "Page/Local-First Tool Checklist",
        title: "Local-First Tool Checklist",
        objectType: "Page",
        bodyMarkdown: """
        Checklist before shipping any small local macOS utility:

        - Single inspectable SQLite file under Application Support
        - macOS Keychain for API tokens (never plaintext)
        - Zero third-party packages in `Package.swift`
        - Keyboard-first primary loop with full Undo
        """,
        tags: ["macos", "local-first"],
        collections: ["Craft"],
        createdDay: today.adding(days: -790),
        updatedDay: today.adding(days: -780),
        inboundLinks: ["11111111-1111-4111-8111-111111111101"],
        wordCount: 42,
        excerpt: "Checklist before shipping any small local macOS utility."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111108",
        structureId: "RootPage",
        relativePath: "Page/Local First Tool Checklist Draft",
        title: "Local First Tool Checklist Draft",
        objectType: "Page",
        bodyMarkdown: "Rough duplicate note: remember to verify codesigning entitlements before tagging a release.",
        tags: ["macos"],
        createdDay: today.adding(days: -820),
        updatedDay: today.adding(days: -820),
        wordCount: 14,
        excerpt: "Rough duplicate note: remember to verify codesigning entitlements before tagging a release."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111104",
        structureId: "RootPage",
        relativePath: "Page/Weekend Espresso Dial-In Log",
        title: "Weekend Espresso Dial-In Log",
        objectType: "Page",
        bodyMarkdown: "18g in, 38g out in 29s at 93°C. Try two clicks coarser next bag.",
        tags: ["coffee"],
        createdDay: today.adding(days: -840),
        updatedDay: today.adding(days: -840),
        wordCount: 15,
        excerpt: "18g in, 38g out in 29s at 93°C. Try two clicks coarser next bag."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111106",
        structureId: "MediaWebResource",
        relativePath: "Weblink/Hypertext Gardens",
        title: "Hypertext Gardens — Mark Bernstein (1998)",
        objectType: "Weblink",
        bodyMarkdown: "Saved bookmark with no personal notes yet.",
        tags: ["hypertext"],
        createdDay: today.adding(days: -760),
        updatedDay: today.adding(days: -760),
        externalURL: "https://www.eastgate.com/garden/Enter.html",
        domain: "eastgate.com",
        wordCount: 7,
        excerpt: "Saved bookmark with no personal notes yet."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111103",
        structureId: "MediaWebResource",
        relativePath: "Weblink/Making Things Hard on Yourself",
        title: "Making Things Hard on Yourself, But in a Good Way",
        objectType: "Weblink",
        bodyMarkdown: "Bjork paper bookmark saved two years ago. Decide whether to read or drop it.",
        tags: ["learning"],
        createdDay: today.adding(days: -745),
        updatedDay: today.adding(days: -745),
        externalURL: "https://bjorklab.psych.ucla.edu/research/",
        domain: "bjorklab.psych.ucla.edu",
        wordCount: 14,
        excerpt: "Bjork paper bookmark saved two years ago."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111101",
        structureId: "RootPage",
        relativePath: "Page/Small Surface Area Software",
        title: "Small Surface Area Software",
        objectType: "Page",
        bodyMarkdown: """
        Most tools become exhausting not because any single screen is hard, but because surface area grows faster than actual habits.

        - Restraint is a product feature, not a missing feature.
        - When unsure, cut the screen down to one clear decision at a time.
        - Related: Local-First Tool Checklist.
        """,
        tags: ["craft", "software-design"],
        collections: ["Craft"],
        createdDay: today.adding(days: -800),
        updatedDay: today.adding(days: -790),
        outboundLinks: ["11111111-1111-4111-8111-111111111105"],
        wordCount: 48,
        excerpt: "Most tools become exhausting not because any single screen is hard, but because surface area grows faster than actual habits."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111102",
        structureId: "RootPage",
        relativePath: "Page/Notes on Desk Setup 2023",
        title: "Notes on Desk Setup 2023",
        objectType: "Page",
        bodyMarkdown: """
        Old comparison between monitor arms and desk lamps from two apartments ago.

        - Considered Ergotron LX vs Amazon Basics clone.
        - Wanted warmer bias lighting behind the Studio Display.
        - Probably outdated now — keep only if buying another arm.
        """,
        tags: ["home"],
        createdDay: today.adding(days: -920),
        updatedDay: today.adding(days: -920),
        wordCount: 40,
        excerpt: "Old comparison between monitor arms and desk lamps from two apartments ago."
      ),
      VaultNote(
        id: "11111111-1111-4111-8111-111111111109",
        structureId: "RootDailyNote",
        relativePath: "DailyNote/\(today.adding(days: -810).isoString)",
        title: today.adding(days: -810).displayShort,
        objectType: "DailyNote",
        bodyMarkdown: "Quick thought from two years ago: should probably go through old bookmarks and either merge or trash the ones I never opened.",
        createdDay: today.adding(days: -810),
        updatedDay: today.adding(days: -810),
        reviewed: false,
        wordCount: 22,
        excerpt: "Quick thought from two years ago: should probably go through old bookmarks and either merge or trash the ones I never opened."
      ),
    ]

    var typeCounts: [String: Int] = [:]
    for n in notes { typeCounts[n.objectType, default: 0] += 1 }
    let duplicates = VaultLoader.detectLikelyDuplicates(in: notes)

    let source = VaultSource(
      name: "Sample Notes",
      kind: .sample,
      spaceId: nil,
      noteCount: notes.count,
      hydratedCount: notes.count
    )

    return VaultLoadResult(source: source, notes: notes, objectTypeCounts: typeCounts, duplicates: duplicates)
  }
}
