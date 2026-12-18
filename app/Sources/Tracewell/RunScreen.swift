import AppKit
import SwiftUI

// MARK: - 4.x Generate · 5.x Result · 6.x Incomplete

struct RunScreen: View {
    @Environment(Studio.self) private var studio
    @Environment(KeyState.self) private var keys
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                let plate = min(560, g.size.height - 72, (g.size.width - 120) * 0.47)
                HStack(alignment: .center, spacing: max(40, min(64, g.size.width - 120 - 576 - plate))) {
                    LeftColumn()
                        .frame(width: min(576, g.size.width - 120 - plate - 40), alignment: .leading)
                        .opacity(shown ? 1 : 0)
                        .offset(x: shown ? 0 : -24)
                    PlateView(bridge: studio.plate)
                        .frame(width: plate, height: plate)
                        .background(RoundedRectangle(cornerRadius: Noir.radiusLG, style: .continuous).fill(Color(hex: 0x0B0B0C)))
                        .clipShape(RoundedRectangle(cornerRadius: Noir.radiusLG, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Noir.radiusLG, style: .continuous).strokeBorder(Noir.hairline, lineWidth: 1))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            BottomBar()
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 16)
        }
        .onAppear {
            withAnimation(Motion.settle(Motion.gentle)) { shown = true }
            studio.syncPlate(splitFrom: studio.phase == .done ? 1 : nil)
        }
        .onChange(of: keys.optionDown) { _, down in if down && studio.phase == .done && studio.openExport == nil { studio.plate.sweep() } }
    }
}

// MARK: Left column

private struct LeftColumn: View {
    @Environment(Studio.self) private var studio

    var body: some View {
        Group {
            switch studio.phase {
            case .painting, .reading, .drawing: PhasesView()
            case .review: ReviewView()
            case .done: DoneView()
            case .limit: LimitView()
            case .broken: InterruptedView()
            }
        }
        // Each layout fades its own content in on appear. A transition here could leave the old
        // layout stuck on screen while a looping animation inside it kept the transaction open.
        .modifier(FadeIn())
        .id(layoutKey)
    }

    private var layoutKey: Int {
        switch studio.phase {
        case .painting, .reading, .drawing: 0
        case .review: 1
        case .done: 2
        case .limit: 3
        case .broken: 4
        }
    }
}

/// Fades a layout in when it appears (gentle, glide), without a removal transition.
private struct FadeIn: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0).offset(y: on ? 0 : 6)
            .onAppear { withAnimation(Motion.glide(Motion.gentle)) { on = true } }
    }
}

private struct PhasesView: View {
    @Environment(Studio.self) private var studio

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow(text: "Making your SVG · all on this Mac")
                .padding(.bottom, 6)
            PhaseRow(index: 1, word: "Painting", state: paintState) { paintDetail }
            PhaseRow(index: 2, word: "Reading", state: state(for: .reading)) { readDetail }
            PhaseRow(index: 3, word: "Drawing", state: state(for: .drawing)) { drawDetail }
        }
    }

    private var paintState: PhaseRow<AnyView>.State {
        if studio.route == .image { return .skipped("Skipped · tracing \(studio.runTitle) as it is") }
        if studio.phase == .painting { return .active }
        return .done("Painted in \(formatSeconds(studio.paintSeconds ?? 0))" + (studio.runSeed.map { " · seed \($0)" } ?? ""))
    }

    private func state(for p: Studio.Phase) -> PhaseRow<AnyView>.State {
        let order: [Studio.Phase] = [.painting, .reading, .drawing]
        let cur = order.firstIndex(of: studio.phase) ?? 0, me = order.firstIndex(of: p) ?? 0
        if me > cur { return .upcoming }
        if me == cur { return .active }
        return .done(p == .reading ? "Read in \(formatSeconds(studio.readSeconds ?? 0))" : "")
    }

    private var paintDetail: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            StepSegments(done: studio.paintStep, total: studio.paintTotal)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(paintLine).font(Noir.font(13)).foregroundStyle(Noir.text2)
            }
        })
    }

    private var paintLine: String {
        let step = min(studio.paintStep + 1, studio.paintTotal)
        let px = studio.speed.pixels
        let (w, h) = studio.shape == .square ? (px, px) : studio.shape == .landscape ? (Int(Double(px) * 1.3125), Int(Double(px) * 0.75)) : (Int(Double(px) * 0.75), Int(Double(px) * 1.3125))
        var s = "Step \(step) of \(studio.paintTotal) · \(w / 16 * 16) × \(h / 16 * 16)"
        if studio.stepStamps.count >= 2, let first = studio.stepStamps.first, let last = studio.stepStamps.last {
            let per = last.timeIntervalSince(first) / Double(studio.stepStamps.count - 1)
            let left = per * Double(studio.paintTotal - studio.paintStep) - Date().timeIntervalSince(last)
            if left > 1 { s += " · about \(Int(left.rounded())) s left" }
        } else if !studio.refs.isEmpty || studio.route == .both {
            s += " · with \(studio.refs.count) reference image\(studio.refs.count == 1 ? "" : "s")"
        }
        return s
    }

    private var readDetail: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            ProgressLine(fraction: nil, height: 3).frame(width: 420)
            Text("Looking at shapes and colours · \(max(studio.imageTokens, 1057).grouped) image tokens")
                .font(Noir.font(13)).foregroundStyle(Noir.text2)
        })
    }

    private var drawDetail: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            ProgressLine(fraction: Double(studio.tokens) / Double(max(studio.runMaxTokens, 1)), height: 3).frame(width: 420)
            Text("\(studio.shapes) shape\(studio.shapes == 1 ? "" : "s") · \(studio.tokens.grouped) / \(studio.runMaxTokens.grouped) tokens")
                .font(Noir.font(13)).foregroundStyle(Noir.text2)
                .contentTransition(.numericText())
                .animation(Motion.snap, value: studio.shapes)
            CodeLines(lines: Studio.codeTail(studio.svgText), live: true)
        })
    }
}

/// Phase word with its number. One phase is ever lit (engraved); the finished ones drain to grey.
struct PhaseRow<Detail: View>: View {
    enum State: Equatable { case upcoming, active, done(String), skipped(String) }
    let index: Int
    let word: String
    let state: State
    @ViewBuilder let detail: () -> Detail
    @SwiftUI.State private var strike: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                EngravedText(text: word, size: 76, weight: .heavy, lit: state == .active,
                             idle: idleColor, spacing: 4.5, animating: state == .active)
                    .overlay(alignment: .leading) {
                        if case .skipped = state {
                            Rectangle().fill(Noir.text3).frame(height: 3)
                                .scaleEffect(x: strike, anchor: .leading)
                                .onAppear { withAnimation(Motion.ink(0.18)) { strike = 1 } }
                        }
                    }
                Text(String(format: "%02d", index)).font(Noir.mono(11)).foregroundStyle(Noir.text3).padding(.top, 14)
                if case .done = state {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Noir.text3)
                        .padding(.top, 40)
                        .transition(.opacity)
                }
            }
            .frame(height: 84, alignment: .leading)
            switch state {
            case .active: detail().transition(.opacity.combined(with: .offset(y: -4)))
            case .done(let s), .skipped(let s):
                if !s.isEmpty { Text(s).font(Noir.font(12)).foregroundStyle(Noir.text3).transition(.opacity) }
            case .upcoming: EmptyView()
            }
        }
        .animation(Motion.glide(Motion.gentle), value: state)
    }

    private var idleColor: Color {
        switch state {
        case .upcoming: Noir.surface3
        case .skipped: Noir.surface3
        default: Noir.text3
        }
    }
}

/// The 4 painting steps; the active one breathes 60↔100% (1.2 s).
struct StepSegments: View {
    let done: Int
    let total: Int
    @State private var breathe = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(total, 1), id: \.self) { i in
                Capsule().fill(i < done ? Noir.text1 : i == done ? Noir.text1.opacity(breathe ? 1 : 0.6) : Noir.track)
                    .frame(height: 3)
            }
        }
        .frame(width: 420)
        .animation(Motion.settle(Motion.base), value: done)
        .onAppear { if !Motion.reduce { withAnimation(.easeInOut(duration: 0.6).repeatForever()) { breathe = true } } }
    }
}

struct CodeLines: View {
    let lines: [(Int, String)]
    var live = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                let newest = i == lines.count - 1
                HStack(spacing: 12) {
                    Text("\(l.0)").font(Noir.mono(11)).foregroundStyle(Noir.text3).frame(width: 24, alignment: .trailing)
                    Text(l.1).font(Noir.mono(11)).foregroundStyle(newest ? Noir.text1 : Noir.text3).lineLimit(1).truncationMode(.tail)
                    if newest && live { Rectangle().fill(Noir.text1).frame(width: 6, height: 12) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(height: 23)
                .background(RoundedRectangle(cornerRadius: Noir.radiusXS).fill(newest && live ? Noir.selectedTint : .clear))
            }
        }
        .frame(width: 460, alignment: .leading)
    }
}

// MARK: Review (auto-convert off)

private struct ReviewView: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Eyebrow(text: "Painted · check it before it's traced")
            EngravedText(text: "Painted.", size: 96, weight: .heavy, lit: true)
            FileMeta(title: studio.runTitle, detail: "\(Int(studio.imageSize.width)) × \(Int(studio.imageSize.height)) PNG · nothing traced yet")
            Receipt(items: ["Painted \(formatSeconds(studio.paintSeconds ?? 0))"] + (studio.runSeed.map { ["seed \($0)"] } ?? []))
            HStack(spacing: 10) {
                Button { studio.traceReviewed() } label: { HStack(spacing: 10) { Text("Trace to SVG"); KeyHint(keys: "⌘↩", dark: true) } }
                    .buttonStyle(PillPrimary(height: 41, size: 14))
                Button { studio.newSeed() } label: { HStack(spacing: 8) { Text("New seed"); KeyHint(keys: "⌘R") } }
                    .buttonStyle(PillSecondary(height: 40, size: 13))
            }
            AgainRow(lead: "Not this one?", newSeed: false)
        }
    }
}

// MARK: 5.1–5.4 Done

private struct DoneView: View {
    @Environment(Studio.self) private var studio
    @State private var buttons = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Eyebrow(text: studio.stoppedEarly ? "Stopped early · saved to \(Config.shared.outputFolder.lastPathComponent)/ and history"
                                              : "Done · saved to \(Config.shared.outputFolder.lastPathComponent)/ and history")
            EngravedText(text: "\(studio.shapes.grouped) path\(studio.shapes == 1 ? "" : "s").", size: studio.shapes > 999 ? 96 : 120, weight: .heavy, lit: true)
                .frame(maxWidth: 576, alignment: .leading)
            FileMeta(title: studio.savedURL?.lastPathComponent ?? studio.fileName,
                     detail: "\(formatBytes(Int64(studio.svgText.utf8.count))) · \(Int(studio.viewBox.width)) × \(Int(studio.viewBox.height)) · every shape editable")
            Receipt(items: receiptItems(studio))
            HStack(spacing: 10) {
                SaveSVGButton()
                Button { studio.setExport(.png) } label: { Text("PNG…") }
                    .buttonStyle(PillSecondary(height: 40, size: 13))
                    .overlay(alignment: .bottomLeading) {
                        if studio.openExport == .png {
                            PNGOptions().offset(y: -50).fixedSize()
                                .transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
                        }
                    }
                    .zIndex(studio.openExport == .png ? 5 : 0)
                Button { studio.copySVG() } label: {
                    HStack(spacing: 6) {
                        if studio.copied { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                        Text(studio.copied ? "Copied" : "Copy code")
                    }
                }
                .buttonStyle(PillSecondary(height: 40, size: 13))
                Button("Reveal") { studio.reveal() }
                    .buttonStyle(PillSecondary(height: 40, size: 13))
            }
            .opacity(buttons ? 1 : 0).offset(y: buttons ? 0 : 8)
            .zIndex(5)
            GapRow()
            AgainRow(lead: "Not quite?", newSeed: true)
                .opacity(studio.fixing ? 0.35 : 1)
                .allowsHitTesting(!studio.fixing)
        }
        .onAppear { withAnimation(Motion.settle(0.3).delay(0.2)) { buttons = true } }
    }
}

@MainActor func receiptItems(_ s: Studio) -> [String] {
    var r: [String] = []
    if s.route == .image { r.append("Painting skipped") } else if let p = s.paintSeconds { r.append("Painted \(formatSeconds(p))") }
    if let rd = s.readSeconds { r.append("Read \(formatSeconds(rd))") }
    if let d = s.seconds { r.append("Drew \(formatSeconds(d))") }
    return r
}

private struct SaveSVGButton: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        HStack(spacing: 0) {
            Button { studio.saveSVG() } label: {
                HStack(spacing: 10) { Text("Save SVG…"); KeyHint(keys: "⌘S", dark: true) }
                    .padding(.leading, 20).padding(.trailing, 12).frame(height: 41)
            }
            .buttonStyle(.plain)
            Rectangle().fill(Color.black.opacity(0.15)).frame(width: 1, height: 22)
            Button { studio.setExport(.svg) } label: {
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(studio.openExport == .svg ? 0 : 180))
                    .frame(width: 38, height: 41)
            }
            .buttonStyle(.plain)
            .help("SVG options")
        }
        .font(Noir.font(14, .semibold))
        .foregroundStyle(Noir.onPrimary)
        .background(Capsule().fill(Noir.fillPrimary))
        .overlay(alignment: .bottomLeading) {
            if studio.openExport == .svg {
                SVGOptions().offset(y: -51).fixedSize()
                    .transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            }
        }
        .zIndex(studio.openExport == .svg ? 5 : 0)
    }
}

private struct SVGOptions: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        @Bindable var studio = studio
        let svg = studio.exportSVG ?? ""
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: "Save SVG").padding(.bottom, 8)
            Toggle("Keep the background shape", isOn: $studio.svgKeepBackground).toggleStyle(NoirSwitch()).optionRow()
                .disabled(studio.backgroundIndex < 0)
            Toggle("Minify code", isOn: $studio.svgMinify).toggleStyle(NoirSwitch()).optionRow()
            Toggle("Include XML header", isOn: $studio.svgXMLHeader).toggleStyle(NoirSwitch()).optionRow()
            Text("\(formatBytes(Int64(svg.utf8.count))) · \(Studio.countShapes(svg)) paths · viewBox 0 0 \(Int(studio.viewBox.width)) \(Int(studio.viewBox.height))")
                .font(Noir.font(12)).foregroundStyle(Noir.text3).padding(.vertical, 8)
                .contentTransition(.numericText())
            Button { studio.saveSVG() } label: { HStack(spacing: 10) { Text("Save SVG…"); KeyHint(keys: "⌘S", dark: true) }.frame(maxWidth: .infinity) }
                .buttonStyle(PillPrimary(height: 41, size: 14))
        }
        .padding(24)
        .frame(width: 300)
        .glassPanel(radius: Noir.radiusLG)
    }
}

private struct PNGOptions: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        @Bindable var studio = studio
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: "Export PNG").padding(.bottom, 8)
            HStack {
                Text("Size").font(Noir.font(13)).foregroundStyle(Noir.text2)
                Spacer()
                NoirSegmented(options: [(1, "1×"), (2, "2×"), (4, "4×")], selection: $studio.pngScale, height: 27)
            }
            .frame(height: 44)
            let w = studio.pngInfo.w > 0 ? studio.pngInfo.w : Int(studio.viewBox.width) * studio.pngScale
            let h = studio.pngInfo.h > 0 ? studio.pngInfo.h : Int(studio.viewBox.height) * studio.pngScale
            Text("\(w) × \(h) px" + (studio.pngInfo.bytes > 0 ? " · about \(formatBytes(Int64(studio.pngInfo.bytes)))" : ""))
                .font(Noir.font(12)).foregroundStyle(Noir.text3)
            Toggle("Transparent background", isOn: $studio.pngTransparent).toggleStyle(NoirSwitch()).optionRow()
                .disabled(studio.backgroundIndex < 0)
            Button { studio.exportPNG() } label: { HStack(spacing: 10) { Text("Export PNG…"); KeyHint(keys: "⌘⇧E", dark: true) }.frame(maxWidth: .infinity) }
                .buttonStyle(PillPrimary(height: 41, size: 14))
                .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 300)
        .glassPanel(radius: Noir.radiusLG)
        .onChange(of: studio.pngScale) { _, _ in studio.pngInfo = (0, 0, 0); studio.syncPlate() }
        .onChange(of: studio.pngTransparent) { _, _ in studio.pngInfo = (0, 0, 0); studio.syncPlate() }
    }
}

extension View {
    func optionRow() -> some View {
        self.font(Noir.font(13)).foregroundStyle(Noir.text2).frame(height: 42)
    }
}

// MARK: 6.1 Token limit

private struct LimitView: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        @Bindable var studio = studio
        let kept = studio.keptCount
        VStack(alignment: .leading, spacing: 20) {
            Eyebrow(text: "Stopped at the limit · nothing is lost")
            EngravedText(text: "Incomplete.", size: 96, weight: .heavy, lit: true)
            FileMeta(title: "\(kept.grouped) path\(kept == 1 ? "" : "s") drawn before the limit",
                     detail: "The \(studio.route == .image ? "image" : "painting") had more to draw than the \(studio.runMaxTokens.grouped)-token limit allowed.")
            Receipt(items: receiptItems(studio))
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Limit for the next try").font(Noir.font(12)).foregroundStyle(Noir.text2)
                    Spacer()
                    TokenField(value: $studio.nextLimit)
                }
                LimitSlider(value: $studio.nextLimit, from: studio.runMaxTokens)
            }
            .frame(width: 440)
            HStack(spacing: 10) {
                Button { studio.retryLonger() } label: {
                    HStack(spacing: 10) { Text("Try again with \(studio.nextLimit.grouped) tokens"); KeyHint(keys: "⌘↩", dark: true) }
                }
                .buttonStyle(PillPrimary(height: 41, size: 14))
                Button("Keep \(kept.grouped) path\(kept == 1 ? "" : "s")") { studio.keep() }
                    .buttonStyle(PillSecondary(height: 40, size: 13))
                    .disabled(kept == 0)
            }
            Text(timeLine).font(Noir.font(13)).foregroundStyle(Noir.text3)
        }
    }

    private var timeLine: String {
        let rate = studio.rate > 1 ? studio.rate : 100
        var s = "\(studio.nextLimit.grouped) tokens can take up to \(formatDuration(Double(studio.nextLimit) / rate)) on this Mac."
        if studio.nextLimit > 32_768 { s += " Past 32,768 the model may drift." }
        return s
    }
}

private struct LimitSlider: View {
    @Binding var value: Int
    let from: Int
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let lo = Double(from), hi = Double(Studio.tokenLimit)
            let f = hi > lo ? (Double(value) - lo) / (hi - lo) : 1
            ZStack(alignment: .topLeading) {
                Capsule().fill(Noir.track).frame(height: 6)
                Capsule().fill(Noir.text1).frame(width: max(6, w * f), height: 6)
                Circle().fill(Noir.fillPrimary).frame(width: 18, height: 18).shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: w * f - 9, y: -6)
                Text("stopped at \(from.grouped)").font(Noir.font(10)).foregroundStyle(Noir.text3).offset(y: 20)
                ForEach([50_000, 75_000, 100_000].filter { Double($0) > lo + (hi - lo) * 0.25 }, id: \.self) { v in
                    // Fixed-width slots instead of alignment guides, which would widen the slider.
                    Text("\(v / 1000)k").font(Noir.font(10)).foregroundStyle(Noir.text3).lineLimit(1)
                        .frame(width: 40, alignment: v == 100_000 ? .trailing : .center)
                        .offset(x: v == 100_000 ? w - 40 : w * (Double(v) - lo) / (hi - lo) - 20, y: 20)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let v = lo + (hi - lo) * min(max(d.location.x / w, 0), 1)
                value = max(from, min(Studio.tokenLimit, Int((v / 1000).rounded()) * 1000))
            })
        }
        .frame(height: 40)
    }
}

// MARK: 6.2 Interrupted

private struct InterruptedView: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        let split = Studio.splitAtLastShape(studio.svgText)
        let kept = split.count
        VStack(alignment: .leading, spacing: 20) {
            Eyebrow(text: "Interrupted · \(kept.grouped) path\(kept == 1 ? "" : "s") kept")
            EngravedText(text: "Interrupted.", size: 96, weight: .heavy, lit: true)
            FileMeta(title: split.cut != nil ? "The drawing broke off in path \(kept + 1)" : "The drawing stopped before the SVG was finished",
                     detail: studio.failMessage.isEmpty
                        ? "We closed the SVG after path \(kept), so everything drawn is valid and editable."
                        : studio.failMessage)
            Receipt(items: receiptItems(studio))
            cutExcerpt(split)
            HStack(spacing: 10) {
                Button { studio.newSeed() } label: {
                    HStack(spacing: 10) { Text("Try again with a new seed"); KeyHint(keys: "⌘R", dark: true) }
                }
                .buttonStyle(PillPrimary(height: 41, size: 14))
                Button("Keep \(kept.grouped) path\(kept == 1 ? "" : "s")") { studio.keep() }
                    .buttonStyle(PillSecondary(height: 40, size: 13))
                    .disabled(kept == 0)
            }
            AgainRow(lead: studio.runSeed.map { "Seed \($0) would break in the same place." } ?? "The same seed would break in the same place.", newSeed: false)
        }
    }

    @ViewBuilder private func cutExcerpt(_ split: (closed: String?, count: Int, cut: String?)) -> some View {
        let lines = Studio.codeTail(studio.svgText, count: 2)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    let isCut = i == lines.count - 1 && split.cut != nil
                    excerptLine(l.0, l.1, tag: isCut ? "cut off" : nil, strong: isCut)
                }
                excerptLine((lines.last?.0 ?? 0) + 1, "</svg>", tag: "closed for you", strong: false)
            }
            .frame(width: 460)
        }
    }

    private func excerptLine(_ n: Int, _ code: String, tag: String?, strong: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(n)").font(Noir.mono(11)).foregroundStyle(Noir.text3).frame(width: 24, alignment: .trailing)
            Text(code).font(Noir.mono(11)).foregroundStyle(strong ? Noir.text1 : tag != nil ? Noir.text2 : Noir.text3).lineLimit(1)
            Spacer(minLength: 4)
            if let tag {
                Text(tag).font(Noir.font(10, .semibold)).foregroundStyle(Noir.text2)
                    .padding(.horizontal, 7).frame(height: 18)
                    .overlay(Capsule().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            }
        }
        .padding(.horizontal, 8).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: Noir.radiusXS).fill(strong ? Noir.selectedTint : .clear))
    }
}

// MARK: Shared pieces

struct FileMeta: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Noir.font(17, .semibold)).foregroundStyle(Noir.text1).lineLimit(2)
            Text(detail).font(Noir.font(14)).foregroundStyle(Noir.text2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Receipt: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 16) {
            ForEach(items, id: \.self) { s in
                HStack(spacing: 6) {
                    Image(systemName: s.contains("skipped") ? "minus" : "checkmark").font(.system(size: 9, weight: .bold))
                    Text(s)
                }
                .font(Noir.font(13)).foregroundStyle(Noir.text3)
            }
        }
    }
}

/// Offered when the check finds parts of the source missing from the SVG (GapFix.swift).
/// Hovering it outlines those parts on the plate.
private struct GapRow: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        Group {
            if studio.fixing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(Noir.text1)
                    Text(studio.fixTotal > 1 ? "Tracing the missing pieces · \(studio.fixStep) of \(studio.fixTotal)" : "Tracing the missing piece")
                        .font(Noir.font(13)).foregroundStyle(Noir.text2).monospacedDigit()
                    Button { studio.stop() } label: { HStack(spacing: 6) { Text("Stop"); KeyHint(keys: "esc") } }
                        .buttonStyle(LinkStyle(size: 13, color: Noir.text1))
                }
            } else if let last = studio.lastFix {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Noir.text1)
                    Text("Fixed \(last.count) area\(last.count == 1 ? "" : "s").").font(Noir.font(13)).foregroundStyle(Noir.text2)
                    Button("Undo") { studio.undoFix() }.buttonStyle(LinkStyle(size: 13, color: Noir.text1))
                    if studio.canFixGaps {
                        Button("Fix more") { studio.fixGaps() }.buttonStyle(LinkStyle(size: 13, color: Noir.text1))
                    }
                }
            } else if studio.canFixGaps {
                HStack(spacing: 14) {
                    Text("Something doesn't look quite right.").font(Noir.font(13)).foregroundStyle(Noir.text2)
                    Button { studio.fixGaps() } label: { HStack(spacing: 6) { Text("Fix it"); KeyHint(keys: "⌥⌘F") } }
                        .buttonStyle(PillSecondary(height: 32, size: 13))
                        .help("Trace the parts that look missing again, on their own, and fit them in")
                }
                .contentShape(Rectangle())
                .onHover { studio.showGaps = $0 }
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .animation(Motion.settle(Motion.base), value: studio.canFixGaps)
        .animation(Motion.settle(Motion.base), value: studio.lastFix?.count)
    }
}

private struct AgainRow: View {
    @Environment(Studio.self) private var studio
    let lead: String
    let newSeed: Bool
    var body: some View {
        HStack(spacing: 14) {
            Text(lead).font(Noir.font(13)).foregroundStyle(Noir.text3)
            if studio.canTraceAgain {
                Button { studio.traceAgain() } label: { HStack(spacing: 6) { Text("Trace again"); KeyHint(keys: "⇧⌘R") } }
                    .buttonStyle(LinkStyle(size: 13, color: Noir.text1))
                    .help("Keep this painting and trace it to SVG again")
            }
            if newSeed {
                Button { studio.newSeed() } label: { HStack(spacing: 6) { Text(studio.route == .image ? "New seed" : "Paint again"); KeyHint(keys: "⌘R") } }
                    .buttonStyle(LinkStyle(size: 13, color: Noir.text1))
            }
            Button("Edit prompt") { studio.editPrompt() }
                .buttonStyle(LinkStyle(size: 13, color: Noir.text1))
        }
    }
}

// MARK: Bottom bar

private struct BottomBar: View {
    @Environment(Studio.self) private var studio

    var body: some View {
        HStack(spacing: 20) {
            if studio.isRunning {
                Button { studio.stop() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill").font(.system(size: 9))
                        Text(studio.phase == .drawing && studio.shapes > 0 ? "Stop · keep the \(studio.shapes) shapes" : "Stop")
                        KeyHint(keys: "esc")
                    }
                }
                .buttonStyle(PillSecondary(height: 32, size: 13))
            } else {
                Button { studio.newGraphic() } label: {
                    HStack(spacing: 8) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)); Text("New graphic"); KeyHint(keys: "⌘N") }
                }
                .buttonStyle(PillSecondary(height: 32, size: 13))
            }
            Text(routeText).font(Noir.font(12)).foregroundStyle(Noir.text3)
            Spacer()
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                HStack(spacing: 18) {
                    ForEach(stats, id: \.self) { Text($0) }
                }
                .font(Noir.mono(12)).foregroundStyle(Noir.text3)
            }
        }
        .padding(.horizontal, 40)
        .frame(height: 64)
        .hairline(.top)
    }

    private var routeText: String {
        let suffix: String
        switch studio.phase {
        case .done: suffix = studio.stoppedEarly ? " · stopped early" : " · finished"
        case .limit: suffix = " · stopped at the limit"
        case .broken: suffix = " · interrupted"
        case .review: suffix = " · waiting for you"
        default: suffix = ""
        }
        return studio.runRouteText + suffix
    }

    private var stats: [String] {
        var s: [String] = []
        let elapsed = studio.runStarted.map { Date().timeIntervalSince($0) } ?? 0
        switch studio.phase {
        case .painting:
            s.append(formatSeconds(elapsed))
            if let seed = studio.runSeed { s.append("seed \(seed)") }
        case .reading:
            s.append(formatSeconds(elapsed))
            if studio.route == .image { s.append("\(Int(studio.imageSize.width)) × \(Int(studio.imageSize.height)) image") }
        case .drawing:
            s.append("\(studio.tokens.grouped) tok · \(Int(studio.rate)) tok/s")
            s.append(formatSeconds(elapsed))
        default:
            if studio.tokens > 0 { s.append("\(studio.tokens.grouped) tok · \(Int(studio.rate)) tok/s") }
            let total = (studio.paintSeconds ?? 0) + (studio.readSeconds ?? 0) + (studio.seconds ?? 0)
            if total > 0 { s.append(formatSeconds(total)) }
        }
        if studio.peakGB > 0 { s.append(String(format: "%.1f GB peak", studio.peakGB)) }
        return s
    }
}
