import AppKit
import SwiftUI

/// 1.6: how to connect an AI agent to Tracewell's MCP server. Opened from the title bar pill or the
/// splash's "See how". The scrim fades in over 220 ms while the window blurs to 12 px; the sheet rises
/// 12 px and scales from 0.98 on the settle curve (320 ms). Esc, Done, × or the scrim close it (200 ms).
extension AgentHub {
    func openSheet() {
        guard !sheetOpen else { return }
        sheetOpen = true
        DispatchQueue.main.async { withAnimation(Motion.settle(Motion.gentle)) { AgentHub.shared.sheetShown = true } }
    }

    func closeSheet() {
        guard sheetOpen else { return }
        withAnimation(Motion.exit(0.2)) { sheetShown = false }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(210))
            if !AgentHub.shared.sheetShown { AgentHub.shared.sheetOpen = false }
        }
    }
}

enum AgentKind: String, CaseIterable, Identifiable {
    case claude = "Claude Code", cursor = "Cursor", codex = "Codex", other = "Other"
    var id: String { rawValue }

    /// The executable inside this copy of Tracewell (wherever it's installed).
    static var executable: String {
        let p = Bundle.main.executableURL?.path ?? "/Applications/Tracewell.app/Contents/MacOS/Tracewell"
        return p.contains(" ") ? "'\(p)'" : p
    }

    var stepTitle: String {
        switch self {
        case .claude, .codex: "Run this in Terminal"
        case .cursor: "Add this to ~/.cursor/mcp.json"
        case .other: "Add this to your agent's MCP settings"
        }
    }

    /// The lines shown in the box.
    var lines: [String] {
        let exe = Self.executable
        switch self {
        case .claude: return ["claude mcp add --scope user tracewell \\", "  -- \(exe) mcp"]
        case .codex: return ["codex mcp add tracewell \\", "  -- \(exe) mcp"]
        case .cursor, .other:
            let cmd = Self.executable.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return ["{", "  \"mcpServers\": {", "    \"tracewell\": {",
                    "      \"command\": \"\(cmd)\",", "      \"args\": [\"mcp\"]", "    }", "  }", "}"]
        }
    }

    /// What Copy puts on the clipboard: one line for commands, the JSON as shown.
    var clipboard: String {
        switch self {
        case .claude: "claude mcp add --scope user tracewell -- \(Self.executable) mcp"
        case .codex: "codex mcp add tracewell -- \(Self.executable) mcp"
        case .cursor, .other: lines.joined(separator: "\n")
        }
    }
}

struct ConnectAgentOverlay: View {
    @State private var hub = AgentHub.shared

    var body: some View {
        ZStack {
            Noir.scrim
                .ignoresSafeArea()
                .opacity(hub.sheetShown ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture { hub.closeSheet() }
            ConnectAgentSheet()
                .scaleEffect(hub.sheetShown ? 1 : 0.98)
                .offset(y: hub.sheetShown ? 0 : 12)
                .opacity(hub.sheetShown ? 1 : 0)
        }
    }
}

struct ConnectAgentSheet: View {
    @State private var hub = AgentHub.shared
    @State private var kind: AgentKind = .claude
    @State private var copied = false
    @State private var pulse = false
    @Namespace private var ns

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            header
            picker
            stepOne
            stepTwo
            Rectangle().fill(Noir.hairline).frame(height: 1)
            footer
        }
        .padding(48)
        .frame(width: 600)
        .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Noir.surface1))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.8), radius: 50, y: 40)
        .onChange(of: hub.connectPulse) { _, _ in
            pulse = false
            withAnimation(.easeOut(duration: 0.7)) { pulse = true }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("MCP · ON THIS MAC").font(Noir.font(11, .semibold)).tracking(1.6).foregroundStyle(Noir.text3)
                Text("Connect your AI agent").font(Noir.font(30, .heavy)).tracking(-1).foregroundStyle(Noir.text1)
                Text("Your agent can ask Tracewell to draw from words or trace an image. Results land in History, like your own.")
                    .font(Noir.font(14, .medium)).foregroundStyle(Noir.text2).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 24)
            Button { hub.closeSheet() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Noir.text2)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Noir.surface3))
            }
            .buttonStyle(.plain)
            .help("Close (esc)")
        }
    }

    private var picker: some View {
        HStack(spacing: 2) {
            ForEach(AgentKind.allCases) { k in
                let on = k == kind
                Button {
                    withAnimation(Motion.settle()) { kind = k }
                    copied = false
                } label: {
                    Text(k.rawValue)
                        .font(Noir.font(12, on ? .semibold : .medium))
                        .foregroundStyle(on ? Noir.text1 : Noir.text2)
                        .frame(maxWidth: .infinity).frame(height: 30)
                        .background {
                            if on { RoundedRectangle(cornerRadius: Noir.radiusSM).fill(Noir.selectedTint).matchedGeometryEffect(id: "seg", in: ns) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.surface2))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairline, lineWidth: 1))
    }

    private var stepOne: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                stepHead("1", kind.stepTitle)
                Spacer()
                Button(action: copy) {
                    HStack(spacing: 8) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .semibold))
                        Text(copied ? "Copied" : "Copy").font(Noir.font(12, .semibold)).contentTransition(.opacity)
                    }
                    .foregroundStyle(Noir.onPrimary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.fillPrimary))
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(kind.lines.enumerated()), id: \.offset) { i, line in
                    Text(line)
                        .font(Noir.mono(12, .medium))
                        .foregroundStyle(i == 0 || kind == .cursor || kind == .other ? Noir.text1 : Noir.text2)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12).padding(.leading, 16).padding(.trailing, 12)
            .background(RoundedRectangle(cornerRadius: Noir.radiusMD).fill(Noir.bg))
            .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairline, lineWidth: 1))
            .id(kind)
            .transition(.opacity)
        }
    }

    private var stepTwo: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepHead("2", kind == .claude || kind == .codex ? "Ask your agent" : "Restart it, then ask")
            VStack(alignment: .leading, spacing: 8) {
                Text("“Use Tracewell to draw a coffee cup icon.”")
                Text("“Trace ~/Desktop/logo.png into an SVG.”")
            }
            .font(Noir.font(14, .medium)).foregroundStyle(Noir.text2)
            .textSelection(.enabled)
            .padding(.leading, 24)
        }
    }

    private func stepHead(_ n: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Text(n).font(Noir.mono(12, .medium)).foregroundStyle(Noir.text3)
            Text(title).font(Noir.font(14, .semibold)).foregroundStyle(Noir.text1).contentTransition(.opacity)
        }
    }

    private var status: String {
        if let who = hub.workingFor { return "\(who) is drawing “\(hub.workingTitle)”" }
        let names = hub.connectedNames
        if !names.isEmpty { return "\(names.joined(separator: ", ")) connected" }
        return hub.listening ? "Server ready · waiting for an agent" : "Server not running. Restart Tracewell."
    }

    private var footer: some View {
        HStack {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Noir.text1).frame(width: 6, height: 6)
                    Circle().stroke(Noir.text1, lineWidth: 1).frame(width: 6, height: 6)
                        .scaleEffect(pulse ? 3 : 1).opacity(pulse ? 0 : 0.8)
                }
                .opacity(hub.listening ? 1 : 0.3)
                Text(status).font(Noir.font(12, .medium)).foregroundStyle(Noir.text2)
                    .lineLimit(1).truncationMode(.tail)
                    .contentTransition(.opacity)
                    .animation(Motion.glide(Motion.base), value: status)
            }
            Spacer()
            Button("Done") { hub.closeSheet() }
                .buttonStyle(.plain)
                .font(Noir.font(12, .semibold)).foregroundStyle(Noir.text1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                .contentShape(Rectangle())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(kind.clipboard, forType: .string)
        Haptic.level()
        withAnimation(Motion.glide(Motion.base)) { copied = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            withAnimation(Motion.glide(Motion.base)) { copied = false }
        }
    }
}

/// Title bar: opens the connect sheet; says when an agent is connected or drawing.
struct AgentPill: View {
    @State private var hub = AgentHub.shared
    @State private var hover = false

    private var label: String {
        if let who = hub.workingFor { return "\(who) is drawing…" }
        if let first = hub.connectedNames.first { return hub.connectedNames.count > 1 ? "\(hub.connectedNames.count) agents connected" : "\(first) connected" }
        return "Connect your AI agents"
    }

    var body: some View {
        Button { hub.openSheet() } label: {
            HStack(spacing: 6) {
                if hub.workingFor != nil || !hub.connectedNames.isEmpty {
                    Circle().fill(Noir.text1).frame(width: 5, height: 5)
                        .opacity(hub.workingFor != nil ? 0.5 : 1)
                        .animation(hub.workingFor != nil ? .easeInOut(duration: 0.8).repeatForever() : .default, value: hub.workingFor)
                } else {
                    Image(systemName: "powerplug").font(.system(size: 10, weight: .semibold)).foregroundStyle(Noir.text1)
                }
                Text(label).font(Noir.font(11.5, .medium)).foregroundStyle(Noir.text1)
                    .contentTransition(.opacity)
                    .animation(Motion.glide(Motion.base), value: label)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Noir.text3)
            }
            .padding(.leading, 10).padding(.trailing, 9).frame(height: 26)
            .background(Capsule().fill(hover ? Noir.surface3 : Noir.surface2))
            .overlay(Capsule().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: Motion.instant), value: hover)
        .help("Let Claude Code, Cursor or Codex use Tracewell")
    }
}

/// Splash 1.5, bottom right.
struct AgentLine: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "powerplug").font(.system(size: 10, weight: .semibold)).foregroundStyle(Noir.text3)
            Text("Connect your AI agent to Tracewell.").foregroundStyle(Noir.text3)
            Button("See how") { AgentHub.shared.openSheet() }
                .buttonStyle(LinkStyle(size: 12, color: Noir.text1))
        }
        .font(Noir.font(12, .medium))
    }
}
