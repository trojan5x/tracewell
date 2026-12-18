import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The one window: setup, splash, compose, the run, settings, with the history drawer on top.
struct RootView: View {
    @Environment(Studio.self) private var studio
    @Environment(\.openWindow) private var openWindow
    @State private var dropTargeted = false
    @State private var pasteMonitor: Any?
    @State private var keyMonitor: Any?

    var body: some View {
        @Bindable var studio = studio
        ZStack(alignment: .top) {
            Noir.bg.ignoresSafeArea()

            Group {
                switch studio.screen {
                case .setup: SetupScreen()
                case .splash: SplashScreen()
                case .compose: ComposeScreen().transition(.opacity)
                case .run: RunScreen().transition(.opacity)
                case .settings:
                    SettingsPage()
                        .transition(.asymmetric(insertion: .offset(y: 16).combined(with: .opacity),
                                                removal: .offset(y: 16).combined(with: .opacity)))
                }
            }
            .padding(.top, studio.screen.hasTitleBar ? TitleBar.height : 0)

            if studio.screen.hasTitleBar { TitleBar() }

            if studio.historyOpen {
                HistoryDrawer()
                    .padding(.top, TitleBar.height + 84)
                    .transition(.move(edge: .bottom))
                    .zIndex(5)
            }

            if let t = studio.toast {
                ToastView(toast: t)
                    .padding(.top, TitleBar.height + 22)
                    .transition(.asymmetric(insertion: .offset(y: -12).combined(with: .opacity),
                                            removal: .offset(y: -8).combined(with: .opacity)))
                    .zIndex(10)
            }

            if let b = studio.banner {
                BannerView(text: b) { withAnimation(Motion.exit()) { studio.banner = nil } }
                    .padding(.top, TitleBar.height + 22)
                    .transition(.opacity.combined(with: .offset(y: -8)))
                    .zIndex(11)
            }

            // 8.6 drop target: the whole window; the border brightens and breathes.
            if dropTargeted {
                DropBorder().allowsHitTesting(false).zIndex(20)
            }
        }
        .blur(radius: AgentHub.shared.sheetShown ? 12 : 0)
        .overlay {
            if AgentHub.shared.sheetOpen { ConnectAgentOverlay() }
        }
        .background(Noir.bg)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            guard studio.screen == .compose || studio.screen == .run || studio.screen == .splash, !studio.isRunning else { return false }
            loadDrop(providers)
            return true
        }
        .onAppear { installMonitors() }
        .onDisappear { removeMonitors() }
        .animation(Motion.drawer, value: studio.historyOpen)
    }

    private func loadDrop(_ providers: [NSItemProvider]) {
        for p in providers.prefix(Studio.maxRefs) {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in studio.addImages([url]) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in studio.addImage(data: data, name: "Dropped image.png") }
                }
            }
        }
    }

    /// ⌘V with an image on the clipboard adds it; with text it pastes as usual. Esc stops or closes.
    private func installMonitors() {
        KeyState.shared.start()
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated {
                let s = Studio.shared
                let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods == .command, e.charactersIgnoringModifiers == "v", s.screen == .compose || s.screen == .splash {
                    let pb = NSPasteboard.general
                    let hasText = pb.string(forType: .string) != nil
                    let hasImage = pb.canReadObject(forClasses: [NSImage.self], options: nil) ||
                        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL])?.isEmpty == false
                    if hasImage && !hasText { return s.pasteImage() ? nil : e }
                }
                if e.keyCode == 53 { // esc
                    if AgentHub.shared.sheetOpen { AgentHub.shared.closeSheet(); return nil }
                    if s.isRunning { s.stop(); return nil }
                    if s.openExport != nil { s.setExport(nil); return nil }
                    if s.historyOpen {
                        if !s.historyQuery.isEmpty { s.historyQuery = "" } else { s.historyOpen = false }
                        return nil
                    }
                    if s.screen == .settings { s.closeSettings(); return nil }
                }
                return e
            }
        }
    }

    private func removeMonitors() {
        if let m = pasteMonitor { NSEvent.removeMonitor(m); pasteMonitor = nil }
    }
}

extension Studio.Screen {
    var hasTitleBar: Bool { self == .compose || self == .run || self == .settings }
}

extension Studio {
    func openSettings() {
        guard screen != .settings else { return }
        screenBeforeSettings = screen == .run && isRunning ? .run : screen
        historyOpen = false
        withAnimation(Motion.settle(Motion.gentle)) { screen = .settings }
    }

    func closeSettings() {
        withAnimation(Motion.settle(Motion.gentle)) { screen = screenBeforeSettings }
    }

    func toggleHistory() {
        guard screen == .compose || screen == .run || screen == .splash else { return }
        if screen == .splash { withAnimation(Motion.glide()) { screen = .compose } }
        historyOpen.toggle()
        Haptic.level()
    }
}

// MARK: - Title bar

struct TitleBar: View {
    static let height: CGFloat = 52
    @Environment(Studio.self) private var studio
    @State private var gearTurn = 0.0

    var title: String {
        switch studio.screen {
        case .settings: "Settings"
        case .run: studio.runTitle
        default: "New graphic"
        }
    }

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                Color.clear.frame(width: 70) // traffic lights
                if studio.screen == .settings {
                    Button { studio.closeSettings() } label: {
                        HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)); Text("Back") }
                    }
                    .buttonStyle(BarIconStyle())
                } else {
                    Button { studio.toggleHistory() } label: {
                        HStack(spacing: 6) { Image(systemName: "sidebar.left").font(.system(size: 11)); Text("History") }
                    }
                    .buttonStyle(BarIconStyle())
                    .help("History ⌘Y")
                }
                Spacer()
                AgentPill()
                    .padding(.trailing, 4)
                Button {
                    withAnimation(Motion.glide(Motion.gentle)) { gearTurn += studio.screen == .settings ? -60 : 60 }
                    if studio.screen == .settings { studio.closeSettings() } else { studio.openSettings() }
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 12)).rotationEffect(.degrees(gearTurn))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(studio.screen == .settings ? Noir.surface3 : .clear))
                }
                .buttonStyle(BarIconStyle())
                .help("Settings ⌘,")
            }
            .padding(.horizontal, 14)

            Text(title)
                .font(Noir.font(12.5, .semibold))
                .foregroundStyle(Noir.text1)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 560)
                .contentTransition(.opacity)
                .animation(Motion.glide(Motion.slow), value: title)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Noir.bg)
        .hairline(.bottom)
    }
}

// MARK: - Toasts and banners

struct ToastView: View {
    let toast: Studio.Toast
    @Environment(Studio.self) private var studio
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.icon).font(.system(size: 11, weight: .semibold))
            Text(toast.title).font(Noir.font(12, .semibold))
            Text(toast.detail).font(Noir.font(12)).foregroundStyle(Noir.text2)
        }
        .foregroundStyle(Noir.text1)
        .padding(.horizontal, 14).frame(height: 30)
        .background(Capsule().fill(Color(hex: 0x141416).opacity(0.96)))
        .overlay(Capsule().strokeBorder(Noir.glassEdge, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
        .onHover { studio.toastHovered = $0 }
    }
}

struct BannerView: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 12))
            Text(text).font(Noir.font(12)).lineLimit(3)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(LinkStyle())
        }
        .foregroundStyle(Noir.text1)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: 560)
        .glassPanel(radius: Noir.radiusMD)
    }
}

struct DropBorder: View {
    @State private var breathe = false
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Noir.text2.opacity(breathe ? 1 : 0.45), lineWidth: 1.5)
            .padding(6)
            .ignoresSafeArea()
            .onAppear { withAnimation(.easeInOut(duration: 1.2).repeatForever()) { breathe = true } }
    }
}
