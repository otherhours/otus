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
          appState.syncPendingToCapacities()
        }
        .keyboardShortcut("s", modifiers: [.command, .shift])
        .disabled(appState.pendingGroups.isEmpty || appState.isSyncingPending)

        Divider()

        Button("Try Sample Notes") {
          appState.loadSampleVault()
        }
      }

      CommandGroup(replacing: .undoRedo) {
        Button(appState.undoTitle) {
          appState.undoLastAction()
        }
        .keyboardShortcut("z", modifiers: [.command])
        .disabled(!appState.canUndo)
      }

      CommandMenu("Navigate") {
        Button("Queue") { appState.selectedSection = .queue }
          .keyboardShortcut("1", modifiers: [.command])
        Button("Pending") { appState.selectedSection = .pending }
          .keyboardShortcut("2", modifiers: [.command])
        Button("Done") { appState.selectedSection = .done }
          .keyboardShortcut("3", modifiers: [.command])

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
