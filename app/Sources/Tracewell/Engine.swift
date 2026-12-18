import Foundation
import Darwin

/// Runs the local Python server (server.py) that holds the SVG model and calls the image model.
@Observable
final class Engine {
    static let shared = Engine()

    enum State: Equatable {
        case stopped
        case starting(String)
        case ready
        case failed(String)
    }

    var state: State = .stopped
    var imageAvailable = false
    private(set) var port = 0
    private var process: Process?
    private var startTask: Task<Void, Never>?

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var isReady: Bool { state == .ready }

    /// Starts the server and waits until the SVG model has loaded.
    @MainActor
    func start(_ config: Config) async {
        if state == .ready, process?.isRunning == true { return }
        stop()
        guard config.ready(.svg), let runtime = config.svgRuntime, let weights = config.svgWeights else {
            state = .failed("The SVG model isn't set up.")
            return
        }
        guard let script = Bundle.main.url(forResource: "server", withExtension: "py") else {
            state = .failed("server.py is missing from the app bundle.")
            return
        }
        state = .starting("Starting the engine")
        port = Self.freePort()
        imageAvailable = config.ready(.image)

        try? FileManager.default.createDirectory(at: AppPaths.logs, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: AppPaths.engineLog.path, contents: nil)
        let log = try? FileHandle(forWritingTo: AppPaths.engineLog)

        let p = Process()
        p.executableURL = runtime.appendingPathComponent("bin/python")
        p.arguments = ["-u", script.path]
        var env = ProcessInfo.processInfo.environment
        env["TRACEWELL_PORT"] = String(port)
        env["TRACEWELL_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        env["TRACEWELL_SVG_MODEL"] = weights.path
        env["TRACEWELL_OUTPUTS"] = config.outputFolder.path
        if imageAvailable, let iw = config.imageWeights, let ir = config.imageRuntime {
            env["TRACEWELL_IMAGE_MODEL"] = iw.path
            env["TRACEWELL_IMAGE_CLI"] = ir.appendingPathComponent("bin/mflux-generate-flux2").path
        } else {
            env["TRACEWELL_IMAGE_MODEL"] = "/nonexistent"
        }
        p.environment = env
        p.currentDirectoryURL = script.deletingLastPathComponent()
        p.standardOutput = log
        p.standardError = log
        do {
            try p.run()
        } catch {
            state = .failed("Couldn't start Python: \(error.localizedDescription)")
            return
        }
        process = p
        state = .starting("Loading the SVG model")

        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline {
            if !p.isRunning {
                state = .failed(Self.logTail())
                return
            }
            if await health() != nil {
                state = .ready
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        state = .failed("The engine took too long to start.\n" + Self.logTail())
    }

    @MainActor
    func stop() {
        if let p = process, p.isRunning {
            p.terminate()
            p.waitUntilExit()
        }
        process = nil
        state = .stopped
    }

    @MainActor
    func restart(_ config: Config) async {
        stop()
        await start(config)
    }

    struct Health: Decodable {
        struct Model: Decodable { let name: String; let bytes: Int64; let ready: Bool }
        let ready: Bool
        let busy: Bool
        let models: [String: Model]
        let max_tokens: Int?
        let image_tokens: Int?
    }

    func health() async -> Health? {
        guard port > 0 else { return nil }
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONDecoder().decode(Health.self, from: data)
    }

    static func logTail(_ n: Int = 6) -> String {
        let text = (try? String(contentsOf: AppPaths.engineLog, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").suffix(n)
        return lines.isEmpty ? "The engine stopped without an error message." : lines.joined(separator: "\n")
    }

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        return port > 0 ? port : 8765
    }
}

// MARK: - Streaming API

enum APIError: LocalizedError {
    case http(Int, String)
    var errorDescription: String? {
        if case .http(let code, let msg) = self {
            switch code {
            case 409: return "Tracewell is already working on an image."
            case 503: return "The image model isn't set up."
            default: return msg.isEmpty ? "The engine returned an error (\(code))." : msg
            }
        }
        return nil
    }
}

enum API {
    typealias Event = [String: Any]

    /// Words and/or reference images (local paths with a "subject" or "style" role) → PNG.
    static func paint(prompt: String, refs: [[String: String]], look: Look, speed: Speed, shape: String, seed: Int?) -> AsyncThrowingStream<Event, Error> {
        var req = URLRequest(url: Engine.shared.baseURL.appendingPathComponent("image"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["prompt": prompt, "style": look.rawValue, "quality": speed.rawValue,
                                   "shape": shape, "save": false, "refs": refs]
        if let seed { body["seed"] = seed }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return events(req)
    }

    static func convert(image: Data, name: String, temperature: Double, maxTokens: Int, seed: Int?, memoryGB: Int) -> AsyncThrowingStream<Event, Error> {
        var c = URLComponents(url: Engine.shared.baseURL.appendingPathComponent("convert"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "temperature", value: String(temperature)),
            .init(name: "max_tokens", value: String(maxTokens)),
            .init(name: "name", value: name),
            .init(name: "mem_gb", value: String(memoryGB)),
            .init(name: "save", value: "0"),
        ] + (seed.map { [.init(name: "seed", value: String($0))] } ?? [])
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.httpBody = image
        return events(req)
    }

    static func events(_ request: URLRequest) -> AsyncThrowingStream<Event, Error> {
        var request = request
        request.timeoutInterval = 900
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if code != 200 {
                        var body = ""
                        for try await line in bytes.lines { body += line }
                        let msg = body.range(of: "Message: (.*?)\\.?<", options: .regularExpression)
                            .map { String(body[$0]).replacingOccurrences(of: "Message: ", with: "").trimmingCharacters(in: CharacterSet(charactersIn: ".<")) } ?? ""
                        throw APIError.http(code, msg)
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: "),
                              let data = line.dropFirst(6).data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? Event else { continue }
                        cont.yield(obj)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
