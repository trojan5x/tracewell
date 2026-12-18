import AppKit
import SwiftUI

struct TracewellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var studio = Studio.shared
    @State private var keys = KeyState.shared

    var body: some Scene {
        Window("Tracewell", id: "main") {
            RootView()
                .background(WindowChrome())
                .environment(studio)
                .environment(keys)
                .frame(minWidth: 1100, minHeight: 760)
                .task { await studio.boot() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands { TracewellCommands(studio: studio) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        MainActor.assumeIsolated {
            AgentHub.shared.start()
            // Boot here too, not only from the window: an agent can open Tracewell in the background,
            // and the window may not be shown until the app is activated. boot() runs once.
            Task { await Studio.shared.boot() }
        }
    }
    /// Images opened with Tracewell (Open With, or dropped on the Dock icon) are added to the prompt.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let s = Studio.shared
            if [.compose, .splash].contains(s.screen) && !s.isRunning {
                s.addImages(Array(urls.prefix(Studio.maxRefs)))
            } else {
                Studio.pendingOpen = Array((Studio.pendingOpen + urls).prefix(Studio.maxRefs))
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AgentHub.shared.stop()
            Engine.shared.stop()
        }
    }
}

struct TracewellCommands: Commands {
    let studio: Studio

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { studio.openSettings() }.keyboardShortcut(",")
                .disabled(studio.screen == .setup)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Graphic") {
                if studio.screen == .splash { studio.startSomething() } else { studio.newGraphic() }
            }
            .keyboardShortcut("n")
            .disabled(studio.isRunning || studio.screen == .setup)
            Button("Add Image…") { studio.openPanel() }
                .keyboardShortcut("o")
                .disabled(studio.isRunning || studio.screen == .setup)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save SVG…") { studio.saveSVG() }.keyboardShortcut("s").disabled(!isDone)
            Button("Export PNG…") {
                if studio.openExport == .png { studio.exportPNG() } else { studio.setExport(.png) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!isDone)
            Button("Copy SVG Code") { studio.copySVG() }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(!isDone)
            Button("Reveal in Finder") { studio.reveal() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!isDone)
        }
        CommandMenu("Graphic") {
            Button(primaryTitle) { primary() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(primaryTitle.isEmpty)
            Button("Stop") { studio.stop() }.keyboardShortcut(".").disabled(!studio.isRunning)
            Divider()
            Button("New Seed") { studio.newSeed() }.keyboardShortcut("r")
                .disabled(studio.screen != .run || studio.isRunning)
            Button("Trace Again") { studio.traceAgain() }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!studio.canTraceAgain)
            Button("Fix Missing Pieces") { studio.fixGaps() }.keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!studio.canFixGaps)
            Button("Edit Prompt") { studio.editPrompt() }
                .disabled(studio.screen != .run || studio.isRunning)
            Divider()
            Button(studio.historyOpen ? "Hide History" : "Show History") { studio.toggleHistory() }.keyboardShortcut("y")
                .disabled(studio.screen == .setup || studio.screen == .settings)
            Button("Find in History") { studio.historyOpen = true; studio.historySearchFocus += 1 }.keyboardShortcut("f")
                .disabled(studio.screen == .setup || studio.screen == .settings)
        }
    }

    private var isDone: Bool { studio.screen == .run && studio.phase == .done }

    private var primaryTitle: String {
        switch studio.screen {
        case .compose: return studio.plannedRoute == .image ? "Trace to SVG" : "Generate"
        case .splash: return "Start Something"
        case .run:
            switch studio.phase {
            case .review: return "Trace to SVG"
            case .limit: return "Try Again with \(studio.nextLimit.grouped) Tokens"
            default: return ""
            }
        default: return ""
        }
    }

    private func primary() {
        switch studio.screen {
        case .compose: studio.primary()
        case .splash: studio.startSomething()
        case .run:
            if studio.phase == .review { studio.traceReviewed() } else if studio.phase == .limit { studio.retryLonger() }
        default: break
        }
    }
}

/// Gives the main window a 52 pt unified title row (empty toolbar, no separator), so macOS centres the
/// traffic lights on the same line as the History button and the title, as in the design's title bar.
struct WindowChrome: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            if w.toolbar == nil {
                let bar = NSToolbar(identifier: "tracewell.chrome")
                bar.showsBaselineSeparator = false
                bar.allowsUserCustomization = false
                w.toolbar = bar
            }
            w.toolbarStyle = .unified
            w.titlebarSeparatorStyle = .none
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
