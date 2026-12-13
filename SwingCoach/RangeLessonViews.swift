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
                .sheet(item: $selected) { lesson in
                    RangeLessonSheet(lesson: lesson, result: result, report: report,
                                     theme: theme, start: session?.start, swing: swing, swings: sessionSwings)
                }
        }
    }

    private var sessionSwings: [SavedSwing] {
        session?.swings ?? SwingSession.group(SwingLibrary.shared.swings.filter { !$0.isReference })
            .first { $0.swings.contains { $0.id == swing.id } }?.swings ?? []
    }

    private var theme: CoachingTheme? {
        guard report.exclusion == nil, result.isJudged else { return nil }
        let reports = sessionSwings.compactMap { SwingCoachingStore.shared.report(for: $0) }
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
    let swing: SavedSwing
    let swings: [SavedSwing]
    @State private var detent: PresentationDetent = .fraction(0.69)
    @State private var comparing = false
    @State private var alternative: RangeWords?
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
            .id(practicing)
            .safeAreaInset(edge: .bottom) {
                if let theme {
                    if !practicing {
                        action("Practice this pattern") {
                            speech.stop()
                            detent = .large
                            practicing = true
                        }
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
        .presentationDetents([.fraction(0.69), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .task(id: lesson.id) {
            let explainer = RangeExplainer.shared
            let initial = explainer.snapshot(lesson)
            words = initial
            guard result.isJudged, report.exclusion == nil else { return }
            await explainer.request(lesson)
            let updated = explainer.snapshot(lesson)
            if updated != initial { alternative = updated }
        }
        .onDisappear { speech.stop() }
    }

    @ViewBuilder private var explanation: some View {
        let copy = words ?? lesson.local
        let neutral = report.isNeutral(result) || !result.isJudged
        Text(neutral ? result.definition.title : CoachingWords.headline(result)).font(.title2.bold())
        if result.id == .headHeightImpact && !neutral {
            Text(impactObservation).foregroundStyle(.white.opacity(0.86))
        } else {
            section("Read the drawing", result.definition.measures)
            if neutral {
                Text(CoachingWords.notJudgedReason(result, in: report) ?? "Reference only").foregroundStyle(.secondary)
            } else {
                Text("Your mark is \(result.level == 0 ? "inside" : "outside") the middle 70% of our tour sample.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        section("Why it matters", copy.why)
        if result.id == .headHeightImpact && !neutral {
            Text("Head height alone can’t tell us how you struck it. Let your head turn freely.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if let other = comparison, !neutral {
            Button(comparing ? "Hide comparison" : "Compare with your in-zone swing", systemImage: "rectangle.split.2x1") {
                comparing.toggle()
                detent = .large
            }.font(.subheadline.bold()).frame(minHeight: 40)
            if comparing {
                RangePictures(swing: swing, report: report, metric: result.id, other: other)
            }
        }
        if let alternative {
            Button("Show AI wording", systemImage: "text.bubble") {
                words = alternative
                self.alternative = nil
            }
        }
        if theme == nil && !neutral {
            Text("Practice opens when this pattern repeats on at least four swings and half the measured swings.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var impactObservation: String {
        var line = result.value > 0.5 ? "Your head rose from setup to impact."
            : result.value < -0.5 ? "Your head was lower at impact than at setup." : "Your head stayed near its setup height."
        if let bend = report.countedMetric(.postureImpact), bend.level < 0 {
            line += " Your torso also lost about \(Int(abs(bend.value).rounded()))° of forward bend."
        }
        return line + " The green band shows the middle 70% of our tour sample."
    }

    private var comparison: (SavedSwing, SwingCoachingReport)? {
        guard result.level != 0 else { return nil }
        for candidate in swings where candidate.id != swing.id {
            guard let other = SwingCoachingStore.shared.report(for: candidate), other.exclusion == nil,
                  let check = other.countedMetric(result.id), check.isJudged, check.inZone else { continue }
            return (candidate, other)
        }
        return nil
    }

    @ViewBuilder private func drill(_ theme: CoachingTheme) -> some View {
        let drill = RangeDrill(theme)
        Text("\(theme.fault.title) · \(theme.swings) of \(theme.measured) swings")
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        Text(drill.feel).font(.title.bold()).foregroundStyle(Color.accentLime)
        if result.id == .headHeightImpact {
            StrikeGuide()
        } else {
            RangePictures(swing: swing, report: report, metric: result.id, other: comparison)
        }
        section("On the range", drill.range)
        if result.id == .headHeightImpact {
            Text("Check the strike yourself. Auto tracks head height, not where the club touched the mat.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        DisclosureGroup("At home") {
            Text(drill.home).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
        if result.definition.needsClip {
            Text("Club checks need the saved clip. Review after hitting to compare this line.")
        } else if start != nil {
            if result.id != .headHeightImpact {
                Text("Auto checks \(result.definition.title.lowercased()) on three readable swings. First readings can change on review.")
                .font(.footnote).foregroundStyle(.secondary)
            }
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

private struct RangePictures: View {
    let swing: SavedSwing
    let report: SwingCoachingReport
    let metric: CoachingMetricID
    let other: (SavedSwing, SwingCoachingReport)?

    var body: some View {
        let reports = [report, other?.1].compactMap { $0 }
        let region = CoachingFrameView.golferRegion(reports, pictured: reports.compactMap { $0.metric(metric) })
        HStack(spacing: 8) {
            picture(swing, report, "This swing", region)
            if let other { picture(other.0, other.1, "In zone", region) }
        }
        .frame(height: 226)
    }

    private func picture(_ clip: SavedSwing, _ reading: SwingCoachingReport, _ name: String, _ region: CGRect?) -> some View {
        CoachingFrameView(swing: clip, report: reading, metric: metric, cropsToGolfer: true, region: region)
            .overlay(alignment: .bottomLeading) {
                Text(name).font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.black.opacity(0.75), in: Capsule()).padding(8)
            }
            .clipShape(.rect(cornerRadius: 14))
    }
}

/// An iron moving toward the target, viewed from face on. These are illustrative
/// paths. No club-ground contact or ball flight is estimated from the video.
private struct StrikeGuide: View {
    enum PathChoice: String, CaseIterable {
        case setup = "Setup", early = "Heavy", clean = "Ball first", thin = "Thin"

        var detail: String {
            switch self {
            case .setup: "Look down at the mat. Picture a line through the ball and a brush mark just beyond it."
            case .early: "The club meets the ground behind the ball. That can take speed off the shot."
            case .clean: "Aim for the ball first, then a light brush on the target side of the line."
            case .thin: "The leading edge catches the ball near its middle. You may feel a thin strike."
            }
        }
    }
    @State private var choice = PathChoice.setup

    private func setup(_ context: inout GraphicsContext, size: CGSize, x: CGFloat) {
        let mid = size.height / 2
        let ball = CGRect(x: x - 12, y: mid - 12, width: 24, height: 24)
        for i in stride(from: CGFloat.zero, to: size.width, by: 44) {
            context.fill(Path(CGRect(x: i, y: 0, width: 22, height: size.height)),
                         with: .color(.white.opacity(0.03)))
        }
        var guide = Path()
        guide.move(to: CGPoint(x: x, y: 0))
        guide.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(guide, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
        let mark = CGRect(x: x + 19, y: mid - 17, width: min(88, size.width * 0.27), height: 34)
        context.fill(Path(roundedRect: mark, cornerRadius: 10), with: .color(.accentLime.opacity(0.28)))
        for dy in stride(from: -10, through: 10, by: 4) {
            let strip = CGRect(x: mark.minX + CGFloat(abs(dy)), y: mid + CGFloat(dy),
                               width: mark.width - CGFloat(abs(dy) * 2), height: 1.5)
            context.fill(Path(strip), with: .color(.accentLime))
        }
        context.fill(Path(ellipseIn: ball), with: .linearGradient(Gradient(colors: [.white, .gray]),
                    startPoint: ball.origin, endPoint: CGPoint(x: ball.maxX, y: ball.maxY)))
        context.draw(Text("Ball line").font(.caption.bold()).foregroundColor(.white),
                     at: CGPoint(x: x - 9, y: 23), anchor: .trailing)
        context.draw(Text("Brush here").font(.caption.bold()).foregroundColor(.accentLime),
                     at: CGPoint(x: mark.midX, y: mid + 35))
        context.draw(Text("Target →").font(.caption.bold()).foregroundColor(.white),
                     at: CGPoint(x: size.width - 14, y: 23), anchor: .trailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Iron contact", selection: $choice) {
                ForEach(PathChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Canvas { context, size in
                let width = size.width, floor = size.height - 34
                let x = width * 0.42, radius: CGFloat = 12
                let ink = choice == .clean ? Color.accentLime : .orange
                if choice == .setup {
                    setup(&context, size: size, x: x)
                    return
                }
                let low = choice == .early ? x - 42 : x + 44
                let bottom = floor + (choice == .thin ? -5 : 4)
                let ground = CGRect(x: 0, y: floor, width: width, height: 34)
                context.fill(Path(ground), with: .color(Color(red: 0.12, green: 0.27, blue: 0.20)))
                var guide = Path()
                guide.move(to: CGPoint(x: x, y: 33))
                guide.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(guide, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                if choice != .thin {
                    context.fill(Path(roundedRect: CGRect(x: low - 34, y: floor, width: 68, height: 6),
                                      cornerRadius: 3), with: .color(ink))
                }
                let ball = CGRect(x: x - radius, y: floor - radius * 2, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: ball), with: .linearGradient(Gradient(colors: [.white, .gray]),
                    startPoint: ball.origin, endPoint: CGPoint(x: ball.maxX, y: ball.maxY)))
                var arc = Path()
                for i in 0...160 {
                    let dx = width * CGFloat(i) / 160 - low
                    let point = CGPoint(x: dx + low, y: bottom - dx * dx / 290)
                    if i == 0 { arc.move(to: point) } else { arc.addLine(to: point) }
                }
                context.stroke(arc, with: .color(ink), lineWidth: 3)
                context.draw(Text("Target →").font(.caption.bold()).foregroundColor(.white),
                             at: CGPoint(x: width - 14, y: 16), anchor: .trailing)
                context.draw(Text("Ball line").font(.caption.bold()).foregroundColor(.white),
                             at: CGPoint(x: x - 8, y: floor + 18), anchor: .trailing)
            }
            .frame(height: 148)
            .background(Color(red: 0.06, green: 0.13, blue: 0.11), in: .rect(cornerRadius: 14))
            .clipShape(.rect(cornerRadius: 14))
            .accessibilityHidden(true)
            Text(choice.detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}
