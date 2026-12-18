import AppKit

/// What this Mac has, for the setup warnings and the diagnostics report.
enum SystemCheck {
    static var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    /// Tested on 24 GB. A run peaks near 7 GB for the tracer plus up to 6 GB painting; 16 GB leaves macOS room.
    static let recommendedGB = 16.0
    static var lowMemory: Bool { memoryGB < recommendedGB - 0.5 }

    static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "dev") (\(i?["CFBundleVersion"] as? String ?? "0"))"
    }

    /// A plain-text report to paste into a support email. Paths are shown relative to the home folder.
    @MainActor
    static func diagnostics(config: Config = .shared) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "Tracewell \(appVersion)",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(chip) · \(Int(memoryGB.rounded())) GB memory",
            "Free disk: \(formatGB(freeDiskBytes())) · memory cap \(config.memoryCapGB) GB",
        ]
        for p in Pack.allCases {
            lines.append("\(p.title): weights \(config.weightsReady(p) ? "ready" : "missing") (\(displayPath(config.weights(p)))), "
                         + "runtime \(config.runtimeReady(p) ? "ready" : "missing") (\(displayPath(config.runtime(p))))")
        }
        let log = (try? String(contentsOf: AppPaths.engineLog, encoding: .utf8)) ?? "(no engine log yet)"
        let tail = log.split(separator: "\n", omittingEmptySubsequences: false).suffix(150).joined(separator: "\n")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        lines += ["", "— engine.log, last 150 lines —", tail.replacingOccurrences(of: home, with: "~")]
        return lines.joined(separator: "\n")
    }
}
