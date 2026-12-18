import AppKit
import SwiftUI

// MARK: - 7.1 Settings (a page in the main window)

struct SettingsPage: View {
    @Environment(Studio.self) private var studio
    private var config = Config.shared
    @State private var outputSize: Int64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline) {
                    EngravedText(text: "Settings", size: 56, weight: .heavy, lit: true)
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "lock").font(.system(size: 10, weight: .semibold))
                        Text("No account, no uploads. Nothing leaves this Mac.")
                    }
                    .font(Noir.font(12)).foregroundStyle(Noir.text3)
                }
                .padding(.bottom, 36)

                row("Models", "Both run on this Mac’s GPU. \(formatGB(installedBytes)) on disk.") {
                    HStack(spacing: 16) {
                        ModelCard(pack: .image)
                        ModelCard(pack: .svg)
                    }
                }
                row("Memory cap", "The most Tracewell may use during a run.") { MemoryRow() }
                row("Default look", "Used for every new graphic.") { LookCards() }
                row("Output folder", "SVGs and PNGs are saved here as they finish.") { folderRow }
                row("Help", "Tracewell \(SystemCheck.appVersion). If something goes wrong, the report helps whoever you ask.") { helpRow }
            }
            .frame(maxWidth: 1200)
            .padding(.horizontal, 60).padding(.top, 48).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .task(id: config.outputFolder) { outputSize = await Task.detached { folderSize(Config.shared.outputFolder) }.value }
    }

    private var installedBytes: Int64 {
        Pack.allCases.reduce(0) { $0 + (config.ready($1) ? $1.weightsBytes + $1.runtimeBytes : 0) }
    }

    private func row<C: View>(_ title: String, _ detail: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(Noir.font(15, .semibold)).foregroundStyle(Noir.text1)
                Text(detail).font(Noir.font(12)).foregroundStyle(Noir.text3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 220, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 24)
        .hairline(.top)
    }

    @State private var copied = false

    private var helpRow: some View {
        HStack(spacing: 10) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(SystemCheck.diagnostics(), forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11))
                    Text(copied ? "Copied" : "Copy diagnostics")
                }
            }
            .buttonStyle(PillSecondary(height: 32, size: 13))
            .help("Copies this Mac's details, model status and the engine log, with your home folder shortened to ~")
            Button("Show engine log") {
                if FileManager.default.fileExists(atPath: AppPaths.engineLog.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.engineLog])
                } else { NSWorkspace.shared.open(AppPaths.support) }
            }
            .buttonStyle(PillSecondary(height: 32, size: 13))
            Button("Acknowledgements") {
                if let u = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") { NSWorkspace.shared.open(u) }
            }
            .buttonStyle(PillSecondary(height: 32, size: 13))
            Spacer()
        }
    }

    private var folderRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(Noir.text2)
            Text(displayPath(config.outputFolder)).font(Noir.mono(12)).foregroundStyle(Noir.text1)
            let n = studio.history.items.filter { $0.savedPath != nil }.count
            Text("\(n) result\(n == 1 ? "" : "s")" + (outputSize.map { " · \(formatBytes($0))" } ?? ""))
                .font(Noir.font(12)).foregroundStyle(Noir.text3)
            Spacer()
            Button("Change…") {
                let p = NSOpenPanel()
                p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                p.directoryURL = config.outputFolder
                p.prompt = "Use Folder"
                if p.runModal() == .OK, let u = p.url { config.outputFolder = u }
            }
            .buttonStyle(PillSecondary(height: 32, size: 13))
            Button("Reveal in Finder") {
                try? FileManager.default.createDirectory(at: config.outputFolder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(config.outputFolder)
            }
            .buttonStyle(PillSecondary(height: 32, size: 13))
        }
        .padding(.horizontal, 14).frame(height: 48)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairline, lineWidth: 1))
    }
}

/// Painter / Tracer: what it does, shown with the last result.
private struct ModelCard: View {
    @Environment(Studio.self) private var studio
    let pack: Pack
    private var config = Config.shared
    private var installer = Installer.shared
    init(pack: Pack) { self.pack = pack }

    var body: some View {
        let ready = config.ready(pack)
        HStack(alignment: .top, spacing: 16) {
            example
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: Noir.radiusSM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Noir.radiusSM, style: .continuous).strokeBorder(Noir.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(pack.title).font(Noir.font(24, .heavy)).foregroundStyle(Noir.text1)
                    Text(ready ? "Ready" : installer.isRunning(pack) ? "Installing" : "Not set up")
                        .font(Noir.font(11, .semibold)).foregroundStyle(ready ? Noir.text1 : Noir.text2)
                        .padding(.horizontal, 8).frame(height: 20)
                        .overlay(Capsule().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                }
                Text("\(pack.brand) · \(pack.maker)").font(Noir.font(12, .medium)).foregroundStyle(Noir.text2).lineLimit(1)
                Text(pack == .image ? "Paints the reference image from your words" : "Reads an image and writes the SVG code")
                    .font(Noir.font(13)).foregroundStyle(Noir.text2)
                if let p = installer.progress[pack], installer.isRunning(pack) {
                    ProgressLine(fraction: p.fraction, height: 3).frame(width: 220)
                    Text(p.detail.isEmpty ? p.stage : p.detail).font(Noir.font(11)).foregroundStyle(Noir.text3).lineLimit(1)
                } else if ready {
                    Text("\(formatGB(pack.weightsBytes)) installed · \(pack == .svg ? "8-bit" : "4-bit") · \(displayPath(config.weights(pack)))")
                        .font(Noir.font(11)).foregroundStyle(Noir.text3).lineLimit(1).truncationMode(.middle)
                } else {
                    if let e = installer.errors[pack] { Text(e).font(Noir.font(11)).foregroundStyle(Noir.text2).lineLimit(2) }
                    HStack(spacing: 8) {
                        Button("Download · \(formatGB(installer.needed(pack, config)))") { installer.install(pack, config: config) }
                            .buttonStyle(PillPrimary(height: 28, size: 12))
                        Button("Choose…") { choose() }.buttonStyle(PillSecondary(height: 28, size: 12))
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            if ready {
                Button("Change…") { choose() }.buttonStyle(LinkStyle(size: 12, color: Noir.text3))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairline, lineWidth: 1))
    }

    @ViewBuilder private var example: some View {
        let last = studio.history.items.first { pack == .image ? ($0.source == .text && $0.imageFile != nil) : $0.status == .done }
        if let last, pack == .image, let url = studio.history.imageURL(last), let img = NSImage(contentsOf: url) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else if let last, pack == .svg, let img = HistoryStore.shared.thumbnail(last) {
            ZStack { Color.white; Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(6) }
        } else {
            ZStack {
                Noir.surface2
                Image(systemName: pack == .image ? "paintbrush.pointed" : "scribble.variable").font(.system(size: 24, weight: .light)).foregroundStyle(Noir.text3)
            }
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.message = "Choose the \(pack.title) model folder (\(pack.folderName))"
        p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url else { return }
        if pack.isValidWeights(url) {
            config.setWeights(pack, url)
            if !config.runtimeReady(pack) { installer.install(pack, config: config) }
            Task { await Engine.shared.restart(config) }
        } else {
            studio.banner = pack == .svg ? "That folder isn't the Tracer: it needs model.safetensors and unlimited_svg_mlx.py."
                                         : "That folder isn't the Painter: it needs transformer, text_encoder, vae and tokenizer."
        }
    }
}

/// Memory cap bar: the grey end is what macOS and other apps use right now; can't go below 8 GB.
private struct MemoryRow: View {
    @Environment(Studio.self) private var studio
    private var config = Config.shared
    @State private var usedNow: Double = SystemMemory.usedGB()
    @State private var dragCap: Double?

    var body: some View {
        let total = SystemMemory.totalGB
        let highest = studio.history.items.compactMap(\.peakGB).max()
        let cap = dragCap ?? Double(config.memoryCapGB)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("This Mac has \(Int(total.rounded())) GB of unified memory").font(Noir.font(12)).foregroundStyle(Noir.text2)
                Spacer()
                HStack(spacing: 6) {
                    Text("\(Int(cap))").font(Noir.mono(13)).foregroundStyle(Noir.text1)
                    Text("GB").font(Noir.font(12)).foregroundStyle(Noir.text3)
                }
                .padding(.horizontal, 10).frame(height: 25)
                .background(RoundedRectangle(cornerRadius: Noir.radiusXS).fill(Noir.surface1))
                .overlay(RoundedRectangle(cornerRadius: Noir.radiusXS).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            }
            GeometryReader { g in
                let w = g.size.width
                let x = { (gb: Double) in w * min(max(gb / total, 0), 1) }
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Noir.track).frame(height: 8)
                    Capsule().fill(Noir.text1).frame(width: x(cap), height: 8)
                    Capsule().fill(Noir.text3).frame(width: x(usedNow), height: 8).offset(x: w - x(usedNow))
                    Rectangle().fill(Noir.text2).frame(width: 1, height: 14).offset(x: x(8), y: -3)
                    if let h = highest { Rectangle().fill(Noir.bg).frame(width: 2, height: 8).offset(x: x(h)) }
                    Circle().fill(Noir.fillPrimary).frame(width: 18, height: 18).shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .offset(x: x(cap) - 9, y: -5)
                    HStack(spacing: 0) {
                        if let h = highest { label("highest run so far \(String(format: "%.1f", h))", x(h), Noir.text3) }
                    }
                    label("min 8", x(8), Noir.text3, y: 34)
                    label("cap \(Int(cap))", x(cap), Noir.text1, y: 20)
                    Text("macOS and open apps · \(String(format: "%.1f", usedNow)) now").font(Noir.font(10)).foregroundStyle(Noir.text3)
                        .frame(width: w, alignment: .trailing).offset(y: 20)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { d in dragCap = (total * min(max(d.location.x / w, 0), 1)).rounded() }
                    .onEnded { _ in
                        let v = max(8, min(Int(total) - 2, Int(dragCap ?? cap)))
                        if Double(v) != dragCap { Haptic.alignment() }
                        withAnimation(Motion.snap) { dragCap = nil; config.memoryCapGB = v }
                    })
            }
            .frame(height: 52)
        }
        .task {
            while !Task.isCancelled {
                usedNow = SystemMemory.usedGB()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func label(_ s: String, _ x: CGFloat, _ c: Color, y: CGFloat = 20) -> some View {
        Text(s).font(Noir.font(10)).foregroundStyle(c).fixedSize()
            .alignmentGuide(.leading) { $0.width / 2 }
            .offset(x: x, y: y)
    }
}

private struct LookCards: View {
    @Environment(Studio.self) private var studio
    private var config = Config.shared
    var body: some View {
        HStack(spacing: 12) {
            ForEach(Look.allCases) { look in
                let on = config.defaultLook == look
                let ex = studio.history.items.first { $0.look == look && $0.status == .done && $0.svgFile != nil }
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        if let ex, let img = HistoryStore.shared.thumbnail(ex) {
                            Color.white
                            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(8)
                        } else {
                            Noir.surface2
                            Image(systemName: look.symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Noir.text2)
                        }
                    }
                    .frame(height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: Noir.radiusSM, style: .continuous))
                    Text(look.title).font(Noir.font(12, on ? .semibold : .medium)).foregroundStyle(on ? Noir.text1 : Noir.text2)
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(on ? Noir.surface2 : Noir.surface1))
                .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(on ? Noir.text2 : Noir.hairline, lineWidth: 1))
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(Motion.snap) { config.defaultLook = look }
                    if !studio.isRunning { studio.look = look }
                    Haptic.alignment()
                }
            }
        }
    }
}

enum SystemMemory {
    static var totalGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    /// Active + wired + compressed pages: roughly what Activity Monitor calls "Memory Used".
    static func usedGB() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 0 }
        let page = Double(vm_kernel_page_size)
        let used = Double(stats.active_count + stats.wire_count + stats.compressor_page_count) * page
        return used / 1_073_741_824
    }
}
