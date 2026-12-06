import SwiftUI

@main
struct KeyboardDictationDemoApp: App {
    var body: some Scene {
        WindowGroup {
            CalciRootView()
        }
    }
}

private struct CalciRootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsIntro = true

    var body: some View {
        ZStack {
            if showsIntro && !reduceMotion {
                CalciLaunchAnimation()
                    .transition(.opacity)
                    .zIndex(1)
            } else {
                NavigationStack {
                    ContentView()
                }
                .transition(.identity)
            }
        }
        .task {
            guard showsIntro, !reduceMotion else {
                showsIntro = false
                return
            }
            do {
                try await Task.sleep(for: CalciLaunchAnimation.duration)
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.18)) {
                showsIntro = false
            }
        }
        .onChange(of: reduceMotion) {
            if reduceMotion { showsIntro = false }
        }
    }
}
