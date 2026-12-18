import AppKit
import SwiftUI

// MARK: - Boot

extension Studio {
    /// Decides between first-launch setup and the splash, and starts the engine when the models are in place.
    /// Runs once per launch. SwiftUI can re-run the window's task (for example when a file is
    /// opened with the app), which must not send someone back to the splash.
    func boot() async {
        guard !Self.booted else { return }
        Self.booted = true
        backfillDescriptions()
        let config = Config.shared
        if let preview = ProcessInfo.processInfo.environment["TRACEWELL_SETUP_PREVIEW"] {
            setupPreview = preview
            screen = .setup
            return
        }
        if !(config.ready(.svg) && config.ready(.image) && config.setupFinished) {
            let found = await Task.detached { Detector.scan() }.value
            _ = Detector.adopt(found, into: config)
        }
        let needsSetup = !config.ready(.svg) || (!config.setupFinished && !config.ready(.image))
        if needsSetup {
            screen = .setup
        } else {
            config.setupFinished = true
            screen = .splash
            await startEngine()
        }
    }

    func startEngine() async {
        guard !Engine.shared.isReady else { return }
        await Engine.shared.start(Config.shared)
        if Engine.shared.isReady { takePendingOpen() }
    }

    /// Setup is done (found, chosen or downloaded): fill the wordmark, then the splash.
    func finishSetup() {
        Config.shared.setupFinished = true
        Haptic.level()
        withAnimation(Motion.glide(Motion.slow)) { screen = .splash }
        Task { await startEngine() }
    }

    /// Splash → compose (8.3: the splash turns into the workspace).
    func startSomething() {
        guard screen == .splash else { return }
        withAnimation(Motion.glide(0.7)) { screen = .compose }
    }
}

// MARK: - Shared layout: wordmark, tracer line, side labels, content, footer

struct LaunchLayout<Content: View>: View {
    /// Where the tracer line stands across the wordmark, 0...1; nil puts it at the left edge with no engraving.
    var tracer: CGFloat?
    var trim: CGFloat = 1
    var scanning = false
    var lineGrow: CGFloat = 1
    var leftLabel: String = ""
    var rightLabel: String
    var footerIcon = "lock"
    var footer: String
    /// Splash 1.5: "Connect your AI agent to Tracewell. See how", bottom right.
    var agentLine = false
    var contentShown = true
    @ViewBuilder var content: () -> Content
    @State private var contentH: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let side: CGFloat = 40
            let w = g.size.width - side * 2
            let h = w * WordmarkGeometry.unit.aspect
            // 246 of 900 in the design: the wordmark sits a little above centre.
            let designTop: CGFloat = max(46, ((g.size.height - h) * 0.389).rounded())
            // When the content is taller than the room under the wordmark (a short window, or the
            // expanded model list), everything moves up so nothing runs into the footer.
            let overflow = max(0, designTop + h + 24 + 42 + contentH - (g.size.height - 68))
            let top: CGFloat = max(16, designTop - overflow)
            let lineX = side + (tracer ?? 0) * w
            ZStack(alignment: .topLeading) {
                Wordmark(tracer: tracer, trim: trim, scanning: scanning, showAnchors: true)
                    .frame(width: w, height: h)
                    .offset(x: side, y: top)

                TracerLine(handleY: top + h * 0.45)
                    .frame(height: g.size.height)
                    .scaleEffect(y: lineGrow, anchor: UnitPoint(x: 0.5, y: (top + h * 0.5) / max(g.size.height, 1)))
                    .offset(x: lineX - 13)

                // Side labels hang off the tracer line.
                let labelY = top + h + 24
                Text(leftLabel.uppercased())
                    .font(Noir.font(11, .semibold)).tracking(1.1)
                    .foregroundStyle(Noir.text3)
                    .frame(width: 320, alignment: .trailing)
                    .offset(x: lineX - 16 - 320, y: labelY)
                    .opacity(contentShown ? 1 : 0)
                Text(rightLabel.uppercased())
                    .font(Noir.font(11, .semibold)).tracking(1.1)
                    .foregroundStyle(Noir.text1)
                    .contentTransition(.opacity)
                    .fixedSize()
                    .offset(x: lineX + 16, y: labelY)
                    .opacity(contentShown ? 1 : 0)
                    .offset(y: contentShown ? 0 : 6)

                content()
                    .frame(width: 420, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentH = $0 }
                    .offset(x: 60, y: labelY + 42)
                    .opacity(contentShown ? 1 : 0)
                    .offset(y: contentShown ? 0 : 12)

                HStack(spacing: 8) {
                    Image(systemName: footerIcon).font(.system(size: 10, weight: .semibold))
                    Text(footer).contentTransition(.opacity)
                }
                .font(Noir.font(12, .medium))
                .foregroundStyle(Noir.text3)
                .offset(x: 60, y: g.size.height - 44)
                .opacity(contentShown ? 1 : 0)

                if agentLine {
                    AgentLine()
                        .frame(width: g.size.width - 60, alignment: .trailing)
                        .offset(y: g.size.height - 44)
                        .opacity(contentShown ? 1 : 0)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .background(Noir.bg)
    }
}

struct Headline: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Noir.font(28, .medium))
            .foregroundStyle(Noir.text1)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 1.5 Splash

struct SplashScreen: View {
    @Environment(Studio.self) private var studio
    private var engine = Engine.shared
    @State private var trim: CGFloat = 0
    @State private var tracer: CGFloat = 0
    @State private var lineGrow: CGFloat = 0
    @State private var shown = false
    @State private var buttonsShown = false

    private static let tracerAt: CGFloat = 0.745

    var footer: String {
        switch engine.state {
        case .ready:
            let bytes = Pack.allCases.reduce(Int64(0)) { $0 + (Config.shared.ready($1) ? $1.weightsBytes + $1.runtimeBytes : 0) }
            let both = Config.shared.ready(.image)
            return "No account, no uploads. \(both ? "Both models are" : "The Tracer is") on this Mac and ready · \(formatGB(bytes))."
        case .starting(let s): return s == "Loading the SVG model" ? "Loading the Tracer into memory…" : "\(s)…"
        case .failed: return "The engine didn't start."
        case .stopped: return "Starting…"
        }
    }

    var body: some View {
        LaunchLayout(tracer: tracer, trim: trim, lineGrow: lineGrow,
                     leftLabel: "The image it painted", rightLabel: "The SVG you keep",
                     footerIcon: "lock", footer: footer, agentLine: true, contentShown: shown) {
            VStack(alignment: .leading, spacing: 28) {
                Headline(text: "Words or images in.\nEditable SVG out.")
                if case .failed(let msg) = engine.state {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(msg).font(Noir.mono(11)).foregroundStyle(Noir.text2).lineLimit(6).textSelection(.enabled)
                        HStack(spacing: 10) {
                            Button("Try again") { Task { await studio.startEngine() } }.buttonStyle(PillPrimary(height: 38, size: 14))
                            Button("Show log") { NSWorkspace.shared.open(AppPaths.engineLog) }.buttonStyle(PillSecondary(height: 38, size: 13))
                            Button("Set up models") { withAnimation(Motion.glide()) { studio.screen = .setup } }.buttonStyle(LinkStyle(size: 13))
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        Button { studio.startSomething() } label: {
                            HStack(spacing: 10) { Text("Start something"); KeyHint(keys: "⌘N", dark: true) }
                        }
                        .buttonStyle(PillPrimary(height: 41, size: 14))
                        .opacity(buttonsShown ? 1 : 0).offset(y: buttonsShown ? 0 : 8)

                        if !studio.history.items.isEmpty {
                            Button { studio.startSomething(); studio.historyOpen = true } label: {
                                HStack(spacing: 10) {
                                    RecentStack(items: Array(studio.history.items.prefix(3)))
                                    Text("Open recent")
                                    KeyHint(keys: "⌘Y")
                                }
                            }
                            .buttonStyle(PillSecondary(height: 44, size: 14))
                            .opacity(buttonsShown ? 1 : 0).offset(y: buttonsShown ? 0 : 8)
                            .animation(Motion.settle(0.3).delay(0.04), value: buttonsShown)
                        }
                    }
                }
            }
        }
        .task { await play() }
    }

    /// 8.3: once a day the wordmark is traced and engraved (1.6 s); after that it just appears (420 ms).
    private func play() async {
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let ceremony = Config.defaults.double(forKey: "lastSplashDay") != day && !Motion.reduce
        Config.defaults.set(day, forKey: "lastSplashDay")
        if ceremony {
            withAnimation(Motion.ink(0.9)) { trim = 1 }
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(Motion.glide(0.6)) { tracer = Self.tracerAt }
            withAnimation(Motion.settle(Motion.gentle).delay(0.1)) { lineGrow = 1 }
            try? await Task.sleep(for: .milliseconds(500))
        } else {
            trim = 1
            tracer = Self.tracerAt
            withAnimation(Motion.settle(Motion.gentle)) { lineGrow = 1 }
        }
        withAnimation(Motion.settle(Motion.gentle)) { shown = true }
        try? await Task.sleep(for: .milliseconds(80))
        withAnimation(Motion.settle(0.3)) { buttonsShown = true }
    }
}

/// Three recent results, fanned, inside the Open recent button.
struct RecentStack: View {
    let items: [HistoryItem]
    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated().reversed()), id: \.element.id) { i, it in
                Thumb(item: it, size: 22, radius: 5)
                    .rotationEffect(.degrees(Double(i) * -8))
                    .offset(x: CGFloat(i) * -7)
            }
        }
        .frame(width: 36, height: 26)
    }
}

/// A history thumbnail (the SVG when there is one).
struct Thumb: View {
    let item: HistoryItem
    var size: CGFloat
    var radius: CGFloat = Noir.radiusSM
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white)
            if let img = HistoryStore.shared.thumbnail(item) {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "scribble").foregroundStyle(Color.black.opacity(0.3))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Noir.hairline, lineWidth: 1))
    }
}

// MARK: - 1.1–1.4 Setup

struct SetupScreen: View {
    @Environment(Studio.self) private var studio
    private var config = Config.shared
    private var installer = Installer.shared

    enum Step { case find, none, download }
    @State private var step: Step = .find
    @State private var otherWays = false
    @State private var looking = false
    @State private var lookedIn: String?
    @State private var choosing: Pack?
    @State private var chooseError: [Pack: String] = [:]
    @State private var plannedTotal: Int64 = 0
    @State private var shown = false
    @State private var trim: CGFloat = 0
    @State private var fill: CGFloat?

    private var preview: String? { studio.setupPreview }

    private var neededTotal: Int64 {
        if preview != nil { return 10_450_000_000 }
        return Pack.allCases.reduce(0) { $0 + installer.needed($1, config) }
    }
    private var chosenCount: Int { Pack.allCases.filter { config.weightsReady($0) }.count }
    private var doneBytes: Int64 {
        if preview == "download" { return 6_500_000_000 }
        return Pack.allCases.reduce(0) { $0 + (installer.progress[$1]?.done ?? 0) }
    }
    private var downloadFraction: CGFloat {
        plannedTotal > 0 ? CGFloat(Double(doneBytes) / Double(plannedTotal)) : 0
    }

    var body: some View {
        LaunchLayout(tracer: step == .download ? max(0.001, downloadFraction) : fill,
                     trim: trim, scanning: looking,
                     leftLabel: step == .download ? "Downloaded \(formatGB(doneBytes))" : "",
                     rightLabel: rightLabel, footerIcon: "lock", footer: footer, contentShown: shown) {
            VStack(alignment: .leading, spacing: 28) {
                Headline(text: step == .download ? "Getting Tracewell ready." : "Words or images in.\nEditable SVG out.")
                switch step {
                case .download: downloading
                default: actions
                }
            }
        }
        .task {
            if let p = preview { step = p == "download" ? .download : p == "none" ? .none : .find; otherWays = p == "choose"; plannedTotal = 10_450_000_000 }
            withAnimation(Motion.ink(0.9)) { trim = 1 }
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(Motion.settle(Motion.gentle)) { shown = true }
        }
        .onChange(of: chosenCount) { _, n in if n == 2 { continueWithChosen() } }
    }

    private var rightLabel: String {
        switch step {
        case .download: "\(formatGB(max(0, plannedTotal - doneBytes))) to go"
        case .none: "No models found on this Mac"
        case .find:
            if otherWays, chosenCount > 0 { "\(chosenCount) of 2 models chosen" }
            else { "Two models · \(formatGB(neededTotal)) · not set up" }
        }
    }

    private var footer: String {
        switch step {
        case .download, .none: "Downloads once from Hugging Face. After that, Tracewell never goes online."
        case .find: otherWays ? "Tracewell checks each file before using it. Nothing is copied or uploaded."
                              : "Tracewell only reads model files. No account, no uploads."
        }
    }

    // MARK: Find / none / choose

    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 16) {
            systemNotes
            if step == .find && !otherWays {
                Text("Tracewell needs two models that run on this Mac. It can look for ones you already have.")
                    .font(Noir.font(14)).foregroundStyle(Noir.text2).fixedSize(horizontal: false, vertical: true)
                Button { lookInFolder() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: looking ? "ellipsis" : "folder").font(.system(size: 12, weight: .semibold))
                        Text(looking ? "Looking…" : "Allow access to look")
                        KeyHint(keys: "⌘↩", dark: true)
                    }
                }
                .buttonStyle(PillPrimary(height: 41, size: 14))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(looking)
            } else if step == .none && !otherWays {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Noir.text3).padding(.top, 2)
                    Text("No models in \(lookedIn ?? "the folders Tracewell can see") or the Hugging Face cache.")
                        .font(Noir.font(14)).foregroundStyle(Noir.text2).fixedSize(horizontal: false, vertical: true)
                }
                downloadButton(primary: true)
            } else {
                downloadButton(primary: false)
            }

            Button {
                withAnimation(Motion.settle(Motion.gentle)) { otherWays.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Other ways to get started")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(otherWays ? 180 : 0))
                }
            }
            .buttonStyle(LinkStyle(size: 13, color: otherWays ? Noir.text1 : Noir.text2))

            if otherWays { chooseBlock.transition(.opacity.combined(with: .offset(y: -6))) }
        }
    }

    /// Warns, without blocking, when this Mac is short of memory or of disk space for the download.
    @ViewBuilder private var systemNotes: some View {
        if SystemCheck.lowMemory {
            systemNote("memorychip", "This Mac has \(Int(SystemCheck.memoryGB.rounded())) GB of memory. Tracewell is made for \(Int(SystemCheck.recommendedGB)) GB or more; here it may be slow or stop partway through a drawing.")
        }
        let free = freeDiskBytes()
        if neededTotal > 0 && free < neededTotal + 2_000_000_000 {
            systemNote("internaldrive", "\(formatGB(free)) free on this Mac. The models need \(formatGB(neededTotal)), plus about 2 GB to work in.")
        }
    }

    private func systemNote(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Noir.text2).padding(.top, 2)
            Text(text).font(Noir.font(13)).foregroundStyle(Noir.text2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairline, lineWidth: 1))
    }

    private func downloadButton(primary: Bool) -> some View {
        Button { startDownload() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                Text("Download models · \(formatGB(neededTotal))")
                if primary { KeyHint(keys: "⌘↩", dark: true) }
            }
        }
        .modifier(PillChoice(primary: primary))
        .keyboardShortcut(primary ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }

    private var chooseBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: "Choose the model files")
            ForEach([Pack.image, .svg]) { p in modelRow(p) }
            Button { lookInFolder() } label: {
                HStack(spacing: 8) { Image(systemName: "folder").font(.system(size: 11)); Text("Or look in another folder…") }
            }
            .buttonStyle(LinkStyle(size: 13))
            .padding(.top, 2)
        }
    }

    private func modelRow(_ p: Pack) -> some View {
        let ok = config.weightsReady(p)
        return HStack(spacing: 10) {
            ZStack {
                Circle().strokeBorder(ok ? Color.clear : Noir.hairlineStrong, lineWidth: 1)
                    .background(Circle().fill(ok ? Noir.fillPrimary : .clear))
                if ok { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.black) }
            }
            .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.title).font(Noir.font(13, .semibold)).foregroundStyle(Noir.text1)
                    Text(p.brand).font(Noir.font(12)).foregroundStyle(Noir.text3)
                }
                Text(rowDetail(p)).font(Noir.font(11)).foregroundStyle(ok ? Noir.text2 : Noir.text3).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button(ok ? "Change" : "Choose…") { choose(p) }
                .buttonStyle(LinkStyle(size: 12, color: ok ? Noir.text3 : Noir.text1))
        }
        .padding(.horizontal, 12).frame(height: 48)
        .background(RoundedRectangle(cornerRadius: Noir.radiusSM).fill(choosing == p ? Noir.surface2 : Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusSM).strokeBorder(Noir.hairline, lineWidth: 1))
    }

    private func rowDetail(_ p: Pack) -> String {
        if choosing == p { return "Choosing…" }
        if let e = chooseError[p] { return e }
        if let u = config.weights(p), config.weightsReady(p) {
            return "\(u.lastPathComponent) · \(formatGB(p.weightsBytes)) · checked"
        }
        return "\(p.modelName) · \(p == .svg ? "reads images, writes SVG" : "paints from words")"
    }

    // MARK: Downloading (1.4)

    @ViewBuilder private var downloading: some View {
        VStack(alignment: .leading, spacing: 16) {
            let rate = preview == "download" ? 48_000_000.0 : installer.rate
            let left = max(0, plannedTotal - doneBytes)
            Text("\(formatGB(doneBytes).replacingOccurrences(of: " GB", with: "")) of \(formatGB(plannedTotal))"
                 + (rate > 0 && !installer.paused ? " · \(formatBytes(Int64(rate)))/s · \(formatDuration(Double(left) / rate)) left" : "")
                 + (installer.paused ? " · paused" : ""))
                .font(Noir.mono(12)).foregroundStyle(Noir.text2)
            ForEach([Pack.image, .svg]) { p in downloadRow(p) }
            if let e = installer.errors.values.first {
                Text(e).font(Noir.font(12)).foregroundStyle(Noir.text2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                if installer.isDownloading {
                    Button { installer.pause() } label: {
                        HStack(spacing: 8) { Image(systemName: "pause.fill").font(.system(size: 10)); Text("Pause") }
                    }
                    .buttonStyle(PillSecondary(height: 41, size: 14))
                } else {
                    Button { startDownload() } label: {
                        HStack(spacing: 8) { Image(systemName: "play.fill").font(.system(size: 10)); Text(installer.errors.isEmpty ? "Resume" : "Try again") }
                    }
                    .buttonStyle(PillPrimary(height: 41, size: 14))
                }
                Button("Cancel") {
                    installer.cancelAndDelete()
                    withAnimation(Motion.glide()) { step = .none; otherWays = false }
                }
                .buttonStyle(LinkStyle(size: 13))
            }
        }
    }

    private func downloadRow(_ p: Pack) -> some View {
        let total = preview == "download" ? (p == .image ? 6_200_000_000 : 4_300_000_000) : (installer.progress[p]?.total ?? installer.needed(p, config))
        let done = preview == "download" ? (p == .image ? total : 300_000_000) : (installer.progress[p]?.done ?? 0)
        let ready = preview == "download" ? p == .image : (config.ready(p) && installer.progress[p]?.stage != "Preparing")
        let size = p.weightsBytes + p.runtimeBytes
        return VStack(spacing: 6) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: ready ? "checkmark" : "arrow.down").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ready ? Noir.text1 : Noir.text3)
                    Text(p.title).font(Noir.font(14, .semibold)).foregroundStyle(Noir.text1)
                    Text(p.brand).font(Noir.font(13)).foregroundStyle(Noir.text3)
                }
                Spacer()
                Text(ready ? "\(formatGB(total > 0 ? total : size)) · ready"
                     : installer.progress[p]?.stage == "Installing runtime" ? "Installing runtime…"
                     : "\(formatGB(done).replacingOccurrences(of: " GB", with: "")) of \(formatGB(max(total, 1)))")
                    .font(Noir.mono(11)).foregroundStyle(Noir.text3)
            }
            ProgressLine(fraction: ready ? 1 : (total > 0 ? Double(done) / Double(total) : 0), height: 4)
        }
    }

    // MARK: Actions

    private func startDownload() {
        guard preview == nil else { withAnimation(Motion.glide()) { step = .download }; return }
        if !installer.isDownloading && plannedTotal == 0 || step != .download {
            plannedTotal = max(neededTotal, 1)
        }
        withAnimation(Motion.glide()) { step = .download }
        installer.installAll(config) { studio.finishSetup() }
    }

    /// Both weights chosen: install any missing runtime, else go straight on.
    private func continueWithChosen() {
        if Pack.allCases.allSatisfy({ config.ready($0) }) {
            withAnimation(Motion.glide(Motion.slow)) { fill = 1 }
            Task {
                try? await Task.sleep(for: .milliseconds(520))
                studio.finishSetup()
            }
        } else {
            startDownload()
        }
    }

    /// "Allow access to look" / "Or look in another folder…": the user picks a folder; Tracewell
    /// looks in it for the two model folders (and their Python environments).
    private func lookInFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.message = "Choose a folder for Tracewell to look in. It only reads model files."
        p.prompt = "Look Here"
        guard p.runModal() == .OK, let root = p.url else { return }
        looking = true
        Task {
            let found = await Task.detached { Detector.scan(in: root) }.value
            _ = Detector.adopt(found, into: config)
            looking = false
            lookedIn = root.lastPathComponent
            if Pack.allCases.allSatisfy({ config.weightsReady($0) }) {
                continueWithChosen()
            } else if chosenCount > 0 {
                withAnimation(Motion.settle(Motion.gentle)) { step = .find; otherWays = true }
            } else {
                withAnimation(Motion.settle(Motion.gentle)) { step = .none; otherWays = false }
            }
        }
    }

    private func choose(_ pack: Pack) {
        choosing = pack
        defer { choosing = nil }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = "Choose the \(pack.title) model folder (\(pack.folderName))"
        p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url else { return }
        if pack.isValidWeights(url) {
            config.setWeights(pack, url)
            chooseError[pack] = nil
            // Its Python environment is often right beside a project's models folder.
            if !config.runtimeReady(pack) {
                let found = Detector.scan(in: url.deletingLastPathComponent().deletingLastPathComponent())
                if let rt = found.runtimes[pack] { config.setRuntime(pack, rt) }
            }
        } else {
            chooseError[pack] = pack == .svg ? "Not the Tracer: needs model.safetensors and unlimited_svg_mlx.py"
                                             : "Not the Painter: needs transformer, text_encoder, vae, tokenizer"
        }
    }
}

/// Primary or secondary pill, chosen at run time.
struct PillChoice: ViewModifier {
    let primary: Bool
    func body(content: Content) -> some View {
        if primary { content.buttonStyle(PillPrimary(height: 41, size: 14)) }
        else { content.buttonStyle(PillSecondary(height: 41, size: 14)) }
    }
}

extension Detector {
    /// Looks under one folder the user picked (up to four levels) for the model folders and environments.
    static func scan(in root: URL) -> Found {
        var found = Found()
        let fm = FileManager.default
        let names = Dictionary(uniqueKeysWithValues: Pack.allCases.map { ($0.folderName, $0) })
        let envNames: [String: Pack] = [".venv-mlx": .svg, ".venv-image": .image, "svg": .svg, "image": .image]
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return found }
        let skip: Set<String> = ["node_modules", ".git", "Library", "build", "DerivedData", "Pods"]
        for case let url as URL in e {
            if e.level > 4 { e.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let name = url.lastPathComponent
            if skip.contains(name) { e.skipDescendants(); continue }
            if let p = names[name], found.weights[p] == nil, p.isValidWeights(url) { found.weights[p] = url; e.skipDescendants(); continue }
            if let p = envNames[name], found.runtimes[p] == nil, p.isValidRuntime(url) { found.runtimes[p] = url; e.skipDescendants(); continue }
            // Hugging Face cache snapshots: models--Org--Name/snapshots/<id>
            if name.hasPrefix("models--") {
                for p in Pack.allCases where name == "models--" + p.repo.replacingOccurrences(of: "/", with: "--") {
                    let snaps = url.appendingPathComponent("snapshots")
                    for id in (try? fm.contentsOfDirectory(atPath: snaps.path)) ?? [] where found.weights[p] == nil {
                        let s = snaps.appendingPathComponent(id)
                        if p.isValidWeights(s) { found.weights[p] = s }
                    }
                }
                e.skipDescendants()
            } else if name.hasPrefix("."), name != ".cache", name != "huggingface", name != "hub", !envNames.keys.contains(name) {
                e.skipDescendants()
            }
        }
        return found
    }
}
