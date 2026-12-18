import AppKit
import Foundation

struct HistoryItem: Codable, Identifiable, Hashable {
    enum Source: String, Codable { case text, image }
    enum Status: String, Codable { case painting, painted, imported, converting, done, incomplete, failed }

    var id = UUID()
    var created = Date()
    var source: Source
    var title: String
    var prompt: String?
    var look: Look?
    var imageSeed: Int?
    var imageFile: String?
    var imageWidth = 0
    var imageHeight = 0
    var imageBytes = 0
    var paintSeconds: Double?
    var svgFile: String?
    var svgBytes = 0
    var status: Status
    var tokens: Int?
    var seconds: Double?
    var rate: Double?
    var peakGB: Double?
    var temperature: Double?
    var maxTokens: Int?
    var shapes: Int?
    var savedPath: String?
    /// Words for search: the parts the tracer drew and what Vision recognised (on-device).
    var keywords: [String]?
    var note: String?
    /// Reference images used to paint it (words + images route).
    var refs: Int?
    var readSeconds: Double?
    /// The AI agent that asked for it through Tracewell's MCP server, e.g. "Claude Code".
    var agent: String?

    var slug: String {
        let s = title.lowercased()
            .replacingOccurrences(of: "\\.(png|jpe?g|webp)$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(s.prefix(40)).isEmpty ? "tracewell" : String(s.prefix(40))
    }
}

@Observable
final class HistoryStore {
    static let shared = HistoryStore()
    var items: [HistoryItem] = []
    @ObservationIgnored private var thumbs: [UUID: NSImage] = [:]

    init() { load() }

    func folder(_ id: UUID) -> URL { AppPaths.history.appendingPathComponent(id.uuidString, isDirectory: true) }
    func imageURL(_ item: HistoryItem) -> URL? { item.imageFile.map { folder(item.id).appendingPathComponent($0) } }
    func svgURL(_ item: HistoryItem) -> URL? { item.svgFile.map { folder(item.id).appendingPathComponent($0) } }

    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.history, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: AppPaths.history, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        items = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("item.json")),
                  var item = try? dec.decode(HistoryItem.self, from: data) else { return nil }
            // Anything left mid-run by a quit is no longer running.
            if item.status == .painting { item.status = .failed; item.note = "Stopped" }
            if item.status == .converting { item.status = item.svgFile == nil ? .incomplete : .incomplete }
            return item
        }
        .sorted { $0.created > $1.created }
    }

    func upsert(_ item: HistoryItem) {
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item } else { items.insert(item, at: 0) }
        let dir = folder(item.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(item).write(to: dir.appendingPathComponent("item.json"), options: .atomic)
    }

    func writeImage(_ data: Data, ext: String, for item: inout HistoryItem) {
        let name = "image.\(ext)"
        let dir = folder(item.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
        item.imageFile = name
        item.imageBytes = data.count
        thumbs[item.id] = nil
    }

    func writeSVG(_ text: String, for item: inout HistoryItem) {
        thumbs[item.id] = nil
        let dir = folder(item.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? text.write(to: dir.appendingPathComponent("result.svg"), atomically: true, encoding: .utf8)
        item.svgFile = "result.svg"
        item.svgBytes = text.utf8.count
    }

    func readSVG(_ item: HistoryItem) -> String? {
        svgURL(item).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    func delete(_ item: HistoryItem) {
        try? FileManager.default.trashItem(at: folder(item.id), resultingItemURL: nil)
        items.removeAll { $0.id == item.id }
    }

    /// The SVG result when there is one (that's what the strip and drawer show), else the image.
    func thumbnail(_ item: HistoryItem) -> NSImage? {
        if let t = thumbs[item.id] { return t }
        if let svgURL = svgURL(item), item.status == .done || item.status == .incomplete,
           let svg = try? String(contentsOf: svgURL, encoding: .utf8),
           let closed = Studio.extractSVG(svg) ?? Studio.splitAtLastShape(svg).closed,
           let data = closed.data(using: .utf8), let vec = NSImage(data: data), vec.size.width > 0 {
            let side: CGFloat = 220
            let k = side / max(vec.size.width, vec.size.height)
            let out = NSImage(size: NSSize(width: vec.size.width * k, height: vec.size.height * k))
            out.lockFocus()
            vec.draw(in: NSRect(origin: .zero, size: out.size))
            out.unlockFocus()
            thumbs[item.id] = out
            return out
        }
        guard let url = imageURL(item), let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 320,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbs[item.id] = img
        return img
    }
}
