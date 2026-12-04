import ImageIO
import MapKit
import PhotosUI
import SwiftUI

/// 매물 상세 (데모 "임차인의 매물 보기" 2번째 화면):
/// 사진(+ 3D로 보기 · 평면도) · 표시(3D · 실측 · 인증) · 가격 · 핵심 4칸 · 3D 공간(평면도 · 실측 · 둘러보기 / 입주 예상 / 내 가구) · 상세 정보 · 옵션 아이콘 · 생활 환경 · 위치 · ♡ + 채팅하기
struct ListingDetailView: View {
    let listingId: String
    @EnvironmentObject private var session: Session
    @Environment(\.navigate) private var navigate
    @State private var listing: Listing?
    @State private var space: SpaceResponse?
    @State private var myRoomState: RoomState?          // 내가 만든 입주 상태 (다른 사람 것은 볼 수 없다)
    @State private var job: AIJob?
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var viewer: ViewerRoute?
    @State private var showCapture = false
    @State private var showSavedUpload = false          // (디버그) 기기에 남은 촬영본을 이 매물에 올리기
    @State private var showReport = false
    @State private var openingChat = false
    @State private var reloadToken = 0
    @State private var isVisible = false
    @State private var confirmCancelJob = false
    @State private var showPhotoEditor = false
    @State private var coverCount = 0                    // 이 기기에서 방금 공간을 촬영해 골라 둔 방 사진 수 (올린 사람만)
    @State private var preparing3D: Double?              // 3D 를 이 기기로 미리 받는 중 (0…1, 12.04). 사진 칸에 방 미리보기 영상
    @State private var prefetchRun: UUID?

    /// 이 매물을 올린 중개사 본인인가
    private var isOwner: Bool {
        guard let me = session.userId, let owner = listing?.agent?.userId else { return false }
        return me == owner
    }

    var body: some View {
        Group {
            if let l = listing {
                content(l)
            } else if let loadError {
                VStack(spacing: DB.Space.m) {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "매물을 불러오지 못했습니다", message: loadError)
                    Button("다시 시도") { reloadToken += 1 }.buttonStyle(.dbPill())
                }
                .frame(maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !isOwner {           // 내가 올린 매물은 신고할 수 없다 (서버 SELF_REPORT_FORBIDDEN)
                    Menu {
                        Button("신고하기", systemImage: "exclamationmark.bubble") { showReport = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
                if isOwner {
                    Menu {
                        Button("매물 사진 바꾸기", systemImage: "photo.on.rectangle") { showPhotoEditor = true }
                        #if DEBUG                // 개발용: 다시 찍지 않고 기기에 남은 촬영본으로 실서버 처리를 시험
                        Button("저장된 촬영본 올리기 (개발)", systemImage: "tray.and.arrow.up") { showSavedUpload = true }
                        #endif
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
        .task(id: reloadToken) { await load() }
        .task(id: prefetchKey) { await prefetch3D() }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .fullScreenCover(item: $viewer, onDismiss: { Task { await reloadSpaceCard() } }) { r in
            SpaceViewerView(route: r, isBroker: isOwner)
        }
        .fullScreenCover(isPresented: $showCapture, onDismiss: { reloadToken += 1 }) {
            CaptureFlowView(target: .listing(listingId))
        }
        .sheet(isPresented: $showSavedUpload, onDismiss: { reloadToken += 1 }) {
            SavedCaptureUploadView(listingId: listingId)
        }
        .sheet(isPresented: $showPhotoEditor, onDismiss: { reloadToken += 1 }) {
            ListingPhotoEditor(listingId: listingId, currentCount: listing?.photoUris.count ?? 0)
        }
        .sheet(isPresented: $showReport) {
            ReportSheet(listingId: listingId).presentationDetents([.large])
        }
        .errorAlert($actionError)
        .confirmationDialog("대기 중인 3D 작업을 취소할까요?", isPresented: $confirmCancelJob, titleVisibility: .visible) {
            Button("작업 취소", role: .destructive) { Task { await cancelJob() } }
            Button("계속 기다리기", role: .cancel) {}
        } message: {
            Text("AI 가 아직 시작하지 않은 작업이에요. 취소하면 공간을 다시 촬영해 올릴 수 있어요.")
        }
    }

    // MARK: - 본문

    private func content(_ l: Listing) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PhotoCarousel(uris: l.photoUris, show3D: l.isSpaceReady, generating3D: l.isSpaceGenerating,
                              preparing3D: preparing3D, onOpen3D: { open3D(l) }, onOpenPlan: { openPlan(l) })

                VStack(alignment: .leading, spacing: DB.Space.xxxl) {
                    if isOwner, coverCount > 0 { coverPrompt }
                    VStack(alignment: .leading, spacing: DB.Space.xs) {
                        badges(l)
                        Text(Fmt.price(l)).font(.title.weight(.bold)).foregroundStyle(DB.ink)
                        if !l.location.isEmpty {
                            Text(l.location).font(.subheadline).foregroundStyle(DB.sub)
                        }
                        FactGrid(listing: l).padding(.top, DB.Space.l)
                    }

                    section("3D 공간") { spaceCard(l) }

                    section("상세 정보") {
                        InfoRow(label: Fmt.dealLabel(l), value: Fmt.priceShort(l))
                        InfoRow(label: "관리비", value: Fmt.fee(l))
                        InfoRow(label: "방종류", value: Fmt.roomType(l.roomType).ifEmpty("-"))
                        InfoRow(label: "해당층/건물층", value: Fmt.floors(l))
                        InfoRow(label: "전용/공급면적", value: Fmt.areas(l))
                        InfoRow(label: "방 수/욕실 수", value: Fmt.roomsBaths(l))
                        InfoRow(label: "입주 가능일", value: Fmt.available(l.availableFrom))
                    }

                    if let opts = l.rentalOptions, !opts.isEmpty {
                        section("옵션") { OptionIconGrid(keys: opts) }
                    }

                    if let env = l.livingEnvironment?.trimmed, !env.isEmpty {
                        section("생활 환경") {
                            Text(env).font(.subheadline).foregroundStyle(DB.ink).fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let lat = l.latitude, let lng = l.longitude {
                        section("위치") {
                            LocationPreview(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                            caption: Fmt.shortLocation(l.location))
                        }
                    }

                    if let a = l.agent, a.name != nil || a.officeName != nil {
                        section(a.isVerified ? "중개사" : "등록한 사람") { agentRow(a) }
                    }
                }
                .padding(.horizontal, DB.Space.xl)
                .padding(.top, DB.Space.xxl)
                .padding(.bottom, DB.Space.xxl)
            }
        }
        .ignoresSafeArea(edges: .top)
        .refreshable { await load(followJob: false) }
        .safeAreaInset(edge: .bottom) { bottomBar(l) }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.m) {
            Text(title).font(.title3.weight(.bold)).foregroundStyle(DB.ink)
            content()
        }
    }

    /// 방금 이 기기에서 공간을 촬영했으면 그 사진으로 매물 사진을 바꿀 수 있다고 알린다 (올린 사람만, 12.04)
    private var coverPrompt: some View {
        Button { showPhotoEditor = true } label: {
            HStack(spacing: DB.Space.m) {
                Image(systemName: "photo.on.rectangle.angled").font(.title3).foregroundStyle(DB.accentInk)
                VStack(alignment: .leading, spacing: DB.Space.xxs) {
                    Text("방금 찍은 방 사진 \(coverCount)장이 있어요").font(.subheadline.weight(.semibold)).foregroundStyle(DB.ink)
                    Text("매물 사진을 실제 방 사진으로 바꿀 수 있어요").font(.caption).foregroundStyle(DB.sub)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(DB.sub)
            }
            .padding(DB.Space.m)
            .background(DB.accentSoft, in: RoundedRectangle(cornerRadius: DB.Radius.m))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 가격 위 표시: 3D 공간(만드는 중이면 3D 생성 중), LiDAR 실측, 인증 중개사 (바탕 없이 아이콘 + 글자)
    @ViewBuilder private func badges(_ l: Listing) -> some View {
        let measured = l.isSpaceReady && (space?.roomDimensions != nil || space?.roomGeometry?.walls.isEmpty == false)
        if l.isSpaceReady || l.isSpaceGenerating || l.agent?.isVerified == true {
            HStack(spacing: DB.Space.m) {
                if l.isSpaceReady { StatusLabel(text: "3D 공간", icon: "cube.fill") }
                else if l.isSpaceGenerating { StatusLabel(text: "3D 생성 중", icon: "hourglass", color: DB.warning) }
                if measured { StatusLabel(text: "LiDAR 실측", icon: "ruler") }
                if l.agent?.isVerified == true { VerifiedBrokerBadge() }
            }
            .padding(.bottom, DB.Space.xs)
        }
    }

    private func open3D(_ l: Listing) {
        viewer = ViewerRoute(listing: l, knownRoomStateId: myRoomState?.roomStateId)
    }

    /// 평면도: 같은 3D 뷰어를 위에서 내려다보는 '평면' 보기로 연다
    private func openPlan(_ l: Listing) {
        var r = ViewerRoute(listing: l, knownRoomStateId: myRoomState?.roomStateId)
        r.startInPlan = true
        viewer = r
    }

    // MARK: - 3D 미리 받기 (12.04)

    /// 미리 받을 방 파일 (3D 가 있고 공간 정보를 받았을 때). 바뀌면 다시 받는다
    private var prefetchKey: String? {
        guard listing?.isSpaceReady == true, let s = space else { return nil }
        return SpacePrefetch.roomFile(s)?.uri
    }

    /// 상세를 보는 동안 뷰어가 열 파일을 받아 둔다 (Wi-Fi 에서만). 실제로 받는 동안 사진 칸에 '3D 준비 중'과 방 미리보기 영상
    private func prefetch3D() async {
        guard prefetchKey != nil, let s = space else { return }
        let run = UUID()
        prefetchRun = run
        await SpacePrefetch.run(s) { p in
            Task { @MainActor in if prefetchRun == run { preparing3D = min(max(p, 0), 1) } }
        }
        guard prefetchRun == run else { return }
        prefetchRun = nil
        withAnimation(.snappy) { preparing3D = nil }
    }

    // MARK: - 3D 공간 카드 (둘러방 기능)

    private func spaceCard(_ l: Listing) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.m) {
            switch l.isSpaceGenerating ? "GENERATING" : (l.space3DInfo?.status ?? "NONE") {
            case "COMPLETED":
                if regenerating {                                // 다시 촬영한 촬영본으로 새로 만드는 중 (예전 3D 는 그대로 볼 수 있다)
                    HStack(spacing: DB.Space.s) {
                        ProgressView()
                        Text("새 촬영본으로 3D 를 다시 만드는 중" + (job?.percent.map { " \($0)%" } ?? ""))
                            .font(.subheadline).foregroundStyle(DB.ink)
                    }
                }
                HStack(spacing: DB.Space.m) {
                    Button { openPlan(l) } label: {
                        MiniFloorPlan(room: space.map { Room(space: $0) })
                            .frame(width: 104, height: 78)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: DB.Radius.s))
                            .overlay(RoundedRectangle(cornerRadius: DB.Radius.s).stroke(DB.line))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("평면도 보기")
                    if let s = space {
                        spaceSummary(s)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                Button {
                    open3D(l)
                } label: {
                    Label("3D 공간 둘러보기", systemImage: "cube.transparent")
                }
                .buttonStyle(.dbPrimary)
                HStack(spacing: DB.Space.s) {
                    // 입주 예상 공간은 각자 만든다: 만든 게 있으면 열고, 없으면 "가구 빼 보기"로 만든다
                    if let rs = myRoomState?.roomStateId {
                        Button {
                            viewer = ViewerRoute(listing: l, roomStateId: rs)
                        } label: {
                            Label("입주 예상 공간", systemImage: "sparkles")
                        }
                        .buttonStyle(.dbSecondary)
                    } else if space?.objects.contains(where: \.canRemove) == true {
                        Button {
                            viewer = ViewerRoute(listing: l, openRemoval: true)
                        } label: {
                            Label("가구 빼 보기", systemImage: "sparkles")
                        }
                        .buttonStyle(.dbSecondary)
                    }
                    Button {
                        viewer = ViewerRoute(listing: l, roomStateId: myRoomState?.roomStateId, openFurnitureTray: true)
                    } label: {
                        Label("내 가구 놓아보기", systemImage: "sofa")
                    }
                    .buttonStyle(.dbSecondary)
                }
            case "GENERATING":                                   // 실서버는 NONE + jobId, 데모 서버는 QUEUED, RUNNING (Listing.isSpaceGenerating)
                HStack(spacing: DB.Space.s) {
                    ProgressView()
                    Text(progressText).font(.subheadline).foregroundStyle(DB.ink)
                }
                Text("촬영본으로 3D 공간을 만드는 중입니다. 완료되면 이 화면에서 바로 둘러볼 수 있어요.")
                    .font(.caption).foregroundStyle(DB.sub)
                if isOwner, job?.isQueued == true {             // 대기열에 오래 머물면 취소하고 다시 올릴 수 있다
                    Button("대기 중인 작업 취소", role: .destructive) { confirmCancelJob = true }
                        .font(.footnote)
                }
            case "FAILED":
                Label("3D 생성에 실패했습니다", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(DB.danger)
                Text(isOwner ? "공간을 다시 촬영해 주세요." : "중개사에게 재촬영을 요청해 주세요.")
                    .font(.caption).foregroundStyle(DB.sub)
            default:
                Text("아직 3D 공간이 없는 매물입니다. 사진만 볼 수 있습니다.")
                    .font(.subheadline).foregroundStyle(DB.sub)
            }
            if isOwner, !l.isSpaceGenerating, !regenerating {   // 만드는 동안 다시 올리면 서버가 거절한다 (409 ACTIVE_JOB_EXISTS)
                Button {
                    showCapture = true
                } label: {
                    Label(l.isSpaceReady ? "공간 다시 촬영" : "공간 촬영하기", systemImage: "camera.viewfinder")
                }
                .buttonStyle(.dbSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func spaceSummary(_ s: SpaceResponse) -> some View {
        let room = Room(space: s)
        let d = s.roomDimensions
        let f = room.footprint                                  // 벽으로 잰 크기가 있으면 그것 (서버 값은 축에 맞춘 범위일 수 있다)
        let w = f?.width ?? d?.width ?? room.width, dp = f?.depth ?? d?.depth ?? room.depth
        let h = d?.height ?? (room.ceilingY - room.floorY)
        let counts = [("문", room.doors.count), ("창", room.windows.count), ("가구", s.objects.count)]
            .filter { $0.1 > 0 }.map { "\($0.0) \($0.1)개" }
        return VStack(alignment: .leading, spacing: DB.Space.xxs) {      // 'LiDAR 실측' 은 가격 위 표시에 있다
            Text(String(format: "%.2f × %.2f m", w, dp)).font(.title3.weight(.bold)).foregroundStyle(DB.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text("층고 \(Fmt.m(h)), \(Fmt.area(f?.area ?? d?.area ?? w * dp))").font(.caption).foregroundStyle(DB.sub)
                .lineLimit(1).minimumScaleFactor(0.8)
            if !counts.isEmpty {                                  // 문 0, 창 0 처럼 없는 것은 쓰지 않는다
                Text(counts.joined(separator: ", ")).font(.caption).foregroundStyle(DB.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 이미 3D 가 있는데 다시 촬영한 촬영본으로 새로 만드는 중 (실서버: COMPLETED + jobId. 작업은 올린 사람만 읽을 수 있다)
    private var regenerating: Bool {
        guard listing?.isSpaceReady == true, let j = job else { return false }
        return !j.isDone && !j.isFailed
    }

    /// 만드는 중 한 줄. 작업을 읽지 못한 사람(올린 사람이 아님)에게는 진행률 없이 '3D 생성 중'
    private var progressText: String {
        guard let j = job else { return "3D 생성 중" }
        if j.isQueued { return "3D 생성 대기 중" }
        return "3D 생성 중" + (j.percent.map { " \($0)%" } ?? "")       // 서버 상태 이름(RUNNING …)을 그대로 보여 주던 것
    }

    private func agentRow(_ a: AgentSummary) -> some View {
        HStack(spacing: DB.Space.m) {
            Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(DB.faint)
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                HStack(spacing: DB.Space.s) {
                    Text(a.officeName ?? a.name ?? "중개사").font(.subheadline.weight(.bold)).foregroundStyle(DB.ink)
                    if a.isVerified { VerifiedBrokerBadge() }
                }
                let line = [a.officeName == nil ? nil : a.name, a.phone].compactMap { $0 }.joined(separator: ", ")
                if !line.isEmpty { Text(line).font(.caption).foregroundStyle(DB.sub) }
                if !a.isVerified {
                    Text("집주인 직접 등록 매물").font(.caption).foregroundStyle(DB.sub)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 하단 바

    private func bottomBar(_ l: Listing) -> some View {
        HStack(spacing: DB.Space.m) {
            HeartButton(listingId: l.listingId, framed: true)
            if isOwner, l.isSpaceGenerating || regenerating {    // 만드는 동안에는 다시 올릴 수 없다 (409 ACTIVE_JOB_EXISTS)
                Button("3D 생성 중") {}
                    .buttonStyle(.dbPrimary)
                    .disabled(true)
            } else if isOwner {
                Button(l.isSpaceReady ? "공간 다시 촬영" : "공간 촬영하기") { showCapture = true }
                    .buttonStyle(.dbPrimary)
            } else {
                Button {
                    Task { await openChat(l) }
                } label: {
                    if openingChat { ProgressView().tint(Color.white) } else { Text("채팅하기") }
                }
                .buttonStyle(.dbPrimary)
                .disabled(openingChat)
            }
        }
        .padding(.horizontal, DB.Space.xl)
        .padding(.top, DB.Space.m)
        .padding(.bottom, DB.Space.s)
        .background(Color.white.shadow(DB.Shadow.bar.style))
    }

    // MARK: - 동작

    private func openChat(_ l: Listing) async {
        openingChat = true
        defer { openingChat = false }
        do {
            let chatId = try await ChatAPI.open(listingId: l.listingId)
            if isVisible { navigate(.chat(chatId)) }      // 그 사이 화면을 떠났으면 밀어 넣지 않는다
        } catch {
            actionError = error.userMessage
        }
    }

    /// followJob: 3D 생성 중이면 끝날 때까지 진행률을 보여 준 뒤 한 번만 다시 불러온다
    private func load(followJob: Bool = true) async {
        do {
            let l = try await ListingAPI.get(listingId)
            listing = l
            loadError = nil
            coverCount = CoverPhotos.saved(listingId: listingId).count
            session.recordView(l)
            if l.isSpaceReady {
                await reloadSpaceCard()
            }
            // 만드는 중이면(처음 만들기, 또는 다시 촬영해 새로 만들기) 끝날 때까지 진행률을 보여 준 뒤 한 번만 다시 불러온다.
            // 작업은 올린 사람만 읽을 수 있어서 다른 사람에게는 진행률 없이 '3D 생성 중' 만 보인다
            if followJob, isOwner, let jobId = l.space3DInfo?.jobId, l.isSpaceGenerating || l.isSpaceReady {
                do {
                    job = try await JobAPI.wait(jobId, every: 5) { j in job = j }
                } catch {
                    return                                       // 진행률을 못 읽어도(취소 포함) 화면은 그대로 둔다
                }
                await load(followJob: false)
            }
        } catch {
            if error.isCancellation { return }
            if listing == nil { loadError = error.userMessage } else { actionError = error.userMessage }
        }
    }

    /// 대기열에 머문 3D 작업 취소 (올린 사람만). 취소하면 공간을 다시 촬영해 올릴 수 있다 (409 ACTIVE_JOB_EXISTS 해소)
    private func cancelJob() async {
        guard let jobId = listing?.space3DInfo?.jobId else { return }
        do {
            try await JobAPI.cancel(jobId)
            job = nil
            reloadToken += 1
        } catch {
            if let e = error as? APIError, e.isMissingEndpoint {
                actionError = "지금은 앱에서 작업을 취소할 수 없어요"
            } else {
                actionError = "작업을 취소하지 못했어요. \(error.userMessage)"
            }
        }
    }

    /// 3D 카드: 공간 정보와 내 입주 상태를 함께 받아 한 번에 바꾼다 (버튼이 깜빡이지 않게).
    /// 입주 상태는 만든 사람만 보므로 3D 화면에서 새로 만들거나 중개사가 가구 구분을 바꾸고 돌아왔을 때도 다시 받는다
    private func reloadSpaceCard() async {
        guard listing?.isSpaceReady == true else { return }
        let s = try? await ListingAPI.space(listingId)
        let rs = await RoomStateAPI.latestReady(listingId: listingId, spaceVersion: s?.spaceVersion)
        if let s { space = s }
        myRoomState = rs
    }
}

// MARK: - 사진 넘기기

/// 사진 넘기기 + 아래 [사진 i/n · 3D로 보기 · 평면도] 칩 (3D 가 준비된 매물만 3D · 평면도). 사진은 옆으로 밀어 넘긴다.
/// 3D 를 준비하는 동안(서버가 만드는 중, 이 기기로 받는 중) 사진이 짧은 방 미리보기 영상으로 저절로 넘어간다 (12.04, 사용자 요청: 핫클립처럼).
/// 영상은 지금 보이는 사진 칸 안에서 재생하고 사진 칸을 영상의 사진에 맞춰 두어서, 밀면 그 사진부터 손으로 넘어가고 영상은 멈춘다.
/// 누르기만 해도 멈춘다. 다 받으면 지금 사진이 다 넘어간 뒤 멈춘다
struct PhotoCarousel: View {
    let uris: [String]
    var show3D = false
    var generating3D = false                 // 3D 를 만드는 중: 누를 수 없는 '3D 생성 중' 칩
    var preparing3D: Double? = nil           // 3D 를 이 기기로 받는 중 (0…1): '3D 준비 중' 칩. 눌러도 바로 열리고 뷰어가 이어 받는다
    var onOpen3D: () -> Void = {}
    var onOpenPlan: () -> Void = {}
    @State private var index = 0
    @State private var clipOn = false                   // 영상을 틀어 두었다 (사진을 불러오는 중일 수도)
    @State private var clip: ClipFrames.Loaded?         // 불러온 사진 (있으면 재생 중)
    @State private var clipStart = Date()
    @State private var clipIndex = 0                    // 영상이 보여 주는 사진. 사진 칸(index)을 이것에 맞춘다
    @State private var clipStopped = false              // 손으로 멈췄거나 오래 틀었다: 이 화면에서는 다시 틀지 않는다
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 한 번에 이보다 오래 틀지 않는다 (서버가 3D 를 만드는 데는 몇 분이 걸린다)
    static let clipLimit: Duration = .seconds(30)

    private var wantsClip: Bool {
        (generating3D || preparing3D != nil) && !uris.isEmpty && !clipStopped && !voiceOver
    }
    private var playing: Bool { clipOn && clip != nil }

    var body: some View {
        ZStack(alignment: .bottom) {
            if uris.isEmpty {
                ZStack {
                    DB.field
                    VStack(spacing: DB.Space.s) {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(DB.faint)
                        Text("등록된 사진이 없습니다").font(.caption).foregroundStyle(DB.sub)
                    }
                }
            } else {
                TabView(selection: $index) {
                    ForEach(uris.indices, id: \.self) { i in
                        ZStack {
                            RemoteImage(uri: uris[i])
                            if playing, i == index, let clip {
                                ClipCanvas(clip: clip, start: clipStart, still: reduceMotion) { follow($0) }
                                    .transition(.opacity)
                            }
                        }
                        .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .onChange(of: index) { _, i in
                    if clipOn && i != clipIndex { stopClip(byHand: true) }      // 손으로 넘겼다
                }
                .simultaneousGesture(TapGesture().onEnded { if clipOn { stopClip(byHand: true) } })
            }

            // 위 · 아래 그라데이션: 투명 내비게이션 바의 버튼과 아래 칩이 사진 위에서도 보이게
            LinearGradient(colors: [DB.photoShade, Color.clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 120)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            LinearGradient(colors: [Color.clear, DB.photoShade], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .allowsHitTesting(false)

            // 재생 막대: 사진마다 한 칸, 지금 사진 칸이 차오른다 (아래 가장자리)
            if playing, let clip, clip.frames.count > 1 {
                ClipBars(count: clip.frames.count, start: clipStart, still: reduceMotion)
                    .padding(.horizontal, DB.Space.l)
                    .padding(.bottom, 5)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            HStack(spacing: DB.Space.s) {
                if !uris.isEmpty {
                    if playing {
                        chip(icon: "play.fill", text: "\(index + 1)/\(uris.count)", fill: DB.scrim, fg: Color.white)
                            .accessibilityLabel("방 미리보기 재생 중, 사진 \(uris.count)장 중 \(index + 1)번째")
                    } else {
                        chip(icon: "photo", text: "사진 \(index + 1)/\(uris.count)", fill: DB.scrim, fg: Color.white)
                            .accessibilityLabel("사진 \(uris.count)장 중 \(index + 1)번째")
                    }
                }
                if show3D {
                    Button(action: onOpen3D) {
                        if let p = preparing3D {
                            preparingChip(p)
                        } else {
                            chip(icon: "cube.fill", text: "3D로 보기", fill: DB.accent, fg: Color.white)
                                .dbShadow(.pin)
                        }
                    }
                    .buttonStyle(.plain)
                    Button(action: onOpenPlan) {
                        chip(icon: "square.split.bottomrightquarter", text: "평면도", fill: Color.white, fg: DB.ink)
                    }
                    .buttonStyle(.plain)
                }
                if generating3D {
                    chip(icon: "hourglass", text: "3D 생성 중", fill: DB.scrim, fg: Color.white)
                        .accessibilityLabel("3D 공간을 만드는 중")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DB.Space.l)
            .padding(.bottom, DB.Space.m)
            .animation(.snappy, value: preparing3D == nil)
        }
        .frame(height: 320)
        .frame(maxWidth: .infinity)
        .clipped()
        .onChange(of: wantsClip, initial: true) { _, on in
            if on { startClip() } else { finishClip() }
        }
        .task(id: clipOn ? uris : nil) {
            guard clipOn else { return }
            guard let loaded = await ClipFrames.load(uris, from: index), clipOn, !Task.isCancelled else { return }
            clipStart = Date()
            clip = loaded
            follow(0)                                   // 지금 사진을 못 읽었으면 사진 칸을 영상의 첫 사진에 맞춘다
            try? await Task.sleep(for: Self.clipLimit)
            if clipOn && !Task.isCancelled { clipStopped = true }       // 그러면 지금 사진이 다 넘어간 뒤 멈춘다
        }
    }

    private func startClip() {
        guard !clipOn, !clipStopped else { return }
        clipIndex = index
        clipOn = true
    }

    /// 더 틀 까닭이 없다(다 받음, 오래 틂): 지금 사진이 다 넘어간 뒤(다음 장면 시작) 멈춘다. 그 사이 다시 준비가 시작되면 계속 튼다
    private func finishClip() {
        guard clipOn else { return }
        guard clip != nil else { stopClip(byHand: false); return }          // 사진을 불러오는 중이면 바로
        let segment = ClipTimeline.segment(still: reduceMotion)
        let wait = segment - Date().timeIntervalSince(clipStart).truncatingRemainder(dividingBy: segment)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            if !wantsClip { stopClip(byHand: false) }
        }
    }

    private func stopClip(byHand: Bool) {
        if byHand { clipStopped = true }
        guard clipOn else { return }
        withAnimation(.easeOut(duration: 0.5)) {
            clipOn = false
            clip = nil
        }
    }

    /// 영상이 다음 사진으로 넘어갔다: 사진 칸도 그 사진으로 (넘기는 움직임 없이. 영상은 그 칸에서 이어 그린다)
    private func follow(_ shown: Int) {
        guard clipOn, let clip, clip.order.indices.contains(shown) else { return }
        let i = clip.order[shown]
        guard uris.indices.contains(i) else { return }
        clipIndex = i
        guard i != index else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { index = i }
    }

    /// 3D 를 받는 중: 진행 고리 + '3D 준비 중'
    private func preparingChip(_ p: Double) -> some View {
        HStack(spacing: DB.Space.xs) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.35), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.04, min(p, 1)))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            Text("3D 준비 중").font(.footnote.weight(.semibold))
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, DB.Space.m)
        .frame(height: 34)
        .background(DB.accent, in: Capsule())
        .dbShadow(.pin)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("3D 준비 중, \(Int((p * 100).rounded()))퍼센트")
        .accessibilityHint("누르면 바로 열고 이어서 받아요")
    }

    private func chip(icon: String, text: String, fill: Color, fg: Color) -> some View {
        HStack(spacing: DB.Space.xs) {
            Image(systemName: icon).font(.caption.weight(.bold))
            Text(text).font(.footnote.weight(.semibold))
        }
        .foregroundStyle(fg)
        .padding(.horizontal, DB.Space.m)
        .frame(height: 34)
        .background(fill, in: Capsule())
    }
}

// MARK: - 방 미리보기 영상 (12.04)

/// 방 미리보기 영상의 시간표. 사진마다 segment 초 동안 보이고, 마지막 fade 초에 다음 사진이 겹쳐 올라온다.
/// 사진은 보이는 동안 천천히 다가가거나 물러나며 옆으로 흐른다(켄 번스). 서버에 영상 파일이 없어서 매물 사진으로 영상처럼 보이게 한다.
/// 첫 사진은 확대 1배, 가운데에서 시작해 사진 칸에서 영상으로 바뀌는 티가 나지 않는다. 마지막 사진 다음에는 첫 사진으로 돌아간다.
/// still(동작 줄이기)이면 움직이지 않고 겹쳐 넘기기만 하며 조금 더 오래 보인다
struct ClipTimeline {
    /// 확대 배율과 옮김. x, y 는 확대로 넘치는 만큼의 몇 배 (−1…1). 그래서 사진 칸 밖이 드러나지 않는다
    struct Move: Equatable {
        var scale: Double
        var x: Double
        var y: Double
        static let rest = Move(scale: 1, x: 0, y: 0)
    }

    struct Frame {
        var current: Int            // 아래에 깔린 사진
        var next: Int               // 겹쳐 올라오는 사진
        var currentMove: Move
        var nextMove: Move
        var nextOpacity: Double     // 0 이면 다음 사진은 아직 안 보인다
        var shown: Int              // 지금 더 많이 보이는 사진
    }

    let count: Int
    var still = false
    static let fade = 0.8
    static func segment(still: Bool) -> Double { still ? 3.6 : 3.0 }
    var segment: Double { Self.segment(still: still) }

    /// 장면마다 (시작, 끝) 움직임: 다가가기와 물러나기, 흐르는 방향을 번갈아 쓴다. 첫 장면은 제자리에서 시작한다
    static let paths: [(Move, Move)] = [
        (.rest, Move(scale: 1.12, x: 0.8, y: -0.3)),
        (Move(scale: 1.14, x: 0.8, y: 0.3), Move(scale: 1.04, x: -0.8, y: 0)),
        (Move(scale: 1.04, x: -0.8, y: 0), Move(scale: 1.15, x: 0.6, y: 0.4)),
        (Move(scale: 1.15, x: -0.6, y: -0.3), Move(scale: 1.05, x: 0.8, y: 0)),
    ]

    /// 장면 k 의 움직임 (u: 그 장면이 보이는 동안 0 에서 1 로)
    func move(scene k: Int, at u: Double) -> Move {
        if still { return .rest }
        let (a, b) = Self.paths[k % Self.paths.count]
        let v = min(max(u, 0), 1)
        return Move(scale: a.scale + (b.scale - a.scale) * v, x: a.x + (b.x - a.x) * v, y: a.y + (b.y - a.y) * v)
    }

    func frame(at time: Double) -> Frame {
        let n = max(count, 1)
        let t = max(time, 0)
        let k = Int(t / segment)
        let local = t - Double(k) * segment
        let from = k == 0 ? 0 : Double(k) * segment - Self.fade          // 장면 k 가 보이기 시작한 때 (첫 장면은 0 초)
        let currentU = (t - from) / (Double(k + 1) * segment - from)
        let fading = local - (segment - Self.fade)                         // 다음 장면이 올라오기 시작한 지 몇 초
        let opacity = fading > 0 ? Self.smooth(fading / Self.fade) : 0
        let cur = k % n, nxt = (k + 1) % n
        return Frame(current: cur, next: nxt,
                     currentMove: move(scene: k, at: currentU),
                     nextMove: move(scene: k + 1, at: max(fading, 0) / (segment + Self.fade)),
                     nextOpacity: opacity, shown: opacity > 0.5 ? nxt : cur)
    }

    /// 재생 막대: 사진마다 얼마나 찼는지 (0…1). 한 바퀴를 돌면 다시 비운다
    func bars(at time: Double) -> [Double] {
        let n = max(count, 1)
        let t = max(time, 0)
        let k = Int(t / segment)
        let p = k % n
        let local = (t - Double(k) * segment) / segment
        return (0..<n).map { i in i < p ? 1 : i == p ? local : 0 }
    }

    static func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }
}

/// 방 미리보기 영상에 쓸 사진 불러오기. 화면 크기에 맞게 줄여 읽는다 (원본 여러 장을 들고 있으면 메모리가 크다)
enum ClipFrames {
    struct Loaded {
        let frames: [UIImage]
        let order: [Int]            // frames[i] 가 매물 사진의 몇 번째인지
    }

    static let maxPhotos = 5
    static let maxPixel = 1600

    /// start 번째 사진부터 차례로 maxPhotos 장까지 (끝에 닿으면 처음으로). 못 읽은 사진은 건너뛰고, 하나도 못 읽으면 nil
    static func load(_ uris: [String], from start: Int) async -> Loaded? {
        let n = uris.count
        guard n > 0 else { return nil }
        let picks = (0..<min(n, maxPhotos)).map { (max(start, 0) + $0) % n }
        var images = [UIImage?](repeating: nil, count: picks.count)
        await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (slot, i) in picks.enumerated() {
                guard let url = AssetURL.resolve(uris[i]) else { continue }
                group.addTask { (slot, await Self.image(url)) }
            }
            for await (slot, img) in group { images[slot] = img }
        }
        var frames: [UIImage] = [], order: [Int] = []
        for (slot, img) in images.enumerated() {
            guard let img else { continue }
            frames.append(img)
            order.append(picks[slot])
        }
        return frames.isEmpty ? nil : Loaded(frames: frames, order: order)
    }

    /// 사진 하나 (서버 주소면 내려받고, 기기 안의 파일이면 바로). 긴 변 maxPixel 로 줄여 미리 풀어 둔다
    static func image(_ url: URL) async -> UIImage? {
        let data: Data?
        if url.isFileURL {
            data = nil
        } else {
            guard let d = try? await URLSession.shared.data(from: url).0 else { return nil }
            data = d
        }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let source: CGImageSource?
            if let data {
                source = CGImageSourceCreateWithData(data as CFData, nil)
            } else {
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            }
            guard let source,
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: Self.maxPixel,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}

/// 방 미리보기 영상 그리기: 시작 시각부터 지난 시간으로 어느 사진을 얼마나 키우고 옮겨 보일지 정한다 (ClipTimeline)
struct ClipCanvas: View {
    let clip: ClipFrames.Loaded
    let start: Date
    var still = false
    var onShown: (Int) -> Void = { _ in }        // 더 많이 보이는 사진이 바뀌었다 (clip.frames 의 몇 번째)

    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { ctx in
                let f = ClipTimeline(count: clip.frames.count, still: still).frame(at: ctx.date.timeIntervalSince(start))
                ZStack {
                    layer(clip.frames[f.current], f.currentMove, g.size)
                    if f.nextOpacity > 0 {
                        layer(clip.frames[f.next], f.nextMove, g.size).opacity(f.nextOpacity)
                    }
                }
                .onChange(of: f.shown) { _, shown in onShown(shown) }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func layer(_ image: UIImage, _ m: ClipTimeline.Move, _ size: CGSize) -> some View {
        let s = CGFloat(m.scale)
        return Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .scaleEffect(s)
            .offset(x: CGFloat(m.x) * (s - 1) * size.width / 2, y: CGFloat(m.y) * (s - 1) * size.height / 2)
            .frame(width: size.width, height: size.height)
            .clipped()
    }
}

/// 방 미리보기 영상의 재생 막대 (사진마다 한 칸, 흰 2pt)
struct ClipBars: View {
    let count: Int
    let start: Date
    var still = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let fill = ClipTimeline(count: count, still: still).bars(at: ctx.date.timeIntervalSince(start))
            HStack(spacing: 4) {
                ForEach(fill.indices, id: \.self) { i in
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.35))
                            Capsule().fill(Color.white).frame(width: g.size.width * fill[i])
                        }
                    }
                }
            }
            .frame(height: 2)
        }
        .accessibilityHidden(true)
    }
}

/// 사진 칸이 없는 곳(3D 뷰어를 처음 여는 동안)에서 쓰는 방 미리보기 영상. dim: 위에 덮는 검정.
/// 영상 사진을 불러오는 동안에는 첫 사진을 그대로 보인다 (12.04: 뷰어를 처음 열 때 사진을 늦게 읽으면 '3D 뷰어 준비 중' 뒤가 검게 남았다).
/// 영상은 그 사진, 그 크기에서 시작해 이어진다
struct RoomClip: View {
    let uris: [String]
    var dim = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clip: ClipFrames.Loaded?
    @State private var start = Date()

    var body: some View {
        Color.clear
            .overlay {
                if let clip {
                    ClipCanvas(clip: clip, start: start, still: reduceMotion)
                        .overlay(Color.black.opacity(dim))
                        .transition(.opacity)
                } else if let first = uris.first {
                    ClipPoster(uri: first).overlay(Color.black.opacity(dim))
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: uris) {
                guard let loaded = await ClipFrames.load(uris, from: 0), !Task.isCancelled else { return }
                start = Date()
                withAnimation(.easeIn(duration: 0.4)) { clip = loaded }
            }
    }
}

/// 영상 사진을 불러오는 동안 보이는 첫 사진. 기기 안의 사진은 읽어 둔 것을 바로(상세 화면에서 이미 읽었다),
/// 서버 사진은 받는 대로 보이고, 그 전에는 비워 둔다 (어두운 뷰어 위에 밝은 자리 표시가 번쩍이지 않게)
private struct ClipPoster: View {
    let uri: String

    var body: some View {
        let url = AssetURL.resolve(uri)
        if let url, url.isFileURL {
            if let image = LocalImageCache.shared.cached(url) {
                Image(uiImage: image).resizable().scaledToFill()
            }
        } else if let url {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase { image.resizable().scaledToFill() } else { Color.clear }
            }
        }
    }
}


// MARK: - 신고

struct ReportSheet: View {
    let listingId: String
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ReportSheet.reasons[0]
    @State private var detail = ""
    @State private var busy = false
    @State private var error: String?
    @State private var done = false

    static let reasons = ["허위 매물이에요", "실제 공간이 사진이나 3D 와 달라요", "가격 정보가 달라요", "이미 거래된 매물이에요", "기타"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DB.Space.xl) {
                    VStack(alignment: .leading, spacing: DB.Space.xs) {
                        Text("매물 신고").font(.title2.weight(.bold)).foregroundStyle(DB.ink)
                        Text("신고 내용은 관리자가 확인한 뒤 조치합니다.").font(.subheadline).foregroundStyle(DB.sub)
                    }
                    VStack(alignment: .leading, spacing: DB.Space.m) {
                        ForEach(Self.reasons, id: \.self) { r in
                            Button {
                                reason = r
                            } label: {
                                HStack(spacing: DB.Space.s) {
                                    Image(systemName: reason == r ? "largecircle.fill.circle" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(reason == r ? DB.accent : DB.faint)
                                    Text(r).font(.subheadline).foregroundStyle(DB.ink)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    FieldBlock(title: "자세한 내용 (선택)") {
                        TextEditor(text: $detail)
                            .frame(minHeight: 120)
                            .scrollContentBackground(.hidden)
                            .padding(DB.Space.m)
                            .background(DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                    }
                }
                .padding(DB.Space.xxl)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await submit() }
                } label: {
                    if busy { ProgressView().tint(Color.white) } else { Text("신고하기") }
                }
                .buttonStyle(.dbPrimary)
                .disabled(busy)
                .padding(.horizontal, DB.Space.xxl)
                .padding(.vertical, DB.Space.s)
                .background(Color.white)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
            }
            .alert("신고를 접수했습니다", isPresented: $done) {
                Button("확인") { dismiss() }
            }
            .errorAlert($error)
        }
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        do {
            let text = detail.trimmed
            if text.utf16.count > 1000 {
                self.error = "신고 내용은 1000자까지 입력할 수 있습니다. (지금 \(text.count)자)"
                return
            }
            try await ListingAPI.report(listingId, reason: reason, detail: text.isEmpty ? nil : text)
            done = true
        } catch {
            self.error = error.validationAwareMessage(hint: "신고 내용은 1000자까지 입력할 수 있습니다.")
        }
    }
}

// MARK: - 상세 조각 (앱 화면 개선)

/// 가격 아래 핵심 4칸: 전용, 층, 관리비, 입주. 상자 없이 글자 크기와 정렬로 나눈다
private struct FactGrid: View {
    let listing: Listing

    var body: some View {
        HStack(alignment: .top, spacing: DB.Space.m) {
            cell("전용", listing.area.map { Fmt.areaShort($0) } ?? "-")
            cell("층", Fmt.floors(listing))
            cell("관리비", Fmt.feeShort(listing))
            cell("입주", Fmt.available(listing.availableFrom))
        }
    }

    private func cell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.xxs) {
            Text(label).font(.caption).foregroundStyle(DB.sub)
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(DB.ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 옵션: 아이콘 + 이름 (5칸 격자)
private struct OptionIconGrid: View {
    let keys: [String]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: DB.Space.s, alignment: .top), count: 5)

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: DB.Space.l) {
            ForEach(keys, id: \.self) { k in
                VStack(spacing: DB.Space.xs) {
                    Image(systemName: Fmt.optionIcon(k))
                        .font(.title3)
                        .foregroundStyle(DB.ink)
                        .frame(height: 28)
                    Text(Fmt.optionLabel(k)).font(.caption).foregroundStyle(DB.ink).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// 3D 카드의 작은 평면도: 벽(검정) · 문(주황) · 창(하늘) · 가구(회색). 실측 좌표 그대로 위에서 본 모습 (x 오른쪽 · z 아래)
struct MiniFloorPlan: View {
    let room: Room?

    var body: some View {
        Canvas { ctx, size in
            guard let room else { return }
            let minX = room.bboxMin.x, minZ = room.bboxMin.z
            let w = max(room.bboxMax.x - minX, 0.5), d = max(room.bboxMax.z - minZ, 0.5)
            let pad: CGFloat = 8
            let scale = min((size.width - 2 * pad) / CGFloat(w), (size.height - 2 * pad) / CGFloat(d))
            let ox = (size.width - CGFloat(w) * scale) / 2, oy = (size.height - CGFloat(d) * scale) / 2
            func pt(_ x: Double, _ z: Double) -> CGPoint {
                CGPoint(x: ox + CGFloat(x - minX) * scale, y: oy + CGFloat(z - minZ) * scale)
            }
            // 가구: yaw 는 위에서 볼 때 반시계 (도) → 로컬 x 축 = (cos, -sin) 이라 화면에서는 -yaw 만큼 돌린다
            for o in room.objects {
                let c = pt(o.position.x, o.position.z)
                let bw = CGFloat(o.dimensions.width) * scale, bd = CGFloat(o.dimensions.depth) * scale
                let box = Path(roundedRect: CGRect(x: -bw / 2, y: -bd / 2, width: bw, height: bd), cornerRadius: 1.5)
                let t = CGAffineTransform(rotationAngle: -CGFloat(o.rotation.yaw * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
                ctx.fill(box.applying(t), with: .color(DB.faint.opacity(0.6)))
            }
            // 벽 (벽 정보가 없으면 방 상자)
            var walls = Path()
            if room.walls.isEmpty {
                walls.addRect(CGRect(origin: pt(minX, minZ), size: CGSize(width: CGFloat(w) * scale, height: CGFloat(d) * scale)))
            }
            for wall in room.walls {
                walls.move(to: pt(wall.from[0], wall.from[1]))
                walls.addLine(to: pt(wall.to[0], wall.to[1]))
            }
            ctx.stroke(walls, with: .color(DB.ink), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            // 문 · 창: 벽 위의 짧은 굵은 선
            for (openings, color) in [(room.doors, DB.planDoor), (room.windows, DB.planWindow)] {
                for o in openings {
                    let c = pt(o.position.x, o.position.z)
                    let a = CGFloat(o.rotation.yaw * .pi / 180)
                    let half = CGFloat(o.dimensions.width) * scale / 2
                    var p = Path()
                    p.move(to: CGPoint(x: c.x - cos(a) * half, y: c.y + sin(a) * half))
                    p.addLine(to: CGPoint(x: c.x + cos(a) * half, y: c.y - sin(a) * half))
                    ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("평면도 미리보기")
    }
}

/// 대략적인 위치: 반경 150 m 원 (정확한 번지는 보이지 않게) · 움직이지 않는 작은 지도
private struct LocationPreview: View {
    let coordinate: CLLocationCoordinate2D
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.s) {
            Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 900, longitudinalMeters: 900)),
                interactionModes: []) {
                MapCircle(center: coordinate, radius: 150)
                    .foregroundStyle(DB.accent.opacity(0.18))
                    .stroke(DB.accent, lineWidth: 1.5)
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: DB.Radius.m))
            .allowsHitTesting(false)
            Text(caption.isEmpty ? "정확한 위치는 중개사에게 확인하세요" : "\(caption) 부근이에요. 정확한 위치는 중개사에게 확인하세요")
                .font(.caption).foregroundStyle(DB.sub)
        }
    }
}

// MARK: - 매물 사진 바꾸기

/// 매물 사진 바꾸기 (올린 사람만, 12.04). 이 기기에서 방금 공간을 촬영했으면 촬영 사진에서 고른 방 사진이 먼저 들어 있고,
/// 앨범에서 더할 수도 있다. 서버는 사진을 통째로 바꾸고 첫 장을 대표 사진으로 쓴다 (POST /listings/{id}/images)
struct ListingPhotoEditor: View {
    let listingId: String
    let currentCount: Int
    @Environment(\.dismiss) private var dismiss
    @State private var photos: [PickedPhoto] = []
    @State private var selected: [UUID] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var fromCapture = 0                   // 앞쪽의 촬영 사진 장 수
    @State private var loading = false
    @State private var progress: Double?
    @State private var error: String?

    private var maxCount: Int { AppConfig.shared.maxListingPhotos }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DB.Space.l) {
                    Text(lead).font(.subheadline).foregroundStyle(DB.sub).fixedSize(horizontal: false, vertical: true)
                    if !photos.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DB.Space.s), count: 3), spacing: DB.Space.s) {
                            ForEach(photos) { tile($0) }
                        }
                    }
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: maxCount, selectionBehavior: .ordered, matching: .images) {
                        Label("앨범에서 사진 더하기", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(.dbSecondary)
                    .disabled(progress != nil)
                    if loading {
                        HStack(spacing: DB.Space.s) {
                            ProgressView()
                            Text("사진 불러오는 중…").font(.caption).foregroundStyle(DB.sub)
                        }
                    }
                    if let progress {
                        VStack(alignment: .leading, spacing: DB.Space.xs) {
                            Text("사진 올리는 중").font(.caption).foregroundStyle(DB.sub)
                            ProgressView(value: progress)
                        }
                    }
                }
                .padding(DB.Space.xl)
            }
            .navigationTitle("매물 사진 바꾸기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("바꾸기") { Task { await save() } }
                        .disabled(selected.isEmpty || progress != nil || loading)
                }
            }
            .task { loadCaptured() }
            .onChange(of: pickerItems) { _, items in Task { await addFromAlbum(items) } }
            .errorAlert($error)
        }
    }

    private var lead: String {
        var text = "고른 순서대로 매물 사진이 돼요. 1번이 목록에 보이는 대표 사진이에요."
        if currentCount > 0 { text += " 지금 사진 \(currentCount)장은 모두 바뀌어요." }
        if fromCapture > 0 { text += " 앞의 \(fromCapture)장은 이 기기에서 찍은 공간 촬영 사진 중 방이 잘 보이는 것을 고른 거예요." }
        if photos.isEmpty { text += " 앨범에서 방 사진을 골라 주세요." }
        return text
    }

    private func tile(_ p: PickedPhoto) -> some View {
        let order = selected.firstIndex(of: p.id)
        return Button {
            if let order { selected.remove(at: order) } else if selected.count < maxCount { selected.append(p.id) }
        } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(uiImage: p.thumb).resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
                .overlay(RoundedRectangle(cornerRadius: DB.Radius.s).stroke(order != nil ? DB.ink : DB.line, lineWidth: order != nil ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    ZStack {
                        if let order {
                            Circle().fill(DB.ink)
                            Text("\(order + 1)").font(.caption2.weight(.bold)).foregroundStyle(Color.white)
                        } else {
                            Circle().fill(Color.white)
                            Circle().stroke(DB.line)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .padding(DB.Space.s)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(order.map { "\($0 + 1)번째로 고른 사진" } ?? "고르지 않은 사진")
    }

    /// 이 기기에서 방금 공간을 촬영했으면 그때 골라 둔 방 사진 (CoverPhotos)
    private func loadCaptured() {
        guard photos.isEmpty else { return }
        let picked: [PickedPhoto] = CoverPhotos.saved(listingId: listingId).enumerated().compactMap { i, url in
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
            return PickedPhoto(name: String(format: "room_%02d.jpg", i + 1), data: data, thumb: image.downscaled(maxPixel: 360))
        }
        photos = picked
        selected = picked.map(\.id)
        fromCapture = picked.count
    }

    private func addFromAlbum(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        loading = true
        defer { loading = false }
        let maxPixel = AppConfig.shared.photoMaxPixel
        for item in items {
            guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
            let processed = await Task.detached(priority: .userInitiated) { () -> (Data, UIImage)? in
                guard let image = UIImage(data: raw) else { return nil }
                let scaled = image.downscaled(maxPixel: maxPixel)
                guard let jpeg = scaled.jpegData(compressionQuality: 0.85) else { return nil }
                return (jpeg, scaled.downscaled(maxPixel: 360))
            }.value
            guard let processed else { continue }
            let p = PickedPhoto(name: String(format: "photo_%02d.jpg", photos.count + 1), data: processed.0, thumb: processed.1)
            photos.append(p)
            if selected.count < maxCount { selected.append(p.id) }
        }
        pickerItems = []
    }

    private func save() async {
        let chosen = selected.compactMap { id in photos.first { $0.id == id } }
        guard !chosen.isEmpty else { return }
        progress = 0
        defer { progress = nil }
        do {
            let files = chosen.enumerated().map { (filename: String(format: "photo_%02d.jpg", $0.offset + 1), data: $0.element.data) }
            try await ListingAPI.uploadImages(listingId, images: files) { p in
                Task { @MainActor in progress = p }
            }
            CoverPhotos.clear(listingId: listingId)
            dismiss()
        } catch {
            if !error.isCancellation { self.error = error.userMessage }
        }
    }
}
