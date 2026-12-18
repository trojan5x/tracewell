import AppKit
import SwiftUI

// MARK: - 3.1 Browse · 3.2 Search

struct HistoryDrawer: View {
    @Environment(Studio.self) private var studio
    @FocusState private var searchFocused: Bool
    @State private var selected: UUID?
    @State private var drag: CGFloat = 0
    @State private var outputSize: Int64?

    private var filtered: [HistoryItem] {
        let q = studio.historyQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return studio.history.items.filter { it in
            switch studio.historyFilter {
            case .all: break
            case .words: guard it.source == .text else { return false }
            case .images: guard it.source == .image || (it.refs ?? 0) > 0 else { return false }
            case .incomplete: guard it.status == .incomplete else { return false }
            }
            guard !q.isEmpty else { return true }
            // Every word typed must appear somewhere: the name, the prompt, or the keywords.
            let hay = ([it.title, it.prompt ?? "", it.slug, it.agent ?? ""] + (it.keywords ?? [])).joined(separator: " ").lowercased()
            return q.split(separator: " ").allSatisfy { hay.contains($0) }
        }
    }

    private var groups: [(String, [HistoryItem])] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [HistoryItem]] = [:]
        for it in filtered {
            let key: String
            if cal.isDateInToday(it.created) { key = "Today" }
            else if cal.isDateInYesterday(it.created) { key = "Yesterday" }
            else if let d = cal.dateComponents([.day], from: it.created, to: Date()).day, d < 7 { key = "Last week" }
            else { key = it.created.formatted(.dateTime.month(.wide).year()) }
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(it)
        }
        return order.map { ($0, map[$0]!) }
    }

    var body: some View {
        @Bindable var studio = studio
        VStack(spacing: 0) {
            Capsule().fill(Noir.text3).frame(width: 40, height: 4)
                .padding(.top, 10).padding(.bottom, 18)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { drag = max(0, $0.translation.height) }.onEnded { d in
                    if d.translation.height > 80 { studio.historyOpen = false } else { withAnimation(Motion.drawer) { drag = 0 } }
                })
            header
                .padding(.horizontal, 64)
            ScrollView {
                if filtered.isEmpty {
                    Text(studio.history.items.isEmpty ? "Nothing yet. Every result lands here as it finishes."
                                                      : "Nothing matches “\(studio.historyQuery)”.")
                        .font(Noir.font(14)).foregroundStyle(Noir.text3)
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else if !studio.historyQuery.isEmpty {
                    // 3.2: one row, every match keeps its group label.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 24) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { i, it in
                            VStack(alignment: .leading, spacing: 10) {
                                Eyebrow(text: groupName(it))
                                HistoryCard(item: it, selected: selected == it.id, index: i)
                            }
                        }
                    }
                    .padding(.horizontal, 64).padding(.top, 28)
                    .animation(Motion.settle(Motion.gentle), value: filtered.map(\.id))
                } else {
                    VStack(alignment: .leading, spacing: 28) {
                        ForEach(groups, id: \.0) { name, items in
                            VStack(alignment: .leading, spacing: 12) {
                                Eyebrow(text: name)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 205, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                                    ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                                        HistoryCard(item: it, selected: selected == it.id, index: i)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 64).padding(.top, 28).padding(.bottom, 40)
                }
            }
            .scrollIndicators(.never)
            keyHints
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous)
                .fill(Noir.surface1)
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
                .shadow(color: .black.opacity(0.6), radius: 30, y: -8)
        )
        .offset(y: drag)
        .onAppear {
            selected = filtered.first?.id
            Task { outputSize = await Task.detached { folderSize(Config.shared.outputFolder) }.value }
        }
        .onChange(of: studio.historySearchFocus) { _, _ in searchFocused = true }
        .onChange(of: studio.historyQuery) { _, _ in selected = filtered.first?.id }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { if searchFocused { return .ignored }; move(1); return .handled }
        .onKeyPress(.leftArrow) { if searchFocused { return .ignored }; move(-1); return .handled }
        .onKeyPress(.return) {
            if let id = selected, let it = filtered.first(where: { $0.id == id }) { studio.open(it); return .handled }
            return .ignored
        }
        .background {
            Button("") { if let id = selected, let it = filtered.first(where: { $0.id == id }) { studio.copyCode(it) } }
                .keyboardShortcut("c", modifiers: .command).opacity(0).disabled(searchFocused && !studio.historyQuery.isEmpty == false)
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0)
        }
    }

    private var header: some View {
        @Bindable var studio = studio
        return HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                EngravedText(text: "History", size: 56, weight: .heavy, lit: true)
                Text(subtitle).font(Noir.font(13)).foregroundStyle(Noir.text3).contentTransition(.opacity)
            }
            Spacer()
            NoirSegmented(options: [(Studio.HistoryFilter.all, "All"), (.words, "From words"), (.images, "From images"), (.incomplete, "Incomplete")],
                          selection: $studio.historyFilter, height: 27)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Noir.text3)
                TextField("Search prompts and file names", text: $studio.historyQuery)
                    .textFieldStyle(.plain).font(Noir.font(13)).foregroundStyle(Noir.text1)
                    .focused($searchFocused)
                if studio.historyQuery.isEmpty { KeyHint(keys: "⌘F") }
                else {
                    Button { studio.historyQuery = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                        .buttonStyle(LinkStyle(size: 12, color: Noir.text3))
                }
            }
            .padding(.horizontal, 12).frame(width: 320, height: 34)
            .background(Capsule().fill(Noir.bg))
            .overlay(Capsule().strokeBorder(searchFocused ? Noir.text3 : Noir.hairlineStrong, lineWidth: 1))
            Button { studio.historyOpen = false } label: {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).frame(width: 36, height: 36)
                    .overlay(Circle().strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            }
            .buttonStyle(LinkStyle(size: 12))
            .help("Close · esc")
        }
    }

    private var subtitle: String {
        let n = studio.history.items.count
        if !studio.historyQuery.isEmpty { return "\(filtered.count) of \(n) results match “\(studio.historyQuery)”" }
        var s = "\(n) result\(n == 1 ? "" : "s") · saved automatically"
        if let b = outputSize { s += " · \(formatBytes(b)) in \(displayPath(Config.shared.outputFolder))" }
        return s
    }

    @ViewBuilder private var keyHints: some View {
        if !studio.historyQuery.isEmpty || selected != nil {
            HStack(spacing: 22) {
                hint("↑↓", "Move"); hint("↩", "Open"); hint("⌘C", "Copy SVG code")
                hint("esc", studio.historyQuery.isEmpty ? "Close" : "Clear search")
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .hairline(.top)
        }
    }

    private func hint(_ k: String, _ label: String) -> some View {
        HStack(spacing: 7) {
            Text(k).font(Noir.font(11, .semibold)).foregroundStyle(Noir.text2)
                .padding(.horizontal, 6).frame(height: 17)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Noir.hairlineStrong, lineWidth: 1))
            Text(label).font(Noir.font(12)).foregroundStyle(Noir.text3)
        }
    }

    private func groupName(_ it: HistoryItem) -> String {
        groups.first { $0.1.contains(where: { $0.id == it.id }) }?.0 ?? ""
    }

    private func move(_ d: Int) {
        let ids = filtered.map(\.id)
        guard !ids.isEmpty else { return }
        let i = selected.flatMap { ids.firstIndex(of: $0) } ?? -1
        selected = ids[min(max(i + d, 0), ids.count - 1)]
    }
}

struct HistoryCard: View {
    @Environment(Studio.self) private var studio
    let item: HistoryItem
    let selected: Bool
    var index = 0
    @State private var hover = false
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous).fill(Color.white)
                if let img = HistoryStore.shared.thumbnail(item) {
                    Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(10)
                }
                if hover {
                    HStack(spacing: 6) {
                        cardButton("Open") { studio.open(item) }
                        cardButton("Copy code") { studio.copyCode(item) }.disabled(item.svgFile == nil)
                        cardButton("Save SVG") { saveCopy() }.disabled(item.svgFile == nil)
                        Menu {
                            Button("Reveal in Finder") { reveal() }
                            if item.prompt != nil { Button("Use this prompt") { studio.prompt = item.prompt ?? ""; studio.historyOpen = false; studio.composeFocus += 1 } }
                            Divider()
                            Button("Move to Trash") { studio.delete(item) }
                        } label: { Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .frame(width: 30, height: 26)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .foregroundStyle(Noir.text1)
                    }
                    .padding(8)
                    .transition(.opacity.combined(with: .offset(y: 4)))
                }
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Noir.radiusMD, style: .continuous)
                .strokeBorder(selected ? Noir.text1 : Noir.hairline, lineWidth: selected ? 2 : 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.prompt ?? item.title).font(Noir.font(13, .medium)).foregroundStyle(Noir.text1).lineLimit(2)
                Text(meta).font(Noir.font(11)).foregroundStyle(Noir.text3)
            }
        }
        .offset(y: hover ? -4 : 0)
        .opacity(appeared ? 1 : 0)
        .animation(Motion.lift, value: hover)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.settle(Motion.quick)) { hover = h } }
        .onTapGesture(count: 2) { studio.open(item) }
        .onAppear { withAnimation(Motion.settle(Motion.base).delay(Motion.stagger(index))) { appeared = true } }
    }

    private var meta: String {
        let time = Calendar.current.isDate(item.created, equalTo: Date(), toGranularity: .weekOfYear) && !Calendar.current.isDateInToday(item.created) && !Calendar.current.isDateInYesterday(item.created)
            ? item.created.formatted(.dateTime.weekday(.abbreviated))
            : item.created.formatted(date: .omitted, time: .shortened)
        var parts = [time]
        if let n = item.shapes { parts.append("\(n.grouped) paths") }
        if item.status == .incomplete { parts.append("incomplete") }
        else if item.source == .image && (item.refs ?? 0) == 0 { parts.append(Studio.Preset.nearest(item.temperature ?? 0).title) }
        else if let l = item.look { parts.append(l == .flat ? "Flat" : l.title) }
        if let a = item.agent { parts.append("by \(a)") }
        return parts.joined(separator: " · ")
    }

    private func cardButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Noir.font(11, .semibold)).foregroundStyle(Noir.text1)
                .padding(.horizontal, 9).frame(height: 26)
                .background(Capsule().fill(Color.black.opacity(0.75)))
        }
        .buttonStyle(.plain)
    }

    private func saveCopy() {
        guard let svg = studio.history.readSVG(item).flatMap({ Studio.extractSVG($0) ?? Studio.splitAtLastShape($0).closed }) else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.svg]
        p.nameFieldStringValue = item.slug + ".svg"
        p.directoryURL = Config.shared.outputFolder
        if p.runModal() == .OK, let url = p.url { try? svg.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func reveal() {
        if let p = item.savedPath, FileManager.default.fileExists(atPath: p) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
        else if let u = studio.history.svgURL(item) ?? studio.history.imageURL(item) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }
}
