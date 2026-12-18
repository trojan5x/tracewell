import AppKit
import Foundation

/// Agents connected through `Tracewell mcp`, and the drawings they ask for. Agent runs happen in the
/// background with the same engine, naming and History as your own; they never take over the window,
/// and they wait their turn (the engine draws one image at a time).
@MainActor @Observable
final class AgentHub {
    static let shared = AgentHub()

    struct Client: Identifiable { let id: UUID; var name: String; let conn: LineConn }
    struct AgentError: LocalizedError { let message: String; var errorDescription: String? { message } }

    private(set) var clients: [Client] = []
    /// "Claude Code" while one of its drawings runs.
    private(set) var workingFor: String?
    private(set) var workingTitle = ""
    /// Bumps when an agent connects, so the status dot can pulse once.
    private(set) var connectPulse = 0
    private(set) var listening = false
    var sheetOpen = false
    var sheetShown = false

    @ObservationIgnored private var server: AgentSocketServer?
    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    private var busy = false
    var running: Bool { busy }

    var connectedNames: [String] { Array(NSOrderedSet(array: clients.map(\.name))) as? [String] ?? [] }

    func start() {
        guard server == nil else { return }
        let s = AgentSocketServer()
        // Runs on the socket queue before the connection starts reading, so no message can arrive
        // before its handlers exist. main.async keeps add, messages and close in order.
        s.onConnect = { conn in
            let cid = UUID()
            conn.onMessage = { m in DispatchQueue.main.async { MainActor.assumeIsolated { AgentHub.shared.receive(m, from: cid) } } }
            conn.onClose = { DispatchQueue.main.async { MainActor.assumeIsolated { AgentHub.shared.remove(cid) } } }
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentHub.shared.add(conn, id: cid) } }
        }
        listening = s.start(path: AgentLink.socketPath)
        server = s
    }

    func stop() { server?.stop(); server = nil }

    // MARK: Connections

    private func add(_ conn: LineConn, id: UUID) {
        clients.append(Client(id: id, name: "An agent", conn: conn))
    }

    private func remove(_ cid: UUID) {
        clients.removeAll { $0.id == cid }
        for (key, task) in jobs where key.hasPrefix(cid.uuidString) { task.cancel(); jobs[key] = nil }
    }

    private func receive(_ m: [String: Any], from cid: UUID) {
        guard let i = clients.firstIndex(where: { $0.id == cid }) else { return }
        let conn = clients[i].conn
        let method = m["method"] as? String ?? ""
        let params = m["params"] as? [String: Any] ?? [:]
        if method == "hello" {
            clients[i].name = params["client"] as? String ?? "An agent"
            connectPulse += 1
            return
        }
        if method == "cancel", let id = params["id"] as? Int {
            jobs["\(cid.uuidString)-\(id)"]?.cancel()
            return
        }
        guard let id = m["id"] as? Int else { return }
        let who = clients[i].name
        let key = "\(cid.uuidString)-\(id)"
        jobs[key] = Task { @MainActor in
            defer { AgentHub.shared.jobs[key] = nil }
            let report: (Double, String) -> Void = { k, msg in conn.send(["id": id, "progress": k, "message": msg]) }
            do {
                let result: [String: Any]
                switch method {
                case "draw": result = try await draw(params, by: who, report: report)
                case "trace": result = try await trace(params, by: who, report: report)
                case "history": result = search(params)
                default: throw AgentError(message: "Tracewell doesn't know “\(method)”.")
                }
                conn.send(["id": id, "result": result])
            } catch is CancellationError {
                conn.send(["id": id, "error": "Stopped."])
            } catch {
                conn.send(["id": id, "error": (error as? LocalizedError)?.errorDescription ?? error.localizedDescription])
            }
        }
    }

    // MARK: Turns

    /// Waits for the engine and for any drawing already running (yours or another agent's).
    private func takeTurn(_ who: String, title: String, report: (Double, String) -> Void) async throws {
        let config = Config.shared
        guard config.ready(.svg) else {
            throw AgentError(message: "Tracewell isn't set up yet. Open Tracewell and finish setting up its models, then try again.")
        }
        var waited = 0.0
        if !Engine.shared.isReady { report(0, "Loading Tracewell's models") }
        while !Engine.shared.isReady {
            if case .failed = Engine.shared.state {
                throw AgentError(message: "Tracewell's engine didn't start. Open Tracewell to see what went wrong.")
            }
            if waited > 300 { throw AgentError(message: "Tracewell's models took too long to load.") }
            try await Task.sleep(for: .milliseconds(500)); waited += 0.5
        }
        var told = false
        while busy || Studio.shared.isRunning {
            if !told { report(0, "Waiting for the drawing in progress to finish"); told = true }
            try await Task.sleep(for: .milliseconds(500))
        }
        busy = true
        workingFor = who
        workingTitle = title
    }

    private func endTurn() {
        busy = false
        workingFor = nil
        workingTitle = ""
    }

    // MARK: draw

    private func draw(_ p: [String: Any], by who: String, report: @escaping (Double, String) -> Void) async throws -> [String: Any] {
        let prompt = (p["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw AgentError(message: "draw needs a prompt: what to draw.") }
        let look = (p["look"] as? String).flatMap(Look.init(rawValue:)) ?? Config.shared.defaultLook
        let speed = (p["speed"] as? String).flatMap(Speed.init(rawValue:)) ?? .standard
        let shape = (p["shape"] as? String).flatMap(CanvasShape.init(rawValue:)) ?? .square
        let maxTokens = Self.tokens(p)
        var refs: [[String: String]] = []
        for r in (p["references"] as? [Any] ?? []).prefix(Studio.maxRefs) {
            let path = (r as? String) ?? ((r as? [String: Any])?["path"] as? String) ?? ""
            let role = ((r as? [String: Any])?["role"] as? String) == "style" ? "style" : "subject"
            let url = try Self.image(at: path)
            refs.append(["path": url.path, "role": role])
        }
        guard Config.shared.ready(.image) else {
            throw AgentError(message: "Painting needs Tracewell's Painter model, which isn't set up. Set it up in Tracewell's Settings, or use trace with an image file.")
        }

        try await takeTurn(who, title: prompt, report: report)
        defer { endTurn() }
        guard Engine.shared.imageAvailable else {
            throw AgentError(message: "The Painter model didn't load. Open Tracewell's Settings to check it.")
        }

        let history = HistoryStore.shared
        var it = HistoryItem(source: .text, title: prompt, prompt: prompt, look: look, status: .painting)
        it.refs = refs.isEmpty ? nil : refs.count
        it.agent = who
        history.upsert(it)
        let names = refs.map { URL(fileURLWithPath: $0["path"]!).lastPathComponent }
        let naming = Task { Namer.available ? await Namer.name(words: prompt, fileNames: names) : nil }

        var png: Data?
        var seed: Int?
        var paintSeconds: Double?
        report(0, "Painting")
        do {
            for try await ev in API.paint(prompt: prompt, refs: refs, look: look, speed: speed, shape: shape.rawValue, seed: p["seed"] as? Int) {
                switch ev["type"] as? String {
                case "status": seed = ev["seed"] as? Int ?? seed
                case "progress":
                    let step = ev["step"] as? Int ?? 0, total = ev["total"] as? Int ?? 4
                    report(Double(step), "Painting \(step) of \(total)")
                case "done":
                    if let url = ev["image"] as? String, let comma = url.firstIndex(of: ",") {
                        png = Data(base64Encoded: String(url[url.index(after: comma)...]))
                    }
                    seed = ev["seed"] as? Int ?? seed
                    paintSeconds = ev["seconds"] as? Double
                case "error": throw APIError.http(500, ev["msg"] as? String ?? "Painting failed.")
                default: break
                }
            }
        } catch {
            history.delete(it)
            throw error
        }
        guard let png else { history.delete(it); throw AgentError(message: "The Painter didn't return an image.") }
        it.imageSeed = seed
        it.paintSeconds = paintSeconds
        let size = Self.pixelSize(png)
        it.imageWidth = size.0; it.imageHeight = size.1
        history.writeImage(png, ext: "png", for: &it)
        it.status = .painted
        history.upsert(it)

        var result = try await traceAndSave(png, item: &it, temperature: look.temperature, maxTokens: maxTokens,
                                            seed: nil, params: p, report: report, base: 5) { _ in
            await Self.within(seconds: 8) { await naming.value } ?? nil
        }
        result["seed"] = seed
        result["painted_image"] = history.imageURL(it)?.path
        toast(who, drew: it.title)
        return result
    }

    // MARK: trace

    private func trace(_ p: [String: Any], by who: String, report: @escaping (Double, String) -> Void) async throws -> [String: Any] {
        let url = try Self.image(at: p["image"] as? String ?? "")
        let data = try Data(contentsOf: url)
        let preset = (p["kind"] as? String).flatMap(Studio.Preset.init(rawValue:)) ?? .illustration
        let temperature = min(1, max(0, (p["temperature"] as? Double) ?? preset.temperature))
        let maxTokens = Self.tokens(p)

        try await takeTurn(who, title: url.lastPathComponent, report: report)
        defer { endTurn() }

        let history = HistoryStore.shared
        var it = HistoryItem(source: .image, title: url.lastPathComponent, status: .imported)
        it.agent = who
        let size = Self.pixelSize(data)
        it.imageWidth = size.0; it.imageHeight = size.1
        let ext = url.pathExtension.lowercased()
        history.writeImage(data, ext: ext.isEmpty ? "png" : ext, for: &it)
        history.upsert(it)
        let file = url.lastPathComponent
        let result = try await traceAndSave(data, item: &it, temperature: temperature, maxTokens: maxTokens,
                                            seed: p["seed"] as? Int, params: p, report: report, base: 0) { svg in
            let parts = Namer.parts(in: svg)
            let labels = await Namer.labels(for: data)
            guard Namer.available else { return nil }
            return await Self.within(seconds: 8) { await Namer.name(words: nil, fileNames: [file], labels: labels, parts: parts) } ?? nil
        }
        toast(who, drew: it.title)
        return result
    }

    /// Reads the image, writes the SVG, names it, saves it, and builds the agent's result.
    private func traceAndSave(_ image: Data, item it: inout HistoryItem, temperature: Double, maxTokens: Int, seed: Int?,
                              params p: [String: Any], report: @escaping (Double, String) -> Void, base: Double,
                              name: (String) async -> String?) async throws -> [String: Any] {
        let history = HistoryStore.shared
        it.status = .converting
        it.temperature = temperature
        it.maxTokens = maxTokens
        history.upsert(it)
        report(base, "Reading the image")

        var text = "", tokens = 0, rate = 0.0, peak = 0.0, valid = false
        var drawStart: Date?, readSeconds: Double?
        var lastReport = Date.distantPast
        do {
            for try await ev in API.convert(image: image, name: it.slug, temperature: temperature, maxTokens: maxTokens,
                                            seed: seed, memoryGB: Config.shared.memoryCapGB) {
                switch ev["type"] as? String {
                case "status":
                    if ev["msg"] as? String == "Drawing" {
                        readSeconds = ev["prefill"] as? Double
                        drawStart = Date()
                        report(base + 1, "Drawing")
                    }
                case "text":
                    text += ev["delta"] as? String ?? ""
                    tokens = ev["tokens"] as? Int ?? tokens
                    if Date().timeIntervalSince(lastReport) > 1.5 {
                        lastReport = Date()
                        report(base + 1 + Double(tokens) / 1000, "Drawing · \(Studio.countShapes(text)) paths")
                    }
                case "done":
                    tokens = ev["tokens"] as? Int ?? tokens
                    rate = ev["rate"] as? Double ?? rate
                    peak = ev["peak_gb"] as? Double ?? peak
                    valid = ev["valid"] as? Bool ?? false
                case "error": throw APIError.http(500, ev["msg"] as? String ?? "Tracing failed.")
                default: break
                }
            }
        } catch {
            if !text.isEmpty { history.writeSVG(text, for: &it) }
            it.status = .incomplete
            it.note = Task.isCancelled ? "Stopped" : (error as? LocalizedError)?.errorDescription
            history.upsert(it)
            throw error
        }
        let seconds = drawStart.map { Date().timeIntervalSince($0) }
        it.tokens = tokens; it.rate = rate; it.peakGB = peak; it.seconds = seconds; it.readSeconds = readSeconds

        guard valid, let svg = Studio.extractSVG(text) else {
            history.writeSVG(text, for: &it)
            it.status = .incomplete
            it.shapes = Studio.splitAtLastShape(text).count
            history.upsert(it)
            if tokens >= maxTokens {
                throw AgentError(message: "The SVG ran past max_tokens (\(maxTokens)) before it was finished. The draft is in Tracewell's History. Try again with max_tokens \(min(Studio.tokenLimit, maxTokens * 2)).")
            }
            throw AgentError(message: "The tracer stopped before the SVG was complete. Try again; a different seed often helps.")
        }

        report(base + 2 + Double(tokens) / 1000, "Naming and saving")
        if let n = await name(svg), !n.isEmpty { it.title = n }
        it.shapes = Studio.countShapes(svg)
        it.keywords = Array(NSOrderedSet(array: Namer.parts(in: svg))) as? [String]
        history.writeSVG(svg, for: &it)
        it.status = .done
        let saved = Studio.shared.saveToOutputs(svg, name: it.slug)
        it.savedPath = saved?.path
        history.upsert(it)
        // Vision labels for search, in the background (the name above already used them for image runs).
        if let id = Optional(it.id), it.source == .text {
            Task { @MainActor in
                let labels = await Namer.labels(for: image)
                guard var cur = HistoryStore.shared.items.first(where: { $0.id == id }) else { return }
                cur.keywords = Array(NSOrderedSet(array: (cur.keywords ?? []) + labels)) as? [String]
                HistoryStore.shared.upsert(cur)
            }
        }

        var r: [String: Any] = [
            "title": it.title,
            "path": saved?.path ?? history.svgURL(it)?.path ?? "",
            "history_id": it.id.uuidString,
            "paths": it.shapes ?? 0,
            "tokens": tokens,
            "seconds": (seconds ?? 0).rounded(),
        ]
        let box = Self.viewBox(svg)
        r["width"] = box.0; r["height"] = box.1
        if let dest = (p["save_to"] as? String), !dest.isEmpty {
            r["copied_to"] = try Self.copy(svg, to: dest, name: it.slug)
        }
        if p["include_svg"] as? Bool == true { r["svg"] = svg }
        if let preview = Self.preview(svg) { r["preview_png"] = preview.base64EncodedString() }
        return r
    }

    private func toast(_ who: String, drew title: String) {
        Studio.shared.showToast("sparkles", "\(who) drew “\(title)”", "Saved to \(Config.shared.outputFolder.lastPathComponent)/ and added to History")
    }

    // MARK: history

    private func search(_ p: [String: Any]) -> [String: Any] {
        let q = (p["query"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let limit = min(50, max(1, p["limit"] as? Int ?? 10))
        let fmt = ISO8601DateFormatter()
        let hits = HistoryStore.shared.items.filter { it in
            guard it.status == .done else { return false }
            guard !q.isEmpty else { return true }
            let hay = ([it.title, it.prompt ?? "", it.slug] + (it.keywords ?? [])).joined(separator: " ").lowercased()
            return q.split(separator: " ").allSatisfy { hay.contains($0) }
        }.prefix(limit)
        return ["items": hits.map { it -> [String: Any] in
            var d: [String: Any] = ["title": it.title, "created": fmt.string(from: it.created), "id": it.id.uuidString,
                                    "svg_path": it.savedPath ?? HistoryStore.shared.svgURL(it)?.path ?? ""]
            if let pr = it.prompt { d["prompt"] = pr }
            if let a = it.agent { d["made_by"] = a }
            if let s = it.shapes { d["paths"] = s }
            return d
        }]
    }

    // MARK: Helpers

    private static func tokens(_ p: [String: Any]) -> Int {
        min(Studio.tokenLimit, max(500, p["max_tokens"] as? Int ?? Config.defaults.object(forKey: "maxTokens") as? Int ?? 8000))
    }

    static func image(at raw: String) throws -> URL {
        let path = (raw.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard !path.isEmpty else { throw AgentError(message: "No image path was given.") }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw AgentError(message: "Tracewell can't read \(raw). Give an absolute path to an image file on this Mac.")
        }
        guard NSImage(contentsOf: url) != nil else { throw AgentError(message: "\(url.lastPathComponent) isn't an image Tracewell can read.") }
        return url
    }

    private static func pixelSize(_ data: Data) -> (Int, Int) {
        guard let rep = NSBitmapImageRep(data: data) else { return (0, 0) }
        return (rep.pixelsWide, rep.pixelsHigh)
    }

    private static func viewBox(_ svg: String) -> (Int, Int) {
        if let r = svg.range(of: #"viewBox="([-\d.\s,]+)""#, options: .regularExpression) {
            let nums = svg[r].replacingOccurrences(of: "viewBox=", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if nums.count == 4 { return (Int(nums[2]), Int(nums[3])) }
        }
        return (0, 0)
    }

    /// A 512 px PNG of the result, so the agent can see what it got.
    private static func preview(_ svg: String) -> Data? {
        guard let img = NSImage(data: Data(svg.utf8)), img.size.width > 0, img.size.height > 0 else { return nil }
        let side = 512.0
        let scale = side / max(img.size.width, img.size.height)
        let w = Int((img.size.width * scale).rounded()), h = Int((img.size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func copy(_ svg: String, to raw: String, name: String) throws -> String {
        let path = (raw as NSString).expandingTildeInPath
        var url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        if raw.hasSuffix("/") || (FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue) {
            url = url.appendingPathComponent("\(name).svg")
        } else if url.pathExtension.lowercased() != "svg" {
            url = url.appendingPathExtension("svg")
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try svg.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw AgentError(message: "The SVG is saved in Tracewell, but it couldn't be written to \(raw): \(error.localizedDescription)")
        }
        return url.path
    }

    private static func within<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        await withTaskGroup(of: T?.self) { g in
            g.addTask { await work() }
            g.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
    }
}
