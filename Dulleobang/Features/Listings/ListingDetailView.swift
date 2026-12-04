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
                              onOpen3D: { open3D(l) }, onOpenPlan: { openPlan(l) })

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

/// 사진 넘기기 + 아래 [사진 i/n · 3D로 보기 · 평면도] 칩 (3D 가 준비된 매물만 3D · 평면도). 사진은 옆으로 밀어 넘긴다
struct PhotoCarousel: View {
    let uris: [String]
    var show3D = false
    var generating3D = false                 // 3D 를 만드는 중: 누를 수 없는 '3D 생성 중' 칩
    var onOpen3D: () -> Void = {}
    var onOpenPlan: () -> Void = {}
    @State private var index = 0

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
                        RemoteImage(uri: uris[i]).tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }

            // 위 · 아래 그라데이션: 투명 내비게이션 바의 버튼과 아래 칩이 사진 위에서도 보이게
            LinearGradient(colors: [DB.photoShade, Color.clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 120)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            LinearGradient(colors: [Color.clear, DB.photoShade], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .allowsHitTesting(false)

            HStack(spacing: DB.Space.s) {
                if !uris.isEmpty {
                    chip(icon: "photo", text: "사진 \(index + 1)/\(uris.count)", fill: DB.scrim, fg: Color.white)
                        .accessibilityLabel("사진 \(uris.count)장 중 \(index + 1)번째")
                }
                if show3D {
                    Button(action: onOpen3D) {
                        chip(icon: "cube.fill", text: "3D로 보기", fill: DB.accent, fg: Color.white)
                            .dbShadow(.pin)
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
        }
        .frame(height: 320)
        .frame(maxWidth: .infinity)
        .clipped()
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
