import SwiftUI
import WebKit

/// Talks to canvas.html, the plate: engraving (WebGL), the live SVG, compare, PNG preview.
@MainActor
final class PlateBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    var onSplit: ((Double) -> Void)?
    var onPNG: ((Int, Int, Int) -> Void)?
    var onBackground: ((Int, Double, Double) -> Void)?
    /// True while the plate's pen is still tracing or filling shapes it has been given.
    private(set) var penBusy = false
    private var ready = false
    private var sent: [String: AnyHashable] = [:]
    private var want: [String: AnyHashable] = [:]
    private var queued = false

    /// Merge `state` into what the plate should show. Only changed keys are sent.
    func set(_ state: [String: AnyHashable]) {
        for (k, v) in state { want[k] = v }
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private func flush() {
        queued = false
        guard ready, let web = webView else { return }
        var diff: [String: Any] = [:]
        for (k, v) in want where sent[k] != v { diff[k] = v; sent[k] = v }
        // One-shot keys
        for k in ["splitFrom"] where diff[k] != nil { want[k] = nil; sent[k] = nil }
        guard !diff.isEmpty else { return }
        web.callAsyncJavaScript("tw.set(s)", arguments: ["s": diff], in: nil, in: .page)
    }

    /// A new web view (the run screen was rebuilt): forget what the old one was sent.
    func attach(_ web: WKWebView) {
        webView = web
        ready = false
        sent = [:]
    }

    /// Waits until the pen has drawn everything it was given (at most `limit` seconds).
    func penSettled(limit: Double) async {
        try? await Task.sleep(for: .milliseconds(160))   // let the last SVG reach the plate
        let end = Date().addingTimeInterval(limit)
        while penBusy, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func sweep() { webView?.callAsyncJavaScript("tw.sweep()", arguments: [:], in: nil, in: .page) }

    func renderPNG(scale: Int, transparent: Bool) async -> Data? {
        guard let web = webView else { return nil }
        let r = try? await web.callAsyncJavaScript("return await tw.renderPNG(s, t)", arguments: ["s": scale, "t": transparent], contentWorld: .page)
        return (r as? String).flatMap { Data(base64Encoded: $0) }
    }

    nonisolated func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body as? [String: Any] ?? [:]
        MainActor.assumeIsolated {
            if body["ready"] != nil {
                ready = true
                sent = [:]
                flush()
            } else if let v = body["split"] as? Double {
                sent["split"] = v; want["split"] = v
                onSplit?(v)
            } else if let p = body["png"] as? [String: Any] {
                onPNG?(p["bytes"] as? Int ?? 0, p["w"] as? Int ?? 0, p["h"] as? Int ?? 0)
            } else if let i = body["bg"] as? Int {
                onBackground?(i, body["w"] as? Double ?? 0, body["h"] as? Double ?? 0)
            } else if let b = body["pen"] as? Bool {
                penBusy = b
            } else if body["haptic"] != nil {
                Haptic.alignment()
            }
        }
    }
}

/// A web view that never takes file drops (the window handles those) and never takes focus.
final class PlateWebView: WKWebView {
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
    override var acceptsFirstResponder: Bool { false }
}

struct PlateView: NSViewRepresentable {
    let bridge: PlateBridge

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(bridge, name: "tw")
        let web = PlateWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.allowsMagnification = false
        web.unregisterDraggedTypes()
        bridge.attach(web)
        if let url = Bundle.main.url(forResource: "canvas", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
