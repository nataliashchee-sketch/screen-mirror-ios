import SwiftUI

/// First-launch welcome pages.
struct OnboardingView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CastManager.self) private var cast
    @State private var page = 0

    private let pages: [OnboardingPage] = [
        OnboardingPage(symbol: "sparkles.tv.fill", color: .blue, title: "Your iPhone on the big screen", text: "Show photos, videos, music and documents on your TV, and use your iPhone as a remote. Free, with no ads."),
        OnboardingPage(symbol: "wifi", color: .teal, title: "Same Wi-Fi, that’s all", text: "Keep your iPhone and TV on the same Wi-Fi. No cables, no extra boxes."),
        OnboardingPage(symbol: "tv.badge.wifi", color: .indigo, title: "Works with your TV", text: "Android TV, Google TV, Xiaomi, Sony, Philips, TCL, Chromecast, plus many Samsung and LG TVs."),
        OnboardingPage(symbol: "lock.shield.fill", color: .green, title: "Allow Local Network", text: "On the next step iOS asks to find devices on your network. Tap “Allow” so the app can see your TV.")
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, item in
                    OnboardingPageView(page: item, isActive: page == index)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            VStack(spacing: 12) {
                Button {
                    next()
                } label: {
                    Text(page == pages.count - 1 ? "Get Started" : "Continue")
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("onboarding.continue")

                Button("Skip") { finish() }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .opacity(page == pages.count - 1 ? 0 : 1)
                    .accessibilityIdentifier("onboarding.skip")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Color(.systemBackground))
    }

    private func next() {
        Feedback.tap()
        if page < pages.count - 1 {
            withAnimation(.snappy) { page += 1 }
        } else {
            finish()
        }
    }

    private func finish() {
        // Starting discovery shows the Local Network permission prompt.
        cast.startDiscovery()
        AppAnalytics.log("onboarding_done")
        withAnimation(.smooth) { settings.hasOnboarded = true }
    }
}

struct OnboardingPage {
    let symbol: String
    let color: Color
    let title: LocalizedStringKey
    let text: LocalizedStringKey
}

struct OnboardingPageView: View {
    let page: OnboardingPage
    let isActive: Bool

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            ZStack {
                Circle()
                    .fill(page.color.opacity(0.12))
                    .frame(width: 220, height: 220)
                Circle()
                    .fill(page.color.opacity(0.18))
                    .frame(width: 160, height: 160)
                Image(systemName: page.symbol)
                    .font(.system(size: 72, weight: .semibold))
                    .foregroundStyle(page.color.gradient)
                    .symbolRenderingMode(.hierarchical)
                    .symbolEffect(.bounce, value: isActive)
            }
            VStack(spacing: 12) {
                Text(page.title)
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text(page.text)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            Spacer()
            Spacer()
        }
    }
}
