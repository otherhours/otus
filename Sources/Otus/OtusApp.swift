import AppKit
import SwiftUI

@main
struct OtusApp: App {
  @State private var appState = AppState()

  var body: some Scene {
    WindowGroup {
      ContentView(state: appState)
        .frame(minWidth: 960, minHeight: 620)
    }
    .windowStyle(.hiddenTitleBar)
    .windowBackgroundDragBehavior(.enabled)
    .defaultSize(width: 1180, height: 780)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("Connect Capacities API Token…") {
          appState.showConnectSheet = true
        }
        .keyboardShortcut("k", modifiers: [.command, .shift])

        Button("Sync Space Updates") {
          appState.syncCapacitiesIndex(forceFull: false)
        }
        .keyboardShortcut("r", modifiers: [.command])
        .disabled(!appState.hasSavedToken || appState.isSyncingIndex)

        Button("Sync Pending Changes to Capacities") {
          appState.showSyncConfirmation = true
        }
        .keyboardShortcut("s", modifiers: [.command, .shift])
        .disabled(
          appState.pendingGroups.isEmpty
            || appState.isSyncingPending
            || appState.vaultSource?.kind != .capacitiesAPI
        )

        Divider()

        Button("Export Mirror…") {
          appState.showExportMirrorSheet = true
        }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(appState.notes.isEmpty)

        Button("Import Proposals JSON…") {
          appState.importProposalsJSON()
        }
        .keyboardShortcut("i", modifiers: [.command, .shift])
        .disabled(appState.notes.isEmpty)

        Divider()

        Button("Try Sample Notes") {
          appState.loadSampleVault()
        }
      }

      CommandGroup(replacing: .undoRedo) {
        Button(appState.undoTitle) {
          if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
            if let um = textView.undoManager, um.canUndo {
              um.undo()
            }
            return
          }
          appState.undoLastAction()
        }
        .keyboardShortcut("z", modifiers: [.command])
      }

      CommandMenu("Navigate") {
        Button("Queue") { appState.selectedSection = .queue }
          .keyboardShortcut("1", modifiers: [.command])
        Button("Proposals") { appState.selectedSection = .proposals }
          .keyboardShortcut("2", modifiers: [.command])
        Button("Pending") { appState.selectedSection = .pending }
          .keyboardShortcut("3", modifiers: [.command])
        Button("Done") { appState.selectedSection = .done }
          .keyboardShortcut("4", modifiers: [.command])

        Divider()

        Button(appState.queueViewMode == .overview ? "Switch to Focus Mode" : "Switch to Queue Overview") {
          appState.toggleQueueViewMode()
        }
        .keyboardShortcut("l", modifiers: [.command])
        .disabled(appState.selectedSection != .queue)

        Divider()

        Button(appState.showSidebar ? "Hide Sidebar" : "Show Sidebar") {
          appState.showSidebar.toggle()
        }
        .keyboardShortcut("s", modifiers: [.command, .control])

        Button("Reveal Local SQLite Folder") {
          appState.revealDataFolder()
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])

        Button("Keyboard Shortcuts") {
          appState.showShortcutsSheet = true
        }
        .keyboardShortcut("/", modifiers: [.command])
      }
    }
  }
}
