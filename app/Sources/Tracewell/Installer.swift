import Foundation

/// Downloads model weights from Hugging Face and installs the Python runtimes with uv.
@Observable
final class Installer {
    static let shared = Installer()

    struct Progress: Equatable {
        var stage: String
        var detail: String
        var fraction: Double?
        /// Bytes of this pack that are in place (runtime counts as its estimated size once installed).
        var done: Int64 = 0
        var total: Int64 = 0
    }

    var progress: [Pack: Progress] = [:]
    var errors: [Pack: String] = [:]
    /// Download speed of the weights, bytes per second.
    var rate: Double = 0
    var paused = false
    private var tasks: [Pack: Task<Void, Never>] = [:]
    private var runtimesInstalled: Set<Pack> = []
    private var allTask: Task<Void, Never>?

    func isRunning(_ p: Pack) -> Bool { tasks[p] != nil || (allTask != nil && progress[p] != nil) }
    var isDownloading: Bool { allTask != nil }

    /// Bytes this pack still needs on this Mac.
    @MainActor
    func needed(_ p: Pack, _ config: Config) -> Int64 {
        (config.weightsReady(p) ? 0 : p.weightsBytes) + (config.runtimeReady(p) ? 0 : p.runtimeBytes)
    }

    /// Installs whatever this pack is missing: runtime first (quick), then weights.
    @MainActor
    func install(_ pack: Pack, config: Config) {
        guard tasks[pack] == nil, allTask == nil else { return }
        tasks[pack] = Task { @MainActor in
            do { try await installPack(pack, config: config) } catch { record(pack, error) }
            tasks[pack] = nil
        }
    }

    /// First launch: the Painter first, then the Tracer (1.4). `onDone` runs when both are ready.
    @MainActor
    func installAll(_ config: Config, onDone: @escaping @MainActor () -> Void) {
        guard allTask == nil else { return }
        paused = false
        allTask = Task { @MainActor in
            for p in [Pack.image, .svg] where !config.ready(p) {
                do { try await installPack(p, config: config) } catch { record(p, error); break }
            }
            allTask = nil
            if Pack.allCases.allSatisfy({ config.ready($0) }) { onDone() }
        }
    }

    /// Pause keeps the partial files; the next start skips what's complete.
    @MainActor
    func pause() {
        paused = true
        allTask?.cancel()
        for t in tasks.values { t.cancel() }
    }

    /// Cancel deletes what was partly downloaded into Tracewell's own folders.
    @MainActor
    func cancelAndDelete() {
        pause()
        paused = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            for p in Pack.allCases {
                if !p.isValidWeights(p.defaultWeightsURL) { try? FileManager.default.removeItem(at: p.defaultWeightsURL) }
                if !p.isValidRuntime(p.defaultRuntimeURL) { try? FileManager.default.removeItem(at: p.defaultRuntimeURL) }
                progress[p] = nil
            }
        }
    }

    @MainActor
    func cancel(_ pack: Pack) {
        tasks[pack]?.cancel()
    }

    @MainActor
    private func record(_ pack: Pack, _ error: Error) {
        if !paused { progress[pack] = nil }
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        errors[pack] = error.localizedDescription
    }

    @MainActor
    private func installPack(_ pack: Pack, config: Config) async throws {
        errors[pack] = nil
        let needsRuntime = !config.runtimeReady(pack)
        // A runtime installed earlier in this same setup (before a pause) still counts toward the total,
        // because the total on screen was worked out when the setup started.
        let ownRuntime = !needsRuntime && runtimesInstalled.contains(pack)
        let runtimeShare: Int64 = needsRuntime || ownRuntime ? pack.runtimeBytes : 0
        let total = (config.weightsReady(pack) ? 0 : pack.weightsBytes) + runtimeShare
        progress[pack] = Progress(stage: "Preparing", detail: "", fraction: 0, done: ownRuntime ? runtimeShare : 0, total: total)
        try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        if needsRuntime {
            let env = try await installRuntime(pack)
            config.setRuntime(pack, env)
            runtimesInstalled.insert(pack)
        }
        if !config.weightsReady(pack) {
            let dir = try await downloadWeights(pack, base: runtimeShare, total: total)
            config.setWeights(pack, dir)
        }
        progress[pack] = Progress(stage: "Ready", detail: "", fraction: 1, done: total, total: total)
    }

    // MARK: Runtime

    @MainActor
    private func installRuntime(_ pack: Pack) async throws -> URL {
        func stage(_ d: String) {
            progress[pack]?.stage = "Installing runtime"
            progress[pack]?.detail = d
        }
        guard let lock = Pins.lockFile(pack) else { throw InstallError.message("This copy of Tracewell is missing its package list. Download the app again.") }
        let uv = try await ensureUV(pack)
        let env = pack.defaultRuntimeURL
        try? FileManager.default.removeItem(at: env)
        try FileManager.default.createDirectory(at: AppPaths.runtime, withIntermediateDirectories: true)
        stage("Installing Python \(Pins.python)")
        try await run(uv, ["venv", "--managed-python", "--python", Pins.python, env.path], env: uvEnvironment) { _ in }
        stage("Installing \(pack.runtimeLabel)")
        // Every package and file is pinned with a hash; uv refuses anything that doesn't match.
        try await run(uv, ["pip", "install", "--python", env.appendingPathComponent("bin/python").path,
                           "--require-hashes", "--only-binary", ":all:", "-r", lock.path], env: uvEnvironment) { [weak self] line in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty else { return }
            Task { @MainActor in self?.progress[pack]?.detail = String(l.prefix(90)) }
        }
        guard pack.isValidRuntime(env) else { throw InstallError.message("The runtime installed, but Tracewell can't find its packages.") }
        return env
    }

    /// Settings that keep uv inside Tracewell's own folders and away from the user's own uv and Python setup.
    private var uvEnvironment: [String: String] {
        ["UV_PYTHON_INSTALL_DIR": AppPaths.runtime.appendingPathComponent("python").path,
         "UV_CACHE_DIR": AppPaths.caches.appendingPathComponent("uv").path,
         "UV_NO_CONFIG": "1"]
    }

    /// Tracewell's own copy of the pinned uv, checked against its published SHA-256.
    @MainActor
    private func ensureUV(_ pack: Pack) async throws -> URL {
        let dir = AppPaths.runtime.appendingPathComponent("uv-\(Pins.uvVersion)")
        let own = dir.appendingPathComponent("uv-aarch64-apple-darwin/uv")
        if FileManager.default.isExecutableFile(atPath: own.path) { return own }
        progress[pack]?.stage = "Installing runtime"
        progress[pack]?.detail = "Downloading uv \(Pins.uvVersion), the Python installer"
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tarball = dir.appendingPathComponent("uv.tar.gz")
        try await FileDownload(dest: tarball) { _, _ in }.run(Pins.uvURL)
        guard try await sha256Async(of: tarball) == Pins.uvSHA256 else {
            try? FileManager.default.removeItem(at: tarball)
            throw InstallError.message("The Python installer didn't match its checksum, so Tracewell didn't use it. Try again later.")
        }
        try await run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", tarball.path, "-C", dir.path]) { _ in }
        try? FileManager.default.removeItem(at: tarball)
        guard FileManager.default.isExecutableFile(atPath: own.path) else { throw InstallError.message("Couldn't unpack uv.") }
        return own
    }

    // MARK: Weights

    @MainActor
    private func downloadWeights(_ pack: Pack, base packBase: Int64, total packTotal: Int64) async throws -> URL {
        guard let manifest = Pins.manifest(pack) else { throw InstallError.message("This copy of Tracewell is missing its model list. Download the app again.") }
        let dest = pack.defaultWeightsURL
        let fm = FileManager.default
        progress[pack]?.stage = "Downloading model"
        progress[pack]?.detail = "Checking files already here"
        let total = max(manifest.bytes, 1)
        var finished: Int64 = 0
        let meter = RateMeter()
        rate = 0

        for file in manifest.files {
            try Task.checkCancellation()
            let target = dest.appendingPathComponent(file.path)
            // A complete file from an earlier, paused run counts only if it still matches.
            if let attrs = try? fm.attributesOfItem(atPath: target.path), (attrs[.size] as? NSNumber)?.int64Value == file.size {
                progress[pack]?.detail = "Checking \(target.lastPathComponent)"
                if try await sha256Async(of: target) == file.sha256 {
                    finished += file.size
                    progress[pack]?.done = packBase + finished
                    continue
                }
            }
            try? fm.removeItem(at: target)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partial = target.appendingPathExtension("partial")
            let path = file.path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
            let url = URL(string: "https://huggingface.co/\(pack.repo)/resolve/\(manifest.revision)/\(path)")!
            let base = finished
            try await FileDownload(dest: partial) { [weak self] written, _ in
                Task { @MainActor in
                    guard let self, !self.paused else { return }
                    if let r = meter.sample(written) { self.rate = r }
                    let done = base + written
                    self.progress[pack] = Progress(
                        stage: "Downloading model",
                        detail: "\(formatBytes(done)) of \(formatBytes(total))" + (self.rate > 0 ? " · \(formatBytes(Int64(self.rate)))/s" : ""),
                        fraction: Double(done) / Double(total),
                        done: packBase + done, total: packTotal)
                }
            }.run(url)
            progress[pack]?.detail = "Checking \(target.lastPathComponent)"
            guard try await sha256Async(of: partial) == file.sha256 else {
                try? fm.removeItem(at: partial)
                throw InstallError.message("\(target.lastPathComponent) didn't match its checksum, so Tracewell deleted it. Try again.")
            }
            try fm.moveItem(at: partial, to: target)
            finished += file.size
            meter.nextFile()
        }
        guard pack.isValidWeights(dest) else { throw InstallError.message("The download finished, but some model files are missing.") }
        return dest
    }
}

enum InstallError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { m } else { nil } }
}

/// One file download with progress, written to `dest` only when complete.
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let dest: URL
    private let onProgress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private var task: URLSessionDownloadTask?
    private var session: URLSession?

    init(dest: URL, onProgress: @escaping (Int64, Int64) -> Void) {
        self.dest = dest
        self.onProgress = onProgress
    }

    /// What a paused download had already received, so Resume carries on from there (kept while the app is open).
    private static let resumeStore = ResumeStore()

    func run(_ url: URL) async throws {
        if let data = Self.resumeStore.take(url) {
            do { try await start(url, resumeData: data); return }
            catch is CancellationError { throw CancellationError() }
            catch let e as URLError where e.code == .cancelled { throw e }
            catch { /* the server no longer accepts the old range (e.g. an expired link): start this file again */ }
        }
        try await start(url, resumeData: nil)
    }

    private func start(_ url: URL, resumeData: Data?) async throws {
        moveError = nil
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.continuation = c
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                self.session = session
                let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
                self.task = task
                task.resume()
            }
        } onCancel: {
            self.task?.cancel(byProducingResumeData: { data in
                if let data { Self.resumeStore.put(url, data) }
            })
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            moveError = InstallError.message("Download failed (HTTP \(http.statusCode)).")
            return
        }
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
        } catch { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let error = error ?? moveError { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}

/// Runs a command, streaming its output lines, and throws if it fails.
func run(_ exe: URL, _ args: [String], env extra: [String: String] = [:], onLine: @escaping (String) -> Void) async throws {
    let p = Process()
    p.executableURL = exe
    p.arguments = args
    var env = ProcessInfo.processInfo.environment.merging(extra) { $1 }
    env["NO_COLOR"] = "1"
    p.environment = env
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    let tail = TailBuffer()
    pipe.fileHandleForReading.readabilityHandler = { h in
        let data = h.availableData
        guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
        for line in s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            tail.add(String(line)); onLine(String(line))
        }
    }
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                if proc.terminationReason == .uncaughtSignal { c.resume(throwing: CancellationError()) }
                else if proc.terminationStatus == 0 { c.resume() }
                else { c.resume(throwing: InstallError.message(tail.text.isEmpty ? "\(exe.lastPathComponent) failed." : tail.text)) }
            }
            do { try p.run() } catch { c.resume(throwing: error) }
        }
    } onCancel: {
        if p.isRunning { p.terminate() }
    }
}

final class ResumeStore: @unchecked Sendable {
    private var store: [URL: Data] = [:]
    private let lock = NSLock()
    func put(_ u: URL, _ d: Data) { lock.lock(); store[u] = d; lock.unlock() }
    func take(_ u: URL) -> Data? { lock.lock(); defer { lock.unlock() }; return store.removeValue(forKey: u) }
}

/// Download speed averaged over the last few seconds. Gives nothing until it has a real reading.
@MainActor
final class RateMeter {
    private var lastTime = Date()
    private var lastWritten: Int64 = 0
    private var avg: Double = 0
    /// `written` is this file's running total; returns the averaged speed about twice a second.
    func sample(_ written: Int64) -> Double? {
        let now = Date(), dt = now.timeIntervalSince(lastTime)
        guard dt >= 0.5 else { return nil }
        let r = Double(max(0, written - lastWritten)) / dt
        lastTime = now; lastWritten = written
        avg = avg == 0 ? r : avg * 0.75 + r * 0.25
        return avg > 50_000 ? avg : nil
    }
    func nextFile() { lastWritten = 0; lastTime = Date() }
}

final class TailBuffer: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    func add(_ l: String) { lock.lock(); lines.append(l); if lines.count > 4 { lines.removeFirst() }; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}
