import Darwin
import Foundation

/// `Tracewell mcp`: an MCP server on stdin/stdout for AI agents (Claude Code, Cursor, Codex…).
/// It is only a relay. Every request goes to the running Tracewell app over its private socket, so
/// drawings use the same models, land in the same History and appear in the app. Tracewell is opened
/// (in the background) only when an agent actually asks for something, not when the agent starts.
enum MCPBridge {
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let bridge = Bridge()
        bridge.start()
        dispatchMain()
    }
}

private final class Bridge: @unchecked Sendable {
    private let q = DispatchQueue(label: "tracewell.mcp")
    private let outQ = DispatchQueue(label: "tracewell.mcp.out")
    private var app: LineConn?
    private var clientName = "An agent"
    private var nextID = 1
    /// App request id → the JSON-RPC id it answers and the agent's progress token.
    private var pending: [Int: (rpcID: Any, token: Any?, tool: String)] = [:]
    private static let versions = ["2024-11-05", "2025-03-26", "2025-06-18"]

    func start() {
        let t = Thread { [self] in
            while let line = readLine(strippingNewline: true) {
                guard !line.isEmpty, let d = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) else { continue }
                q.async { self.receive(obj) }
            }
            exit(0) // the agent closed stdin
        }
        t.start()
    }

    // MARK: JSON-RPC in

    private func receive(_ obj: Any) {
        if let batch = obj as? [Any] { batch.forEach(receive); return }
        guard let msg = obj as? [String: Any] else { return }
        let method = msg["method"] as? String ?? ""
        let id = msg["id"]
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            if let info = params["clientInfo"] as? [String: Any], let name = info["name"] as? String { clientName = Self.prettyName(name) }
            let asked = params["protocolVersion"] as? String ?? ""
            reply(id, [
                "protocolVersion": Self.versions.contains(asked) ? asked : Self.versions.last!,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "tracewell", "title": "Tracewell", "version": Self.version],
                "instructions": Self.instructions,
            ])
            // Say hello if Tracewell is already open; don't open it just because an agent started.
            if let fd = AgentLink.connect() { attach(fd) }
        case "notifications/initialized", "notifications/roots/list_changed": break
        case "ping": reply(id, [:])
        case "tools/list": reply(id, ["tools": Self.tools])
        case "tools/call": call(id, params)
        case "notifications/cancelled":
            if let rid = params["requestId"], let appID = pending.first(where: { Self.same($0.value.rpcID, rid) })?.key {
                app?.send(["method": "cancel", "params": ["id": appID]])
                pending[appID] = nil
            }
        default:
            if id != nil { fail(id, code: -32601, "Method not found: \(method)") }
        }
    }

    private func call(_ rpcID: Any?, _ params: [String: Any]) {
        guard let rpcID else { return }
        let name = params["name"] as? String ?? ""
        guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
            fail(rpcID, code: -32602, "Unknown tool: \(name)"); return
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        let token = (params["_meta"] as? [String: Any])?["progressToken"]
        DispatchQueue.global().async { [self] in
            let ok = ensureApp { message in self.progress(token, 0, message) }
            q.async { [self] in
                guard ok, let app else {
                    toolError(rpcID, "Tracewell isn't running and couldn't be opened. Open Tracewell, finish its setup, then try again.")
                    return
                }
                let appID = nextID; nextID += 1
                pending[appID] = (rpcID, token, name)
                app.send(["id": appID, "method": name, "params": args])
            }
        }
    }

    // MARK: The app

    private func attach(_ fd: Int32) {
        let conn = LineConn(fd: fd)
        conn.onMessage = { [weak self] m in self?.fromApp(m) }
        conn.onClose = { [weak self] in
            self?.q.async {
                guard let self else { return }
                self.app = nil
                for (_, p) in self.pending { self.toolError(p.rpcID, "Tracewell closed before it finished.") }
                self.pending.removeAll()
            }
        }
        conn.start(queue: q)
        app = conn
        conn.send(["method": "hello", "params": ["client": clientName, "pid": Int(getpid())]])
    }

    /// Connects to Tracewell, opening it in the background if it isn't running.
    private func ensureApp(_ note: (String) -> Void) -> Bool {
        if q.sync(execute: { app != nil }) { return true }
        if let fd = AgentLink.connect() { q.sync { attach(fd) }; return true }
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return false }
        note("Opening Tracewell")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var args = ["-g"]
        if let root = ProcessInfo.processInfo.environment["TRACEWELL_ROOT"] { args += ["--env", "TRACEWELL_ROOT=\(root)"] }
        p.arguments = args + [bundle.path]
        do { try p.run(); p.waitUntilExit() } catch { return false }
        for _ in 0..<120 { // up to a minute for the app to start listening
            usleep(500_000)
            if let fd = AgentLink.connect() { q.sync { attach(fd) }; return true }
        }
        return false
    }

    private func fromApp(_ m: [String: Any]) {
        guard let appID = m["id"] as? Int, let p = pending[appID] else { return }
        if let k = m["progress"] as? Double {
            progress(p.token, k, m["message"] as? String)
            return
        }
        pending[appID] = nil
        if let err = m["error"] as? String { toolError(p.rpcID, err); return }
        let r = m["result"] as? [String: Any] ?? [:]
        reply(p.rpcID, Self.toolResult(p.tool, r))
    }

    // MARK: JSON-RPC out

    private func write(_ obj: [String: Any]) {
        guard let d = AgentLink.encode(obj) else { return }
        outQ.async { FileHandle.standardOutput.write(d) }
    }
    private func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id else { return }
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }
    private func fail(_ id: Any?, code: Int, _ message: String) {
        guard let id else { return }
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }
    private func toolError(_ id: Any, _ message: String) {
        reply(id, ["content": [["type": "text", "text": message]], "isError": true])
    }
    private var lastProgress: [String: Double] = [:]
    private let progressLock = NSLock()
    /// MCP wants progress to only ever go up.
    private func progress(_ token: Any?, _ value: Double, _ message: String?) {
        guard let token else { return }
        progressLock.lock()
        let key = "\(token)"
        let v = max(value, (lastProgress[key] ?? -0.01) + 0.01)
        lastProgress[key] = v
        progressLock.unlock()
        var p: [String: Any] = ["progressToken": token, "progress": (v * 100).rounded() / 100]
        if let message { p["message"] = message }
        write(["jsonrpc": "2.0", "method": "notifications/progress", "params": p])
    }

    private static func same(_ a: Any, _ b: Any) -> Bool {
        "\(a)" == "\(b)" && (type(of: a) == type(of: b) || (a is NSNumber && b is NSNumber))
    }

    static func prettyName(_ raw: String) -> String {
        let known = ["claude-code": "Claude Code", "claude-ai": "Claude", "cursor": "Cursor", "cursor-vscode": "Cursor",
                     "codex": "Codex", "codex-mcp-client": "Codex", "windsurf": "Windsurf", "zed": "Zed", "vscode": "VS Code",
                     "Visual Studio Code": "VS Code", "goose": "Goose", "cline": "Cline"]
        if let k = known[raw] ?? known[raw.lowercased()] { return k }
        return raw.isEmpty ? "An agent" : raw
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0" }

    // MARK: Tools

    static let instructions = """
    Tracewell turns words or images into clean, editable SVG, entirely on this Mac. \
    Use draw to make an SVG from a description (it paints an image, then traces it), and trace to turn an existing \
    image file into an SVG. Both take from about 20 seconds to a few minutes, and run one at a time. Results are saved \
    to the user's Tracewell folder and History; pass save_to to also write the SVG into a project. \
    Keep prompts to the subject ("a coffee cup"); the look adds the flat, simple styling. Use history to find earlier results.
    """

    static let tools: [[String: Any]] = [
        [
            "name": "draw",
            "title": "Draw an SVG from words",
            "description": "Paints an image from a description with the local FLUX.2 [klein] model, then traces it into an editable SVG with Unlimited-SVG, all on this Mac. Optional reference images steer the subject or the style. Returns the saved SVG's path, a PNG preview and stats. Takes from about 20 s to a few minutes.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "prompt": ["type": "string", "description": "What to draw, e.g. \"a coffee cup\" or \"a fox sitting, side view\". Describe the subject; the look handles the styling."],
                    "look": ["type": "string", "enum": ["flat", "icon", "line", "sticker", "none"], "default": "flat",
                             "description": "flat: flat illustration, 3-5 colours. icon: 2-3 colours, reads at small sizes. line: black line art. sticker: rounded shapes, thick outline. none: the prompt as written, no styling."],
                    "speed": ["type": "string", "enum": ["quick", "standard", "detailed"], "default": "standard",
                              "description": "Size of the painted image: 512, 768 or 1024 px. Bigger doesn't make the SVG sharper; standard suits most graphics."],
                    "shape": ["type": "string", "enum": ["square", "landscape", "portrait"], "default": "square"],
                    "references": [
                        "type": "array", "maxItems": 4,
                        "description": "Local image files to paint from. role subject keeps that thing (a character, a product); role style borrows its look.",
                        "items": ["type": "object",
                                  "properties": ["path": ["type": "string", "description": "Absolute path, or ~/…"],
                                                 "role": ["type": "string", "enum": ["subject", "style"], "default": "subject"]],
                                  "required": ["path"]],
                    ],
                    "seed": ["type": "integer", "description": "Repeat a seed to get the same painting again."],
                    "max_tokens": ["type": "integer", "minimum": 500, "maximum": 100000, "default": 8000,
                                   "description": "Longest SVG the tracer may write. Detailed art may need 16000 or more."],
                    "save_to": ["type": "string", "description": "Also write the SVG here: a file path ending in .svg, or a folder."],
                    "include_svg": ["type": "boolean", "default": false, "description": "Also return the SVG markup in the result."],
                ],
                "required": ["prompt"],
            ],
            "annotations": ["title": "Draw an SVG from words", "readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
        ],
        [
            "name": "trace",
            "title": "Trace an image into an SVG",
            "description": "Turns an existing image file (PNG, JPEG, WebP…) into an editable SVG with the local Unlimited-SVG model. Nothing is repainted. Returns the saved SVG's path, a PNG preview and stats.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "image": ["type": "string", "description": "Path to the image: absolute, or ~/…"],
                    "kind": ["type": "string", "enum": ["diagram", "illustration", "photo"], "default": "illustration",
                             "description": "diagram: exact copy, for logos, icons, charts (temperature 0). illustration: the default (0.25). photo: freer, avoids repeating shapes (0.6)."],
                    "temperature": ["type": "number", "minimum": 0, "maximum": 1, "description": "Overrides kind."],
                    "seed": ["type": "integer"],
                    "max_tokens": ["type": "integer", "minimum": 500, "maximum": 100000, "default": 8000],
                    "save_to": ["type": "string", "description": "Also write the SVG here: a file path ending in .svg, or a folder."],
                    "include_svg": ["type": "boolean", "default": false],
                ],
                "required": ["image"],
            ],
            "annotations": ["title": "Trace an image into an SVG", "readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
        ],
        [
            "name": "history",
            "title": "Find earlier Tracewell results",
            "description": "Searches Tracewell's History by name, prompt and the parts in each drawing (\"cup\", \"headset\"). Leave query empty for the most recent. Returns titles and SVG paths.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 50, "default": 10],
                ],
            ],
            "annotations": ["title": "Find earlier Tracewell results", "readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    /// The app's result as MCP content: a short summary, the preview image, and the full record.
    static func toolResult(_ tool: String, _ r: [String: Any]) -> [String: Any] {
        var record = r
        let preview = record.removeValue(forKey: "preview_png") as? String
        let svg = record["svg"] as? String
        var content: [[String: Any]] = []
        if tool == "history" {
            let items = r["items"] as? [[String: Any]] ?? []
            let lines = items.map { "• \($0["title"] ?? "") — \($0["svg_path"] ?? "no SVG") (\($0["created"] ?? ""))" }
            content.append(["type": "text", "text": items.isEmpty ? "Nothing in History matches." : lines.joined(separator: "\n")])
        } else {
            var summary = "Saved “\(r["title"] ?? "SVG")” to \(r["path"] ?? "?")"
            if let copy = r["copied_to"] as? String { summary += " and \(copy)" }
            summary += ". \(r["paths"] ?? 0) paths, \(r["width"] ?? "?")×\(r["height"] ?? "?") viewBox, \(r["tokens"] ?? 0) tokens"
            if let s = r["seconds"] as? Double { summary += ", \(Int(s.rounded())) s" }
            summary += "."
            if let seed = r["seed"] { summary += " Seed \(seed)." }
            content.append(["type": "text", "text": summary])
            if let preview { content.append(["type": "image", "data": preview, "mimeType": "image/png"]) }
            if let svg { content.append(["type": "text", "text": svg]) }
        }
        record.removeValue(forKey: "svg")
        if let d = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8), tool != "history" {
            content.append(["type": "text", "text": s])
        }
        return ["content": content, "structuredContent": tool == "history" ? r : record]
    }
}
