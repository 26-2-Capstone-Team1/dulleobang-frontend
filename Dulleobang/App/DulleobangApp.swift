import SwiftUI

@main
struct DulleobangApp: App {
    @StateObject private var session = Session.shared
    @State private var launching = true                    // 시작 화면 (LaunchView) 을 덮고 있는지

    init() {
        SocialLogin.configure()                            // 카카오 SDK 초기화 (앱 키는 Info.plist)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(session)
                    .preferredColorScheme(.light)          // 데모 디자인은 라이트 모드 기준
                    .tint(DB.accent)
                    .task { await session.refresh() }
                    .onOpenURL { url in SocialLogin.handle(url) }   // 카카오톡 · 구글 로그인 뒤 돌아오는 주소
                if launching {                             // 첫 화면은 밑에서 먼저 불러오고, 준비되면 걷는다
                    LaunchView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .task { await finishLaunch() }
        }
    }

    /// 첫 화면(홈의 첫 매물 목록, 로그인 화면)이 준비되면 시작 화면을 걷는다. 깜빡이지 않게 최소 LaunchView.minSeconds,
    /// 서버가 느려도 LaunchView.maxSeconds 뒤에는 걷는다 (그때는 홈이 자기 불러오는 표시를 보인다)
    @MainActor private func finishLaunch() async {
        let start = Date()
        while !LaunchGate.shared.ready, Date().timeIntervalSince(start) < LaunchView.maxSeconds {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let shown = Date().timeIntervalSince(start)
        if shown < LaunchView.minSeconds { try? await Task.sleep(for: .seconds(LaunchView.minSeconds - shown)) }
        withAnimation(.easeOut(duration: 0.35)) { launching = false }
    }
}
