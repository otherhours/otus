---
name: Otus
description: Calm, local-only macOS editorial reading desk and execution workbench with warm archival paper, deep study ink, botanical moss accents, and bookish serif prose.
colors:
  moss-primary: "#275d42"
  moss-bright: "#5ab889"
  moss-deep: "#1b422e"
  ochre-warning: "#a66321"
  ochre-bright: "#e3a258"
  rust-compost: "#a84426"
  rust-bright: "#e67b5a"
  indigo-link: "#395476"
  indigo-bright: "#85a8d6"
  canvas-dark: "#121311"
  canvas-light: "#f7f5ef"
  sidebar-dark: "#0e0f0e"
  sidebar-light: "#eeebe3"
  elevated-dark: "#1b1d1a"
  elevated-light: "#ffffff"
  muted-dark: "#b8b6ae"
  muted-light: "#595750"
typography:
  note-title:
    fontFamily: "New York, Georgia, serif"
    fontSize: "28px"
    fontWeight: 500
    letterSpacing: "-0.4px"
  reading-body:
    fontFamily: "New York, Georgia, serif"
    fontSize: "16px"
    fontWeight: 400
    lineHeight: "1.65"
  hero-stat:
    fontFamily: "SF Pro Rounded, system-ui, sans-serif"
    fontSize: "40px"
    fontWeight: 600
    letterSpacing: "-1.2px"
  wordmark:
    fontFamily: "SF Pro Rounded, system-ui, sans-serif"
    fontSize: "22px"
    fontWeight: 900
    letterSpacing: "-0.5px"
  section-title:
    fontFamily: "SF Pro, system-ui, sans-serif"
    fontSize: "16.5px"
    fontWeight: 600
  row-title:
    fontFamily: "SF Pro, system-ui, sans-serif"
    fontSize: "14.5px"
    fontWeight: 500
  body:
    fontFamily: "SF Pro, system-ui, sans-serif"
    fontSize: "13.5px"
    fontWeight: 400
  control:
    fontFamily: "SF Pro, system-ui, sans-serif"
    fontSize: "12.5px"
    fontWeight: 600
  meta:
    fontFamily: "SF Pro, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 400
  mono:
    fontFamily: "SF Mono, ui-monospace, monospace"
    fontSize: "12px"
    fontWeight: 400
rounded:
  row: "12px"
  tile: "10px"
  card: "16px"
  pill: "9999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "20px"
  xl: "28px"
  canvas-x: "36px"
  reading-measure: "700px"
  max-measure: "1080px"
---

# Design System: Otus

## Overview

**Creative North Star: "The Quiet Reading Desk"**

Otus is a calm, offline-only macOS 26+ execution and tending desk for personal knowledge vaults. Sibling to Otherhours' `Pica` and `Kerb`, it replaces dashboard chrome and graph clutter with warm archival paper (`#F7F5EF`) in light mode and deep study charcoal (`#121311`) in dark mode, paired with botanical moss, warm ochre, and burnished rust accents.

The interface separates **reading** (generous New York serif prose centered on a comfortable ~65ch measure) from **deciding** (crisp `SF Pro` capsule controls, hairline `0.75pt` rules, and unmistakable keyboard affordances). Every surface stays finite and calm: 5 cards in the Daily Deck, 3–5 numbered slots on the Workbench, and an explicit diffable Outbox.

## Colors

All semantic tokens live in `Sources/Otus/Theme.swift` (`OtusPalette`) using dynamic `NSColor(name:dynamicProvider:)` providers so contrast holds cleanly across dark study and warm archival paper.

### Semantic Accents
- **Botanical Moss** (`#275D42` light / `#5AB889` dark): Workbench active state, Tending / Evergreen promotion, Completed receipts, primary commit pills, local-only status dot, and the `otus •` sidebar mark.
- **Warm Ochre** (`#A66321` light / `#E3A258` dark): Snooze strike warnings (2/3 and 3/3 compost nudge), 14-day Workbench stall reminders, pending Outbox badge.
- **Burnished Rust** (`#A84426` light / `#E67B5A` dark): Compost / Prune actions, orphan badges, destructive trash confirmations.
- **Indigo Slate** (`#395476` light / `#85A8D6` dark): Backlinks, outbound links, local semantic neighbors, Collections, external Weblink indicators.

### Neutrals
- **Archival Paper / Study Ink** (`#F7F5EF` light / `#121311` dark): Primary open window canvas.
- **Recessed Rail** (`#EEEBE3` light / `#0E0F0E` dark): Collapsible sidebar background.
- **Elevated Sheet** (`#FFFFFF` light / `#1B1D1A` dark): Active reading sheet, Workbench slot workspace, Outbox diff panels, toast pill.
- **Muted Ink** (`#595750` light / `#B8B6AE` dark): Secondary copy, timestamps, shortcut legends, inactive tabs (WCAG AA+ on both canvases).
- **Hairline Rule** (`9%` black in light / `9%` white in dark, `0.75pt`): Clean structural dividers without heavy card borders.

## Typography

- **Reading Voice (`Font.Design.serif` — New York):** Note titles (`28pt` medium, `-0.4pt` tracking) and rendered Markdown body (`16pt` regular, `6pt` line spacing) inside the Daily Deck and Workbench source pane, capped at `700pt` width (~65ch) for effortless comprehension.
- **Brand & Slot Numbers (`SF Pro Rounded`):** Lowercase `otus •` (`22pt` black) in the sidebar, slot indices (`1`–`5`), and metabolism totals (`40pt` semibold tabular digits).
- **Operating Chrome (`SF Pro`):** Section headers (`16.5pt` semibold), row titles (`14.5pt` medium), body (`13.5pt`), pill controls (`12.5pt` semibold), metadata/chips (`12pt`).
- **Identifiers & Keys (`SF Mono`):** Relative vault paths, keyboard shortcut badges (`W`, `T`, `S`, `C`), Outbox payload previews.

### Named Rules
- **The 12pt Legibility Floor:** No readable label, badge, or shortcut hint drops below `12pt`.
- **The No-Kicker Rule:** Headings, note titles, and Workbench slots lead directly with their title—never add uppercase micro-eyebrows above them.
- **Single-Elevation Rule:** Declare surface separation once (tonal fill + `0.75pt` hairline border, or soft shadow only on floating toasts/overlays)—never stack heavy shadows under borders.

## Layout & Surfaces

- **Shell:** `.windowStyle(.hiddenTitleBar)` with a collapsible drag-resizable sidebar (`196–272pt`, default `216pt`, toggle `⌃⌘S`) and a minimal integrated top bar (`Vault selector`, `Rescan ⌘R`, `Shortcuts ⌘/`).
- **Daily Deck:** Single centered editorial reading sheet (`maxWidth: 740pt`) showing note title, single-line provenance + surfacing reason, rendered Markdown prose, collapsible local connections (backlinks + semantic neighbors), and a docked bottom action bar (`W` Workbench, `T` Tend, `S` Snooze, `C` Compost). Inline sheets expand cleanly inside the deck without modal jarring.
- **Workbench:** Open horizontal slot strip (`1`–`5` capped slots with visual fullness indicator) above a focused two-column execution canvas (`Execution Move + Checklist + Scratchpad + Related Vault Notes` alongside collapsible `Immutable Source Note`).
- **Outbox:** Clean list of pending mutations grouped by operation with diff/payload preview, vault-mode-aware apply controls (`Apply to Disk` for Obsidian/Markdown; `Copy MCP Prompt` + `Export JSON for CLI` + `Mark Applied` for Capacities).
- **Vault Audit:** Filterable flat hairline list with capsule lens chips (`Orphans`, `Cold`, `Unread Weblinks`, `Unreviewed Daily`, `Stubs`, `Duplicates`, `Tended`, `Composted`) and an inline Deck Eligibility strip for object types.
- **Receipts:** Calm chronological record of executed Workbench moves, tended reflections, and composted clutter—no gamified streak counters or guilt charts.

## Motion & Accessibility

- Use `otusMotion(_:reduceMotion:)` everywhere so `accessibilityReduceMotion` suppresses springs/slides to instant state updates.
- One deliberate transition per moment: card advancement in Daily Deck (`0.22s` ease-out), sliding capsule tab thumb, and subtle toast pill with inline `Undo`.
- Every icon-only button pairs `.accessibilityLabel` and `.help`; destructive disk trash actions show an explicit confirmation with file count and mention macOS Trash recoverability.
