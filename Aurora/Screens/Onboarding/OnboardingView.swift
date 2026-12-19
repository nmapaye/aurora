import AuroraCore
import SwiftUI

/// First run: three skippable "Your day as a sky" scenes, then setup as a
/// short conversation. A relaunch mid-setup skips the scenes and resumes at
/// the next unanswered question.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Starting setup couldn't be saved; the story stays so it can be retried.
    @State private var startFailure: String?

    var body: some View {
        ZStack {
            if case .setup = FirstRun(model.state.onboarding) {
                SetupConversationView()
                    .transition(.opacity)
            } else {
                StoryScenesView(failure: startFailure) {
                    var saved = false
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: Motion.contentDuration)) {
                        saved = model.beginSetup()
                    }
                    startFailure = saved ? nil : (model.mutationFailure ?? "Couldn’t start setup. Try again.")
                    if let startFailure { UIAccessibility.post(notification: .announcement, argument: startFailure) }
                }
                .transition(.opacity)
            }
        }
    }
}

/// Dawn, midday light, dusk. Swipe or Continue; Skip is always available
/// and goes straight to setup. The sky changes with the scene.
struct StoryScenesView: View {
    var failure: String?
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    private let scenes = SetupCopy.scenes

    var body: some View {
        let scene = scenes[page]
        ZStack {
            AuroraSky(daypart: scene.daypart)
                .id(scene.daypart)
                .transition(.opacity)
            VStack(spacing: 0) {
                HStack {
                    AuroraMark().frame(width: 32, height: 32)
                    Spacer()
                    // The 44 pt frame and hit shape sit inside the label so
                    // the button itself (and its accessibility frame) is a
                    // full touch target, not just the text (BUG-1d).
                    Button(action: onFinish) {
                        Text("Skip intro")
                            .font(.body.weight(.medium))
                            .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Agrees to the Terms and Privacy Policy and goes to setup.")
                    .accessibilityIdentifier("onboarding-skip-story")
                }
                .padding(.horizontal, Metrics.lg)
                TabView(selection: $page) {
                    ForEach(scenes) { scene in
                        sceneCard(scene).tag(scene.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .interactive))
                if let failure {
                    StatusText(text: failure, tone: .error)
                        .padding(.horizontal, Metrics.lg)
                        .padding(.bottom, Metrics.xs)
                        .frame(maxWidth: Metrics.contentMaxWidth)
                        .accessibilityIdentifier("story-save-failure")
                }
                LegalAcknowledgement()
                    .padding(.horizontal, Metrics.lg)
                    .padding(.bottom, Metrics.xs)
                    .frame(maxWidth: Metrics.contentMaxWidth)
                Button(page == scenes.count - 1 ? "Begin setup" : "Continue") {
                    if page == scenes.count - 1 { onFinish() } else { page += 1 }
                }
                .buttonStyle(.auroraPrimary)
                .padding(.horizontal, Metrics.lg)
                .padding(.bottom, Metrics.md)
                .frame(maxWidth: Metrics.contentMaxWidth)
                .accessibilityIdentifier("story-continue")
            }
        }
        .background(Palette.screen.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeInOut(duration: Motion.contentDuration), value: page)
        .onChange(of: page) { _, _ in Haptics.selection() }
    }

    /// The glass panel sits at the bottom of the page and hugs its text.
    /// When large text makes it taller than the page, the panel fills the
    /// page and its text scrolls inside the glass, fading at the edges the
    /// way setup's transcript does, so a cut-off line reads as more to come.
    private func sceneCard(_ scene: SetupCopy.Scene) -> some View {
        ViewThatFits(in: .vertical) {
            sceneText(scene).padding(Metrics.xl)
            scrollingText(scene)
        }
        .auroraGlass()
        .padding(.top, Metrics.md)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, Metrics.lg)
        .frame(maxWidth: Metrics.contentMaxWidth)
        .frame(maxWidth: .infinity)
        // Clears the page indicator below the card.
        .padding(.bottom, Metrics.xxl + Metrics.lg)
    }

    private func scrollingText(_ scene: SetupCopy.Scene) -> some View {
        ScrollView {
            sceneText(scene).padding(.horizontal, Metrics.xl)
        }
        // Keeps the first and last lines clear of the fades at rest.
        .safeAreaPadding(.vertical, Metrics.xl)
        .scrollIndicatorsFlash(onAppear: true)
        // Large text: open at the headline, not the end of the body.
        .defaultScrollAnchor(.top)
        .mask(
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Metrics.xl)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Metrics.xl)
            }
        )
    }

    private func sceneText(_ scene: SetupCopy.Scene) -> some View {
        VStack(alignment: .leading, spacing: Metrics.sm) {
            Text("\(scene.eyebrow) · \(scene.id + 1) of \(scenes.count)")
                .font(.eyebrow)
                .foregroundStyle(Palette.textSecondary)
            Text(scene.title)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(scene.body)
                .font(.body)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Lets a view pick between two button styles at run time.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
