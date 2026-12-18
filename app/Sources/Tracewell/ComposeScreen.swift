import AppKit
import SwiftUI

// MARK: - 2.1–2.6 Compose

struct ComposeScreen: View {
    @Environment(Studio.self) private var studio
    @FocusState private var promptFocused: Bool
    @State private var arcOpen = false
    @State private var settingsOpen = false
    @State private var menu: ChoiceKind?
    @State private var shown = false

    enum ChoiceKind { case look, speed, shape, seed, preset, tokens }

    var imageOnly: Bool { studio.plannedRoute == .image || (studio.words.isEmpty && studio.refs.count == 1) }

    var body: some View {
        @Bindable var studio = studio
        VStack(spacing: 0) {
            GeometryReader { g in
                let width = min(1200, g.size.width - 120)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 24)
                    promptBlock(width: width)
                        .zIndex(arcOpen ? 5 : 2)   // the open fan spreads over the sentence below
                    sentence
                        .padding(.top, 34)
                        .opacity(arcOpen ? 0.18 : 1)
                        .zIndex(menu != nil ? 3 : 1)
                    actionRow
                        .padding(.top, 34)
                        .opacity(arcOpen ? 0.18 : 1)
                        .zIndex(settingsOpen ? 4 : 0)
                    Spacer(minLength: 24)
                }
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(Motion.settle(Motion.base), value: arcOpen)

            if studio.history.items.isEmpty {
                Text("Or drop an image anywhere in this window · ⌘V to paste")
                    .font(Noir.font(12)).foregroundStyle(Noir.text3)
                    .frame(height: 47)
                    .frame(maxWidth: .infinity)
                    .hairline(.top)
            } else {
                HistoryStrip()
                    .opacity(studio.historyOpen ? 0 : 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { menu = nil; settingsOpen = false }
        .onAppear {
            promptFocused = true
            withAnimation(Motion.settle(Motion.gentle)) { shown = true }
            studio.takePendingOpen()   // adding an image doesn't need the models loaded
        }
        .onChange(of: studio.composeFocus) { _, _ in promptFocused = true }
    }

    // MARK: Prompt block

    private func promptBlock(width: CGFloat) -> some View {
        @Bindable var studio = studio
        let words = studio.prompt
        let placeholder = studio.refs.count == 1 && words.isEmpty
            ? "Add words to repaint it, or leave this empty to trace the image as it is."
            : "What should we draw next?"
        let size: CGFloat = words.isEmpty ? (studio.refs.count == 1 ? 44 : 68) : (words.count < 56 ? 68 : words.count < 110 ? 52 : 40)
        return VStack(alignment: .leading, spacing: 14) {
            Eyebrow(text: "Describe it, add an image, or both")
            HStack(alignment: .top, spacing: 32) {
                ImageSlot(arcOpen: $arcOpen)
                    .zIndex(2)
                ZStack(alignment: .topLeading) {
                    if words.isEmpty {
                        Text(placeholder)
                            .font(.system(size: size, weight: .bold))
                            .tracking(-size * 0.025)
                            .foregroundStyle(Noir.text3)
                            .lineSpacing(-size * 0.12)
                            .fixedSize(horizontal: false, vertical: true)
                            .allowsHitTesting(false)
                            .padding(.leading, 5)
                    }
                    TextEditor(text: $studio.prompt)
                        .font(.system(size: size, weight: .bold))
                        .foregroundStyle(Noir.text1)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                        .focused($promptFocused)
                        .textEditorStyle(.plain)
                        .animation(Motion.settle(Motion.base), value: size)
                }
                .frame(maxWidth: .infinity, minHeight: 148, maxHeight: 230, alignment: .topLeading)
                .opacity(arcOpen ? 0.18 : 1)
                .animation(Motion.settle(Motion.base), value: arcOpen)
            }
        }
        .frame(width: width, alignment: .leading)
        .opacity(shown ? 1 : 0)
    }

    // MARK: Settings sentence

    @ViewBuilder private var sentence: some View {
        @Bindable var studio = studio
        if imageOnly {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Word("trace it as \(studio.preset.article)")
                Choice(text: studio.preset.title.lowercased(), caption: "Temperature \(fmtTemp(studio.temperature))", open: menu == .preset) { toggle(.preset) } menu: {
                    ChoiceList(options: Studio.Preset.allCases.map { ($0, $0.title, "Temperature \(fmtTemp($0.temperature))") },
                               selected: studio.preset) { studio.temperature = $0.temperature; menu = nil }
                }
                Word("in up to")
                Choice(text: "\(studio.maxTokens.grouped) tokens", caption: "Max \(Studio.tokenLimit.grouped)", open: menu == .tokens) { toggle(.tokens) } menu: {
                    ChoiceList(options: [4000, 8000, 16000, 32000, 64000, 100_000].map { ($0, "\($0.grouped) tokens", $0 > 32768 ? "Past what it was trained on" : "") },
                               selected: studio.maxTokens) { studio.maxTokens = $0; menu = nil }
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Word(studio.look.lead)
                Choice(text: studio.look.phrase, caption: lookCaption, open: menu == .look) { toggle(.look) } menu: {
                    ChoiceList(options: Look.allCases.map { ($0, $0.title, $0.hint) }, selected: studio.look) { studio.look = $0; menu = nil }
                }
                Word(",", tight: true)
                Choice(text: studio.speed.rawValue, caption: "\(studio.speed.pixels) px · about \(Int(studio.speed.seconds)) s", open: menu == .speed) { toggle(.speed) } menu: {
                    ChoiceList(options: Speed.allCases.map { ($0, $0.title, "\($0.pixels) px · about \(Int($0.seconds)) s") }, selected: studio.speed) { studio.speed = $0; menu = nil }
                }
                Word("detail,")
                Choice(text: studio.shape.rawValue, caption: studio.shape.ratio, open: menu == .shape) { toggle(.shape) } menu: {
                    ChoiceList(options: CanvasShape.allCases.map { ($0, $0.rawValue.capitalized, $0.ratio) }, selected: studio.shape) { studio.shape = $0; menu = nil }
                }
                Word(", seed", tight: true)
                Choice(text: studio.fixedSeed.map(String.init) ?? "random",
                       caption: studio.lastSeed.map { "Last used \($0)" } ?? "A new one each time", open: menu == .seed) { toggle(.seed) } menu: {
                    SeedMenu { menu = nil }
                }
            }
        }
    }

    private var lookCaption: String {
        if studio.refs.contains(where: { $0.role == .subject }) && !studio.words.isEmpty { return "Keeps your image’s subject" }
        return Look.allCases.filter { $0 != studio.look }.map(\.title).joined(separator: " · ")
    }

    private func toggle(_ k: ChoiceKind) {
        settingsOpen = false
        withAnimation(Motion.settle(Motion.base)) { menu = menu == k ? nil : k }
    }

    // MARK: Action row

    private var actionRow: some View {
        @Bindable var studio = studio
        return HStack(spacing: 22) {
            Button { studio.primary() } label: {
                HStack(spacing: 12) {
                    Text(imageOnly ? "Trace to SVG" : "Generate")
                    KeyHint(keys: "⌘↩", dark: true)
                }
            }
            .buttonStyle(PillPrimary(height: 51, size: 16))
            .disabled(studio.plannedRoute == nil)

            RouteChips(steps: studio.routeSteps, dim: studio.plannedRoute == nil)
            Spacer()
            Button { withAnimation(Motion.settle(Motion.base)) { menu = nil; settingsOpen.toggle() } } label: {
                Text(settingsLink)
                    .padding(.horizontal, 10).frame(height: 31)
                    .background(Capsule().fill(settingsOpen ? Noir.surface2 : .clear))
            }
            .buttonStyle(LinkStyle(size: 12, color: settingsOpen ? Noir.text1 : Noir.text3))
            .overlay(alignment: .bottomTrailing) {
                if settingsOpen {
                    SVGSettingsPanel()
                        .offset(y: -44)
                        .transition(.scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity))
                        .fixedSize()
                        .alignmentGuide(.bottom) { $0[.bottom] }
                }
            }
        }
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 8)
    }

    private var settingsLink: String {
        if imageOnly, let r = studio.refs.first {
            return "\(Int(r.size.width)) × \(Int(r.size.height)) \((r.name as NSString).pathExtension.uppercased()) · read at 2,048 px"
        }
        return "\(studio.autoConvert ? "Auto-convert" : "Review first") · \(studio.preset.title) \(fmtTemp(studio.temperature)) · \(studio.maxTokens.grouped) tokens"
    }
}

func fmtTemp(_ t: Double) -> String {
    t == 0 ? "0" : String(format: "%g", (t * 100).rounded() / 100)
}

extension Studio {
    var preset: Preset { Preset.nearest(temperature) }
}

extension Look {
    /// "as a flat illustration", "as line art", "with no style"
    var lead: String {
        switch self {
        case .flat, .sticker: "as a"
        case .icon: "as an"
        case .line: "as"
        case .none: "with"
        }
    }
    var phrase: String { title.lowercased() }
    var hint: String {
        switch self {
        case .flat: "3–5 flat colours, bold outlines"
        case .icon: "2–3 colours, reads at small sizes"
        case .line: "Black lines only"
        case .sticker: "Rounded, thick outline"
        case .none: "Your words exactly as typed"
        }
    }
}

extension CanvasShape {
    var ratio: String { self == .square ? "1 : 1" : self == .landscape ? "7 : 4" : "4 : 7" }
}

// MARK: - Sentence pieces

struct Word: View {
    let text: String
    var tight = false
    init(_ text: String, tight: Bool = false) { self.text = text; self.tight = tight }
    var body: some View {
        Text(text).font(Noir.font(26, .medium)).foregroundStyle(Noir.text3)
            .padding(.leading, tight ? -8 : 0)
    }
}

/// A word in the settings sentence you can change. Its caption sits underneath; its menu drops below.
struct Choice<Menu: View>: View {
    let text: String
    let caption: String
    let open: Bool
    let action: () -> Void
    @ViewBuilder let menu: () -> Menu
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Baseline-aligned so the whole sentence reads on one line: the word's baseline is the
            // Choice's baseline, and the chevron sits at the word's x-height middle.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text).font(Noir.font(26, .semibold)).foregroundStyle(Noir.text1).lineLimit(1).fixedSize()
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(hover || open ? Noir.text2 : Noir.text3)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 8 }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(hover || open ? Noir.text2 : Noir.hairlineStrong).frame(height: 1).offset(y: 3)
            }
            Text(caption).font(Noir.font(11)).foregroundStyle(Noir.text3).lineLimit(1).fixedSize()
                .padding(.top, 4)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
        .overlay(alignment: .topLeading) {
            if open {
                menu()
                    .offset(y: 56)
                    .transition(.scale(scale: 0.96, anchor: .top).combined(with: .opacity))
            }
        }
        .zIndex(open ? 10 : 0)
        .animation(Motion.settle(Motion.base), value: open)
    }
}

struct ChoiceList<T: Hashable>: View {
    let options: [(T, String, String)]
    let selected: T
    let pick: (T) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(options, id: \.0) { value, title, detail in
                ChoiceRow(title: title, detail: detail, on: value == selected) { pick(value) }
            }
        }
        .padding(6)
        .frame(width: 280)
        .glassPanel(radius: Noir.radiusMD)
    }
}

struct ChoiceRow: View {
    let title: String
    let detail: String
    let on: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(on ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Noir.font(13, on ? .semibold : .medium)).foregroundStyle(Noir.text1)
                if !detail.isEmpty { Text(detail).font(Noir.font(11)).foregroundStyle(Noir.text3) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Noir.radiusSM).fill(hover ? Noir.surface3 : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

struct SeedMenu: View {
    @Environment(Studio.self) private var studio
    let close: () -> Void
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ChoiceRow(title: "Random", detail: "A new seed each time", on: studio.fixedSeed == nil) { studio.fixedSeed = nil; close() }
            if let last = studio.lastSeed {
                ChoiceRow(title: "Reuse \(last)", detail: "Paint the same image again", on: studio.fixedSeed == last) { studio.fixedSeed = last; close() }
            }
            HStack(spacing: 8) {
                TextField("Type a seed", text: $text)
                    .textFieldStyle(.plain)
                    .font(Noir.mono(12))
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: Noir.radiusSM).fill(Noir.surface1))
                    .overlay(RoundedRectangle(cornerRadius: Noir.radiusSM).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                    .onSubmit(apply)
                Button("Use", action: apply).buttonStyle(PillSecondary(height: 30, size: 12))
            }
            .padding(8)
        }
        .padding(6)
        .frame(width: 280)
        .glassPanel(radius: Noir.radiusMD)
    }
    private func apply() {
        if let n = Int(text.trimmingCharacters(in: .whitespaces)), n >= 0 { studio.fixedSeed = n; close() }
    }
}

// MARK: - Image slot (2.1, 2.3, 2.5)

struct ImageSlot: View {
    @Environment(Studio.self) private var studio
    @Binding var arcOpen: Bool
    @State private var hover = false
    @State private var drawn: CGFloat = 0

    var body: some View {
        ZStack {
            switch studio.refs.count {
            case 0: empty
            case 1: single(studio.refs[0])
            default: stack
            }
        }
        .frame(width: 148, height: 148)
        .onAppear { withAnimation(Motion.settle(0.28)) { drawn = 1 } }
    }

    private var empty: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous).fill(hover ? Noir.surface1 : .clear)
            DashedRoundRect(radius: Noir.radiusMD, color: hover ? Noir.text3 : Noir.hairlineStrong, trim: drawn)
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 16, weight: .light)).foregroundStyle(Noir.text2)
                    .padding(.bottom, 6)
                Text("Add an image").font(Noir.font(12, .medium)).foregroundStyle(Noir.text2)
                Text("Drop · Paste · ⌘O").font(Noir.font(11)).foregroundStyle(Noir.text3)
            }
        }
        .scaleEffect(drawn == 1 ? 1 : 0.94)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { studio.openPanel() }
    }

    private func single(_ ref: Studio.RefImage) -> some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: ref.thumb).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 148, height: 148)
                .clipShape(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                .overlay(alignment: .bottomLeading) {
                    Text(ref.name).font(Noir.font(10, .semibold)).foregroundStyle(Noir.text1).lineLimit(1)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .padding(8)
                }
            RemoveButton { studio.removeRef(ref.id) }.padding(6).opacity(hover ? 1 : 0.85)
            AddMoreButton().offset(x: 8, y: 122).opacity(hover ? 1 : 0)
        }
        .onHover { hover = $0 }
    }

    /// 2.3 → 2.4: the fanned stack. Hovering it swings the cards behind into an arc (see ImageFan).
    private var stack: some View {
        Color.clear
            .overlay(alignment: .topLeading) { ImageFan(open: $arcOpen) }
    }
}

struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Noir.text1)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.72)))
                .overlay(Circle().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Remove")
    }
}

struct AddMoreButton: View {
    @Environment(Studio.self) private var studio
    var body: some View {
        Button { studio.openPanel() } label: {
            Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Noir.text1)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Noir.surface3))
                .overlay(Circle().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Add another image (up to \(Studio.maxRefs))")
    }
}

// MARK: - 2.4 Image fan

/// The stack of reference images (2.3), which opens into the arc (2.4) on hover intent.
/// Motion follows the guide's "Image stack → arc" timeline (8.x): 120 ms rest before anything moves,
/// cards spring along a 1,200 pt arch 30 ms apart from the centre outward. Closing is quicker than the
/// guide's 240 ms grace + ease-in exit, which felt laggy: 120 ms grace, then an ease-out return. The front card stays where it is and simply joins the arch.
struct ImageFan: View {
    @Environment(Studio.self) private var studio
    @Binding var open: Bool
    @State private var hovered: UUID?
    @State private var addHover = false
    @State private var pending: Task<Void, Never>?

    private let side: CGFloat = 148         // the stack
    private let cardSide: CGFloat = 216     // a card in the arc
    private let radius: CGFloat = 1200
    private let spacing: CGFloat = 205      // card centre to card centre
    private let pad: CGFloat = 96           // room around the cards for the hover area

    /// Front card first, then the ones behind it, then the add card.
    private var order: [Studio.RefImage] { studio.refs.reversed() }
    private var canAdd: Bool { studio.refs.count < Studio.maxRefs }
    private var slots: Int { order.count + (canAdd ? 1 : 0) }
    private var middle: Double { Double(slots - 1) / 2 }

    /// Slot i on the arch, as an offset from the stack, and its tilt. The arch's crown is the middle of the run.
    private func arc(_ i: Int) -> (x: CGFloat, y: CGFloat, angle: Double) {
        func theta(_ k: Double) -> Double { asin(max(-0.9, min(0.9, (k - middle) * Double(spacing / radius)))) }
        let t = theta(Double(i)), t0 = theta(0)
        let r = Double(radius)
        return (CGFloat(r * (sin(t) - sin(t0))) + 20, CGFloat(r * (cos(t0) - cos(t))) + 6, t * 180 / .pi)
    }

    /// The closed stack (2.3): front card inset and smaller, the rest tilted behind it.
    private func rest(_ i: Int) -> (x: CGFloat, y: CGFloat, angle: Double, scale: CGFloat) {
        switch i {
        case 0: return (0, 0, 0, 120 / 148)
        case 1: return (8, 2, 16, 143 / 148)
        case 2: return (-6, 4, -12, 138 / 148)
        default: return (2, 2, i % 2 == 0 ? 6 : -6, 132 / 148)
        }
    }

    /// Open: the centre leads and the ends follow. Close: the reverse.
    private func delay(_ i: Int) -> Double {
        let fromCentre = abs(Double(i) - middle).rounded(.down)
        let outer = middle.rounded(.down)
        return Motion.reduce ? 0 : (open ? 0.03 * fromCentre : 0.015 * (outer - fromCentre))
    }

    var body: some View {
        let last = arc(slots - 1)
        let grow = cardSide / side
        ZStack(alignment: .topLeading) {
            ForEach(Array(order.enumerated()).reversed(), id: \.element.id) { i, ref in
                let a = arc(i), r = rest(i), lifted = open && hovered == ref.id
                card(ref, front: i == 0, lifted: lifted)
                    .scaleEffect(open ? grow * (lifted ? 1.06 : 1) : r.scale)
                    .rotationEffect(.degrees(open ? a.angle : r.angle))
                    .offset(x: pad + (open ? a.x : r.x), y: pad + (open ? a.y - (lifted ? 6 : 0) : r.y))
                    .zIndex(lifted ? 20 : Double(slots - i))
                    .animation(open ? Motion.lift.delay(delay(i)) : Motion.settle(Motion.base).delay(delay(i)), value: open)
                    .animation(Motion.lift, value: lifted)
                    .transition(.scale(scale: 0.85).combined(with: .opacity).animation(Motion.exit(0.16)))
            }
            if canAdd {
                let a = arc(slots - 1)
                addCard
                    .scaleEffect(open ? grow * (addHover ? 1.06 : 1) : 0.7)
                    .rotationEffect(.degrees(open ? a.angle : 0))
                    .offset(x: pad + (open ? a.x : 0), y: pad + (open ? a.y - (addHover ? 6 : 0) : 0))
                    .opacity(open ? 1 : 0)
                    .allowsHitTesting(open)
                    .animation(open ? Motion.lift.delay(delay(slots - 1)) : Motion.settle(Motion.quick), value: open)
                    .animation(Motion.lift, value: addHover)
            }
            // Closed-state chrome: count badge and quick add.
            Group {
                HStack(spacing: 5) {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 10, weight: .semibold))
                    Text("\(studio.refs.count)").font(Noir.font(12, .bold)).contentTransition(.numericText())
                }
                .foregroundStyle(Noir.onPrimary)
                .padding(.horizontal, 9).frame(height: 26)
                .background(Capsule().fill(Noir.fillPrimary))
                .offset(x: pad + 110, y: pad + 118)
                if canAdd { AddMoreButton().offset(x: pad + 112, y: pad - 6) }
            }
            .opacity(open ? 0 : 1)
            .allowsHitTesting(!open)
            .animation(Motion.settle(Motion.quick), value: open)
        }
        // Laid out with room all round so the hover area can cover the arch; closed, only the stack counts.
        .frame(width: (open ? last.x + side : side) + pad * 2, height: side + pad * 2, alignment: .topLeading)
        .contentShape(InsetRect(inset: open ? 0 : pad))
        .onHover { inside in set(inside) }
        .offset(x: -pad, y: -pad)
    }

    /// Hover intent: open after the pointer rests 120 ms; close after it has been away 240 ms.
    private func set(_ inside: Bool) {
        pending?.cancel()
        guard inside != open else { return }
        pending = Task { @MainActor in
            // Leaving: a short grace so overshooting a card doesn't collapse it, then a fast-start return.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            open = inside
            if !inside { hovered = nil }
        }
    }

    private func card(_ ref: Studio.RefImage, front: Bool, lifted: Bool) -> some View {
        Image(nsImage: ref.thumb).resizable().aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous)
                .strokeBorder(front || open ? Noir.hairlineStrong : Color.black.opacity(0.6), lineWidth: 1 / (open ? cardSide / side : 1)))
            .shadow(color: .black.opacity(lifted ? 0.6 : 0.42), radius: lifted ? 14 : open ? 9 : 6, y: lifted ? 9 : open ? 5 : 3)
            .overlay(alignment: .topTrailing) {
                if lifted {
                    RemoveButton { studio.removeRef(ref.id) }
                        .scaleEffect(side / cardSide)          // stays 26 pt once the card has grown
                        .padding(4)
                        .transition(.scale(scale: 0.6).combined(with: .opacity).animation(Motion.snap.delay(0.06)))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if lifted {
                    Button { studio.toggleRole(ref.id) } label: {
                        Text(ref.role == .subject ? "SUBJECT" : "STYLE").font(Noir.font(9, .bold)).tracking(0.8)
                            .foregroundStyle(Noir.text1)
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(Capsule().fill(Color.black.opacity(0.7)))
                    }
                    .buttonStyle(.plain)
                    .scaleEffect(side / cardSide, anchor: .bottomLeading)
                    .help(ref.role == .subject ? "Used for what's in the picture. Click to use it for style instead."
                                               : "Used for the art style. Click to use it for what's in the picture.")
                    .padding(6)
                    .transition(.opacity.animation(Motion.snap.delay(0.06)))
                }
            }
            .onHover { h in if h { hovered = ref.id } else if hovered == ref.id { hovered = nil } }
    }

    private var addCard: some View {
        VStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 13, weight: .light)).foregroundStyle(Noir.text2).padding(.bottom, 3)
            Text("Add image").font(Noir.font(10, .semibold)).foregroundStyle(Noir.text1)
            Text("Up to \(Studio.maxRefs) · ⌘O").font(Noir.font(8)).foregroundStyle(Noir.text3)
        }
        .frame(width: side, height: side)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous).fill(Noir.surface1))
        .overlay(DashedRoundRect(radius: Noir.radiusMD, color: addHover ? Noir.text3 : Noir.hairlineStrong, trim: open ? 1 : 0)
            .animation(open ? Motion.ink(0.26).delay(0.12 + delay(slots - 1)) : .linear(duration: 0), value: open))
        .contentShape(Rectangle())
        .onHover { addHover = $0 }
        .onTapGesture { studio.openPanel() }
    }
}

/// A rectangle inset on every side: the hover area of the closed stack inside the fan's larger frame.
struct InsetRect: Shape {
    var inset: CGFloat
    var animatableData: CGFloat { get { inset } set { inset = newValue } }
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: inset, dy: inset)) }
}

// MARK: - 2.6 SVG settings

struct SVGSettingsPanel: View {
    @Environment(Studio.self) private var studio

    var body: some View {
        @Bindable var studio = studio
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Eyebrow(text: "SVG settings")
                Spacer()
                Button("Reset to defaults") {
                    studio.autoConvert = true
                    studio.temperature = studio.look.temperature
                    studio.maxTokens = 8000
                }
                .buttonStyle(LinkStyle(size: 12))
            }
            Toggle(isOn: $studio.autoConvert) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Convert to SVG automatically").font(Noir.font(14, .semibold)).foregroundStyle(Noir.text1)
                    Text("Off: review the painted image before it's traced.").font(Noir.font(12)).foregroundStyle(Noir.text3)
                }
            }
            .toggleStyle(NoirSwitch())
            Rectangle().fill(Noir.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Temperature").font(Noir.font(14, .semibold)).foregroundStyle(Noir.text1)
                    Spacer()
                    Text(fmtTemp(studio.temperature)).font(Noir.mono(13)).foregroundStyle(Noir.text1)
                }
                HStack(spacing: 8) {
                    ForEach(Studio.Preset.allCases) { p in PresetCard(preset: p) }
                }
                NoirSlider(value: $studio.temperature, range: 0...1, step: 0.05, ticks: [0, 0.25, 0.6, 1], snapPoints: [0, 0.25, 0.6])
                Text("Lower copies shapes exactly; higher adds looser detail.").font(Noir.font(12)).foregroundStyle(Noir.text3)
            }
            Rectangle().fill(Noir.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Max length").font(Noir.font(14, .semibold)).foregroundStyle(Noir.text1)
                    Spacer()
                    TokenField(value: $studio.maxTokens)
                }
                TokenBar(limit: $studio.maxTokens, lastUsed: studio.history.items.first(where: { $0.tokens != nil })?.tokens)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: studio.maxTokens > 32_768 ? "exclamationmark.triangle" : "info.circle")
                        .font(.system(size: 11)).foregroundStyle(Noir.text3)
                    Text(studio.maxTokens > 32_768
                         ? "Past 32,768 the model may drift; a 100,000 run can use about 6 GB more memory."
                         : "Stops at \(studio.maxTokens.grouped) · up to \(Studio.tokenLimit.grouped)")
                        .font(Noir.font(12)).foregroundStyle(Noir.text3).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(24)
        .frame(width: 400)
        .glassPanel(radius: Noir.radiusLG)
        .onTapGesture {}
    }
}

struct PresetCard: View {
    @Environment(Studio.self) private var studio
    let preset: Studio.Preset
    @State private var hover = false

    var example: HistoryItem? {
        studio.history.items.first { $0.status == .done && Studio.Preset.nearest($0.temperature ?? -1) == preset && abs(($0.temperature ?? -1) - preset.temperature) < 0.05 }
    }

    var body: some View {
        let on = abs(studio.temperature - preset.temperature) < 0.001
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: Noir.radiusSM).fill(example == nil ? Noir.surface2 : .white)
                if let ex = example, let img = HistoryStore.shared.thumbnail(ex) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(6)
                } else {
                    Image(systemName: preset == .diagram ? "square.on.circle" : preset == .illustration ? "paintpalette" : "photo")
                        .font(.system(size: 22, weight: .light)).foregroundStyle(Noir.text2)
                }
            }
            .frame(height: 76)
            HStack(spacing: 4) {
                Text(preset.title).font(Noir.font(12, on ? .semibold : .medium)).foregroundStyle(on ? Noir.text1 : Noir.text2)
                    .lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
                Spacer(minLength: 0)
                Text(fmtTemp(preset.temperature)).font(Noir.mono(11)).foregroundStyle(Noir.text3).fixedSize()
            }
            Text(example.map { "\($0.shapes ?? 0) paths" } ?? (preset == .diagram ? "Exact shapes" : preset == .illustration ? "Balanced" : "Looser detail"))
                .font(Noir.font(10)).foregroundStyle(Noir.text3)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(on ? Noir.surface2 : hover ? Noir.surface1 : .clear))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(on ? Noir.text2 : Noir.hairline, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(Motion.snap) { studio.temperature = preset.temperature }; Haptic.alignment() }
    }
}

/// Thin Noir slider with ticks; snaps (with a haptic) when dragged near a snap point.
struct NoirSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.01
    var ticks: [Double] = []
    var snapPoints: [Double] = []
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { g in
            // The knob's centre travels between 9 and w − 9, so it never hangs past either end.
            let w = g.size.width, run = max(1, w - 18)
            let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = { (k: Double) in 9 + run * k }
            ZStack(alignment: .leading) {
                Capsule().fill(Noir.track).frame(height: height)
                Capsule().fill(Noir.text1).frame(width: max(height, x(f)), height: height)
                ForEach(ticks, id: \.self) { t in
                    Rectangle().fill(Noir.text3).frame(width: 1, height: 6)
                        .offset(x: x((t - range.lowerBound) / (range.upperBound - range.lowerBound)) - 0.5, y: 9)
                }
                Circle().fill(Noir.fillPrimary).frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: x(f) - 9)
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                var v = range.lowerBound + (range.upperBound - range.lowerBound) * min(max((d.location.x - 9) / run, 0), 1)
                v = (v / step).rounded() * step
                if let s = snapPoints.first(where: { abs($0 - v) < step * 0.75 }) {
                    if abs(value - s) > 0.0001 { Haptic.alignment() }
                    v = s
                }
                value = min(max(v, range.lowerBound), range.upperBound)
            })
        }
        .frame(height: 28)
    }
}

struct TokenField: View {
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(Noir.mono(13))
                .multilineTextAlignment(.trailing)
                .frame(width: 58)
                .focused($focused)
                .onSubmit(commit)
            Text("tokens").font(Noir.font(12)).foregroundStyle(Noir.text3)
        }
        .padding(.horizontal, 10).frame(height: 25)
        .background(RoundedRectangle(cornerRadius: Noir.radiusXS).fill(Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusXS).strokeBorder(focused ? Noir.text3 : Noir.hairlineStrong, lineWidth: 1))
        .onAppear { text = value.grouped }
        .onChange(of: value) { _, v in if !focused { text = v.grouped } }
        .onChange(of: focused) { _, f in if !f { commit() } }
    }
    private func commit() {
        let digits = text.filter(\.isNumber)
        if let n = Int(digits) { value = min(max(n, 256), Studio.tokenLimit) }
        text = value.grouped
    }
}

/// 0…100k bar: filled to the limit, with a small tick where the last result stopped.
struct TokenBar: View {
    @Binding var limit: Int
    var lastUsed: Int?
    var minimum = 256
    var labels: [(Double, String)] = [(0, "0"), (25_000, "25k"), (50_000, "50k"), (75_000, "75k"), (100_000, "100k")]

    var body: some View {
        GeometryReader { g in
            // Knob centre runs 8…w−8; labels sit at fixed-width slots, so nothing widens the bar.
            let w = g.size.width, max = Double(Studio.tokenLimit), run = Swift.max(1, w - 16)
            let x = { (v: Double) in 8 + run * v / max }
            ZStack(alignment: .topLeading) {
                Capsule().fill(Noir.track).frame(height: 6)
                Capsule().fill(Noir.text1).frame(width: Swift.max(6, x(Double(limit))), height: 6)
                if let u = lastUsed {
                    Capsule().fill(Noir.text2).frame(width: 2, height: 12)
                        .offset(x: x(Double(u)) - 1, y: -3)
                        .help("Your last result used \(u.grouped) tokens")
                }
                Circle().fill(Noir.fillPrimary).frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: x(Double(limit)) - 8, y: -5)
                ForEach(labels, id: \.0) { v, l in
                    let slot: CGFloat = 40
                    Text(l).font(Noir.font(10)).foregroundStyle(Noir.text3).lineLimit(1)
                        .frame(width: slot, alignment: v == 0 ? .leading : v == max ? .trailing : .center)
                        .offset(x: v == 0 ? 0 : v == max ? w - slot : x(v) - slot / 2, y: 20)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let v = Double(Studio.tokenLimit) * Swift.min(Swift.max((d.location.x - 8) / run, 0), 1)
                limit = Swift.max(minimum, Int((v / 1000).rounded()) * 1000)
            })
        }
        .frame(height: 44)
    }
}

// MARK: - History strip (2.1)

struct HistoryStrip: View {
    @Environment(Studio.self) private var studio
    @State private var hovered: UUID?
    @State private var drag: CGFloat = 0

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Eyebrow(text: "History")
                Text("\(studio.history.items.count) result\(studio.history.items.count == 1 ? "" : "s")").font(Noir.font(12)).foregroundStyle(Noir.text2)
            }
            .frame(width: 96, alignment: .leading)

            GeometryReader { g in
                let fit = max(1, Int((g.size.width + 6) / 62))
                HStack(spacing: 6) {
                    ForEach(Array(studio.history.items.prefix(fit).enumerated()), id: \.element.id) { i, it in
                        StripTile(item: it, hovered: $hovered)
                            .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity), removal: .opacity))
                    }
                }
                .frame(height: 56)
                .frame(maxHeight: .infinity)
                .animation(Motion.settle(0.24), value: studio.history.items.map(\.id))
            }
            .frame(height: 64)

            HStack(spacing: 8) {
                Button { studio.historyOpen = true; studio.historySearchFocus += 1 } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).frame(width: 36, height: 36)
                        .overlay(Circle().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                }
                .buttonStyle(LinkStyle(size: 12))
                .help("Search history ⌘F")
                Button { studio.toggleHistory() } label: {
                    HStack(spacing: 8) { Text("Show all"); KeyHint(keys: "⌘Y") }
                }
                .buttonStyle(PillSecondary(height: 32, size: 13))
            }
        }
        .padding(.horizontal, 40)
        .frame(height: 88)
        .hairline(.top)
        .offset(y: min(0, drag) * 0.3)
        .gesture(DragGesture(minimumDistance: 8).onChanged { drag = $0.translation.height }.onEnded { d in
            if d.translation.height < -30 { studio.historyOpen = true; Haptic.level() }
            withAnimation(Motion.snap) { drag = 0 }
        })
    }
}

struct StripTile: View {
    @Environment(Studio.self) private var studio
    let item: HistoryItem
    @Binding var hovered: UUID?
    var body: some View {
        let on = hovered == item.id
        Thumb(item: item, size: 56, radius: Noir.radiusSM)
            .overlay(alignment: .bottomTrailing) {
                if item.status == .incomplete {
                    Circle().fill(Noir.text2).frame(width: 6, height: 6).padding(5)
                }
            }
            .offset(y: on ? -4 : 0)
            .shadow(color: .black.opacity(on ? 0.5 : 0), radius: 8, y: 4)
            .animation(Motion.lift, value: on)
            .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
            .onTapGesture { studio.open(item) }
            .help(item.prompt ?? item.title)
    }
}

/// ⌘↩ and ⌘O while compose is on screen (the TextEditor would otherwise take ⌘↩ as a newline).
struct KeyCatcher: View {
    let primary: () -> Void
    let open: () -> Void
    var body: some View {
        ZStack {
            Button("", action: primary).keyboardShortcut(.return, modifiers: .command)
            Button("", action: open).keyboardShortcut("o", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
