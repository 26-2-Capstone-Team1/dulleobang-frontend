import SwiftUI

/// 3D 뷰어를 여는 정보 (매물 상세 · 비교 결과에서 전체 화면으로 띄운다)
struct ViewerRoute: Identifiable {
    let id = UUID()
    var listingId: String
    var title: String                     // "월세 500/31"
    var subtitle: String                  // "동작구 상도동"
    var roomStateId: String? = nil        // 내 입주 상태로 열기
    var knownRoomStateId: String? = nil   // 이미 알고 있는 내 입주 상태 (현재 모습으로 열되 "입주 예상 보기"를 바로 보여 준다)
    var openFurnitureTray = false
    var openRemoval = false               // 열자마자 "가구 빼 보기"
    var initialPlacements: [Placement]? = nil
    var startInPlan = false               // 평면(위에서 내려다보기)으로 열기 (상세의 '평면도')
    var ownerIsBroker = false             // 인증 중개사가 올린 매물 (가구 구분에서 '내 가구에도 넣기'를 처음엔 끈다)
    var photoUris: [String] = []          // 매물 사진: 처음 3D 를 여는 동안 방 미리보기 영상 (12.04)
}

extension ViewerRoute {
    init(listing l: Listing, roomStateId: String? = nil, knownRoomStateId: String? = nil, openFurnitureTray: Bool = false,
         openRemoval: Bool = false, initialPlacements: [Placement]? = nil) {
        self.init(listingId: l.listingId, title: Fmt.price(l), subtitle: Fmt.shortLocation(l.location),
                  roomStateId: roomStateId, knownRoomStateId: knownRoomStateId, openFurnitureTray: openFurnitureTray,
                  openRemoval: openRemoval, initialPlacements: initialPlacements)
        ownerIsBroker = l.agent?.isVerified == true
        photoUris = l.photoUris
    }
}

/// 매물 3D 탐색 (데모 "임차인의 매물 보기" 3번째 화면: 검정 헤더 · 시점 초기화) + 아래 [둘러보기 | 평면] · [지금 모습 | 입주 예상 AI] · 이름 붙은 도구 칸
/// + 둘러방 기능: 치수 오버레이 · 가구 빼 보기(나만 보는 입주 상태) · 입주 예상 전환 · 내 가구 배치/충돌 확인/저장
/// + (매물을 올린 중개사) 가구 구분
struct SpaceViewerView: View {
    @StateObject private var model: SpaceViewerModel
    private let route: ViewerRoute
    private let isBroker: Bool
    @State private var myRoomStateId: String?
    @State private var showFurniturePicker: Bool
    @State private var showOwnership = false
    @State private var showRemoval = false
    @AppStorage("walkHintShown.v2") private var walkHintShown = false   // 1인칭 조작 안내는 처음 한 번만 (3초)
    @AppStorage(WalkOptions.eyeKey) private var eyeHeight = EyeHeightSlider.defaultHeight
    @State private var walkHint: String?
    @State private var openingClip = true            // 처음 3D 를 여는 동안 불러오는 표시 뒤에 방 미리보기 영상 (12.04)
    @Environment(\.dismiss) private var dismiss

    init(route: ViewerRoute, isBroker: Bool = false) {
        _model = StateObject(wrappedValue: SpaceViewerModel(
            listingId: route.listingId,
            state: route.roomStateId.map { SpaceViewerModel.RoomStateKind.movein($0) } ?? .current,
            initialPlacements: route.initialPlacements))
        _showFurniturePicker = State(initialValue: route.openFurnitureTray)
        _myRoomStateId = State(initialValue: route.roomStateId ?? route.knownRoomStateId)
        self.route = route
        self.isBroker = isBroker
    }

    /// 뺄 수 있는 가구(중개사가 개인 가구로 정한 것)가 있는가
    private var canRemoveAny: Bool { model.objects.contains(where: \.canRemove) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                ViewerWebView(controller: model.viewer)
                if openingClip && !route.photoUris.isEmpty {
                    RoomClip(uris: route.photoUris, dim: 0.35)
                        .transition(.opacity)
                }
                VStack(spacing: DB.Space.s) {
                    HStack(alignment: .top, spacing: DB.Space.s) {
                        if model.overlay && !model.dimensionsText.isEmpty {
                            Text(model.dimensionsText)
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)             // 옆에 'AI로 만든 예상 모습' 이 같이 뜨면 두 줄로 꺾였다
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, DB.Space.m)
                                .padding(.vertical, DB.Space.xs)
                                .background(DB.scrim, in: Capsule())
                        }
                        Spacer(minLength: 0)
                        if model.isMovein { aiBadge }           // 가구를 뺀 모습은 AI 가 만든 예상이라고 밝힌다
                    }
                    Spacer()
                    if let item = model.selected { selectedCard(item) }
                    if !model.placed.isEmpty {
                        HStack {
                            placementPill
                            Spacer()
                        }
                    }
                    modeSwitch
                }
                .padding(DB.Space.m)
                if model.mode == .walk && model.loading == nil {
                    // 눈높이 바: 오른쪽 가장자리에서 16 pt 안쪽, 세로 가운데, 높이의 40 %. 바는 그리기만 하고, 이 자리에서 시작한 터치는
                    // 뷰어(viewer.js)가 둘러보기 · 걷기로 넘기지 않고 손가락 높이를 알려 준다 → model.eyeTouch (SwiftUI 제스처는 3D 위에서 터치를 못 받음)
                    GeometryReader { g in
                        EyeHeightSlider(height: $eyeHeight, maxHeight: model.eyeHeightMax, active: model.eyeAdjusting) { h in
                            model.viewer.call("setEyeHeight", h)
                        }
                        .frame(height: g.size.height * 0.4)
                        .position(x: g.size.width - 16 - EyeHeightSlider.touchWidth / 2, y: g.size.height / 2)
                    }
                }
                if let h = walkHint {
                    Text(h)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, DB.Space.l)
                        .padding(.vertical, DB.Space.m)
                        .background(DB.toast, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                        .padding(.horizontal, DB.minTap + DB.Space.xs)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .task {
                            try? await Task.sleep(for: .seconds(3))
                            withAnimation { walkHint = nil }
                        }
                }
                if let msg = model.loading { loadingCard(msg) }
            }
            bottomPanel
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            if route.startInPlan { model.mode = .overview }     // 상세의 '평면도' 로 열었으면 위에서 내려다보기부터
            await model.load()
            if !walkHintShown && model.mode == .walk {      // 처음 1인칭에 들어오면 3초 동안 조작 안내
                walkHintShown = true
                withAnimation {
                    walkHint = WalkOptions.current.scheme == "B"
                        ? "왼쪽 엄지로 걷고 오른쪽을 끌어 둘러봐요. 바닥을 누르면 그 자리로 가고, 두 손가락을 벌리면 커져요. 눈높이는 오른쪽 바로 바꿔요"
                        : "끌어서 둘러보고 바닥을 누르면 그 자리로 가요. 두 손가락으로 끌면 걷고, 벌리면 커져요. 눈높이는 오른쪽 바로 바꿔요"
                }
            }
            if myRoomStateId == nil {           // 전에 만들어 둔 내 입주 상태가 있으면 "입주 예상 보기"로 바로 갈 수 있게
                myRoomStateId = await RoomStateAPI.latestReady(listingId: model.listingId,
                                                               spaceVersion: model.latestSpaceVersion ?? model.spaceVersion)?.roomStateId
            }
            if route.openRemoval && canRemoveAny && !showFurniturePicker { showRemoval = true }
        }
        .onChange(of: model.loading) { _, msg in
            // 처음 장면이 열리면 방 미리보기 영상을 걷는다 (다시 불러올 때는 틀지 않는다).
            // 뷰어가 첫 장면을 그릴 틈(0.5초)을 두고 걷어 그 사이 검은 화면이 비치지 않게
            guard msg == nil && openingClip else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                withAnimation(.easeOut(duration: 0.5)) { openingClip = false }
            }
        }
        .onChange(of: showOwnership) { _, on in if on { model.requestShots() } }     // 가구 사진은 목록을 열 때 찍는다
        .onChange(of: showRemoval) { _, on in if on { model.requestShots() } }
        .onChange(of: model.unavailableRoomStateId) { _, dead in
            // 열 수 없는 입주 상태(실패 · 삭제됨)면 버튼 대상을 다시 찾는다
            guard let dead, dead == myRoomStateId else { return }
            myRoomStateId = nil
            Task {
                myRoomStateId = await RoomStateAPI.latestReady(listingId: model.listingId,
                                                               spaceVersion: model.latestSpaceVersion ?? model.spaceVersion)?.roomStateId
            }
        }
        .sheet(isPresented: $showFurniturePicker) {
            FurniturePickerSheet(placedIds: Set(model.placed.map(\.id))) { f in
                Task { await model.addFurniture(f) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOwnership, onDismiss: { model.restoreOwnershipColors() }) {
            ObjectOwnershipView(listingId: model.listingId, objects: model.objects, objectsVersion: model.objectsVersion,
                                names: model.objectNames, shots: model.shots, addToMineByDefault: !route.ownerIsBroker,
                                onPreview: { id, type in model.previewOwnership(id, type) },
                                onSaved: { message in
                                    model.toast = message
                                    Task { await model.refreshSpaceInfo() }
                                },
                                onStale: { message in
                                    model.toast = message
                                    Task { await model.refreshSpaceInfo() }
                                })
        }
        .sheet(isPresented: $showRemoval) {
            FurnitureRemovalView(objects: model.objects, removed: model.currentRemovedIds,
                                 names: model.objectNames, shots: model.shots) { ids in model.previewRemoval(ids) }
            .presentationDetents([.medium, .large])
        }
        .errorAlert($model.error)
        .confirmationDialog("이미 저장된 배치가 있어요", isPresented: $model.confirmOverwrite, titleVisibility: .visible) {
            Button("지금 배치로 덮어쓰기", role: .destructive) { Task { await model.save(overwrite: true) } }
            Button("취소", role: .cancel) {}
        } message: {
            Text("다른 기기나 예전에 저장한 배치입니다. 덮어쓰면 그 배치는 사라집니다.")
        }
        .overlay(alignment: .top) {
            if let t = model.toast {
                ToastView(text: t)
                    .padding(.top, DB.minTap + DB.Space.l)
                    .task(id: t) {
                        try? await Task.sleep(for: .seconds(2))
                        if model.toast == t { model.toast = nil }
                    }
            }
        }
    }

    // MARK: - 헤더 · 하단 바

    private var header: some View {
        HStack(spacing: DB.Space.m) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: DB.minTap, height: DB.minTap)
                    .background(DB.nightFill, in: Circle())
            }
            .accessibilityLabel("닫기")
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                if !route.subtitle.isEmpty {
                    Text(route.subtitle).font(.caption2).foregroundStyle(DB.nightSub)
                }
                Text(route.title)                       // '입주 예상' 은 아래 [지금 모습 | 입주 예상] 과 AI 표시가 이미 알려 준다
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            Spacer(minLength: DB.Space.xs)
            Button { model.resetView() } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: DB.minTap, height: DB.minTap)
                    .background(DB.nightFill, in: Circle())
            }
            .accessibilityLabel("시점 초기화")
        }
        .padding(.horizontal, DB.Space.m)
        .padding(.vertical, DB.Space.s)
        .background(Color.black)
    }

    /// 아래 판: [지금 모습 | 입주 예상 AI] (입주 예상이 있을 때) + 이름 붙은 도구 칸 (중개사는 '가구 구분' 한 칸 더)
    private var bottomPanel: some View {
        VStack(spacing: DB.Space.m) {
            if myRoomStateId != nil || model.isMovein { stateSwitch }
            HStack(spacing: 0) {
                tool("치수", icon: "ruler", on: model.overlay) { model.overlay.toggle() }
                tool("가구 빼기", icon: "sparkles", enabled: canRemoveAny && model.loading == nil) { showRemoval = true }
                tool("내 가구", icon: "sofa") { showFurniturePicker = true }
                tool("저장", icon: "square.and.arrow.down", enabled: model.canSave) { Task { await model.save() } }
                if isBroker && !model.objects.isEmpty {
                    tool("가구 구분", icon: "tag") { showOwnership = true }
                }
            }
        }
        .padding(.horizontal, DB.Space.m)
        .padding(.top, DB.Space.m)
        .padding(.bottom, DB.Space.s)
        .background(DB.night)
    }

    /// 지금 모습 ↔ 입주 예상 (내가 가구를 빼서 만든 모습 · AI 생성)
    private var stateSwitch: some View {
        HStack(spacing: 0) {
            stateButton("지금 모습", on: !model.isMovein) { Task { await model.showCurrent() } }
            stateButton("입주 예상", ai: true, on: model.isMovein) {
                Task { if let id = myRoomStateId { await model.showRoomState(id) } }
            }
        }
        .padding(DB.Space.xxs)
        .background(DB.nightFill, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .disabled(model.loading != nil)                 // 불러오는 중에 또 누르지 않게
    }

    private func stateButton(_ title: String, ai: Bool = false, on: Bool, action: @escaping () -> Void) -> some View {
        Button { if !on { action() } } label: {
            HStack(spacing: DB.Space.xs) {
                Text(title)
                if ai {
                    HStack(spacing: DB.Space.xxs) {
                        Image(systemName: "sparkles")
                        Text("AI")
                    }
                    .font(.caption2.weight(.bold))
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, DB.Space.xs)
                    .padding(.vertical, DB.Space.xxs)
                    .background(DB.accent, in: Capsule())
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(on ? DB.ink : DB.nightSub)
            .frame(maxWidth: .infinity)
            .frame(height: DB.minTap)
            .background(on ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: DB.Radius.s))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 이름이 붙은 도구 칸 (처음 보는 사람도 알 수 있게). on = 켜져 있음(초록)
    private func tool(_ title: String, icon: String, on: Bool = false, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: DB.Space.xs) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .frame(width: 46, height: 46)
                    .background(on ? DB.accent : DB.nightFill, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                Text(title).font(.caption2.weight(.semibold)).lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 3D 화면 아래 가운데: [둘러보기 | 평면] (1인칭 ↔ 위에서 내려다보기)
    private var modeSwitch: some View {
        HStack(spacing: 0) {
            modeButton("둘러보기", .walk)
            modeButton("평면", .overview)
        }
        .padding(DB.Space.xxs)
        .background(DB.scrim, in: Capsule())
    }

    private func modeButton(_ title: String, _ m: ViewMode) -> some View {
        let on = model.mode == m
        return Button { model.mode = m } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? DB.ink : DB.nightSub)
                .padding(.horizontal, DB.Space.l)
                .frame(minHeight: DB.minTap - DB.Space.xs)
                .background(on ? Color.white : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 입주 예상(가구를 뺀 모습)일 때: AI 가 만든 모습임을 밝힌다
    private var aiBadge: some View {
        Label("AI로 만든 예상 모습", systemImage: "sparkles")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, DB.Space.m)
            .padding(.vertical, DB.Space.s)
            .background(DB.accent, in: Capsule())
    }

    /// 배치한 내 가구 결과 한 줄
    private var placementPill: some View {
        let bad = model.placed.filter { !$0.ok }.count
        return Label(bad == 0 ? "내 가구 \(model.placed.count)개가 모두 들어가요" : "\(bad)개가 벽이나 가구에 부딪혀요",
                     systemImage: bad == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, DB.Space.m)
            .padding(.vertical, DB.Space.s)
            .background(bad == 0 ? DB.accent : DB.dangerFill, in: Capsule())
    }


    // MARK: - 카드

    private func selectedCard(_ item: PlacedItem) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.s) {
            HStack(spacing: DB.Space.m) {
                Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(item.ok ? DB.success : DB.danger)
                    .font(.title2)
                VStack(alignment: .leading, spacing: DB.Space.xxs) {
                    Text(item.furniture.label).font(.subheadline.weight(.semibold))
                    Text(model.describe(item)).font(.caption).foregroundStyle(item.ok ? DB.success : DB.danger)
                    Text(Fmt.dims(item.dims) + ", 끌어서 옮기기").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.rotateSelected(by: -15) } label: { Image(systemName: "rotate.left") }
                    .accessibilityLabel("왼쪽으로 15° 회전")
                Button { model.rotateSelected(by: 15) } label: { Image(systemName: "rotate.right") }
                    .accessibilityLabel("오른쪽으로 15° 회전")
                Button(role: .destructive) { model.removeSelected() } label: { Image(systemName: "trash") }
                    .accessibilityLabel("빼기")
            }
            // 높이(y축): 벽 선반 · 책상 위 스탠드처럼 띄워 놓기. 5 cm씩, 바닥 아래 · 천장 위로는 못 간다
            HStack(spacing: DB.Space.m) {
                Image(systemName: "arrow.up.and.down").foregroundStyle(.secondary)
                Text(model.heightText(item))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityValue(item.elevation < 0.005 ? "" : "바닥에서 \(Int((item.elevation * 100).rounded()))센티미터")
                Spacer()
                Button { model.dropSelectedToFloor() } label: { Image(systemName: "arrow.down.to.line") }
                    .disabled(!model.canLowerSelected)
                    .accessibilityLabel("바닥에 내려놓기")
                Button { model.raiseSelected(by: -SpaceViewerModel.elevationStep) } label: { Image(systemName: "chevron.down") }
                    .disabled(!model.canLowerSelected)
                    .accessibilityLabel("5cm 내리기")
                Button { model.raiseSelected(by: SpaceViewerModel.elevationStep) } label: { Image(systemName: "chevron.up") }
                    .disabled(!model.canRaiseSelected)
                    .accessibilityLabel("5cm 올리기")
                Button { model.stackSelected() } label: { Image(systemName: "square.stack.3d.up") }
                    .disabled(!model.canStackSelected)
                    .accessibilityLabel("아래 가구 위에 얹기")
            }
        }
        .buttonStyle(.bordered)
        .padding(DB.Space.m)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.l))
    }

    private func loadingCard(_ msg: String) -> some View {
        VStack(spacing: DB.Space.s) {
            if let p = model.progress { ProgressView(value: p).frame(width: 200) } else { ProgressView() }
            Text(msg).font(.callout)
        }
        .padding(DB.Space.xl)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
    }
}

/// 내 가구 목록에서 하나 골라 배치 (여기서 바로 웹에서 가져오기 — 상품 링크로 내 가구에 넣을 수도 있다)
struct FurniturePickerSheet: View {
    let placedIds: Set<String>
    let onPick: (Furniture) -> Void
    @State private var items: [Furniture] = []
    @State private var error: String?
    @State private var loading = true
    @State private var showCatalog = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !loading && items.isEmpty {
                    Text("등록된 가구가 없습니다. 오른쪽 위 ‘웹에서 가져오기’에 상품 링크를 넣거나 마이페이지의 내 가구에서 가구를 촬영해 주세요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { f in
                    let usable = f.isReady && !placedIds.contains(f.furnitureId)
                    Button {
                        onPick(f)
                        dismiss()
                    } label: {
                        HStack {
                            FurnitureRow(furniture: f)
                            if placedIds.contains(f.furnitureId) {
                                Text("배치됨").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(DB.ink)             // 버튼 색(초록)으로 물들지 않게 — 내 가구 목록과 같은 검은 글자 (.primary 는 버튼 색을 따라가서 초록으로 남았다)
                        .opacity(usable ? 1 : 0.45)
                    }
                    .disabled(!usable)
                }
            }
            .navigationTitle("내 가구 불러오기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("웹에서 가져오기") { showCatalog = true }
                }
            }
            .overlay { if loading { ProgressView() } }
            .task { await load() }
            .sheet(isPresented: $showCatalog) {
                WebFurnitureImportView(onAdded: { Task { await load() } })
            }
            .errorAlert($error)
        }
        .preferredColorScheme(.light)        // 3D 뷰어는 다크지만 이 목록 · 웹에서 가져오기는 밝은 화면 기준으로 만든 것이라, 다크에서는 글자가 안 보였다 (11.22)
        .presentationBackground(Color(.systemGroupedBackground))     // 반쯤 올라온 시트는 유리처럼 비쳐서 뒤의 3D 가 글자에 겹쳤다 → 불투명하게
    }

    private func load() async {
        do { items = try await FurnitureAPI.mine() } catch { if !error.isCancellation { self.error = error.userMessage } }
        loading = false
    }
}

// MARK: - 3D 파일 하나 열어 보기 (설정 › 3D 뷰어 시험)

struct MeshPreviewItem: Identifiable {
    let id = UUID()
    let name: String            // 파일 이름 (화면 위에 보여 준다)
    let viewerURL: String       // AssetCache.importLocal 이 돌려준 dulleobang://app/assets/… 주소
}

/// 방 구조(roomGeometry) 없이 3D 파일 하나만 연다. AI 팀이 만든 room.glb 가 폰에서 열리는지, 어떻게 보이는지
/// 서버 없이 확인하는 용도. 바닥 · 천장 · 걸을 수 있는 범위는 뷰어가 메시 크기에서 잡아 알려 준다(bounds)
struct MeshPreviewView: View {
    let item: MeshPreviewItem
    @StateObject private var viewer = ViewerController()
    @State private var mode: ViewMode = .walk
    @State private var loading: String? = "3D 뷰어 준비 중"
    @State private var progress: Double?
    @State private var sizeText = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DB.Space.m) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: DB.minTap, height: DB.minTap)
                        .background(DB.nightFill, in: Circle())
                }
                .accessibilityLabel("닫기")
                VStack(alignment: .leading, spacing: DB.Space.xxs) {
                    Text("3D 파일 열어 보기").font(.caption2).foregroundStyle(DB.nightSub)
                    Text(item.name).font(.headline.weight(.bold)).foregroundStyle(Color.white).lineLimit(1)
                }
                Spacer(minLength: DB.Space.xs)
                Button { viewer.call("resetView") } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: DB.minTap, height: DB.minTap)
                        .background(DB.nightFill, in: Circle())
                }
                .accessibilityLabel("시점 초기화")
            }
            .padding(.horizontal, DB.Space.l)
            .padding(.vertical, DB.Space.m)
            .background(Color.black)
            ZStack {
                ViewerWebView(controller: viewer)
                VStack(spacing: DB.Space.s) {
                    HStack {
                        if !sizeText.isEmpty {
                            Text(sizeText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, DB.Space.m)
                                .padding(.vertical, DB.Space.xs)
                                .background(DB.scrim, in: Capsule())
                        }
                        Spacer(minLength: 0)
                    }
                    Spacer()
                    Picker("보기", selection: $mode) {
                        Text("둘러보기").tag(ViewMode.walk)
                        Text("평면").tag(ViewMode.overview)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                .padding(DB.Space.m)
                if let loading {
                    VStack(spacing: DB.Space.s) {
                        if let p = progress { ProgressView(value: p).frame(width: 200) } else { ProgressView() }
                        Text(loading).font(.callout)
                    }
                    .padding(DB.Space.xl)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: mode) { _, m in viewer.call("setMode", m.rawValue) }
        .task { await open() }
        .errorAlert($error)
    }

    private func open() async {
        viewer.onEvent = { ev in
            switch ev {
            case .loaded:
                loading = nil
                progress = nil
            case .progress(let value):
                progress = value
            case .error(let message):
                error = message
                loading = nil
            case .meshFailed(let message):
                error = "파일을 열지 못했습니다" + (message.isEmpty ? "" : ": \(message)")
                loading = nil
            case .crashed:
                error = "파일이 너무 커서 3D 뷰어가 멈췄습니다 (이 기기의 메모리가 모자람). 삼각형 수와 텍스처 크기를 줄인 파일로 다시 해 보세요."
                loading = nil
            case .bounds(let lo, let hi):
                sizeText = String(format: "%.2f × %.2f m, 높이 %.2f m", hi.x - lo.x, hi.z - lo.z, hi.y - lo.y)
            case .mode(let m):
                if let v = ViewMode(rawValue: m) { mode = v }
            default:
                break
            }
        }
        guard await viewer.waitUntilReady() else {
            error = "3D 뷰어를 시작하지 못했습니다 (인터넷 연결 확인)"
            loading = nil
            return
        }
        loading = "3D 파일 여는 중"
        // .glb · .gltf · .obj 는 메시. PLY 는 3dgsUri 자리로 넘기면 뷰어가 머리말을 보고 메시 · 3DGS · 점 중에 고른다
        let isMesh = SceneAsset.isMesh(item.viewerURL)
        let empty = Room(geometry: nil, dimensions: nil, objects: [])          // 방 구조 없음 → 뷰어가 메시 크기에서 범위를 잡는다
        viewer.call("loadScene", ScenePayload(meshUrl: isMesh ? item.viewerURL : nil, objectModels: [:],
                                              splatUrl: isMesh ? nil : item.viewerURL, pointsUrl: nil,
                                              room: RoomPayload(empty), objects: [], removed: [], sceneRemoved: [], glass: [], mirrors: []))
        viewer.call("setMode", mode.rawValue)
        viewer.call("setOverlay", false)
    }
}

// MARK: - 1인칭 눈높이 바 (앱 제안 11.20)

/// 1인칭에서 화면 오른쪽 가장자리에 세로로 늘 보이는 눈높이 바. 아래 = 낮게.
/// 눈금은 사람 눈높이 구간에 길이의 절반을 준다: 0~25 % = 0.3~1.0 m, 25~75 % = 1.0~1.8 m, 75~100 % = 1.8 m ~ (천장 − 0.15 m).
/// 1.5 m 에 기본값 눈금이 있고 ±3 cm 안에서는 붙는다. 손잡이를 끌거나 트랙을 탭하면 바로 그 값을 보내고(카메라는 뷰어가 0.1초쯤에 걸쳐 따라간다),
/// 조절하지 않을 때는 반투명. 보이는 트랙은 6 pt, 터치 폭은 44 pt. 마지막 값은 기기에 남는다(@AppStorage)
struct EyeHeightSlider: View {
    @Binding var height: Double
    let maxHeight: Double
    var active = false                  // 손가락으로 조절하는 중 (진하게)
    let onChange: (Double) -> Void      // 보이스오버로 조절할 때

    static let minHeight = 0.3, defaultHeight = 1.5, snapRange = 0.03, touchWidth: CGFloat = 44

    /// 바 위의 자리(0 = 아래 ~ 1 = 위) → 눈높이 (m)
    static func height(at t: Double, top: Double) -> Double {
        let t = min(max(t, 0), 1), top = max(top, minHeight)
        let h: Double
        if t <= 0.25 { h = 0.3 + t / 0.25 * 0.7 }
        else if t <= 0.75 { h = 1.0 + (t - 0.25) / 0.5 * 0.8 }
        else { h = 1.8 + (t - 0.75) / 0.25 * max(top - 1.8, 0) }
        return min(h, top)
    }

    /// 눈높이 → 바 위의 자리 (0 = 아래 ~ 1 = 위)
    static func position(of h: Double, top: Double) -> Double {
        let top = max(top, minHeight), h = min(max(h, minHeight), top)
        if h <= 1.0 { return (h - 0.3) / 0.7 * 0.25 }
        if h <= 1.8 { return 0.25 + (h - 1.0) / 0.8 * 0.5 }
        return top > 1.8 ? 0.75 + (h - 1.8) / (top - 1.8) * 0.25 : 0.75
    }

    /// 기본값(1.5 m) ±3 cm 안이면 1.5 m 에 붙이고, 아니면 1 cm 단위로
    static func snapped(_ h: Double) -> Double {
        abs(h - defaultHeight) <= snapRange ? defaultHeight : (h * 100).rounded() / 100
    }

    var body: some View {
        GeometryReader { g in
            let H = max(g.size.height, 1), cx = Self.touchWidth / 2
            let shown = min(max(height, Self.minHeight), maxHeight)
            let y = (1 - Self.position(of: shown, top: maxHeight)) * H
            let tickY = (1 - Self.position(of: Self.defaultHeight, top: maxHeight)) * H
            ZStack {
                Capsule().fill(DB.nightSub).frame(width: 6, height: H).position(x: cx, y: H / 2)
                if Self.defaultHeight <= maxHeight {
                    Capsule().fill(Color.white).frame(width: 16, height: 2).position(x: cx, y: tickY)    // 기본값 1.5 m 눈금
                }
                Circle().fill(Color.white).frame(width: 22, height: 22)
                    .dbShadow(.pin)
                    .position(x: cx, y: y)
                Text(String(format: "%.2f m", shown))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, DB.Space.s)
                    .padding(.vertical, DB.Space.xs)
                    .background(DB.scrim, in: Capsule())
                    .fixedSize()
                    .position(x: -30, y: y)                         // 손잡이 왼쪽 (바는 화면 오른쪽 끝)
                    .opacity(active ? 1 : 0)                        // 조절할 때만 — 늘 떠 있으면 3D 치수 라벨(수납장 등) 위에 겹쳤다 (11.22)
            }
            .frame(width: Self.touchWidth, height: H)
        }
        .allowsHitTesting(false)            // 터치는 뷰어가 받는다 (위 설명)
        .frame(width: Self.touchWidth)
        .opacity(active ? 1 : 0.5)
        .animation(.easeOut(duration: 0.2), value: active)
        .accessibilityElement()
        .accessibilityLabel("눈높이")
        .accessibilityValue(String(format: "%.2f 미터", min(max(height, Self.minHeight), maxHeight)))
        .accessibilityAdjustableAction { dir in
            let step = dir == .increment ? 0.05 : -0.05
            set(min(max(height + step, Self.minHeight), maxHeight))
        }
    }

    /// 1 cm 단위(1.5 m ±3 cm 는 1.5 m)로 맞춰 바로 보낸다. 기본값에 붙을 때 톡
    private func set(_ raw: Double) {
        let h = Self.snapped(raw)
        guard abs(h - height) > 0.0001 else { return }
        if h == Self.defaultHeight { UISelectionFeedbackGenerator().selectionChanged() }
        height = h
        onChange(h)
    }
}
