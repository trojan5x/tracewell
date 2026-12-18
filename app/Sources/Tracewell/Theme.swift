import AppKit
import SwiftUI

/// Noir design tokens ($noir-* variables in the Pencil file). The interface is black and white;
/// only the user's artwork has colour.
enum Noir {
    static let bg = Color(hex: 0x000000)
    static let surface1 = Color(hex: 0x0E0E0F)
    static let surface2 = Color(hex: 0x161618)
    static let surface3 = Color(hex: 0x1F1F21)
    static let hairline = Color.white.opacity(0.08)
    static let hairlineStrong = Color.white.opacity(0.14)
    static let text1 = Color(hex: 0xF2F2F2)
    static let text2 = Color.white.opacity(0.55)
    static let text3 = Color.white.opacity(0.30)
    static let text4 = Color.white.opacity(0.12)   // phases that haven't started
    static let fillPrimary = Color(hex: 0xF2F2F2)
    static let onPrimary = Color.black
    static let glass = Color(hex: 0x1C1C1E).opacity(0.78)
    static let glassEdge = Color.white.opacity(0.10)
    static let scrim = Color.black.opacity(0.65)
    static let selectedTint = Color.white.opacity(0.06)
    static let track = Color.white.opacity(0.15)

    static let radiusXS: CGFloat = 6
    static let radiusSM: CGFloat = 8
    static let radiusMD: CGFloat = 12
    static let radiusLG: CGFloat = 16
    static let radiusPill: CGFloat = 999

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    /// noir-font-mono: code and numbers.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .bold) }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

// MARK: - Motion (board 8.2). Reference these, never raw numbers.

enum Motion {
    static let instant = 0.08, quick = 0.14, base = 0.22, gentle = 0.32, slow = 0.48

    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// With Reduce Motion on, moves and springs become 120 ms crossfades.
    private static func r(_ a: Animation) -> Animation { reduce ? .easeInOut(duration: 0.12) : a }

    static func settle(_ d: Double = base) -> Animation { r(.timingCurve(0.16, 1, 0.3, 1, duration: d)) }
    static func exit(_ d: Double = quick) -> Animation { r(.timingCurve(0.4, 0, 1, 1, duration: d)) }
    static func glide(_ d: Double = gentle) -> Animation { r(.timingCurve(0.65, 0, 0.35, 1, duration: d)) }
    static func ink(_ d: Double = 0.26) -> Animation { r(.timingCurve(0.45, 0.05, 0.25, 1, duration: d)) }
    static var lift: Animation { r(.spring(response: 0.31, dampingFraction: 0.78)) }
    static var drawer: Animation { r(.spring(response: 0.36, dampingFraction: 0.98)) }
    static var snap: Animation { r(.spring(response: 0.26, dampingFraction: 0.57)) }

    /// Lists enter as a wave: 24 ms per item, the first 8 only.
    static func stagger(_ i: Int, step: Double = 0.024) -> Double { reduce ? 0 : Double(min(i, 7)) * step }
}

enum Haptic {
    static func alignment() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    static func level() { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
    static func generic() { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
}

// MARK: - Text

struct Eyebrow: View {
    let text: String
    var color: Color = Noir.text3
    var body: some View {
        Text(text.uppercased())
            .font(Noir.font(10, .semibold))
            .tracking(1.8)
            .foregroundStyle(color)
    }
}

/// "⌘↩"-style hint. Hidden until ⌘ is held for 400 ms, unless `always`.
struct KeyHint: View {
    let keys: String
    var dark = false
    var always = true
    @Environment(KeyState.self) private var keyState
    var body: some View {
        Text(keys)
            .font(Noir.font(10.5, .medium))
            .foregroundStyle(dark ? Color.black.opacity(0.45) : Noir.text3)
            .opacity(always || keyState.commandHeld ? 1 : 0)
            .animation(.easeOut(duration: keyState.commandHeld ? Motion.quick : Motion.instant), value: keyState.commandHeld)
    }
}

/// Tracks whether ⌘ has been held for 400 ms (8.6: hold ⌘ to see every shortcut).
@Observable @MainActor
final class KeyState {
    static let shared = KeyState()
    var commandHeld = false
    var optionDown = false
    private var monitor: Any?
    private var pending: Task<Void, Never>?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            MainActor.assumeIsolated { self?.update(e.modifierFlags) }
            return e
        }
    }

    private func update(_ flags: NSEvent.ModifierFlags) {
        optionDown = flags.contains(.option)
        if flags.contains(.command) {
            guard pending == nil, !commandHeld else { return }
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { commandHeld = true }
            }
        } else {
            pending?.cancel(); pending = nil
            commandHeld = false
        }
    }
}

// MARK: - Buttons

/// White pill: the one primary action per view. Press 0.97 in 80 ms, snap back on release.
struct PillPrimary: ButtonStyle {
    var height: CGFloat = 36
    var size: CGFloat = 13
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Noir.font(size, .semibold))
            .foregroundStyle(Noir.onPrimary)
            .padding(.horizontal, height * 0.55)
            .frame(height: height)
            .background(Capsule().fill(Noir.fillPrimary.opacity(enabled ? (hover ? 1 : 0.94) : 0.3)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: Motion.instant) : Motion.snap, value: configuration.isPressed)
            .animation(.easeOut(duration: Motion.instant), value: hover)
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

/// Hairline pill for secondary actions.
struct PillSecondary: ButtonStyle {
    var height: CGFloat = 36
    var size: CGFloat = 12.5
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Noir.font(size, .medium))
            .foregroundStyle(Noir.text1.opacity(enabled ? 1 : 0.35))
            .padding(.horizontal, height * 0.42)
            .frame(height: height)
            .background(Capsule().fill(hover ? Noir.surface2 : Color.clear))
            .overlay(Capsule().strokeBorder(hover ? Noir.hairlineStrong.opacity(1.6) : Noir.hairlineStrong, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: Motion.instant) : Motion.snap, value: configuration.isPressed)
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

/// Text link: contrast goes up on hover (Noir has no colour to spend).
struct LinkStyle: ButtonStyle {
    var size: CGFloat = 12
    var color: Color = Noir.text2
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Noir.font(size, .medium))
            .foregroundStyle(hover ? Noir.text1 : color)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(.easeOut(duration: Motion.instant), value: hover)
    }
}

/// Small icon button for the title bar.
struct BarIconStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Noir.font(12, .medium))
            .foregroundStyle(hover ? Noir.text1 : Noir.text2)
            .padding(.horizontal, 6).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Noir.radiusXS).fill(hover ? Noir.surface2 : .clear))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}

/// Route chips under the Generate button ("Your words → Paint → Trace → SVG").
struct RouteChips: View {
    let steps: [String]
    var dim = false
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                if i > 0 { Image(systemName: "arrow.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(Noir.text3) }
                Text(s)
                    .font(Noir.font(11, .medium))
                    .foregroundStyle(dim ? Noir.text3 : Noir.text1)
                    .padding(.horizontal, 10).frame(height: 21)
                    .overlay(Capsule().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            }
        }
    }
}

/// Noir switch: knob snaps (spring), track crossfades, knob stretches while held.
struct NoirSwitch: ToggleStyle {
    @State private var pressing = false
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) {
            configuration.label
            Spacer(minLength: 12)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Noir.fillPrimary : Noir.track)
                    .frame(width: 28, height: 16)
                    .animation(.easeOut(duration: Motion.quick), value: configuration.isOn)
                Capsule().fill(configuration.isOn ? Color.black : Noir.text1)
                    .frame(width: pressing ? 15 : 12, height: 12)
                    .padding(2)
            }
            .animation(Motion.snap, value: configuration.isOn)
            .animation(.easeOut(duration: Motion.instant), value: pressing)
            .contentShape(Rectangle())
            .onTapGesture { configuration.isOn.toggle() }
            .onLongPressGesture(minimumDuration: 10, pressing: { pressing = $0 }, perform: {})
        }
    }
}

/// Segmented control: one shared tint glides between segments.
struct NoirSegmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var height: CGFloat = 24
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Text(label)
                    .font(Noir.font(11, on ? .semibold : .regular))
                    .foregroundStyle(on ? Noir.text1 : Noir.text2)
                    .padding(.horizontal, 11).frame(height: height - 4)
                    .background {
                        if on { Capsule().fill(Noir.surface3).matchedGeometryEffect(id: "tint", in: ns) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(Motion.glide(Motion.base)) { selection = value } }
            }
        }
        .padding(2)
        .background(Capsule().fill(Noir.bg))
        .overlay(Capsule().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
    }
}

/// Glass surface for popovers and toasts.
struct GlassPanel: ViewModifier {
    var radius: CGFloat = Noir.radiusLG
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(hex: 0x141416)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Noir.glassEdge, lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
    }
}

extension View {
    func glassPanel(radius: CGFloat = Noir.radiusLG) -> some View { modifier(GlassPanel(radius: radius)) }
    func hairline(_ edge: Edge, color: Color = Noir.hairline) -> some View {
        overlay(alignment: edge == .top ? .top : edge == .bottom ? .bottom : edge == .leading ? .leading : .trailing) {
            if edge == .top || edge == .bottom { Rectangle().fill(color).frame(height: 1) }
            else { Rectangle().fill(color).frame(width: 1) }
        }
    }
}

struct DashedRoundRect: View {
    var radius: CGFloat = Noir.radiusMD
    var color: Color = Noir.hairlineStrong
    var trim: CGFloat = 1
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .trim(from: 0, to: trim)
            .stroke(color, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }
}

/// Hairline progress bar; `fraction` nil draws an indeterminate sweep.
struct ProgressLine: View {
    var fraction: Double?
    var height: CGFloat = 3
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Noir.track)
                if let f = fraction {
                    Capsule().fill(Noir.text1).frame(width: max(height, g.size.width * min(max(f, 0), 1)))
                } else {
                    TimelineView(.animation(paused: Motion.reduce)) { t in
                        let p = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        Capsule().fill(Noir.text1).frame(width: g.size.width * 0.3)
                            .offset(x: (g.size.width * 1.3) * p - g.size.width * 0.3)
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Formatting

extension Int {
    var grouped: String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: self)) ?? "\(self)"
    }
}

func formatBytes(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : (bytes >= 1_000_000 ? [.useMB] : [.useKB])
    return f.string(fromByteCount: bytes)
}

/// "10.5 GB" with one decimal, as the design writes sizes.
func formatGB(_ bytes: Int64) -> String { String(format: "%.1f GB", Double(bytes) / 1e9) }

func formatSeconds(_ s: Double) -> String {
    if s < 60 { return String(format: "%.1f s", s) }
    return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
}

/// "about 1½ min", "about 40 s".
func formatDuration(_ s: Double) -> String {
    if s < 60 { return "\(max(1, Int(s.rounded()))) s" }
    let m = s / 60
    let whole = Int(m), frac = m - Double(whole)
    let q = frac < 0.125 ? "" : frac < 0.375 ? "¼" : frac < 0.625 ? "½" : frac < 0.875 ? "¾" : ""
    let w = frac >= 0.875 ? whole + 1 : whole
    return "\(w == 0 && !q.isEmpty ? "" : String(w))\(q) min"
}
