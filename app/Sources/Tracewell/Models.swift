import Foundation
import SwiftUI

/// Where Tracewell keeps its own files.
enum AppPaths {
    /// TRACEWELL_ROOT=<folder> keeps every file Tracewell writes (support files, caches, outputs, settings) inside
    /// that folder and skips looking for existing models, so a first-run install can be tested without touching
    /// the real ones.
    static let testRoot: URL? = ProcessInfo.processInfo.environment["TRACEWELL_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    static let support: URL = {
        if let r = testRoot { return r.appendingPathComponent("Application Support/Tracewell", isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Tracewell", isDirectory: true)
    }()
    static let caches: URL = {
        if let r = testRoot { return r.appendingPathComponent("Caches/Tracewell", isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Tracewell", isDirectory: true)
    }()
    static let models = support.appendingPathComponent("Models", isDirectory: true)
    static let runtime = support.appendingPathComponent("Runtime", isDirectory: true)
    static let history = support.appendingPathComponent("History", isDirectory: true)
    static let logs = support.appendingPathComponent("Logs", isDirectory: true)
    static let engineLog = logs.appendingPathComponent("engine.log")
    static var defaultOutputs: URL {
        if let r = testRoot { return r.appendingPathComponent("Pictures/Tracewell", isDirectory: true) }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tracewell", isDirectory: true)
    }
}

/// The two local models. Each needs its weights and a Python runtime.
enum Pack: String, CaseIterable, Identifiable {
    case svg, image
    var id: String { rawValue }

    var title: String { self == .svg ? "Tracer" : "Painter" }
    var role: String {
        self == .svg ? "Reads an image and writes clean SVG code"
                     : "Paints a reference image from your description"
    }
    /// The model's own name and who made it, shown next to Painter / Tracer.
    var brand: String { self == .svg ? "Unlimited-SVG" : "FLUX.2 [klein] 4B" }
    var maker: String { self == .svg ? "Baidu" : "Black Forest Labs" }
    var modelName: String { self == .svg ? "Unlimited-SVG · MLX 8-bit" : "FLUX.2 klein 4B · 4-bit" }
    var license: String { self == .svg ? "MIT" : "Apache-2.0" }
    var repo: String { self == .svg ? "Xylolabs/Unlimited-SVG-MLX-8bit" : "mflux-community/flux2-klein-4b-mflux-q4" }
    var folderName: String { String(repo.split(separator: "/").last!) }
    var weightsBytes: Int64 { self == .svg ? 3_932_413_100 : 4_619_704_206 }
    var runtimeBytes: Int64 { self == .svg ? 800_000_000 : 1_100_000_000 }
    var runtimeLabel: String { self == .svg ? "Python 3.12 · MLX · mlx-vlm" : "Python 3.12 · mflux" }
    var required: Bool { self == .svg }
    var defaultWeightsURL: URL { AppPaths.models.appendingPathComponent(folderName, isDirectory: true) }
    var defaultRuntimeURL: URL { AppPaths.runtime.appendingPathComponent(rawValue, isDirectory: true) }

    // MARK: Validation

    func isValidWeights(_ url: URL?) -> Bool {
        guard let url else { return false }
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(p).path) }
        switch self {
        case .svg:
            return has("unlimited_svg_mlx.py") && has("config.json") && has("model.safetensors")
        case .image:
            return ["transformer", "text_encoder", "vae"].allSatisfy { has("\($0)/0.safetensors") } && has("tokenizer")
        }
    }

    func isValidRuntime(_ url: URL?) -> Bool {
        guard let url else { return false }
        let fm = FileManager.default
        switch self {
        case .svg:
            guard fm.isExecutableFile(atPath: url.appendingPathComponent("bin/python").path) else { return false }
            let lib = url.appendingPathComponent("lib")
            let pys = (try? fm.contentsOfDirectory(atPath: lib.path)) ?? []
            return pys.contains { fm.fileExists(atPath: lib.appendingPathComponent("\($0)/site-packages/mlx_vlm").path) }
        case .image:
            return fm.isExecutableFile(atPath: url.appendingPathComponent("bin/mflux-generate-flux2").path)
        }
    }

    /// Accepts a Python executable or anything inside an environment and returns the environment folder.
    func runtimeRoot(from picked: URL) -> URL {
        var u = picked.resolvingSymlinksInPath()
        if u.lastPathComponent.hasPrefix("python") || u.lastPathComponent.hasPrefix("mflux") { u.deleteLastPathComponent() }
        if u.lastPathComponent == "bin" { u.deleteLastPathComponent() }
        return u
    }
}

/// User choices that persist between launches.
@Observable
final class Config {
    static let shared = Config()
    private let d = Config.defaults
    /// Settings live in their own suite during an isolated install test.
    static let defaults: UserDefaults = AppPaths.testRoot == nil ? .standard : UserDefaults(suiteName: "app.tracewell.mac.test")!

    var svgWeights: URL? { didSet { save("svgWeights", svgWeights) } }
    var svgRuntime: URL? { didSet { save("svgRuntime", svgRuntime) } }
    var imageWeights: URL? { didSet { save("imageWeights", imageWeights) } }
    var imageRuntime: URL? { didSet { save("imageRuntime", imageRuntime) } }
    var outputFolder: URL { didSet { save("outputFolder", outputFolder) } }
    var memoryCapGB: Int { didSet { d.set(memoryCapGB, forKey: "memoryCapGB") } }
    var defaultLook: Look { didSet { d.set(defaultLook.rawValue, forKey: "defaultLook") } }
    var setupFinished: Bool { didSet { d.set(setupFinished, forKey: "setupFinished") } }

    private init() {
        let d = Config.defaults
        func url(_ k: String) -> URL? { d.string(forKey: k).map { URL(fileURLWithPath: $0) } }
        svgWeights = url("svgWeights")
        svgRuntime = url("svgRuntime")
        imageWeights = url("imageWeights")
        imageRuntime = url("imageRuntime")
        outputFolder = url("outputFolder") ?? AppPaths.defaultOutputs
        // 8 GB is the least one run needs (SVG model + a long drawing's cache).
        memoryCapGB = max(8, d.object(forKey: "memoryCapGB") as? Int ?? 12)
        defaultLook = Look(rawValue: d.string(forKey: "defaultLook") ?? "") ?? .flat
        setupFinished = d.bool(forKey: "setupFinished")
    }

    private func save(_ key: String, _ url: URL?) {
        if let url { d.set(url.path, forKey: key) } else { d.removeObject(forKey: key) }
    }

    func weights(_ p: Pack) -> URL? { p == .svg ? svgWeights : imageWeights }
    func runtime(_ p: Pack) -> URL? { p == .svg ? svgRuntime : imageRuntime }
    func setWeights(_ p: Pack, _ u: URL?) { if p == .svg { svgWeights = u } else { imageWeights = u } }
    func setRuntime(_ p: Pack, _ u: URL?) { if p == .svg { svgRuntime = u } else { imageRuntime = u } }

    func weightsReady(_ p: Pack) -> Bool { p.isValidWeights(weights(p)) }
    func runtimeReady(_ p: Pack) -> Bool { p.isValidRuntime(runtime(p)) }
    func ready(_ p: Pack) -> Bool { weightsReady(p) && runtimeReady(p) }
}

/// Looks for models and runtimes already on this Mac, so nobody downloads 8 GB twice.
enum Detector {
    struct Found { var weights: [Pack: URL] = [:]; var runtimes: [Pack: URL] = [:] }

    static func scan() -> Found {
        var found = Found()
        if AppPaths.testRoot != nil { return found }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        for pack in Pack.allCases {
            var candidates = [pack.defaultWeightsURL]
            // Hugging Face cache snapshots
            let snaps = home.appendingPathComponent(".cache/huggingface/hub/models--\(pack.repo.replacingOccurrences(of: "/", with: "--"))/snapshots")
            if let ids = try? fm.contentsOfDirectory(atPath: snaps.path) {
                candidates += ids.map { snaps.appendingPathComponent($0) }
            }
            candidates += searchFolders(named: pack.folderName, under: home)
            if let hit = candidates.first(where: { pack.isValidWeights($0) }) { found.weights[pack] = hit }

            var rts = [pack.defaultRuntimeURL]
            // A project folder that holds models/<name> often has its environments beside it.
            for c in candidates where c.deletingLastPathComponent().lastPathComponent == "models" {
                let project = c.deletingLastPathComponent().deletingLastPathComponent()
                rts += [project.appendingPathComponent(pack == .svg ? ".venv-mlx" : ".venv-image")]
            }
            if let hit = rts.first(where: { pack.isValidRuntime($0) }) { found.runtimes[pack] = hit }
        }
        return found
    }

    /// Finds folders with this exact name up to three levels below common places.
    static func searchFolders(named name: String, under home: URL) -> [URL] {
        let fm = FileManager.default
        // Only folders macOS doesn't guard with a privacy prompt (Documents, Downloads and Desktop are guarded).
        // Anything elsewhere can be picked with "Locate on this Mac…".
        let roots = ["Projects", "Developer", "Code", "code", "src", "dev", "Repos", "GitHub", "models", "Models"]
            .map { home.appendingPathComponent($0) }
        let skip: Set<String> = ["node_modules", "Library", ".git", "build", "dist", "Pods", "DerivedData"]
        var hits: [URL] = []
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                if e.level > 3 { e.skipDescendants(); continue }
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                if skip.contains(url.lastPathComponent) { e.skipDescendants(); continue }
                if url.lastPathComponent == name { hits.append(url); e.skipDescendants() }
            }
        }
        return hits
    }

    /// Fills in anything not configured yet from what was found.
    static func adopt(_ found: Found, into config: Config) -> Set<String> {
        var adopted = Set<String>()
        for p in Pack.allCases {
            if !config.weightsReady(p), let u = found.weights[p] { config.setWeights(p, u); adopted.insert("\(p.rawValue).weights") }
            if !config.runtimeReady(p), let u = found.runtimes[p] { config.setRuntime(p, u); adopted.insert("\(p.rawValue).runtime") }
        }
        return adopted
    }
}

func folderSize(_ url: URL) -> Int64 {
    let fm = FileManager.default
    guard let e = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
    var total: Int64 = 0
    for case let f as URL in e {
        let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
        if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
    }
    return total
}

func freeDiskBytes(at url: URL = AppPaths.support) -> Int64 {
    var u = url
    while !FileManager.default.fileExists(atPath: u.path) && u.pathComponents.count > 1 { u.deleteLastPathComponent() }
    let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return v?.volumeAvailableCapacityForImportantUsage ?? 0
}

func displayPath(_ url: URL?) -> String {
    guard let url else { return "Not set" }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
}

// MARK: - Generation options

enum Look: String, CaseIterable, Identifiable, Codable {
    case flat, icon, line, sticker, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .flat: "Flat illustration"
        case .icon: "Icon"
        case .line: "Line art"
        case .sticker: "Sticker"
        case .none: "No style"
        }
    }
    var symbol: String {
        switch self {
        case .flat: "paintpalette"
        case .icon: "app.dashed"
        case .line: "scribble.variable"
        case .sticker: "seal"
        case .none: "textformat"
        }
    }
    /// The SVG temperature that suits this look.
    var temperature: Double { (self == .flat || self == .sticker) ? 0.25 : 0 }
}

enum Speed: String, CaseIterable, Identifiable {
    case quick, standard, detailed
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var pixels: Int { self == .quick ? 512 : (self == .standard ? 768 : 1024) }
    var seconds: Double { self == .quick ? 8 : (self == .standard ? 16 : 25) }
}

enum CanvasShape: String, CaseIterable, Identifiable {
    case square, landscape, portrait
    var id: String { rawValue }
    var symbol: String { self == .square ? "square" : (self == .landscape ? "rectangle" : "rectangle.portrait") }
}
