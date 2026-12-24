import AppKit
import AVKit
import ColleoClient
import ColleoCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

private typealias TP = Theme.Palette

// MARK: - The board

/// Hangs a little crooked and straightens under the pointer.
private struct Pinned<C: View>: View {
    let tilt: Double
    let open: () -> Void
    @ViewBuilder let content: C
    @ViewState private var over = false
    init(tilt: Double, open: @escaping () -> Void, @ViewBuilder content: () -> C) { self.tilt = tilt; self.open = open; self.content = content() }
    var body: some View {
        Button(action: open) { content }.buttonStyle(.plain)
            .shadow(color: .black.opacity(over ? 0.22 : 0.13), radius: over ? 16 : 9, y: over ? 10 : 5)
            .rotationEffect(.degrees(over ? 0 : tilt))
            .animation(Theme.Motion.reduce ? nil : SpotlightMotion.tactile, value: over)
            .onHover { over = $0 }.accessibilityElement(children: .combine)
    }
}

/// What colleagues and the user show each other: pictures, videos, links, texts.
struct BoardView: View {
    @ObservedObject var team: TeamModel
    @ViewState private var width: CGFloat = 1100
    @ViewState private var opened: Int?
    @ViewState private var dropping = false
    @ViewState private var grip: CGSize?
    @Environment(\.teamMotion) private var motion

    private var key: String { team.project?.id ?? "" }
    private var pins: [TeamUpdated.Pin] { Self.arranged((team.now?.board ?? []).filter { $0.kind != "slides" }, team.boardOrder[key] ?? []) }

    /// New ones first, then as the user arranged them.
    static func arranged(_ pins: [TeamUpdated.Pin], _ order: [Int]) -> [TeamUpdated.Pin] {
        let known = Dictionary(pins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), set = Set(order)
        return pins.filter { !set.contains($0.id) } + order.compactMap { known[$0] }
    }

    /// `id` goes where `target` was.
    static func moved(_ ids: [Int], _ id: Int, to target: Int) -> [Int] {
        guard let i = ids.firstIndex(of: id), let j = ids.firstIndex(of: target) else { return ids }
        var out = ids
        out.remove(at: i)
        out.insert(id, at: j)
        return out
    }

    private func put(_ id: Int, at target: Int) { team.boardOrder[key] = Self.moved(pins.map(\.id), id, to: target) }

    private func drag(_ p: TeamUpdated.Pin) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(TeamMotion.space))
            .onChanged { v in
                guard let motion else { return }
                let me = "pin:\(p.id)"
                if grip == nil, let a = motion.at(me) { grip = CGSize(width: a.x - v.startLocation.x, height: a.y - v.startLocation.y); motion.grab(me) }
                if let g = grip { motion.drag(me, to: CGPoint(x: v.location.x + g.width, y: v.location.y + g.height)) }
            }
            .onEnded { v in
                guard let motion, let g = grip else { return }
                grip = nil
                let end = CGPoint(x: v.location.x + g.width + v.velocity.width * 0.18, y: v.location.y + g.height + v.velocity.height * 0.18)
                if let near = motion.nearest(end, pins.map { "pin:\($0.id)" }), let t = Int(near.dropFirst(4)) { put(p.id, at: t) }
                motion.release("pin:\(p.id)", v.velocity)
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let p = pins.first(where: { $0.id == opened }) { detail(p).frame(maxWidth: 860) } else if pins.isEmpty {
                VStack(spacing: 8) {
                    Text("Nothing on the board yet").font(.system(size: 24, weight: .bold)).foregroundStyle(TP.ink)
                    Text("Your colleagues put pictures, videos, links and notes here as they work.\nDrop a file here or write a note below, and they can all read it.")
                        .font(.system(size: 15)).foregroundStyle(TP.ink2).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.top, 150)
            } else {
                GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } }.frame(height: 0)
                let columns = Self.columns(pins, Int(max(1, min(5, (width + 40) / 330)))), all = pins
                let firsts = Set(Dictionary(all.map { ($0.who, $0.id) }, uniquingKeysWith: { a, _ in a }).values)  // where each author stands
                HStack(alignment: .top, spacing: 40) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, list in
                        VStack(spacing: 34) {
                            ForEach(list) { p in
                                Pinned(tilt: Self.tilts[p.id % Self.tilts.count]) { opened = p.id } content: { piece(p, author: firsts.contains(p.id)) }
                                    .travels("pin:\(p.id)", order: all.firstIndex { $0.id == p.id } ?? 0, from: "orb:\(key):\(p.who)")
                                    .highPriorityGesture(drag(p)).zIndex(motion?.held == "pin:\(p.id)" ? 1 : 0)
                                    .accessibilityAction(named: "Move to the front") { if let f = all.first { put(p.id, at: f.id) } }
                            }
                        }
                        .frame(maxWidth: .infinity).zIndex(list.contains { "pin:\($0.id)" == motion?.held } ? 1 : 0)
                    }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420, alignment: .top).contentShape(Rectangle())
        .overlay { if dropping { RoundedRectangle(cornerRadius: 24).strokeBorder(TP.ink, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).padding(-14) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { items in
            for i in items { _ = i.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { put(file: u) } } } }
            return !items.isEmpty
        }
        .onAppear { team.sawBoard() }
        .onChange(of: pins.first?.id) { _, _ in team.sawBoard() }
    }

    /// How crooked things hang, in degrees.
    static let tilts: [Double] = [-1.6, 1.1, -0.7, 1.7, -1.1]

    /// Dealt out from left to right, so the newest stay on top.
    static func columns(_ pins: [TeamUpdated.Pin], _ n: Int) -> [[TeamUpdated.Pin]] {
        (0..<max(1, n)).map { c in pins.enumerated().filter { $0.offset % max(1, n) == c }.map(\.element) }
    }

    private func put(file u: URL) { team.send(TeamCommand("board.add", text: "", file: u.path)) }

    /// The user's words are a sticky note; everything else is a card.
    @ViewBuilder private func piece(_ p: TeamUpdated.Pin, author: Bool) -> some View {
        if p.kind == "text", p.who == "you" {
            Text(verbatim: p.text.isEmpty ? p.title : p.text).font(Handwriting.font(21)).foregroundStyle(Color(nsColor: NSColor(hex: 0x2B2410))).lineLimit(9).multilineTextAlignment(.leading)
                .padding(22).frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading).background(Color(nsColor: NSColor(hex: 0xFCEB96)))
        } else {
            let picture = ["image", "video", "pdf"].contains(p.kind)
            VStack(alignment: .leading, spacing: 8) {
                if picture { PinPicture(pin: p).frame(height: 190).clipShape(RoundedRectangle(cornerRadius: 5)).padding(.bottom, 4) }
                if p.title != p.text || picture { Text(p.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(TP.ink).lineLimit(2) }
                if !p.text.isEmpty, !picture { Text(verbatim: p.text).font(.system(size: 14)).foregroundStyle(p.kind == "text" ? TP.ink : TP.ink2).lineLimit(8) }
                if let u = p.url { Label(u.host() ?? p.link, systemImage: "arrow.up.right.square").font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink).lineLimit(1) }
                by(p, author: author).padding(.top, 2)
            }
            .multilineTextAlignment(.leading).padding(picture ? 12 : 18).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(TP.surface))
        }
    }

    private func by(_ p: TeamUpdated.Pin, author: Bool = false) -> some View {
        HStack(spacing: 7) {
            if let c = team.colleague(p.who) {
                if author { RoamingOrb(id: "orb:\(key):\(p.who)", color: c.color, size: 22) } else { ColleagueOrb(color: c.color, size: 22) }
            }
            Text(team.name(p.who)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(TP.ink)
            Text(verbatim: Date(timeIntervalSince1970: p.at).formatted(.relative(presentation: .named).locale(Words.shared.locale))).font(.system(size: 12)).foregroundStyle(TP.ink2)
        }
    }

    private func detail(_ p: TeamUpdated.Pin) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { opened = nil } label: { Label("Back to the board", systemImage: "chevron.left").font(.system(size: 13, weight: .medium)).foregroundStyle(TP.ink2) }.buttonStyle(.plain)
            Text(p.title).font(.system(size: 22, weight: .bold)).foregroundStyle(TP.ink).textSelection(.enabled)
            by(p)
            switch p.kind {
            case "image": PinPicture(pin: p, fit: true).frame(maxWidth: .infinity, maxHeight: 460)
            case "video": MoviePlayer(file: p.file).frame(height: 400).clipShape(RoundedRectangle(cornerRadius: 12))
            case "pdf": PDFPages(file: p.file).frame(height: 520).clipShape(RoundedRectangle(cornerRadius: 12))
            default: EmptyView()
            }
            if !p.text.isEmpty, p.text != p.title {
                Text(TeamChat.styled(p.text, names: team.colleagues.map(\.name))).font(.system(size: 14.5)).foregroundStyle(TP.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let u = p.url { TeamButton(title: "Open \(u.host() ?? "the link")") { NSWorkspace.shared.open(u) } }
                if let c = team.colleague(p.who) { TeamButton(title: "Ask \(c.name) about it", quiet: true) { team.mention(c.name, about: p.title) } }
                Spacer()
                Button("Take off the board") { team.send(TeamCommand("board.remove", id: String(p.id))); opened = nil }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(TP.ink2)
            }
        }
    }
}

/// A pin's file as a picture; large files are only read as large as shown.
private struct PinPicture: View {
    let pin: TeamUpdated.Pin
    var fit = false
    @ViewState private var image: NSImage?
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        ZStack {
            Rectangle().fill(TP.ink.opacity(0.06))
            if let i = image ?? (isStatic ? NSImage(contentsOfFile: pin.file) : nil) { Image(nsImage: i).resizable().aspectRatio(contentMode: fit ? .fit : .fill) } else {
                Image(systemName: pin.kind == "video" ? "film" : pin.kind == "pdf" ? "doc.richtext" : "photo").font(.system(size: 24)).foregroundStyle(TP.ink3)
            }
            if pin.kind == "video", !fit { Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundStyle(.white, .black.opacity(0.45)) }
        }
        .task(id: pin.file) { image = await Self.thumbnail(pin.file, pin.kind, fit ? 1800 : 640) }
        .accessibilityHidden(true)
    }

    static func thumbnail(_ file: String, _ kind: String, _ side: CGFloat) async -> NSImage? {
        guard !file.isEmpty else { return nil }
        let u = URL(fileURLWithPath: file)
        let picture: CGImage? = await Task.detached {
            switch kind {
            case "video":
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: u))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: side, height: side)
                return try? await g.image(at: .zero).image
            case "pdf":
                return PDFDocument(url: u)?.page(at: 0)?.thumbnail(of: CGSize(width: side, height: side), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
            default:
                guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                 kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
            }
        }.value
        return picture.map { NSImage(cgImage: $0, size: .zero) }
    }
}

private struct MoviePlayer: NSViewRepresentable {
    let file: String
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = AVPlayer(url: URL(fileURLWithPath: file))
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause() }
}

private struct PDFPages: NSViewRepresentable {
    let file: String
    var page: Int?
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.backgroundColor = .clear
        v.displayMode = page == nil ? .singlePageContinuous : .singlePage
        v.document = PDFDocument(url: URL(fileURLWithPath: file))
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if let page, let p = v.document?.page(at: page), p != v.currentPage { v.go(to: p) }
    }
}

// MARK: - The showcase

/// One large stage: a colleague's window live, or a presentation they made.
struct ShowcaseView: View {
    @ObservedObject var team: TeamModel
    @ObservedObject var pages: BrowserStage

    private var key: String { team.project?.id ?? "" }

    private var shows: [TeamUpdated.Pin] { (team.now?.board ?? []).filter { $0.kind == "slides" } }
    private var live: [TeamModel.Desk] { team.desks.filter { d in d.pid != nil && team.desk(of: d.id, in: team.project) != nil } }
    /// Who is on a website now, with a page to show.
    private var online: [String] { (team.project?.colleagues ?? []).map(\.id).filter { pages.pages[$0] != nil } }

    /// What is chosen, else who is live, else the newest presentation, else whoever works.
    static func stage(chosen: String?, people: [String], live: [String], shows: [Int]) -> String? {
        if let c = chosen, people.contains(c) || shows.contains(where: { "pin:\($0)" == c }) { return c }
        return live.first ?? shows.first.map { "pin:\($0)" } ?? people.first
    }

    @ViewBuilder var body: some View {
        let desks = Set(team.desks.map(\.id))
        let people = (team.project?.colleagues ?? []).filter { $0.state != "idle" || desks.contains($0.id) }.map(\.id)
        let on = Self.stage(chosen: team.onStage, people: people, live: live.map(\.id) + online, shows: shows.map(\.id))
        if let on {
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 18) {
                    if let p = shows.first(where: { "pin:\($0.id)" == on }) {
                        SlideShow(team: team, pin: p).id(p.id).travels("show:\(p.id)")
                    } else if team.desks.first(where: { $0.id == on })?.pid == nil, pages.pages[on] != nil {
                        StageCard(stage: pages, who: on)
                            .background(TP.surface).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TP.hairline, lineWidth: 1))
                            .aspectRatio(16 / 11, contentMode: .fit).id(on).travels("win:\(key):\(on)", from: "orb:\(key):\(on)")
                        caption(on)
                    } else {
                        GeometryReader { g in WallTile(team: team, state: team.state, who: on, desk: team.desks.first { $0.id == on }, size: g.size) }
                            .aspectRatio(16 / 10, contentMode: .fit).id(on).travels("win:\(key):\(on)", from: "orb:\(key):\(on)")
                        caption(on)
                    }
                }
                .zIndex(1)  // a window that grows onto the stage passes over the others
                if people.count + shows.count > 1 {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Also on").font(.system(size: 15, weight: .semibold)).foregroundStyle(TP.ink2)
                        ForEach(people.filter { $0 != on }, id: \.self) { id in
                            let d = team.desks.first { $0.id == id }
                            pick(id, orb: id, team.name(id), d.map { "Live in \($0.app)" } ?? team.desk(of: id, in: team.project).map(DashboardView.doing) ?? "", desk: d)
                        }
                        ForEach(shows.filter { "pin:\($0.id)" != on }) { p in pick("pin:\(p.id)", orb: p.who, p.title, "Presentation by \(team.name(p.who))", desk: nil) }
                    }
                    .frame(width: 272)
                }
            }
        } else {
            VStack(spacing: 8) {
                Text("The stage is empty").font(.system(size: 24, weight: .bold)).foregroundStyle(TP.ink)
                Text("When a colleague works in an app, you see the window here, live.\nPresentations they make for you appear here too.")
                    .font(.system(size: 15)).foregroundStyle(TP.ink2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.top, 170)
        }
    }

    /// Who is on, with what, and at which step of the plan.
    private func caption(_ who: String) -> some View {
        let d = team.desk(of: who, in: team.project), live = team.desks.first { $0.id == who }
        let i = team.project?.steps.firstIndex { $0.id == d?.step }
        return HStack(spacing: 16) {
            RoamingOrb(id: "orb:\(key):\(who)", color: team.colleague(who)?.color, size: 56, mood: team.mood(who)).id(who)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(team.name(who)): \(d.map(DashboardView.doing) ?? "Free")").font(.system(size: 20, weight: .semibold)).foregroundStyle(TP.ink).lineLimit(2)
                Text([live.map { "Live in \($0.app)" }, i.flatMap { n in team.project.map { "Step \(n + 1) of \($0.steps.count), \($0.steps[n].title)" } }].compactMap { $0 }.joined(separator: ". "))
                    .font(.system(size: 14.5)).foregroundStyle(TP.ink2).lineLimit(1)
            }
            Spacer(minLength: 8)
        }
    }

    private func pick(_ key: String, orb: String, _ title: String, _ line: String, desk: TeamModel.Desk?) -> some View {
        Button { team.onStage = key } label: {
            VStack(alignment: .leading, spacing: 10) {
                if let desk, desk.pid != nil { LiveThumb(desk: desk, size: CGSize(width: 248, height: 128), tag: false).travels("win:\(self.key):\(orb)", from: "orb:\(self.key):\(orb)") }
                HStack(spacing: 10) {
                    RoamingOrb(id: key.hasPrefix("pin:") ? "orb:\(key)" : "orb:\(self.key):\(orb)", color: team.colleague(orb)?.color, size: 30, mood: desk != nil ? .thinking : .calm)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(TP.ink).lineLimit(2).multilineTextAlignment(.leading)
                        Text(line).font(.system(size: 13)).foregroundStyle(TP.ink2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(TP.surface)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Show \(title), \(line)")
    }
}

/// A presentation: arrows or buttons turn the page, Play lets the colleague tell it.
struct SlideShow: View {
    @ObservedObject var team: TeamModel
    let pin: TeamUpdated.Pin
    @ViewState private var at = 0
    @ViewState private var playing = false
    @ViewState private var pages = 0

    private var count: Int { max(1, pin.slides.isEmpty ? pages : pin.slides.count) }
    private var tells: Bool { pin.slides.contains { !$0.say.isEmpty } && team.now?.meeting == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if pin.slides.isEmpty { PDFPages(file: pin.file, page: at) } else {
                    SlideCard(slide: pin.slides[min(at, pin.slides.count - 1)], tint: ColleagueOrb.tint(team.colleague(pin.who)?.color)).id(at).transition(.opacity)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TP.hairline, lineWidth: 1))
            HStack(spacing: 12) {
                ColleagueOrb(color: team.colleague(pin.who)?.color, size: 30, mood: playing ? .talking : .calm)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pin.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(TP.ink).lineLimit(1)
                    Text("\(team.name(pin.who)), \(at + 1) of \(count)").font(.system(size: 12.5).monospacedDigit()).foregroundStyle(TP.ink2)
                }
                Spacer()
                turn("chevron.left", "Previous slide", at > 0) { go(at - 1) }.keyboardShortcut(.leftArrow, modifiers: [])
                turn("chevron.right", "Next slide", at + 1 < count) { go(at + 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                if tells { TeamButton(title: playing ? "Stop" : "Let \(team.name(pin.who)) present") { playing ? stop() : tell() } }
            }
        }
        .onAppear { if pin.slides.isEmpty { pages = PDFDocument(url: URL(fileURLWithPath: pin.file))?.pageCount ?? 1 } }
        .onChange(of: team.speaking) { was, now in
            guard playing, was != nil, now == nil else { return }
            if at + 1 < count { at += 1; tell() } else { playing = false }
        }
        .onDisappear { if playing { stop() } }
    }

    private func turn(_ icon: String, _ name: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink).frame(width: 32, height: 32).background(Circle().fill(TP.ink.opacity(0.07))) }
            .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.35).accessibilityLabel(name)
    }

    private func go(_ n: Int) {
        if playing { stop() }
        withAnimation(.easeOut(duration: 0.18)) { at = n }
    }

    private func tell() {
        playing = true
        let s = pin.slides[at], words = s.say.isEmpty ? s.title : s.say
        team.voice.say(words.isEmpty ? "Next." : words, who: pin.who, voice: team.colleague(pin.who)?.voice, seat: team.colleagues.firstIndex { $0.id == pin.who } ?? 0)
    }

    private func stop() {
        playing = false
        team.voice.stop()
    }
}

struct SlideCard: View {
    let slide: TeamUpdated.Slide
    let tint: Color

    var body: some View {
        GeometryReader { g in
            let u = g.size.width / 100
            HStack(spacing: 4 * u) {
                VStack(alignment: .leading, spacing: 2.6 * u) {
                    if !slide.title.isEmpty {
                        Text(slide.title).font(.system(size: (slide.points.isEmpty && slide.text.isEmpty ? 6 : 4.4) * u, weight: .bold)).foregroundStyle(TP.ink).minimumScaleFactor(0.6)
                    }
                    ForEach(Array(slide.points.enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .firstTextBaseline, spacing: 1.6 * u) {
                            Circle().fill(tint).frame(width: 1.1 * u, height: 1.1 * u).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 0.35 * u }
                            Text(p).font(.system(size: 2.5 * u)).foregroundStyle(TP.ink).minimumScaleFactor(0.6)
                        }
                    }
                    if !slide.text.isEmpty { Text(verbatim: slide.text).font(.system(size: 2.3 * u)).foregroundStyle(TP.ink2).minimumScaleFactor(0.55) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                if !slide.image.isEmpty, let i = NSImage(contentsOfFile: slide.image) {
                    Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 1.4 * u)).frame(maxWidth: 46 * u, maxHeight: .infinity)
                }
            }
            .padding(6 * u)
        }
        .background(TP.surface)
        .accessibilityElement(children: .combine)
    }
}
