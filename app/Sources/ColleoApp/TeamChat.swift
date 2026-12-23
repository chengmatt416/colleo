import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

private typealias TP = Theme.Palette

/// The group chat of the shown project, in its own window: what was said, what needs an answer,
/// who is busy answering, and a field with @names.
struct TeamChat: View {
    @ObservedObject var team: TeamModel
    /// Part of a page (the dashboard on a screen of its own) instead of a window.
    var inPage = false
    @ViewState private var text = ""

    private struct Row: Identifiable {
        var post: TeamUpdated.Post
        var day: Bool  // the first one of its day
        var more: Bool  // goes on right after the same person
        var id: Int { post.id }
    }

    private static func rows(_ posts: [TeamUpdated.Post]) -> [Row] {
        let c = Calendar.current
        return posts.enumerated().map { i, p in
            let before = i > 0 ? posts[i - 1] : nil
            let day = before.map { !c.isDate(Date(timeIntervalSince1970: $0.at), inSameDayAs: Date(timeIntervalSince1970: p.at)) } ?? true
            return Row(post: p, day: day, more: !day && before?.who == p.who && before?.kind == p.kind && p.kind == "chat" && p.at - (before?.at ?? 0) < 300)
        }
    }

    var body: some View {
        let posts = team.now?.posts ?? [], asks = team.project?.asks ?? []
        VStack(spacing: 0) {
            header
            ScrollViewReader { r in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if posts.isEmpty {
                            Text("Progress, questions and problems appear here. Write to everyone, or type @ to pick a colleague.")
                                .font(.system(size: 13)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(Self.rows(posts)) { row in
                            if row.day { day(row.post.at) }
                            line(row.post, more: row.more).padding(.top, row.more ? 4 : 14).id(row.id)
                        }
                        ForEach(asks) { a in question(a).padding(.top, 14) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: posts.last?.id) { _, _ in withAnimation(SpotlightMotion.tactile) { r.scrollTo("end", anchor: .bottom) } }
                .onChange(of: asks.count) { _, _ in withAnimation(SpotlightMotion.tactile) { r.scrollTo("end", anchor: .bottom) } }
            }
            if let who = answering { Text(who).font(.system(size: 12)).foregroundStyle(TP.ink2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.top, 4) }
            TeamComposer(team: team, text: $text, hint: "Message the team, @ for someone", names: team.members,
                         main: .init(title: "Send") { team.send(TeamCommand("say", text: $0, project: team.project?.id)) })
                .disabled(team.project == nil).padding(14)
        }
        .frame(minWidth: 320, idealWidth: 380, maxWidth: .infinity, minHeight: 380, idealHeight: 640, maxHeight: .infinity)
        .background { if !inPage { TeamGlass() } }
        .environment(\.locale, Locale(identifier: "en_GB"))
        .onAppear { team.sawChat() }
        .onChange(of: posts.last?.id) { _, _ in team.sawChat() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(team.now?.projects ?? []) { p in Button(p.title) { team.showChat(p.id) } }
            } label: {
                HStack(spacing: 5) {
                    Text(team.project?.title ?? "Team chat").font(.system(size: 15, weight: .semibold)).foregroundStyle(TP.ink).lineLimit(1)
                    if (team.now?.projects.count ?? 0) > 1 { Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(TP.ink2) }
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help("Switch to another project's chat")
            Spacer()
            ForEach(team.members.prefix(6), id: \.key) { c in
                Button { write(to: c.name) } label: { ColleagueOrb(color: c.color, size: 24, mood: team.mood(c.key)).contentShape(Circle()) }
                    .buttonStyle(.plain).help("Write to \(c.name)").accessibilityLabel("Write to \(c.name)")
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
    }

    private func write(to name: String) { text = (text.isEmpty ? "" : text.trimmingCharacters(in: .whitespaces) + " ") + "@\(name) " }

    /// Someone the user wrote to who has not answered yet and is at it.
    private var answering: String? {
        guard let posts = team.now?.posts, let at = posts.lastIndex(where: { $0.who == "you" }) else { return nil }
        let later = Set(posts[(at + 1)...].map(\.who))
        let names = team.members.filter { c in
            posts[at].text.localizedCaseInsensitiveContains("@\(c.name)") && !later.contains(c.key) && ["working", "stuck"].contains(team.desk(of: c.key, in: team.project)?.state)
        }.map(\.name)
        return names.isEmpty ? nil : names.count == 1 ? "\(names[0]) is reading it…" : "\(names.formatted(.list(type: .and).locale(Words.shared.locale))) are reading it…"
    }

    private func day(_ at: Double) -> some View {
        let d = Date(timeIntervalSince1970: at), c = Calendar.current
        return Text(c.isDateInToday(d) ? "Today" : c.isDateInYesterday(d) ? "Yesterday" : d.formatted(.dateTime.locale(Words.shared.locale).weekday(.wide).day().month(.wide)))
            .font(.system(size: 12)).foregroundStyle(TP.ink2).frame(maxWidth: .infinity).padding(.top, 14)
    }

    @ViewBuilder private func line(_ p: TeamUpdated.Post, more: Bool) -> some View {
        if p.who == "you", p.kind != "board" {
            Text(Self.styled(p.text, names: team.colleagues.map(\.name))).font(.system(size: 14)).foregroundStyle(TP.surface).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(UnevenRoundedRectangle(topLeadingRadius: 17, bottomLeadingRadius: 17, bottomTrailingRadius: 5, topTrailingRadius: 17).fill(TP.ink))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
                .accessibilityLabel("You: \(p.text)")
        } else {
            HStack(alignment: .top, spacing: 10) {
                if more { Color.clear.frame(width: 28, height: 1) } else if let c = team.colleague(p.who) {
                    Button { write(to: c.name) } label: { ColleagueOrb(color: c.color, size: 28) }.buttonStyle(.plain).help("Write to \(c.name)")
                } else {
                    OBMiniOrbMark(diameter: 28, glyph: .cursor).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if !more {
                        HStack(spacing: 6) {
                            Text(team.name(p.who)).font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink)
                            Text(Date(timeIntervalSince1970: p.at), format: .dateTime.hour().minute()).font(.system(size: 11.5)).foregroundStyle(TP.ink2)
                        }
                    }
                    if p.kind == "board" {
                        Button { team.show(nil, p.text.hasPrefix("Presentation") ? .showcase : .board) } label: {
                            Text(verbatim: p.text).font(.system(size: 14)).underline().foregroundStyle(TP.ink).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                    } else {
                        ((p.kind == "error" ? Text("Problem: ").foregroundStyle(TP.cutaway).fontWeight(.medium) : Text("")) + Text(Self.styled(p.text, names: team.colleagues.map(\.name))))
                            .font(.system(size: 14)).foregroundStyle(TP.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Names stand out, and web addresses can be clicked.
    static func styled(_ text: String, names: [String]) -> AttributedString {
        var out = AttributedString(text)
        for n in names + ["everyone", "you"] {
            var from = out.startIndex
            while let r = out[from...].range(of: "@\(n)", options: .caseInsensitive) {
                out[r].font = .system(size: 14, weight: .semibold)
                from = r.upperBound
            }
        }
        if let find = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in find.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let u = m.url, ["http", "https"].contains(u.scheme), let r = Range(m.range, in: text), let a = Range(r, in: out) else { continue }
                out[a].link = u
                out[a].underlineStyle = .single
            }
        }
        return out
    }

    private func question(_ a: TeamProject.Ask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ColleagueOrb(color: team.colleague(a.who)?.color, size: 28, mood: .stuck)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(team.name(a.who)) needs a decision").font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink)
                    Text(a.prompt).font(.system(size: 14)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            if a.options.isEmpty {
                TeamButton(title: "Answer") { team.answer(a) }
            } else {
                ForEach(a.options, id: \.self) { o in
                    Button { team.send(TeamCommand("decide", id: a.id, text: o)) } label: {
                        Text(o).font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink).multilineTextAlignment(.leading)
                            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(TP.ink.opacity(0.07))).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button("Something else…") { team.answer(a) }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(TP.ink2)
            }
        }
        .padding(13).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TP.ink.opacity(0.05)))
    }
}

/// Where the user writes: the chat's field and the dashboard's bar. Return
/// sends, Shift-Return starts a new line, and @ opens the list of colleagues,
/// which arrows, Return or a click answer.
struct TeamComposer: View {
    /// What the button does with the text, in a word the button shows.
    struct Act {
        var title: String
        var run: (String) -> Void
    }

    @ObservedObject var team: TeamModel
    @Binding var text: String
    var hint: String
    /// The bar is larger and floats over the page.
    var bar = false
    var names: [TeamColleague]
    var main: Act
    var other: Act?
    var attach: (() -> Void)?
    var talk = false
    @ViewState private var cursor = 0
    @ViewState private var picked = 0
    @ViewState private var closedAt: Int?
    @ViewState private var height: CGFloat = 20
    @ViewState private var holding = false

    private var open: (range: NSRange, query: String)? {
        guard let m = Mentions.open(in: text, cursor: cursor), m.range.location != closedAt else { return nil }
        return m
    }
    private var found: [String] {
        guard let m = open else { return [] }
        return Array(Mentions.matches(m.query, in: names.map(\.name) + (names.count > 1 ? ["everyone"] : [])).prefix(6))
    }
    private var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let list = found
        VStack(alignment: .leading, spacing: 8) {
            if !list.isEmpty { people(list) }
            if let why = team.problem {
                Text(why).font(.system(size: 13, weight: .medium)).foregroundStyle(TP.cutaway).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(TP.surface))
            }
            HStack(alignment: .bottom, spacing: bar ? 10 : 6) {
                MessageField(text: $text, cursor: $cursor, height: $height, size: bar ? 16 : 14, key: key)
                    .frame(height: min(max(height, 20), 120))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(hint).font(.system(size: bar ? 16 : 14)).foregroundStyle(TP.ink2).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, bar ? 18 : 11)
                HStack(spacing: bar ? 6 : 4) {
                    if let attach, blank {
                        icon("paperclip", "Put a picture, video or PDF on the board", action: attach)
                    }
                    if talk, blank {
                        Image(systemName: "mic").font(.system(size: 15, weight: .medium)).foregroundStyle(holding ? TP.surface : TP.ink2)
                            .frame(width: 32, height: 32).background(Circle().fill(holding ? TP.cutaway : .clear)).contentShape(Circle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { _ in if !holding { holding = true; team.startWalkie() } }
                                .onEnded { _ in holding = false; team.stopWalkie() })
                            .help("Hold, say a name and your message").accessibilityLabel("Hold to talk to the team")
                    }
                    if let other, !blank {
                        Button(other.title) { run(other) }.buttonStyle(.plain).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TP.ink)
                            .padding(.horizontal, 12).frame(height: 34).contentShape(Rectangle())
                    }
                    if blank {
                        Image(systemName: "arrow.up").font(.system(size: bar ? 15 : 13, weight: .bold)).foregroundStyle(TP.surface)
                            .frame(width: bar ? 38 : 30, height: bar ? 38 : 30).background(Circle().fill(TP.ink.opacity(0.25))).accessibilityHidden(true)
                    } else {
                        TeamButton(title: main.title) { run(main) }
                    }
                }
                .padding(.bottom, bar ? 9 : 4)
            }
            .padding(.leading, bar ? 22 : 16).padding(.trailing, bar ? 9 : 6)
            .background(RoundedRectangle(cornerRadius: bar ? 28 : 21, style: .continuous).fill(bar ? TP.surface : TP.ink.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: bar ? 28 : 21, style: .continuous).stroke(TP.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(bar ? 0.16 : 0), radius: 17, y: 10)
        }
        .onChange(of: open?.query) { _, _ in picked = 0 }
    }

    private func icon(_ name: String, _ what: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 15, weight: .medium)).foregroundStyle(TP.ink2).frame(width: 32, height: 32).contentShape(Circle()) }
            .buttonStyle(.plain).help(what).accessibilityLabel(what)
    }

    private func people(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(list.enumerated()), id: \.element) { i, n in
                let c = names.first { $0.name == n }
                Button { choose(n) } label: {
                    HStack(spacing: 10) {
                        if let c { ColleagueOrb(color: c.color, size: 26) } else {
                            Image(systemName: "person.3.fill").font(.system(size: 11)).foregroundStyle(TP.ink2).frame(width: 26, height: 26)
                        }
                        Text(c == nil ? "Everyone" : n).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(TP.ink)
                        Text(c?.role ?? "The whole team").font(.system(size: 13)).foregroundStyle(TP.ink2).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(i == min(picked, list.count - 1) ? TP.ink.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { if $0 { picked = i } }
            }
        }
        .padding(6).frame(maxWidth: 320)
        .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(TP.surface).shadow(color: .black.opacity(0.16), radius: 14, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(TP.hairline, lineWidth: 1))
    }

    private func choose(_ name: String) {
        guard let m = open else { return }
        let r = Mentions.insert(name, in: text, at: m.range)
        text = r.text
        cursor = r.cursor
    }

    private func run(_ a: Act) {
        guard !blank else { return }
        team.problem = nil
        a.run(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if team.problem == nil { text = ""; cursor = 0; closedAt = nil }  // kept when it could not be sent
    }

    /// Keys that mean something here; true: handled.
    private func key(_ k: MessageField.Key) -> Bool {
        let list = found
        switch k {
        case .up where !list.isEmpty: picked = (min(picked, list.count - 1) + list.count - 1) % list.count
        case .down where !list.isEmpty: picked = (min(picked, list.count - 1) + 1) % list.count
        case .enter where !list.isEmpty, .tab where !list.isEmpty: choose(list[min(picked, list.count - 1)])
        case .escape where !list.isEmpty: closedAt = open?.range.location
        case .enter: run(main)
        default: return false
        }
        return true
    }
}

/// A growing text field. AppKit's, because the arrows and Return must reach
/// the list of names first, and never while an input method is composing.
struct MessageField: NSViewRepresentable {
    enum Key { case up, down, enter, tab, escape }
    @Binding var text: String
    @Binding var cursor: Int
    @Binding var height: CGFloat
    var size: CGFloat = 14
    var key: (Key) -> Bool

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageField
        init(_ p: MessageField) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let v = n.object as? NSTextView else { return }
            parent.text = v.string
            parent.cursor = v.selectedRange().location
            measure(v)
        }
        func textViewDidChangeSelection(_ n: Notification) {
            guard let v = n.object as? NSTextView, v.string == parent.text else { return }
            let at = v.selectedRange().location
            if at != parent.cursor { DispatchQueue.main.async { self.parent.cursor = at } }
        }
        func measure(_ v: NSTextView) {
            guard let c = v.textContainer, let m = v.layoutManager else { return }
            m.ensureLayout(for: c)
            let h = max(18, m.usedRect(for: c).height)
            if abs(h - parent.height) > 0.5 { DispatchQueue.main.async { self.parent.height = h } }
        }
        func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
            switch s {
            case #selector(NSResponder.moveUp(_:)): return parent.key(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.key(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.key(.tab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.key(.escape)
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { v.insertNewlineIgnoringFieldEditor(nil); return true }
                return parent.key(.enter)
            default: return false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollableTextView()
        s.drawsBackground = false
        s.hasVerticalScroller = false
        guard let v = s.documentView as? NSTextView else { return s }
        v.delegate = context.coordinator
        v.drawsBackground = false
        v.isRichText = false
        v.allowsUndo = true
        v.font = .systemFont(ofSize: size)
        v.textColor = NSColor(TP.ink)
        v.insertionPointColor = NSColor(TP.ink)
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.setAccessibilityLabel("Message to the team")
        return s
    }

    func updateNSView(_ s: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let v = s.documentView as? NSTextView, v.string != text, !v.hasMarkedText() else { return }
        v.string = text
        let end = (text as NSString).length
        v.setSelectedRange(NSRange(location: cursor > 0 && cursor <= end && text.hasPrefix("@") == false || cursor > 1 && cursor <= end ? cursor : end, length: 0))
        if !text.isEmpty { v.window?.makeFirstResponder(v) }
        context.coordinator.measure(v)
    }
}
