import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// The mark in front of a step.
struct PlanMark: View {
    let status: String
    var ink: Color
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: Self.symbol(status))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: size + 4, height: size + 4)
            .accessibilityLabel(Self.words(status))
    }

    static func symbol(_ status: String) -> String {
        switch status {
        case "done": return "checkmark.circle.fill"
        case "active": return "circle.dotted.circle"
        case "failed": return "xmark.circle"
        case "skipped": return "minus.circle"
        default: return "circle"
        }
    }

    static func words(_ status: String) -> String {
        switch status {
        case "done": return "Done"
        case "active": return "Working on it"
        case "failed": return "Did not work"
        case "skipped": return "Skipped"
        default: return "Not started"
        }
    }

    static func origin(_ origin: String) -> String? {
        origin == "fix" ? "fix" : origin == "added" ? "added" : nil
    }
}

/// The plan as a small page: a title, a line about it, and steps that open to
/// their details. Everything is edited in place, so one button is enough.
struct PlanCardView: View {
    @ObservedObject var state: AppState
    @ObservedObject var overlayModel: BuddyModel
    let plan: PlanUpdated
    var time: Double = 0

    /// The waiting steps as the user left them; nil: nothing changed.
    @ViewState private var edits: [PlanEdit]?
    @ViewState private var open: Set<String> = []
    @ViewState private var change = ""
    @ViewState private var hovered: String?
    @ViewState private var dragged: String?
    @ViewState private var dragBase: CGFloat = 0
    @FocusState private var editing: String?

    static let width: CGFloat = 440
    static let listHeight: CGFloat = 330
    private static let rowStep: CGFloat = 32

    private typealias P = Theme.Palette
    private var review: Bool { plan.state == "review" }
    private var drafting: Bool { plan.state == "drafting" }
    private var waiting: [PlanEdit] {
        edits ?? plan.steps.filter { $0.status == "pending" }.map { PlanEdit(id: $0.id, title: $0.title, who: $0.who, engine: $0.engine, model: $0.model) }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            heading
            ViewThatFits(in: .vertical) {  // scrolls only when it has to
                page
                ScrollView { page }.defaultScrollAnchor(.top).scrollIndicators(.never)
            }
            .frame(maxHeight: Self.listHeight)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(P.hairline).frame(height: 1).padding(.top, 14)
            bottomBar
        }
        .frame(width: Self.width)
        .contentShape(shape)
        .simultaneousGesture(TapGesture().onEnded { state.holdPlan() })
        .spotlightGlass(shape, emphasized: true, shimmering: drafting, time: time)
        .disabled(drafting)
        .onChange(of: "\(plan.plan_id)#\(plan.rev)") { _, _ in if editing == nil || review { edits = nil } }
        .onChange(of: editing) { _, now in if now == nil { save() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(review ? "Proposed plan" : "Plan")
    }

    // MARK: Page

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(plan.title).font(.system(size: 21, weight: .bold)).foregroundStyle(P.ink).lineLimit(2)
                Spacer(minLength: 0)
                Button { if review { state.cancelPlan() } else { state.planOpen = false } } label: {
                    Image(systemName: review ? "xmark" : "chevron.up")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(P.ink2)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(review ? "Drop this plan (Esc)" : "Close the plan")
                .accessibilityLabel(review ? "Drop this plan" : "Close the plan")
            }
            Text(subtitle).font(.system(size: 13)).foregroundStyle(P.ink2).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 12)
    }

    private var subtitle: String {
        if drafting { return "Changing the plan…" }
        if let note = plan.note { return note }
        return review ? plan.summary : "\(plan.doneCount) of \(plan.counted.count) done"
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(plan.steps.filter { $0.status != "pending" }) { row($0, title: $0.title, at: nil) }
            ForEach(Array(waiting.enumerated()), id: \.element.id) { i, e in
                if let s = plan.steps.first(where: { $0.id == e.id }) { row(s, title: e.title, at: i) }
            }
            if review && !plan.assumptions.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: "lightbulb").font(.system(size: 12)).accessibilityHidden(true)
                    Text(verbatim: tr("I assumed:") + " " + plan.assumptions.joined(separator: " · ")).font(.system(size: 12.5))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(P.ink2)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(P.ink.opacity(0.05)))
                .padding(.horizontal, 26).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `at`: its place among the waiting steps, which can be edited; nil once it started.
    private func row(_ s: PlanStep, title: String, at: Int?) -> some View {
        let shown = open.contains(s.id) || s.status == "active"
        let details = title == s.title ? s.details : []  // a reworded step gets new ones
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                handle(s.id, at: at).opacity(at != nil && (hovered == s.id || dragged == s.id) ? 1 : 0)
                Button {
                    state.holdPlan()
                    if open.contains(s.id) { open.remove(s.id) } else { open.insert(s.id) }
                } label: {
                    Group {
                        if review || s.status == "pending" {
                            Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                                .foregroundStyle(P.ink2).rotationEffect(.degrees(shown ? 90 : 0))
                                .opacity(details.isEmpty ? 0.25 : 1)
                        } else {
                            PlanMark(status: s.status, ink: s.status == "done" ? OB.ok : s.status == "failed" ? P.cutaway : P.ink)
                        }
                    }
                    .frame(width: 18, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title), \(PlanMark.words(s.status))")
                .accessibilityHint(details.isEmpty ? "" : "Shows the details")
                if at != nil {
                    TextField("Step", text: Binding(get: { title }, set: { rename(s.id, $0) }))
                        .textFieldStyle(.plain).focused($editing, equals: s.id).onSubmit { editing = nil }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(P.ink)
                } else {
                    Text(title).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(s.status == "active" ? P.ink : P.ink2).lineLimit(2)
                }
                if let tag = PlanMark.origin(s.origin) {
                    Text(tag).font(.system(size: 11, weight: .medium)).foregroundStyle(P.ink2)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(P.ink.opacity(0.08)))
                }
                Spacer(minLength: 0)
                if let who = waiting.first(where: { $0.id == s.id })?.who ?? s.who {
                    let e = waiting.first { $0.id == s.id }
                    colleague(who, e?.engine ?? s.engine ?? "", e?.model ?? s.model ?? "", for: s.id, title: title)
                }
                if let at, hovered == s.id {
                    Button { remove(at) } label: {
                        Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(P.ink2)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Remove this step").accessibilityLabel("Remove \(title)")
                }
            }
            .frame(minHeight: 28)
            if shown {
                ForEach(Array(details.enumerated()), id: \.offset) { _, d in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(d.done ? "✓" : "•").foregroundStyle(d.done ? OB.ok : P.ink3).frame(width: 10)
                        Text(d.text).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 13))
                    .padding(.leading, 48).padding(.vertical, 1)
                }
            }
        }
        .padding(.leading, 6).padding(.trailing, 20)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(P.ink.opacity(dragged == s.id ? 0.08 : hovered == s.id ? 0.04 : 0)).padding(.horizontal, 8))
        .contentShape(Rectangle())
        .onHover { over in if over { hovered = s.id } else if hovered == s.id { hovered = nil } }
        .contextMenu {
            if let at {
                Button("Move up") { move(at, by: -1) }.disabled(at == 0)
                Button("Move down") { move(at, by: 1) }.disabled(at == waiting.count - 1)
                Button("Remove", role: .destructive) { remove(at) }
            }
        }
    }

    /// Who does the step, and with what when it is not their own model; a click changes both.
    private func colleague(_ who: String, _ engine: String, _ model: String, for id: String, title: String) -> some View {
        let c = state.team.colleague(who), own = engine.isEmpty ? "" : state.team.modelName(engine, model)
        return StepWorkerMenu(team: state.team, who: who, engine: engine, model: model) { w, e, m in
            state.holdPlan()
            var rows = waiting
            if let i = rows.firstIndex(where: { $0.id == id }) { (rows[i].who, rows[i].engine, rows[i].model) = (w, e, m) }
            edits = rows
            save()
        } label: {
            HStack(spacing: 7) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(c?.name ?? "").font(.system(size: 13)).foregroundStyle(P.ink2)
                    if !own.isEmpty { Text(verbatim: own).font(.system(size: 10.5, weight: .medium)).foregroundStyle(P.ink).lineLimit(1).frame(maxWidth: 130, alignment: .trailing) }
                }
                ColleagueOrb(color: c?.color, size: 22)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title) is done by \(c?.name ?? "nobody"). Change")
        .accessibilityValue(own)
    }

    private func handle(_ id: String, at: Int?) -> some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(P.ink3)
            .frame(width: 16, height: 24).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { g in
                    if dragged != id { dragged = id; dragBase = 0 }
                    guard let now = waiting.firstIndex(where: { $0.id == id }) else { return }
                    let away = g.translation.height - dragBase
                    if away > Self.rowStep * 0.7, now < waiting.count - 1 { move(now, by: 1); dragBase += Self.rowStep }
                    if away < -Self.rowStep * 0.7, now > 0 { move(now, by: -1); dragBase -= Self.rowStep }
                }
                .onEnded { _ in dragged = nil; save() })
            .help("Drag to reorder")
            .accessibilityHidden(true)
    }

    // MARK: One field, one button

    private var bottomBar: some View {
        HStack(spacing: 10) {
            TextField(review ? "Ask for a change…" : "Add something…", text: $change)
                .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(P.ink)
                .onChange(of: change) { _, _ in state.holdPlan() }
                .onSubmit {
                    if let edits { state.editPlan(kept(edits), rev: plan.rev) }
                    state.revisePlan(change)
                    change = ""
                }
            if review || drafting {
                TimelineView(.periodic(from: .now, by: 0.5)) { t in
                    main(startTitle(t.date), key: "↩", ring: overlayModel.highlighted == 1) { state.startPlan(edits.map(kept)) }
                        .disabled(kept(waiting).isEmpty)
                }
            } else {
                main(state.runState.paused ? "Resume" : "Pause") {
                    state.runState.paused ? state.resumeTask() : state.pauseTask()
                }
            }
        }
        .padding(.leading, 26).padding(.trailing, 14).padding(.vertical, 12)
    }

    private func startTitle(_ now: Date) -> String {
        guard let end = state.planDeadline else { return "Start" }
        return "Start in \(max(0, Int(end.timeIntervalSince(now).rounded(.up)))) s"
    }

    private func main(_ title: String, key: String? = nil, ring: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                if let key, overlayModel.keysTaken { Text(key).font(.system(size: 12, weight: .medium)).opacity(0.7) }
            }
            .foregroundStyle(P.surface)
            .padding(.horizontal, 20).frame(height: 36)
            .background(Capsule(style: .continuous).fill(P.ink))
            .overlay(Capsule(style: .continuous).inset(by: -3).stroke(P.ink.opacity(ring ? 0.35 : 0), lineWidth: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Editing in place

    private func rename(_ id: String, _ title: String) {
        guard waiting.first(where: { $0.id == id })?.title != title else { return }
        state.holdPlan()
        var rows = waiting
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].title = title }
        edits = rows
    }

    private func move(_ i: Int, by d: Int) {
        guard waiting.indices.contains(i), waiting.indices.contains(i + d) else { return }
        state.holdPlan()
        var rows = waiting
        rows.swapAt(i, i + d)
        withAnimation(SpotlightMotion.tactile) { edits = rows }
        if dragged == nil { save() }
    }

    private func remove(_ i: Int) {
        guard waiting.indices.contains(i) else { return }
        state.holdPlan()
        var rows = waiting
        rows.remove(at: i)
        withAnimation(SpotlightMotion.tactile) { edits = rows }
        save()
    }

    /// A proposal's changes go with Start; a running plan takes them at once.
    private func save() {
        guard !review, !drafting, let edits else { return }
        state.editPlan(kept(edits), rev: plan.rev)
    }

    private func kept(_ rows: [PlanEdit]) -> [PlanEdit] {
        rows.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// Handwriting for the sticky note. Bradley Hand has no Chinese, Japanese or
/// Korean, so those come from pen-written fonts too instead of the system one.
enum Handwriting {
    static let latin = "BradleyHandITCTT-Bold"
    static let others = ["HanziPenTC-W5", "HanziPenSC-W5", "Klee-Demibold", "NanumPen"]

    static func nsFont(_ size: CGFloat) -> NSFont {
        let d = NSFontDescriptor(name: latin, size: size).addingAttributes([
            .cascadeList: others.map { NSFontDescriptor(name: $0, size: size) },
        ])
        return NSFont(descriptor: d, size: size) ?? .systemFont(ofSize: size)
    }

    static func font(_ size: CGFloat) -> Font { Font(nsFont(size) as CTFont) }
}

/// A box drawn by hand, with a tick, a cross, a dash or an arrow in it.
struct PenMark: Shape {
    let status: String

    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var p = Path()
        p.move(to: at(0.10, 0.16))
        p.addQuadCurve(to: at(0.86, 0.12), control: at(0.48, 0.07))
        p.addQuadCurve(to: at(0.88, 0.90), control: at(0.93, 0.50))
        p.addQuadCurve(to: at(0.08, 0.92), control: at(0.50, 0.97))
        p.addQuadCurve(to: at(0.12, 0.10), control: at(0.05, 0.52))
        switch status {
        case "done":
            p.move(to: at(0.24, 0.48))
            p.addQuadCurve(to: at(0.46, 0.76), control: at(0.38, 0.60))
            p.addQuadCurve(to: at(1.10, -0.10), control: at(0.66, 0.22))
        case "failed":
            p.move(to: at(0.26, 0.28)); p.addQuadCurve(to: at(0.74, 0.76), control: at(0.54, 0.48))
            p.move(to: at(0.74, 0.26)); p.addQuadCurve(to: at(0.24, 0.76), control: at(0.46, 0.54))
        case "skipped":
            p.move(to: at(0.26, 0.54)); p.addQuadCurve(to: at(0.74, 0.50), control: at(0.50, 0.47))
        case "active":
            p.move(to: at(0.24, 0.52)); p.addQuadCurve(to: at(0.74, 0.51), control: at(0.50, 0.47))
            p.move(to: at(0.54, 0.31)); p.addQuadCurve(to: at(0.75, 0.51), control: at(0.68, 0.40))
            p.addQuadCurve(to: at(0.53, 0.72), control: at(0.67, 0.62))
        default: break
        }
        return p
    }
}

/// The sticky note: progress only, never takes a click. The same paper in
/// light and dark mode, like a real one.
struct PlanNoteView: View {
    let plan: PlanUpdated
    var paused = false

    static let width: CGFloat = 248
    static let rows = 8
    static let paper = [Color(red: 1.0, green: 0.93, blue: 0.56), Color(red: 0.99, green: 0.88, blue: 0.45)]
    private static let ink = Color(red: 0.20, green: 0.16, blue: 0.05)
    private static let soft = Color(red: 0.38, green: 0.31, blue: 0.11)

    /// At most `rows` steps, always with the running one and what follows it.
    static func window(_ steps: [PlanStep]) -> (shown: ArraySlice<PlanStep>, before: Int, after: Int) {
        guard steps.count > rows else { return (steps[...], 0, 0) }
        let at = steps.firstIndex { $0.status == "active" } ?? steps.firstIndex { $0.status == "pending" } ?? steps.count
        let from = min(max(0, at - 2), steps.count - rows)
        return (steps[from..<(from + rows)], from, steps.count - from - rows)
    }

    private var status: String {
        if paused { return "Paused" }
        switch plan.state {
        case "fixing": return "Finding another way"
        case "waiting": return "Waiting for you"
        case "done": return "All done"
        case "stopped": return "Stopped"
        default: return "\(plan.doneCount) of \(plan.counted.count)"
        }
    }

    var body: some View {
        let w = Self.window(plan.steps)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.title).font(Handwriting.font(17)).lineLimit(2)
                Spacer(minLength: 6)
                Text(status).font(Handwriting.font(13))
                    .foregroundStyle(Self.soft).lineLimit(1).fixedSize()
            }
            if w.before > 0 { more("\(w.before) earlier") }
            ForEach(w.shown) { s in row(s) }
            if w.after > 0 { more("\(w.after) more") }
            if let note = plan.note, plan.underWay {
                Text(note).font(Handwriting.font(13))
                    .foregroundStyle(Self.soft).lineLimit(2)
            }
        }
        .foregroundStyle(Self.ink)
        .padding(.horizontal, 14).padding(.top, 15).padding(.bottom, 13)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 14, topTrailingRadius: 2)
                .fill(LinearGradient(colors: Self.paper, startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.24), radius: 9, x: 1, y: 6)
        )
        .overlay(alignment: .top) {  // the glued strip
            Rectangle().fill(.black.opacity(0.045)).frame(height: 9)
        }
        .rotationEffect(.degrees(0.8))
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 22, trailing: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Plan progress: \(plan.title), \(status)")
    }

    private func more(_ text: String) -> some View {
        Text(text).font(Handwriting.font(13)).foregroundStyle(Self.soft).padding(.leading, 22)
    }

    private func row(_ s: PlanStep) -> some View {
        let gone = s.status == "done" || s.status == "failed" || s.status == "skipped"
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                PenMark(status: s.status)
                    .stroke(s.status == "failed" ? Color(red: 0.70, green: 0.16, blue: 0.12) : Self.ink,
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    .frame(width: 12, height: 12)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    .padding(.trailing, 3)
                    .accessibilityLabel(PlanMark.words(s.status))
                Text(s.title).strikethrough(gone, color: Self.soft)
                    .underline(s.status == "active", color: Self.ink.opacity(0.55))
                    .font(Handwriting.font(15))
                    .foregroundStyle(gone ? Self.soft : Self.ink).lineLimit(2)
                if let tag = PlanMark.origin(s.origin) {
                    Text("(\(tag))").font(Handwriting.font(13)).foregroundStyle(Self.soft).fixedSize()
                }
            }
            if s.status == "active" {
                ForEach(Array(s.details.prefix(6).enumerated()), id: \.offset) { _, d in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(d.done ? "✓" : "–").frame(width: 9)
                        Text(d.text).strikethrough(d.done).lineLimit(2)
                    }
                    .font(Handwriting.font(13.5))
                    .foregroundStyle(Self.soft)
                    .padding(.leading, 20)
                }
            }
        }
    }
}
