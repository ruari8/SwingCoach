import SwiftUI

struct RangeSession {
    let swings: [SavedSwing]
    let start: (CoachingTheme) -> Void
}

extension EnvironmentValues {
    @Entry var rangeSession: RangeSession? = nil
}

struct ExplainCheck: View {
    let result: CoachingMetricResult
    let report: SwingCoachingReport
    let swing: SavedSwing
    @Environment(\.rangeSession) private var session
    @State private var selected: RangeLesson?

    var body: some View {
        if let lesson = RangeLesson.all[result.id] {
            Button { selected = lesson } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Explain", systemImage: "text.bubble").fixedSize()
                    Text("Explain").fixedSize()
                    Image(systemName: "text.bubble").frame(width: 44)
                }
            }
                .accessibilityLabel("Explain")
                .font(.appLabel)
                .foregroundStyle(Color.accentLime)
                .frame(minHeight: 44)
                .accessibilityIdentifier("range-explain")
                .task(id: lesson.id) { await RangeExplainer.shared.warm(lesson) }
                .sheet(item: $selected) { lesson in
                    RangeLessonSheet(lesson: lesson, result: result, report: report,
                                     theme: theme, start: session?.start)
                }
        }
    }

    private var theme: CoachingTheme? {
        guard report.exclusion == nil, result.isJudged else { return nil }
        let swings = session?.swings ?? SwingSession.group(SwingLibrary.shared.swings.filter { !$0.isReference })
            .first { $0.swings.contains { $0.id == swing.id } }?.swings ?? []
        let reports = swings.compactMap { SwingCoachingStore.shared.report(for: $0) }
        return CoachingFeedback.themes(in: reports).first {
            $0.metric == result.id && (result.level == 0 || result.level.signum() == $0.direction)
        }
    }
}

private struct RangeLessonSheet: View {
    let lesson: RangeLesson
    let result: CoachingMetricResult
    let report: SwingCoachingReport
    let theme: CoachingTheme?
    let start: ((CoachingTheme) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var speech = RangeSpeech()
    @State private var practicing = false
    @State private var words: RangeWords?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if practicing, let theme {
                        drill(theme)
                    } else {
                        explanation
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 14)
            }
            .safeAreaInset(edge: .bottom) {
                if let theme {
                    if !practicing {
                        action("Practice this pattern") { practicing = true }
                    } else if let start, !result.definition.needsClip {
                        action("Try 3 swings") { dismiss(); start(theme) }
                    }
                }
            }
            .navigationTitle(practicing ? "Practice" : CoachingWalkthrough.place(result.position))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !practicing {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Listen", systemImage: "speaker.wave.2.fill") {
                            speech.speak((words ?? lesson.local).voice)
                        }
                    }
                }
                if practicing {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.left") { practicing = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.accentLime)
        .presentationDetents([.fraction(0.63), .large])
        .presentationDragIndicator(.visible)
        .onAppear { words = RangeExplainer.shared.snapshot(lesson) }
        .onDisappear { speech.stop() }
    }

    @ViewBuilder private var explanation: some View {
        let copy = words ?? lesson.local
        let neutral = report.isNeutral(result) || !result.isJudged
        Text(neutral ? result.definition.title : CoachingWords.headline(result)).font(.title2.bold())
        section("Read the drawing", result.id == .headHeightImpact
                ? "Compare the circle around your head with its height at setup." : result.definition.measures)
        if neutral {
            Text(CoachingWords.notJudgedReason(result, in: report) ?? "Reference only").foregroundStyle(.secondary)
        } else {
            Text("The zone shows the middle 70% of our tour sample. Your mark is \(result.level == 0 ? "inside" : "outside") that range.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        section("Why it matters", copy.why)
        if theme == nil && !neutral {
            Text("Practice opens when this pattern repeats on at least four swings and half the measured swings.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func drill(_ theme: CoachingTheme) -> some View {
        let drill = RangeDrill(theme)
        Text("\(theme.fault.title) · \(theme.swings) of \(theme.measured) swings")
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        Text(drill.feel).font(.title.bold()).foregroundStyle(Color.accentLime)
        section("On the range", drill.range)
        DisclosureGroup("At home") {
            Text(drill.home).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
        if result.definition.needsClip {
            Text("Club checks need the saved clip. Review after hitting to compare this line.")
        } else if start != nil {
            Text("Auto checks \(result.definition.title.lowercased()) on three readable swings. First readings can change on review.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("To track a set, open a matching swing in Auto during your range visit.")
        }
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(body).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func action(_ title: String, run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5) }
            .buttonStyle(.borderedProminent).foregroundStyle(.black)
            .padding(.horizontal, 20).padding(.vertical, 10).background(.ultraThinMaterial)
    }
}

struct PracticePanel: View {
    @ObservedObject var coach: RangeCoach
    let swings: [SavedSwing]
    let open: (AutoSwingReviewPresentation) -> Void
    @State private var reviewing = false

    var body: some View {
        if let set = coach.practice {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(set.complete ? (set.stopped ? "Set stopped" : "Set complete") : RangeDrill(set.theme).feel)
                        .font(.headline)
                    Text("\(set.reps.count) of 3" + (set.skipped.map { " · Skipped: " + $0 } ?? ""))
                        .font(.subheadline.bold()).foregroundStyle(.white)
                }
                Spacer()
                if set.complete {
                    Button("Dismiss set", systemImage: "xmark") { coach.reset() }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44).foregroundStyle(.white)
                    Button("Review") { reviewing = true }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                } else {
                    Button("Stop") { coach.stop() }.buttonStyle(.bordered)
                }
            }
            .padding().background(.black.opacity(0.8), in: .rect(cornerRadius: 20)).padding(.bottom, 10)
            .sheet(isPresented: $reviewing) {
                NavigationStack {
                    List {
                        Section {
                            Text(set.reps.isEmpty ? "No readable swings" : "\(set.inZone) of \(set.reps.count) in zone")
                                .font(.title2.bold())
                            ForEach(Array(set.reps.enumerated()), id: \.element.id) { index, rep in
                                Button {
                                    reviewing = false
                                    open(AutoSwingReviewPresentation(startAt: rep.id, metric: set.theme.metric))
                                } label: {
                                    HStack {
                                        if let swing = swings.first(where: { $0.id == rep.id }),
                                           let report = SwingCoachingStore.shared.report(for: swing) {
                                            CoachingFrameView(swing: swing, report: report, metric: set.theme.metric,
                                                              cropsToGolfer: true)
                                                .frame(width: 80, height: 100).clipShape(.rect(cornerRadius: 10))
                                        }
                                        Text("Rep \(index + 1)")
                                        Spacer()
                                        VStack(alignment: .trailing) {
                                            Text(rep.label(direction: set.theme.direction))
                                            if rep.level != 0 {
                                                Text(CoachingSeverity(level: rep.level).word)
                                                    .font(.caption.bold()).foregroundStyle(Color.coachingLevelText(rep.level))
                                            }
                                        }.foregroundStyle(.white)
                                        Image(systemName: "chevron.right")
                                    }
                                }.disabled(!swings.contains { $0.id == rep.id })
                            }
                        } header: {
                            Text(CoachingMetricDefinition.definition(set.theme.metric).title)
                        } footer: {
                            Text("First readings from Auto. The saved clip may refine these checks.")
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        VStack(spacing: 10) {
                            Button {
                                reviewing = false
                                coach.start(set.theme, swings: swings)
                            } label: {
                                Text("Repeat · 3 swings").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
                            }
                            .buttonStyle(.borderedProminent).foregroundStyle(.black)
                            Button("Finish") { reviewing = false; coach.reset() }
                                .frame(minHeight: 44)
                        }.padding(.horizontal, 20).padding(.top, 10).background(.ultraThinMaterial)
                    }
                    .navigationTitle(set.stopped ? "Stopped early" : "Practice review")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .presentationDetents([.large])
                .preferredColorScheme(.dark)
                .tint(.accentLime)
            }
        }
    }
}
