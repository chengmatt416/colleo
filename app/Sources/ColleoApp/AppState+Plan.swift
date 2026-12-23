import ColleoClient
import ColleoCore
import Foundation

/// The work plan in the app: the proposal and its countdown, the user's word
/// on it, and when it leaves the screen. The brain owns the plan itself.
extension AppState {
    /// The proposal waits for the user, or they opened the plan of running work.
    var planCardShown: Bool {
        guard let p = plan, !p.steps.isEmpty, !p.over else { return false }
        let m = overlay.model
        guard m.confirm == nil, m.decision == nil, m.clarify == nil else { return false }
        return planOpen || p.state == "review" || p.state == "drafting"
    }

    var planPossible: Bool { effectiveMode != .guide }

    func togglePlanNext() {
        planNext.toggle()
        session?.setPlanNext(planNext)
    }

    func planChanged(_ p: PlanUpdated) {
        let before = plan
        if before?.plan_id != p.plan_id { planOpen = false }
        plan = p
        if p.state == "review" {
            let shown = "\(p.plan_id)#\(p.rev)"
            overlay.model.answerReview = { [weak self] yes in yes ? self?.startPlan() : self?.cancelPlan() }
            if overlay.model.review != shown { overlay.model.review = shown }
            if before?.plan_id == p.plan_id, before?.steps.isEmpty == false, before?.rev != p.rev {
                holdPlan()  // the user changed it, so they are reading it
            }
            if planAutoAccept || inCall, planHeld != p.plan_id, planDeadline == nil { countDown(p) }
        } else {
            overlay.model.review = nil
            stopCountdown()
        }
        if p.over {
            planOpen = false
            // Nothing was proposed: gone at once. Else the note shows how it ended.
            let stay: Double = p.steps.isEmpty ? 0 : p.state == "done" ? 8 : 3
            planTimer?.cancel()
            planTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(stay))
                guard !Task.isCancelled, let self, self.plan?.plan_id == p.plan_id else { return }
                self.plan = nil
            }
        }
    }

    private func countDown(_ p: PlanUpdated) {
        let end = Date().addingTimeInterval(Double(planAutoSeconds))
        planDeadline = end
        planTimer?.cancel()
        planTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            guard !Task.isCancelled, let self, self.planDeadline == end else { return }
            self.startPlan()
        }
    }

    private func stopCountdown() {
        guard planDeadline != nil else { return }
        planDeadline = nil
        planTimer?.cancel()
    }

    /// The user touched the proposal: it waits for them from now on.
    func holdPlan() {
        guard let p = plan, p.state == "review" else { return }
        planHeld = p.plan_id
        stopCountdown()
    }

    func startPlan(_ edits: [PlanEdit]? = nil) {
        guard let p = plan, p.state == "review" else { return }
        stopCountdown()
        overlay.model.review = nil
        session?.planReply(PlanReply(planID: p.plan_id, action: .start, rev: p.rev, steps: edits))
    }

    func cancelPlan() {
        guard let p = plan else { return }
        stopCountdown()
        overlay.model.review = nil
        guard p.state == "review" else { return stop() }
        // Their own choice, not a failure to report.
        userStoppedRuns.insert(TaskBook.run(session: brainSession, task: p.task_id))
        session?.planReply(PlanReply(planID: p.plan_id, action: .cancel))
    }

    /// `rev`: the version the user was editing; steps added since are kept.
    func editPlan(_ steps: [PlanEdit], rev: Int) {
        guard let p = plan else { return }
        holdPlan()
        session?.planReply(PlanReply(planID: p.plan_id, action: .edit, rev: rev, steps: steps))
    }

    func revisePlan(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let p = plan, !t.isEmpty else { return }
        holdPlan()
        session?.planReply(PlanReply(planID: p.plan_id, action: .revise, text: t))
    }

    func dropPlan() {
        stopCountdown()
        overlay.model.review = nil
        planOpen = false
        plan = nil
    }
}
