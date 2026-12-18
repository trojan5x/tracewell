import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Everything the window shows, and the words/images → paint → trace pipeline behind it.
@Observable @MainActor
final class Studio {
    static let shared = Studio()
    /// An image opened before the engine was ready; added when compose appears.
    /// Images opened with Tracewell while it was busy or still starting; added on the next compose screen.
    static var pendingOpen: [URL] = []
    static var booted = false

    enum Screen: Equatable { case setup, splash, compose, run, settings }
    enum Phase: Equatable { case painting, review, reading, drawing, done, limit, broken }
    /// Words only: paint first. Image only: trace it as it is. Both: paint using the words and the images.
    enum Route: Equatable { case words, both, image }
    enum Preset: String, CaseIterable, Identifiable {
        case diagram, illustration, photo
        var id: String { rawValue }
        var temperature: Double { self == .diagram ? 0 : self == .illustration ? 0.25 : 0.6 }
        var title: String { rawValue.capitalized }
        var article: String { self == .illustration ? "an" : "a" }
        static func nearest(_ t: Double) -> Preset { allCases.min { abs($0.temperature - t) < abs($1.temperature - t) }! }
    }
    enum Role: String, Codable { case subject, style }
    struct RefImage: Identifiable, Equatable {
        let id = UUID()
        var data: Data
        var name: String
        var role: Role = .subject
        var size: CGSize
        var thumb: NSImage
        var fileURL: URL
    }
    struct Toast: Equatable { var icon: String; var title: String; var detail: String }
    enum Export { case svg, png }
    enum HistoryFilter: String, CaseIterable { case all, words, images, incomplete }

    // Navigation
    var screen: Screen = .splash
    /// TRACEWELL_SETUP_PREVIEW: show a setup state without scanning or downloading (for design checks).
    var setupPreview: String?
    var composeFocus = 0
    var historySearchFocus = 0
    var screenBeforeSettings: Screen = .compose
    var historyOpen = false
    var historyQuery = ""
    var historyFilter: HistoryFilter = .all

    // Inputs
    var prompt = ""
    var refs: [RefImage] = []
    var look: Look = Config.shared.defaultLook { didSet { if look != oldValue { temperature = look.temperature } } }
    var speed: Speed = .standard
    var shape: CanvasShape = .square
    var fixedSeed: Int?
    var lastSeed: Int? = Config.defaults.object(forKey: "lastSeed") as? Int { didSet { Config.defaults.set(lastSeed, forKey: "lastSeed") } }
    var autoConvert = Config.defaults.object(forKey: "autoConvert") as? Bool ?? true { didSet { Config.defaults.set(autoConvert, forKey: "autoConvert") } }
    var temperature = Config.shared.defaultLook.temperature
    var maxTokens = Config.defaults.object(forKey: "maxTokens") as? Int ?? 8000 { didSet { Config.defaults.set(maxTokens, forKey: "maxTokens") } }
    static let tokenLimit = 100_000
    static let maxRefs = 4

    // The current run
    var phase: Phase = .painting
    var route: Route = .words
    var item: HistoryItem?
    var runTitle = ""
    var imageData: Data?
    var imageSize = CGSize(width: 1, height: 1)
    var imageName = ""
    var paintStep = 0
    private var pushedShapes = 0
    var paintTotal = 4
    var paintStarted: Date?
    var stepStamps: [Date] = []
    var paintSeconds: Double?
    var readSeconds: Double?
    var drawStarted: Date?
    var runStarted: Date?
    var imageTokens = 0
    var svgText = ""
    var shapes = 0
    var tokens = 0
    var rate = 0.0
    var peakGB = 0.0
    var seconds: Double?
    var runMaxTokens = 8000
    var runSeed: Int?
    var stoppedEarly = false
    var failMessage = ""
    var savedURL: URL?
    var nextLimit = 16000
    // Missing-piece check and one-click fix (GapFix.swift)
    var gapReport: GapReport?
    var fixing = false
    var fixStep = 0
    var fixTotal = 0
    var lastFix: (before: String, count: Int)?
    var showGaps = false { didSet { if showGaps != oldValue { plate.set(["gapsOn": showGaps]) } } }

    // Result and export
    var toast: Toast?
    var banner: String?
    var openExport: Export?
    var svgKeepBackground = Config.defaults.object(forKey: "svgKeepBackground") as? Bool ?? true { didSet { Config.defaults.set(svgKeepBackground, forKey: "svgKeepBackground") } }
    var svgMinify = Config.defaults.bool(forKey: "svgMinify") { didSet { Config.defaults.set(svgMinify, forKey: "svgMinify") } }
    var svgXMLHeader = Config.defaults.bool(forKey: "svgXMLHeader") { didSet { Config.defaults.set(svgXMLHeader, forKey: "svgXMLHeader") } }
    var pngScale = Config.defaults.object(forKey: "pngScale") as? Int ?? 4 { didSet { Config.defaults.set(pngScale, forKey: "pngScale") } }
    var pngTransparent = Config.defaults.object(forKey: "pngTransparent") as? Bool ?? true { didSet { Config.defaults.set(pngTransparent, forKey: "pngTransparent") } }
    var pngInfo: (bytes: Int, w: Int, h: Int) = (0, 0, 0)
    var backgroundIndex = -1
    var viewBox = CGSize(width: 0, height: 0)
    var copied = false
    var split = 0.5

    let history = HistoryStore.shared
    let plate = PlateBridge()
    private var task: Task<Void, Never>?
    private var job: UUID?
    private var pending = ""
    private var lastPush = Date.distantPast

    init() {
        plate.onSplit = { [weak self] v in self?.split = v }
        plate.onPNG = { [weak self] b, w, h in self?.pngInfo = (b, w, h) }
        plate.onBackground = { [weak self] i, w, h in self?.backgroundIndex = i; self?.viewBox = CGSize(width: w, height: h) }
    }

    // MARK: - Derived

    var words: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// What Generate would do with the current inputs.
    var plannedRoute: Route? {
        if !words.isEmpty { return refs.isEmpty ? .words : .both }
        if refs.count == 1 { return .image }
        if refs.count > 1 { return .both }
        return nil
    }
    var isRunning: Bool { screen == .run && ([.painting, .reading, .drawing].contains(phase) || fixing) }
    var engineReady: Bool { Engine.shared.isReady }
    var painterReady: Bool { Engine.shared.imageAvailable }
    var fileName: String { (item?.slug ?? "tracewell") + ".svg" }
    var keptCount: Int { Self.splitAtLastShape(svgText).count }
    var routeSteps: [String] {
        switch plannedRoute ?? .words {
        case .words: ["Your words", "Paint", "Trace", "SVG"]
        case .both: [words.isEmpty ? "\(refs.count) images" : "Your words + \(refs.count) image\(refs.count == 1 ? "" : "s")", "Paint", "Trace", "SVG"]
        case .image: ["Your image", "Trace", "SVG"]
        }
    }
    var runRouteText: String {
        switch route {
        case .words: "Your words → Paint → Read → Draw SVG"
        case .both: "Your words + images → Paint → Read → Draw SVG"
        case .image: "Your image → Read → Draw SVG"
        }
    }

    // MARK: - Starting a run

    /// ⌘↩ on compose.
    /// While an agent's drawing runs, the engine is busy: say so instead of starting.
    private func agentHasEngine() -> Bool {
        guard AgentHub.shared.running else { return false }
        banner = "\(AgentHub.shared.workingFor ?? "An agent") is drawing with Tracewell. Yours can start when it finishes."
        return true
    }

    func primary() {
        guard let r = plannedRoute, screen == .compose else { return }
        guard !agentHasEngine() else { return }
        guard engineReady else { banner = "The models are still loading. One moment."; return }
        if r != .image && !painterReady { banner = "Painting needs the Painter model. Set it up in Settings."; return }
        if r == .image, let ref = refs.first { trace(data: ref.data, name: ref.name, title: ref.name, source: .image) }
        else { paint(route: r) }
    }

    private func begin(route r: Route, title: String) {
        task?.cancel()
        route = r
        runTitle = title
        resetRun()
        runStarted = Date()
        openExport = nil
        historyOpen = false
        withAnimation(Motion.glide(Motion.slow)) { screen = .run }
    }

    private func paint(route r: Route, seed: Int? = nil) {
        let text = words
        let refList = refs
        begin(route: r, title: text.isEmpty ? refList.map(\.name).joined(separator: " + ") : text)
        var fresh = HistoryItem(source: .text, title: runTitle, prompt: text.isEmpty ? nil : text, look: look, status: .painting)
        fresh.refs = refList.isEmpty ? nil : refList.count
        history.upsert(fresh)
        item = fresh
        if !text.isEmpty { autoName(fresh.id, words: text, fileNames: refList.map(\.name)) }
        phase = .painting
        paintStep = 0; paintTotal = 4
        paintStarted = Date(); stepStamps = [Date()]
        if let first = refList.first(where: { $0.role == .subject }) ?? refList.first {
            setImage(first.data, name: first.name, keepAsResult: false)
        }
        syncPlate()
        let id = UUID(); job = id
        let (look, speed) = (look, speed)
        let shape: String = shape.rawValue
        let seed = seed ?? fixedSeed
        let refArgs = refList.map { ["path": $0.fileURL.path, "role": $0.role.rawValue] }

        task = Task {
            do {
                for try await ev in API.paint(prompt: text, refs: refArgs, look: look, speed: speed, shape: shape, seed: seed) {
                    guard job == id else { return }
                    switch ev["type"] as? String {
                    case "status":
                        if let s = ev["seed"] as? Int { runSeed = s; lastSeed = s }
                    case "progress":
                        let step = ev["step"] as? Int ?? paintStep
                        if step > paintStep { stepStamps.append(Date()) }
                        paintStep = step
                        paintTotal = ev["total"] as? Int ?? paintTotal
                        syncPlate()
                    case "done":
                        guard let url = ev["image"] as? String, let comma = url.firstIndex(of: ","),
                              let data = Data(base64Encoded: String(url[url.index(after: comma)...])) else { continue }
                        setImage(data, name: "painted", keepAsResult: true)
                        runSeed = ev["seed"] as? Int ?? runSeed
                        paintSeconds = ev["seconds"] as? Double
                        if var it = item {
                            it.imageSeed = runSeed
                            it.paintSeconds = paintSeconds
                            it.imageWidth = Int(imageSize.width); it.imageHeight = Int(imageSize.height)
                            history.writeImage(data, ext: "png", for: &it)
                            it.status = .painted
                            history.upsert(it); item = it
                        }
                    case "error":
                        throw APIError.http(500, ev["msg"] as? String ?? "Painting failed.")
                    default: break
                    }
                }
                guard job == id else { return }
                guard imageData != nil, paintSeconds != nil else { throw APIError.http(500, "The Painter didn't return an image.") }
                if autoConvert { await traceJob(id) } else {
                    withAnimation(Motion.settle()) { phase = .review }
                    syncPlate()
                    job = nil
                }
            } catch {
                guard job == id, !Task.isCancelled else { return }
                fail(error)
            }
        }
    }

    /// Trace an image as it is (image-only route, or a history image).
    private func trace(data: Data, name: String, title: String, source: HistoryItem.Source) {
        begin(route: .image, title: title)
        setImage(data, name: name, keepAsResult: true)
        var it = HistoryItem(source: source, title: title, status: .imported)
        it.imageWidth = Int(imageSize.width); it.imageHeight = Int(imageSize.height)
        let ext = (name as NSString).pathExtension.lowercased()
        history.writeImage(data, ext: ext.isEmpty ? "png" : ext, for: &it)
        history.upsert(it)
        item = it
        let id = UUID(); job = id
        task = Task { await traceJob(id) }
    }

    /// Review screen (auto-convert off): trace the painted image.
    func traceReviewed() {
        guard screen == .run, phase == .review else { return }
        guard !agentHasEngine() else { return }
        let id = UUID(); job = id
        task = Task { await traceJob(id) }
    }

    private func traceJob(_ id: UUID, seed: Int? = nil) async {
        guard let data = imageData, var it = item else { return }
        svgText = ""; pending = ""; shapes = 0; tokens = 0; rate = 0; peakGB = 0; seconds = nil; readSeconds = nil
        pushedShapes = 0
        savedURL = nil; stoppedEarly = false; failMessage = ""; backgroundIndex = -1
        runMaxTokens = maxTokens
        withAnimation(Motion.glide(Motion.gentle)) { phase = .reading }
        let readStart = Date()
        syncPlate()
        it.status = .converting
        it.temperature = temperature
        it.maxTokens = runMaxTokens
        history.upsert(it); item = it

        do {
            for try await ev in API.convert(image: data, name: it.slug, temperature: temperature, maxTokens: runMaxTokens,
                                            seed: seed, memoryGB: Config.shared.memoryCapGB) {
                guard job == id else { return }
                switch ev["type"] as? String {
                case "status":
                    if let n = ev["image_tokens"] as? Int { imageTokens = n }
                    if ev["msg"] as? String == "Drawing" {
                        readSeconds = ev["prefill"] as? Double ?? Date().timeIntervalSince(readStart)
                        drawStarted = Date()
                        withAnimation(Motion.glide(Motion.gentle)) { phase = .drawing }
                        syncPlate()
                    }
                case "text":
                    pending += ev["delta"] as? String ?? ""
                    tokens = ev["tokens"] as? Int ?? tokens
                    rate = ev["rate"] as? Double ?? rate
                    peakGB = ev["peak_gb"] as? Double ?? peakGB
                    flush()
                case "done":
                    flush(force: true)
                    tokens = ev["tokens"] as? Int ?? tokens
                    rate = ev["rate"] as? Double ?? rate
                    peakGB = ev["peak_gb"] as? Double ?? peakGB
                    seconds = drawStarted.map { Date().timeIntervalSince($0) }
                    finish(valid: ev["valid"] as? Bool ?? false)
                    return
                case "error":
                    throw APIError.http(500, ev["msg"] as? String ?? "Tracing failed.")
                default: break
                }
            }
            guard job == id else { return }
            flush(force: true)
            finish(valid: false)
        } catch {
            guard job == id, !Task.isCancelled else { return }
            flush(force: true)
            fail(error)
        }
    }

    /// UI repaints on path events, not on every token (8.7).
    /// Streams the SVG to the plate: the whole document when a shape has closed, and otherwise just the
    /// unfinished tail (the shape being written) about 20 times a second, which the plate draws as a live stroke.
    private func flush(force: Bool = false) {
        guard !pending.isEmpty || force else { return }
        svgText += pending
        pending = ""
        let n = Self.countShapes(svgText)
        shapes = n
        let since = Date().timeIntervalSince(lastPush)
        let tail = Self.liveTail(svgText)
        if n != pushedShapes || force {
            guard force || since > 0.07 else { return }
            lastPush = Date(); pushedShapes = n
            plate.set(["svg": svgText, "animate": true, "tail": tail])
        } else if since > 0.05 {
            lastPush = Date()
            plate.set(["tail": tail])
        }
    }

    /// Whatever comes after the last complete tag: the start of the shape the model is writing now.
    nonisolated static func liveTail(_ text: String) -> String {
        guard let r = text.range(of: ">", options: .backwards) else { return "" }
        return String(text[r.upperBound...].suffix(20_000))
    }

    private func finish(valid: Bool) {
        job = nil
        guard var it = item else { return }
        it.tokens = tokens; it.rate = rate; it.peakGB = peakGB; it.seconds = seconds; it.shapes = shapes
        it.readSeconds = readSeconds
        if valid, let svg = Self.extractSVG(svgText) {
            history.writeSVG(svg, for: &it)
            it.status = .done
            savedURL = saveToOutputs(svg, name: it.slug)
            it.savedPath = savedURL?.path
            history.upsert(it); item = it
            describe(it.id, fileNames: [it.title], image: imageData, svg: svg, rename: it.prompt == nil)
            // let the pen finish its last strokes and drops before the result replaces the drawing
            let id = it.id
            Task { @MainActor in
                await plate.penSettled(limit: 8)
                guard phase == .drawing, item?.id == id else { return }
                land(.done)
                showToast("checkmark.circle", "Saved to \(Config.shared.outputFolder.lastPathComponent)/", "and added to History")
            }
        } else {
            let kept = Self.splitAtLastShape(svgText)
            history.writeSVG(svgText, for: &it)
            it.status = .incomplete
            it.shapes = kept.count
            history.upsert(it); item = it
            if tokens >= runMaxTokens {
                nextLimit = min(Self.tokenLimit, max(runMaxTokens * 2, 2000))
                land(.limit)
            } else {
                failMessage = ""
                land(.broken)
            }
        }
    }

    private func land(_ p: Phase) {
        withAnimation(Motion.glide(Motion.gentle)) { phase = p }
        syncPlate(splitFrom: p == .done ? 1 : nil)
        if p == .done { checkGaps() } else { gapReport = nil; lastFix = nil }
    }

    private func fail(_ error: Error) {
        job = nil
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if phase == .painting || (phase == .reading && svgText.isEmpty && route != .image && imageData == nil) {
            if let it = item { history.delete(it) }
            item = nil
            withAnimation(Motion.glide()) { screen = .compose }
            banner = message
            return
        }
        failMessage = message
        if var it = item {
            if !svgText.isEmpty { history.writeSVG(svgText, for: &it) }
            it.status = .incomplete
            it.note = message
            history.upsert(it); item = it
        }
        land(.broken)
    }

    /// esc / Stop. During drawing the SVG is closed after the last whole path and kept (8.4).
    func stop() {
        guard isRunning else { return }
        if fixing {   // stop a fix: keep the drawing as it was
            task?.cancel()
            withAnimation(Motion.settle(Motion.base)) { fixing = false }
            showGaps = false
            return
        }
        task?.cancel()
        job = nil
        flush(force: true)
        switch phase {
        case .painting:
            if let it = item { history.delete(it) }
            item = nil
            withAnimation(Motion.glide()) { screen = .compose }
        case .reading:
            if var it = item {
                it.status = route == .image ? .imported : .painted
                history.upsert(it); item = it
            }
            withAnimation(Motion.glide()) { screen = .compose }
        default:
            stoppedEarly = true
            seconds = drawStarted.map { Date().timeIntervalSince($0) }
            keep(stopped: true)
        }
    }

    /// "Keep N paths": save the closed partial SVG and land on Done.
    func keep(stopped: Bool = false) {
        guard var it = item else { return }
        let kept = Self.splitAtLastShape(svgText)
        guard let svg = kept.closed else { return }
        history.writeSVG(svg, for: &it)
        it.status = .done
        it.shapes = kept.count; it.tokens = tokens; it.seconds = seconds; it.peakGB = peakGB; it.rate = rate
        it.note = stopped ? "Stopped early" : "Kept \(kept.count) paths"
        savedURL = saveToOutputs(svg, name: it.slug)
        it.savedPath = savedURL?.path
        history.upsert(it); item = it
        describe(it.id, fileNames: [it.title], image: imageData, svg: svg, rename: it.prompt == nil)
        svgText = svg
        shapes = kept.count
        stoppedEarly = true
        plate.set(["svg": svg, "animate": false])
        land(.done)
        showToast("checkmark.circle", "Saved \(kept.count) paths to \(Config.shared.outputFolder.lastPathComponent)/", "and added to History")
    }

    func retryLonger() {
        guard !agentHasEngine() else { return }
        maxTokens = nextLimit
        retrace(seed: runSeed)
    }

    /// "New seed" / "Try again with a new seed".
    func newSeed() {
        guard screen == .run, !isRunning else { return }
        guard !agentHasEngine() else { return }
        let seed = Int.random(in: 1...2_000_000_000)
        if route == .image {
            // At temperature 0 a seed changes nothing, so the retry samples a little.
            if temperature == 0 { temperature = 0.25 }
            retrace(seed: seed)
        } else {
            paint(route: route, seed: seed)
        }
    }

    /// Painted routes: keep the painting and trace it again with a new seed. The new SVG is a new History item,
    /// so the earlier result stays. (At temperature 0 tracing is exact and a seed would change nothing.)
    var canTraceAgain: Bool { screen == .run && !isRunning && route != .image && imageData != nil && phase != .review }

    func traceAgain() {
        guard canTraceAgain, let data = imageData, let old = item else { return }
        guard !agentHasEngine() else { return }
        if temperature == 0 { temperature = 0.25 }
        var fresh = HistoryItem(source: old.source, title: old.title, prompt: old.prompt, look: old.look, status: .painted)
        fresh.imageSeed = old.imageSeed; fresh.paintSeconds = old.paintSeconds; fresh.refs = old.refs
        fresh.imageWidth = old.imageWidth; fresh.imageHeight = old.imageHeight
        history.writeImage(data, ext: "png", for: &fresh)
        history.upsert(fresh)
        item = fresh
        retrace(seed: Int.random(in: 1...2_000_000_000))
    }

    private func retrace(seed: Int?) {
        guard imageData != nil else { return }
        openExport = nil
        runStarted = Date()
        let id = UUID(); job = id
        plate.set(["svg": "", "animate": false, "cut": "", "marker": ""])
        task = Task { await traceJob(id, seed: seed) }
    }

    func editPrompt() {
        guard !isRunning else { return }
        openExport = nil
        withAnimation(Motion.glide()) { screen = .compose }
    }

    func newGraphic() {
        guard !isRunning else { return }
        prompt = ""
        refs = []
        openExport = nil
        historyOpen = false
        withAnimation(Motion.glide()) { screen = .compose }
    }

    // MARK: - Reference images

    /// Adds images that were opened with Tracewell while it couldn't take them yet.
    func takePendingOpen() {
        guard !Studio.pendingOpen.isEmpty, !isRunning else { return }
        let urls = Studio.pendingOpen
        Studio.pendingOpen = []
        addImages(urls)
    }

    func addImages(_ urls: [URL]) {
        for u in urls { if let d = try? Data(contentsOf: u) { addImage(data: d, name: u.lastPathComponent) } }
    }

    func addImage(data: Data, name: String) {
        guard refs.count < Self.maxRefs else { banner = "Up to \(Self.maxRefs) images."; return }
        guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data).flatMap({ NSBitmapImageRep(data: $0.tiffRepresentation ?? Data()) }),
              let image = NSImage(data: data) else {
            banner = "\(name) isn't an image Tracewell can read."
            return
        }
        let dir = AppPaths.support.appendingPathComponent("Inputs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = (name as NSString).pathExtension.isEmpty ? "png" : (name as NSString).pathExtension
        let file = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try? data.write(to: file)
        let ref = RefImage(data: data, name: name, role: refs.isEmpty ? .subject : .subject,
                           size: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh), thumb: image, fileURL: file)
        withAnimation(Motion.settle(Motion.gentle)) { refs.append(ref) }
        if screen != .compose && !isRunning { withAnimation(Motion.glide()) { screen = .compose } }
    }

    func removeRef(_ id: UUID) {
        Haptic.generic()
        withAnimation(Motion.lift) { refs.removeAll { $0.id == id } }
    }

    func toggleRole(_ id: UUID) {
        guard let i = refs.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.snap) { refs[i].role = refs[i].role == .subject ? .style : .subject }
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .jpeg, .webP, .heic, .tiff]
        p.allowsMultipleSelection = true
        p.message = "Choose up to \(Self.maxRefs - refs.count) images"
        if p.runModal() == .OK { addImages(Array(p.urls.prefix(Self.maxRefs - refs.count))) }
    }

    @discardableResult
    func pasteImage() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL],
           !urls.isEmpty {
            addImages(urls); return true
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type) {
                let png = type == .png ? data : (NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) ?? data)
                addImage(data: png, name: "Pasted image.png")
                return true
            }
        }
        return false
    }

    // MARK: - History

    func open(_ it: HistoryItem) {
        guard !isRunning else { return }
        task?.cancel(); job = nil
        resetRun()
        item = it
        route = it.source == .image ? .image : ((it.refs ?? 0) > 0 ? .both : .words)
        runTitle = it.title
        if let p = it.prompt { prompt = p }
        if let l = it.look { look = l }
        runSeed = it.imageSeed
        paintSeconds = it.paintSeconds
        readSeconds = it.readSeconds
        if let url = history.imageURL(it), let data = try? Data(contentsOf: url) { setImage(data, name: url.lastPathComponent, keepAsResult: true) }
        imageName = it.title
        svgText = history.readSVG(it) ?? ""
        shapes = Self.countShapes(svgText)
        tokens = it.tokens ?? 0; rate = it.rate ?? 0; peakGB = it.peakGB ?? 0; seconds = it.seconds
        runMaxTokens = it.maxTokens ?? maxTokens
        if let t = it.temperature { temperature = t }
        savedURL = it.savedPath.map { URL(fileURLWithPath: $0) }
        stoppedEarly = it.note == "Stopped early"
        failMessage = it.note ?? ""
        historyOpen = false
        openExport = nil
        let p: Phase
        switch it.status {
        case .done: p = .done
        case .incomplete, .converting:
            p = (it.tokens ?? 0) >= (it.maxTokens ?? .max) ? .limit : .broken
            nextLimit = min(Self.tokenLimit, max((it.maxTokens ?? 8000) * 2, 2000))
        case .painted: p = .review
        case .imported:
            // Never traced: start over from compose with it attached.
            refs = []
            if let d = imageData { addImage(data: d, name: it.title) }
            withAnimation(Motion.glide()) { screen = .compose }
            return
        case .painting, .failed:
            withAnimation(Motion.glide()) { screen = .compose }
            return
        }
        phase = p
        plate.set(["svg": p == .review ? "" : (p == .done ? (Self.extractSVG(svgText) ?? svgText) : Self.splitAtLastShape(svgText).closed ?? ""), "animate": false])
        withAnimation(Motion.glide(Motion.slow)) { screen = .run }
        syncPlate(splitFrom: p == .done ? 1 : nil)
        if p == .done { checkGaps() }
    }

    func delete(_ it: HistoryItem) {
        if item?.id == it.id { if isRunning { return }; item = nil }
        history.delete(it)
    }

    func copyCode(_ it: HistoryItem) {
        guard let svg = history.readSVG(it).flatMap({ Self.extractSVG($0) ?? Self.splitAtLastShape($0).closed }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(svg, forType: .string)
        showToast("doc.on.clipboard", "SVG code copied", "\(Self.countShapes(svg)) paths · \(formatBytes(Int64(svg.utf8.count)))")
    }

    // MARK: - Plate

    func syncPlate(splitFrom: Double? = nil) {
        var s: [String: AnyHashable] = [:]
        let imageURL = imageData.map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""
        s["image"] = imageURL
        s["noise"] = imageData == nil
        s["chipC"] = ""
        s["marker"] = ""
        s["chipL"] = ""; s["chipR"] = ""
        s["thumbLabel"] = route == .image ? "Your image" : "Painted"
        if phase != .drawing { s["tail"] = "" }
        switch phase {
        case .painting:
            s["view"] = "paint"
            // Comes into focus across the steps: blur 24 → 8, line spacing 9 → 5.
            let f = Double(paintStep) / Double(max(paintTotal, 1))
            s["blur"] = imageData == nil || route == .both ? 24 - 16 * f : 0
            s["sp"] = 9 - 4 * f
        case .review:
            s["view"] = "review"; s["blur"] = 0
            s["chipL"] = "Painted · \(Int(imageSize.width)) px PNG"
        case .reading:
            s["view"] = "read"; s["blur"] = 0; s["sp"] = 5
            s["chipC"] = "Reading the image…"
        case .drawing:
            s["view"] = "draw"; s["blur"] = 0; s["sp"] = 5
        case .done:
            s["view"] = openExport == .png ? "png" : "done"
            s["blur"] = 0
            s["chipL"] = openExport == .png ? "PNG preview\(pngTransparent ? " · transparent" : "")" :
                (route == .image ? "Your image · \(Int(imageSize.width)) px" : "Painted · \(Int(imageSize.width)) px PNG")
            s["chipR"] = openExport == .png ? "" : "Your SVG · \(shapes) paths"
            s["png"] = openExport == .png ? ["scale": pngScale, "transparent": pngTransparent] as [String: AnyHashable] : AnyHashable(NSNull())
        case .limit:
            s["view"] = "limit"; s["blur"] = 0; s["sp"] = 5
            s["svg"] = Self.splitAtLastShape(svgText).closed ?? ""
            s["animate"] = false
            s["chipL"] = "Not traced yet"
            s["marker"] = "Stopped here · token \(tokens.grouped)"
        case .broken:
            let k = Self.splitAtLastShape(svgText)
            s["view"] = "broken"; s["blur"] = 0
            s["svg"] = k.closed ?? ""
            s["animate"] = false
            s["cut"] = k.cut.map { Self.closeTags($0, wrap: false) } ?? ""
            s["chipL"] = "Kept · \(k.count) paths"
            s["marker"] = k.cut == nil ? "" : "Broke off here"
        }
        if let splitFrom { s["splitFrom"] = splitFrom }
        plate.set(s)
    }

    func setExport(_ e: Export?) {
        withAnimation(Motion.settle(Motion.base)) { openExport = openExport == e ? nil : e }
        syncPlate()
    }

    private func setImage(_ data: Data, name: String, keepAsResult: Bool) {
        imageData = data
        imageName = name
        if let rep = NSBitmapImageRep(data: data) { imageSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
    }

    private func resetRun() {
        imageData = nil
        imageSize = CGSize(width: 1, height: 1)
        svgText = ""; pending = ""; shapes = 0; tokens = 0; rate = 0; peakGB = 0
        seconds = nil; paintSeconds = nil; readSeconds = nil; savedURL = nil
        stoppedEarly = false; failMessage = ""; split = 0.5; runSeed = nil
        paintStep = 0; stepStamps = []; drawStarted = nil; backgroundIndex = -1
        toast = nil; banner = nil; copied = false
        gapReport = nil; lastFix = nil; fixing = false
        plate.set(["svg": "", "animate": false, "cut": "", "marker": "", "view": "empty"])
    }

    // MARK: - Export

    /// The SVG as it will be saved or copied, with the Save SVG options applied.
    var exportSVG: String? {
        guard phase == .done, var svg = Self.extractSVG(svgText) ?? Self.splitAtLastShape(svgText).closed else { return nil }
        if !svgKeepBackground, backgroundIndex >= 0 { svg = Self.removeShape(svg, index: backgroundIndex) }
        if svgMinify { svg = Self.minify(svg) }
        if svgXMLHeader { svg = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + svg }
        return svg
    }

    // MARK: - Naming (Apple Intelligence, on-device)

    /// Words runs: asks the on-device model for a title from the prompt, in the background, as painting starts.
    private func autoName(_ id: UUID, words: String? = nil, fileNames: [String] = []) {
        guard Namer.available else { return }
        Task { [weak self] in
            guard let name = await Namer.name(words: words, fileNames: fileNames) else { return }
            self?.applyName(name, to: id)
        }
    }

    /// After a trace, in the background: stores search keywords (drawn parts + Vision labels) for every run,
    /// and for runs without words, names the artwork from them.
    private func describe(_ id: UUID, words: String? = nil, fileNames: [String], image: Data?, svg: String, rename: Bool) {
        Task { [weak self] in
            let parts = Namer.parts(in: svg)
            let labels = image != nil ? await Namer.labels(for: image!) : []
            if let self, var it = self.history.items.first(where: { $0.id == id }) {
                it.keywords = Array(NSOrderedSet(array: parts + labels)) as? [String]
                self.history.upsert(it)
                if self.item?.id == id { self.item = it }
            }
            guard rename, Namer.available,
                  let name = await Namer.name(words: words, fileNames: fileNames, labels: labels, parts: parts) else { return }
            self?.applyName(name, to: id)
        }
    }

    /// Once per launch, in the background: gives older history items search keywords, and names
    /// image-only ones that still carry a file name as their title.
    func backfillDescriptions() {
        let todo = history.items.filter { $0.keywords == nil && $0.svgFile != nil && $0.status == .done }
        guard !todo.isEmpty else { return }
        Task { [weak self] in
            for old in todo {
                guard let self, let svg = HistoryStore.shared.readSVG(old) else { continue }
                let image = HistoryStore.shared.imageURL(old).flatMap { try? Data(contentsOf: $0) }
                self.describe(old.id, words: old.prompt, fileNames: old.prompt == nil ? [old.title] : [], image: image, svg: svg, rename: true)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// Retitles a history item, and renames its saved SVG if it still carries the old name.
    private func applyName(_ name: String, to id: UUID) {
        guard var it = history.items.first(where: { $0.id == id }), it.title != name else { return }
        let oldSlug = it.slug
        it.title = name
        if let path = it.savedPath {
            let old = URL(fileURLWithPath: path)
            let stem = old.deletingPathExtension().lastPathComponent
            if it.slug != oldSlug, stem == oldSlug || stem.hasPrefix(oldSlug + "-"), FileManager.default.fileExists(atPath: path) {
                let dir = old.deletingLastPathComponent()
                var url = dir.appendingPathComponent("\(it.slug).svg"), n = 2
                while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(it.slug)-\(n).svg"); n += 1 }
                if (try? FileManager.default.moveItem(at: old, to: url)) != nil {
                    it.savedPath = url.path
                    if item?.id == id { savedURL = url }
                }
            }
        }
        history.upsert(it)
        if item?.id == id {
            item = it
            withAnimation(Motion.glide(Motion.gentle)) { runTitle = name }
        }
    }

    func saveToOutputs(_ svg: String, name: String) -> URL? {
        let dir = Config.shared.outputFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir.appendingPathComponent("\(name).svg")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(name)-\(n).svg"); n += 1 }
        do { try svg.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }

    func saveSVG() {
        guard let svg = exportSVG else { return }
        openExport = nil
        syncPlate()
        let p = NSSavePanel()
        p.allowedContentTypes = [.svg]
        p.nameFieldStringValue = fileName
        p.directoryURL = Config.shared.outputFolder
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            try svg.write(to: url, atomically: true, encoding: .utf8)
            savedURL = url
            showToast("checkmark.circle", "Saved \(url.lastPathComponent)", formatBytes(Int64(svg.utf8.count)))
        } catch { banner = "Couldn't save the SVG: \(error.localizedDescription)" }
    }

    func exportPNG() {
        guard phase == .done else { return }
        let (scale, transparent) = (pngScale, pngTransparent)
        let p = NSSavePanel()
        p.allowedContentTypes = [.png]
        p.nameFieldStringValue = (item?.slug ?? "tracewell") + ".png"
        p.directoryURL = Config.shared.outputFolder
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            if let data = await plate.renderPNG(scale: scale, transparent: transparent), (try? data.write(to: url)) != nil {
                showToast("photo", "Exported \(url.lastPathComponent)", formatBytes(Int64(data.count)))
                openExport = nil
                syncPlate()
            } else { banner = "Couldn't render the PNG." }
        }
    }

    func copySVG() {
        guard let svg = exportSVG else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(svg, forType: .string)
        withAnimation(Motion.settle(Motion.quick)) { copied = true }
        showToast("doc.on.clipboard", "SVG code copied", "\(shapes) paths · \(formatBytes(Int64(svg.utf8.count))) · paste it anywhere")
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(.easeOut(duration: Motion.base)) { copied = false }
        }
    }

    func reveal() {
        if let url = savedURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let it = item, let url = history.svgURL(it) ?? history.imageURL(it) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private var toastToken: UUID?
    var toastHovered = false
    func showToast(_ icon: String, _ title: String, _ detail: String) {
        withAnimation(Motion.settle(Motion.base)) { toast = Toast(icon: icon, title: title, detail: detail) }
        let token = UUID(); toastToken = token
        Task {
            try? await Task.sleep(for: .seconds(3))
            while toastHovered { try? await Task.sleep(for: .milliseconds(300)) }
            if toastToken == token { withAnimation(Motion.exit(0.16)) { toast = nil } }
        }
    }

    // MARK: - SVG text helpers

    nonisolated static let shapePattern = "<(path|rect|circle|ellipse|polygon|polyline|line|text)\\b[^<>]*?(/>|>[^<]*</\\1>)"

    /// Counts whole shapes only (a path whose tag hasn't closed yet isn't drawn).
    nonisolated static func countShapes(_ s: String) -> Int {
        guard !s.isEmpty, let re = try? NSRegularExpression(pattern: shapePattern) else { return 0 }
        return re.numberOfMatches(in: s, range: NSRange(s.startIndex..., in: s))
    }

    /// Splits a (possibly unfinished) SVG after its last whole shape.
    /// `closed` is a valid SVG with every whole shape; `cut` is the unfinished rest, if any.
    nonisolated static func splitAtLastShape(_ s: String) -> (closed: String?, count: Int, cut: String?) {
        guard let start = s.range(of: "<svg"), let re = try? NSRegularExpression(pattern: shapePattern) else { return (nil, 0, nil) }
        let body = String(s[start.lowerBound...])
        let matches = re.matches(in: body, range: NSRange(body.startIndex..., in: body))
        if let full = extractSVG(body) { return (full, matches.count, nil) }
        guard let last = matches.last, let r = Range(last.range, in: body) else {
            guard let open = body.range(of: ">") else { return (nil, 0, nil) }
            return (String(body[..<open.upperBound]) + "</svg>", 0, nil)
        }
        let head = String(body[..<r.upperBound])
        let rest = String(body[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = rest.range(of: "<(path|rect|circle|ellipse|polygon|polyline|line|text)\\b", options: .regularExpression) != nil ? rest : nil
        return (closeTags(head), matches.count, cut)
    }

    nonisolated static func extractSVG(_ s: String) -> String? {
        guard let start = s.range(of: "<svg"), let end = s.range(of: "</svg>", options: .backwards), start.lowerBound < end.upperBound else { return nil }
        let svg = String(s[start.lowerBound..<end.upperBound])
        guard let data = svg.data(using: .utf8), XMLParser(data: data).parse() else { return nil }
        return svg
    }

    /// Closes any open tags. With `wrap` false, returns just the closed fragment (for the cut path).
    nonisolated static func closeTags(_ text: String, wrap: Bool = true) -> String {
        var t = text
        if !wrap {
            // Close a half-written attribute value, or drop a half-written attribute name, so it parses.
            if t.filter({ $0 == "\"" }).count % 2 == 1 { t += "\"" }
            else { t = t.replacingOccurrences(of: "\\s+[\\w:-]*=?$", with: "", options: .regularExpression) }
            if !t.hasSuffix(">") { t += "/>" }
            return t
        }
        guard let re = try? NSRegularExpression(pattern: "<(/?)([a-zA-Z][\\w:.-]*)\\b[^>]*?(/?)>") else { return t }
        var stack: [String] = []
        for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            let closing = Range(m.range(at: 1), in: t).map { !t[$0].isEmpty } ?? false
            let name = Range(m.range(at: 2), in: t).map { String(t[$0]) } ?? ""
            let selfClosing = Range(m.range(at: 3), in: t).map { !t[$0].isEmpty } ?? false
            if closing { if let i = stack.lastIndex(of: name) { stack.removeSubrange(i...) } }
            else if !selfClosing { stack.append(name) }
        }
        return t + stack.reversed().map { "</\($0)>" }.joined()
    }

    nonisolated static func removeShape(_ svg: String, index: Int) -> String {
        guard let re = try? NSRegularExpression(pattern: shapePattern) else { return svg }
        let m = re.matches(in: svg, range: NSRange(svg.startIndex..., in: svg))
        guard index < m.count, let r = Range(m[index].range, in: svg) else { return svg }
        var out = svg
        out.removeSubrange(r)
        return out
    }

    nonisolated static func minify(_ svg: String) -> String {
        var s = svg.replacingOccurrences(of: ">\\s+<", with: "><", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(\\d+\\.\\d{2})\\d+", with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The last two element lines of the code, for the drawing and interrupted screens.
    nonisolated static func codeTail(_ s: String, count: Int = 2) -> [(Int, String)] {
        guard let start = s.range(of: "<svg") else { return [] }
        let body = String(s[start.lowerBound...])
        let parts = body.components(separatedBy: "<").dropFirst().map { "<" + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let numbered = parts.enumerated().map { ($0.offset + 1, $0.element) }
        return Array(numbered.suffix(count))
    }
}

// MARK: - Missing pieces

extension Studio {
    /// One-click fix offered on Done when the check finds pieces of the source missing or drawn wrong.
    var canFixGaps: Bool {
        screen == .run && phase == .done && !fixing && imageData != nil && gapReport?.looksIncomplete == true
    }

    private var sourceImage: CGImage? {
        imageData.flatMap { NSImage(data: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    }

    /// Compares the finished SVG with the image it was traced from, off the main thread.
    func checkGaps() {
        gapReport = nil; lastFix = nil; showGaps = false
        plate.set(["gaps": [] as [Double]])
        guard phase == .done, let src = sourceImage, let svg = Self.extractSVG(svgText) else { return }
        let id = item?.id
        Task.detached(priority: .utility) { [weak self] in
            let report = GapCheck.check(source: src, svg: svg)
            await MainActor.run {
                guard let self, self.item?.id == id, self.phase == .done, let report else { return }
                self.gapReport = report
                self.plate.set(["gaps": report.looksIncomplete ? report.gaps.prefix(8).flatMap {
                    [Double($0.rect.minX), Double($0.rect.minY), Double($0.rect.width), Double($0.rect.height)] } : []])
            }
        }
    }

    /// Crops each missing area, traces it on its own, and lays the result over the SVG, clipped to the gap.
    /// A patch is kept only if the whole drawing then matches the source better.
    func fixGaps() {
        guard canFixGaps, !agentHasEngine(), let src = sourceImage, let report = gapReport,
              let start = Self.extractSVG(svgText), let it = item else { return }
        let regions = Patcher.regions(for: report, sourceSize: CGSize(width: src.width, height: src.height))
        guard !regions.isEmpty else { return }
        withAnimation(Motion.settle(Motion.base)) { fixing = true }
        fixStep = 0; fixTotal = regions.count; showGaps = true
        let temp = max(temperature, 0.15)
        task = Task { [weak self] in
            guard let self else { return }
            var merged = start, fixed = 0
            var before = report.missingFraction
            var index = start.components(separatedBy: "<g id=\"tw-fix").count
            for (i, region) in regions.enumerated() {
                self.fixStep = i + 1
                guard let crop = Patcher.cropImage(src, region) else { continue }
                var text = ""
                do {
                    for try await ev in API.convert(image: crop, name: it.slug + "-fix", temperature: temp, maxTokens: 5_000,
                                                    seed: nil, memoryGB: Config.shared.memoryCapGB) {
                        if ev["type"] as? String == "text" { text += ev["delta"] as? String ?? "" }
                        if ev["type"] as? String == "error" { throw APIError.http(500, ev["msg"] as? String ?? "") }
                    }
                } catch { if Task.isCancelled { return }; continue }
                guard !Task.isCancelled, self.item?.id == it.id, let patch = Self.extractSVG(text),
                      let next = Patcher.merge(svg: merged, patch: patch, region: region, index: index) else { continue }
                let after = await Task.detached(priority: .userInitiated) { GapCheck.check(source: src, svg: next)?.missingFraction ?? 1 }.value
                if after < before - 0.002 { merged = next; before = after; fixed += 1; index += 1 }
            }
            guard !Task.isCancelled else { return }
            self.finishFix(from: start, to: merged, fixed: fixed)
        }
    }

    private func finishFix(from old: String, to svg: String, fixed: Int) {
        withAnimation(Motion.settle(Motion.base)) { fixing = false }
        showGaps = false
        guard var it = item, phase == .done else { return }
        guard fixed > 0 else {
            showToast("questionmark.circle", "Couldn't find a better match", "Try Trace again for a fresh pass")
            return
        }
        apply(svg, to: &it)
        lastFix = (before: old, count: fixed)
        showToast("checkmark.circle", "Fixed \(fixed) area\(fixed == 1 ? "" : "s")", "Saved over \(savedURL?.lastPathComponent ?? fileName)")
        let report = lastFix
        checkGaps()
        lastFix = report
    }

    /// Puts back the SVG from before the last fix.
    func undoFix() {
        guard let last = lastFix, var it = item, !fixing else { return }
        apply(last.before, to: &it)
        checkGaps()
        showToast("arrow.uturn.backward", "Fix undone", "Saved over \(savedURL?.lastPathComponent ?? fileName)")
    }

    private func apply(_ svg: String, to it: inout HistoryItem) {
        svgText = svg
        shapes = Self.countShapes(svg)
        history.writeSVG(svg, for: &it)
        it.shapes = shapes
        if let url = savedURL { try? svg.write(to: url, atomically: true, encoding: .utf8) }
        history.upsert(it); item = it
        plate.set(["svg": svg, "animate": false])
        syncPlate()
    }
}
