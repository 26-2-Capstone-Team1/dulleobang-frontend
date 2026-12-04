import AVFoundation
import SwiftUI

/// 전체 화면 촬영 UI. 방(중개사) / 가구(임차인) / 오프라인(zip 만들기) / 매물 등록용(촬영본만 돌려줌) 공용.
/// 화면 짜임과 흐름은 Polycam 의 공간 촬영을 따른다 (12.04, 사용자가 보낸 화면 녹화). 위아래 검은 띠 사이에 카메라를 사진 비율(3:4)
/// 그대로 두어 화면에 보이는 것이 저장되는 사진과 같다. 카메라 위 왼쪽은 넓이(또는 사진 수), 오른쪽은 경고 아이콘 하나, 가운데 위는
/// 짧은 알림, 오른쪽 가운데는 손전등, 아래쪽은 지금 할 일 한두 줄이다. 아래 띠 가운데는 시작, 일시정지 버튼이고 오른쪽은 완료 버튼
/// (사진이 끝낼 만큼 모이면 켜진다). 끝내면 카메라 화면을 흐리게 하고 '저장 중' 알림을 띄운다
struct CaptureFlowView: View {
    @StateObject private var model: CaptureFlowModel
    private let onFinish: () -> Void
    private let onCaptured: ((CapturedSpace) -> Void)?
    @State private var confirmCancelJob = false
    @State private var confirmClose = false
    @State private var showTips = false
    @State private var showFurnitureList = false
    @AppStorage("capture.tipsSeen.room") private var roomTipsSeen = false
    @AppStorage("capture.tipsSeen.furniture") private var furnitureTipsSeen = false
    @AppStorage("capture.mapHidden") private var mapHidden = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 위 띠(촬영 팁, 닫기) 높이와 아래 띠의 가장 작은 높이. 카메라는 그 사이에 3:4 로 두고, 화면이 작으면 아래 띠를 지키며 위아래를 조금 자른다
    private static let topBarHeight: CGFloat = 64
    private static let bottomBarMin: CGFloat = 128

    init(target: CaptureFlowModel.Target, onFinish: @escaping () -> Void = {},
         onCaptured: ((CapturedSpace) -> Void)? = nil) {
        _model = StateObject(wrappedValue: CaptureFlowModel(target: target))
        self.onFinish = onFinish
        self.onCaptured = onCaptured
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let width = geo.size.width
                let height = min(width * 4 / 3, max(geo.size.height - Self.topBarHeight - Self.bottomBarMin, width))
                VStack(spacing: 0) {
                    topBar
                        .frame(height: Self.topBarHeight)
                    ZStack {
                        camera
                        if case .wideShot = model.phase {                  // 촬영을 마친 뒤 0.5× 광각 사진 (카메라 화면 위에 덮음)
                            UltraWidePreview(session: model.wideCamera.session)
                        }
                        viewportOverlay
                    }
                    .frame(width: width, height: height)
                    .clipped()
                    bottomBar
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .alert(model.stopWarning?.title ?? "",
                   isPresented: Binding(get: { model.stopWarning != nil }, set: { if !$0 { model.stopWarning = nil } })) {
                Button("더 찍기", role: .cancel) { if model.paused { model.resume() } }
                if model.stopWarning?.offersWide == true {
                    Button("끝내고 0.5× 광각으로 찍기") { model.stop(force: true, wide: true) }
                }
                Button("그대로 끝내기") { model.stop(force: true) }
            } message: {
                Text(model.stopWarning?.message ?? "")
            }

            if let card = statusCard { card }
        }
        .environment(\.colorScheme, .dark)                                 // 검은 띠 위의 글자와 경고 색은 어두운 화면 값으로
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
        .task { await showTipsFirstTime() }
        .task(id: model.flash?.id) { await expireFlash() }
        .sheet(isPresented: $showTips) { CaptureTipsSheet(kind: model.kind, roomPlan: model.useRoomPlan) }
        .statusBarHidden()
        .confirmationDialog("대기 중인 작업을 취소할까요?", isPresented: $confirmCancelJob, titleVisibility: .visible) {
            Button("작업 취소", role: .destructive) { Task { await model.cancelJob() } }
            Button("계속 기다리기", role: .cancel) {}
        } message: {
            Text("AI 가 아직 시작하지 않은 작업이에요. 취소하면 같은 대상을 다시 촬영해 올릴 수 있어요.")
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("확인", role: .cancel) {}
        }
    }

    /// 카메라 화면. RoomPlan 방 촬영이면 촬영 중에 아직 안 찍힌 곳을 파랗게 덮고 찍힌 면은 흰 그물, 찾은 벽과 가구는 흰 선으로 보인다
    private var camera: some View {
        ARCameraView(session: model.session, roomPlan: model.useRoomPlan ? model.roomPlan : nil,
                     covering: model.showsScanCover)
    }

    private var title: String {
        switch model.target {
        case .listing: return model.useRoomPlan ? "방 촬영 (RoomPlan)" : "방 촬영"
        case .furniture: return "가구 촬영"
        case .localOnly(let k): return k == .room ? "오프라인 방 촬영" : "오프라인 가구 촬영"
        case .deferred(let k): return k == .room ? (model.useRoomPlan ? "공간 촬영 (RoomPlan)" : "공간 촬영") : "가구 촬영"
        }
    }

    // MARK: 위 띠 (시작 전 '촬영 팁', 닫기)

    private var topBar: some View {
        HStack(spacing: DB.Space.m) {
            if model.phase == .ready {
                Button { showTips = true } label: {
                    Label("촬영 팁", systemImage: "lightbulb")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, DB.Space.l)
                        .frame(minHeight: DB.minTap)
                        .overlay(Capsule().stroke(DB.nightSub, lineWidth: 1))
                        .contentShape(Capsule())
                }
            } else if case .wideShot(let step) = model.phase {
                Text("0.5× 광각 사진 \(step.index + 1)/\(step.total)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white)
            }
            Spacer(minLength: 0)
            Button { requestClose() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: DB.minTap, height: DB.minTap)
                    .overlay(Circle().stroke(DB.nightSub, lineWidth: 1))
                    .contentShape(Circle())
            }
            .accessibilityLabel("닫기")
            .confirmationDialog("촬영을 그만둘까요?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("그만두기", role: .destructive) { close() }
                Button("계속 찍기", role: .cancel) {}
            } message: {
                Text("지금까지 찍은 사진은 지워져요")
            }
        }
        .padding(.horizontal, DB.Space.l)
    }

    // MARK: 카메라 화면 위

    @ViewBuilder private var viewportOverlay: some View {
        switch model.phase {
        case .ready, .recording:
            liveOverlay
        case .finishing(let msg):
            ZStack(alignment: .top) {
                Rectangle().fill(.ultraThinMaterial)                       // 저장하는 동안 카메라 화면을 흐리게
                CaptureNote(text: msg, icon: "arrow.down.doc")
                    .padding(.top, DB.Space.l)
            }
            .transition(.opacity)
        case .review:
            reviewOverlay
        case .wideShot(let step):
            VStack {
                GuideBar(icon: "camera.aperture",
                         title: step.alsoCount > 0 ? "\(step.label) (같은 모양 \(step.alsoCount)개도 이 사진으로)" : step.label,
                         detail: "벽 쪽으로 최대한 물러나 \(Josa.eulReul(step.label)) 화면 가운데에 두고, 전체가 다 들어오게 찍어 주세요")
                Spacer(minLength: 0)
            }
            .padding(DB.Space.m)
        default:
            EmptyView()
        }
    }

    private var liveOverlay: some View {
        let recording = model.phase == .recording
        return ZStack {
            VStack(alignment: .leading, spacing: DB.Space.s) {
                HStack(spacing: DB.Space.s) {
                    leadingChips
                    Spacer(minLength: 0)
                    if recording, !model.paused, let alert = model.stats.alert {
                        WarningButton(alert: alert) { model.explain(alert) }
                            .transition(.opacity)
                    }
                }
                if recording, showFurnitureList, !model.stats.furniture.isEmpty {
                    FurnitureChecklist(chips: model.stats.furniture, showsCount: false)
                }
                if let note = currentNote {
                    CaptureNote(text: note.text, detail: note.detail, icon: note.icon)
                        .frame(maxWidth: .infinity)
                        .id(note.key)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                if recording, !model.paused {
                    HStack(alignment: .bottom, spacing: DB.Space.s) {
                        guide.layoutPriority(1)
                        Spacer(minLength: 0)
                        miniMap
                    }
                }
            }
            .padding(DB.Space.m)
            if recording, model.stats.torchAvailable {                     // 손전등: 오른쪽 가운데 (Polycam 과 같은 자리)
                HStack {
                    Spacer()
                    torchButton
                }
                .padding(.trailing, DB.Space.m)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: currentNote)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.stats.alert)
    }

    /// 끝내기 전 3D 미리보기 (카메라 자리, Polycam 의 처리 전 미리보기). 위에는 넓이와 안내, 아래에는 찍은 양과 색 설명
    private var reviewOverlay: some View {
        ZStack {
            DB.night
            if let content = model.preview {
                if content.isEmpty {
                    Text("보여 줄 3D 가 아직 없어요")
                        .font(.subheadline)
                        .foregroundStyle(DB.nightSub)
                } else {
                    ScanPreviewView(content: content)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel("3D 미리보기를 만드는 중")
            }
            VStack(alignment: .leading, spacing: DB.Space.s) {
                HStack(spacing: DB.Space.s) {
                    leadingChips
                    Spacer(minLength: 0)
                }
                CaptureNote(text: model.kind == .room ? "찍은 곳을 확인해 주세요" : "돈 길을 확인해 주세요",
                            detail: "빈 곳이 있으면 '더 찍기'로 멈춘 자리에서 이어 찍어요", icon: "cube.transparent")
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
                GuideBar(icon: nil, title: reviewSummary, detail: reviewLegend)
            }
            .padding(DB.Space.m)
        }
        .transition(.opacity)
    }

    /// 미리보기 아래 한 줄: 사진 수와 바닥, 천장, 전체 %
    private var reviewSummary: String {
        var parts = ["사진 " + Self.keptText(model.stats.kept, kind: model.kind)]
        if let floor = model.stats.floorCoverage { parts.append("바닥 \(Self.percent(floor))%") }
        if let ceiling = model.stats.ceilingCoverage { parts.append("천장 \(Self.percent(ceiling))%") }
        if let surface = model.stats.surfaceCoverage { parts.append("전체 \(Self.percent(surface))%") }
        return parts.joined(separator: ", ")
    }

    /// 미리보기 색 설명
    private var reviewLegend: String {
        let hasMesh = !(model.preview?.meshes.isEmpty ?? true)
        return (hasMesh ? "회색은 LiDAR 로 본 면, 흰 선은 찾은 벽과 가구, 초록 선은 사진을 찍은 자리예요. " : "초록 선은 사진을 찍은 자리예요. ")
            + "손가락으로 밀면 돌아가요"
    }

    /// 왼쪽 위 흰 표시: 시작 전에는 촬영 종류, 촬영 중에는 넓이(RoomPlan) 또는 사진 수. 가구를 찾았으면 '가구 2/5' (누르면 목록)
    private var leadingChips: some View {
        HStack(spacing: DB.Space.s) {
            if model.phase == .ready {
                CameraChip(icon: model.kind == .room ? "cube.transparent" : "sofa", text: title)
            } else if model.useRoomPlan {
                let area = model.areaM2.flatMap { Self.areaText($0) }
                CameraChip(icon: "ruler", text: area ?? "넓이 재는 중")
                    .accessibilityLabel(area.map { "방 넓이 \($0)" } ?? "방 넓이 재는 중")
            } else {
                CameraChip(icon: "photo.stack", text: "사진 " + Self.keptText(model.stats.kept, kind: model.kind))
            }
            if model.phase == .recording, !model.stats.furniture.isEmpty {
                furnitureChip
            }
        }
    }

    private var furnitureChip: some View {
        let chips = model.stats.furniture
        let done = chips.filter { $0.state != .pending }.count
        return Button { showFurnitureList.toggle() } label: {
            CameraChip(icon: done == chips.count ? "checkmark.circle.fill" : "sofa", text: "가구 \(done)/\(chips.count)")
                .frame(minHeight: DB.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("가구 \(chips.count)개 중 \(done)개 전체 사진 있음")
        .accessibilityHint(showFurnitureList ? "두 번 탭하면 가구 목록을 닫아요" : "두 번 탭하면 가구 목록을 보여 줘요")
    }

    /// '약 12㎡ (3.6평)'. 1㎡ 보다 작으면 아직 잴 수 없다고 본다 (벽을 한두 개만 찾았을 때)
    private static func areaText(_ sqm: Double) -> String? {
        guard sqm >= 1 else { return nil }
        return "약 " + String(format: "%.0f㎡", sqm) + " (" + Fmt.pyeong(sqm) + ")"
    }

    private struct NoteContent: Equatable {
        let key: String
        let icon: String?
        let text: String
        let detail: String?
    }

    /// 가운데 위 알림: 잠깐 뜨는 알림이 먼저, 그다음 일시정지, 시작 전 안내 (Polycam 의 'Slow down', 'capture paused', 'Tap record button once to begin' 자리)
    private var currentNote: NoteContent? {
        if let f = model.flash {
            return NoteContent(key: f.id.uuidString, icon: f.icon, text: f.text, detail: f.detail)
        }
        if model.phase == .recording, model.paused {
            return NoteContent(key: "paused", icon: "pause.fill", text: "촬영을 잠시 멈췄어요", detail: "가운데 버튼을 누르면 이어서 찍어요")
        }
        if model.phase == .ready, model.cameraStuck {
            return NoteContent(key: "cameraStuck", icon: "exclamationmark.triangle", text: "카메라가 열리지 않아요",
                               detail: "화면을 닫았다가 다시 열어 주세요")
        }
        if model.phase == .ready, !model.cameraReady {
            return NoteContent(key: "camera", icon: "camera", text: "카메라를 여는 중이에요", detail: nil)
        }
        if model.phase == .ready {
            return NoteContent(key: "ready", icon: nil, text: "아래 버튼을 한 번 누르면 촬영을 시작해요", detail: nil)
        }
        return nil
    }

    /// 아래쪽 안내 한두 줄: 아직 전체 사진이 없는 가구(경고가 없을 때) > 덜 찍힌 곳(가야 할 쪽 화살표) > 그 밖의 안내
    @ViewBuilder private var guide: some View {
        if model.stats.alert == nil, let tip = model.stats.furnitureTip {
            GuideBar(icon: tip.icon, title: tip.title, detail: tip.detail)
                .id(tip.objectId)
        } else if let gap = model.stats.coverageGap {
            GuideBar(icon: gap.near ? "arrow.down.to.line" : "arrow.up", rotation: gap.near ? 0 : gap.bearingDeg,
                     title: gap.title, detail: gap.detail)
        } else if !model.stats.hint.isEmpty {
            GuideBar(icon: nil, title: model.stats.hint, detail: nil)
        }
    }

    /// 덜 찍힌 곳 미니맵 (오른쪽 아래). 누르면 접혀서 지도 버튼만 남는다 (다음 촬영에도 그대로)
    @ViewBuilder private var miniMap: some View {
        if let map = model.stats.coverageMap {
            if mapHidden {
                Button { mapHidden = false } label: {
                    Image(systemName: "map")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: DB.minTap, height: DB.minTap)
                        .background(DB.scrim, in: Circle())
                }
                .accessibilityLabel("촬영 지도 보기")
            } else {
                Button { mapHidden = true } label: {
                    CoverageMiniMap(map: map, share: model.stats.surfaceCoverage)
                }
                .buttonStyle(.plain)
                .accessibilityHint("두 번 탭하면 지도를 접어요")
            }
        }
    }

    /// 손전등 (어두우면 앱이 켬, 눌러서 켜고 끔)
    private var torchButton: some View {
        Button { model.toggleTorch() } label: {
            Image(systemName: model.stats.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.headline)
                .foregroundStyle(model.stats.torchOn ? DB.warning : Color.white)
                .frame(width: DB.minTap, height: DB.minTap)
                .background(DB.scrim, in: Circle())
        }
        .accessibilityLabel(model.stats.torchOn ? "손전등 끄기" : "손전등 켜기")
    }

    // MARK: 아래 띠 (진행 숫자, 시작과 일시정지, 완료)

    @ViewBuilder private var bottomBar: some View {
        switch model.phase {
        case .ready, .recording, .finishing:
            HStack(spacing: DB.Space.m) {
                statsColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
                RecordButton(mode: recordMode, progress: model.phase == .ready ? 0 : model.stats.coverage) {
                    if model.phase == .ready { model.start() } else { model.togglePause() }
                }
                .disabled(model.phase == .ready && !model.cameraReady)          // 카메라가 들어오기 전에는 시작하지 않는다
                .opacity(model.phase == .ready && !model.cameraReady ? 0.4 : 1)
                DoneButton(active: model.phase == .recording, ready: model.canFinish || isFinishing) { model.stop() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, DB.Space.l)
            .padding(.top, DB.Space.xl)
        case .review:
            reviewBar
        case .wideShot:
            HStack(spacing: DB.Space.m) {
                Button { model.skipAllWide() } label: {
                    Text("모두 건너뛰기").foregroundStyle(.white).frame(minHeight: DB.minTap)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RecordButton(mode: .shutter, busy: model.wideBusy) { model.shootWide() }
                Button { model.skipWide() } label: {
                    Text("건너뛰기").foregroundStyle(.white).frame(minHeight: DB.minTap)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.subheadline)
            .padding(.horizontal, DB.Space.l)
            .padding(.top, DB.Space.xl)
        default:
            EmptyView()
        }
    }

    /// 미리보기 아래 띠: 왼쪽 '더 찍기', 오른쪽 '올리기' (Polycam 의 Extend, Process 자리)
    private var reviewBar: some View {
        HStack(spacing: DB.Space.m) {
            Button { model.continueCapture() } label: {
                Label("더 찍기", systemImage: "plus")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, DB.Space.xl)
                    .frame(minHeight: DB.minTap)
                    .overlay(Capsule().stroke(DB.nightSub, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .accessibilityHint("멈춘 자리에서 이어서 찍어요")
            Spacer(minLength: 0)
            Button { model.confirmFinish() } label: {
                Label(finishTitle, systemImage: "checkmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, DB.Space.xl)
                    .frame(minHeight: DB.minTap)
                    .background(DB.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityHint("촬영을 끝내고 파일을 정리해요")
        }
        .padding(.horizontal, DB.Space.l)
        .padding(.top, DB.Space.xl)
    }

    /// 미리보기에서 끝내는 버튼 이름: 바로 올리는 촬영은 '올리기', 매물 등록 중이거나 오프라인 촬영은 '끝내기'
    private var finishTitle: String {
        switch model.target {
        case .listing, .furniture: return "올리기"
        case .deferred, .localOnly: return "끝내기"
        }
    }

    private var recordMode: RecordButton.Mode {
        switch model.phase {
        case .ready: return .record
        case .recording: return model.paused ? .resume : .pause
        default: return .saving
        }
    }

    private var isFinishing: Bool {
        if case .finishing = model.phase { return true }
        return false
    }

    /// 왼쪽 아래 진행 숫자 (촬영 중): 사진 수(넓이를 보여 줄 때), 바닥, 천장, 전체. 기준보다 낮으면 주황
    @ViewBuilder private var statsColumn: some View {
        if model.phase == .recording {
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                if model.useRoomPlan {
                    Text("사진 " + Self.keptText(model.stats.kept, kind: model.kind))
                }
                if let floor = model.stats.floorCoverage {
                    Text("바닥 \(Self.percent(floor))%")
                        .foregroundStyle(floor < CaptureCoach.Config().floorAlertBelow ? DB.warning : DB.nightSub)
                        .accessibilityLabel("걸어온 길 중 바닥을 찍은 곳 \(Self.percent(floor))퍼센트")
                }
                if let ceiling = model.stats.ceilingCoverage {                 // 첫 바퀴를 마친 뒤부터 (LiDAR 기기만)
                    Text("천장 \(Self.percent(ceiling))%")
                        .foregroundStyle(model.stats.ceilingLow ? DB.warning : DB.nightSub)
                        .accessibilityLabel("걸어온 길 위의 천장을 찍은 곳 \(Self.percent(ceiling))퍼센트")
                }
                if let surface = model.stats.surfaceCoverage {                  // 벽, 바닥 중 사진 3장 이상에 나온 곳 (RoomPlan)
                    Text("전체 \(Self.percent(surface))%")
                        .foregroundStyle(model.stats.surfaceLow ? DB.warning : DB.nightSub)
                        .accessibilityLabel("벽과 바닥 중 사진 세 장 이상에 나온 곳 \(Self.percent(surface))퍼센트")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(DB.nightSub)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private static func percent(_ v: Double) -> Int { Int((v * 100).rounded()) }

    /// 촬영 중 사진 수. 가구는 서버 한도(300장)를 넘으면 '312장 중 300장'. 끝낼 때 고르게 솎아 300장만 보낸다
    nonisolated static func keptText(_ kept: Int, kind: CaptureKind) -> String {
        let cap = AppConfig.shared.furnitureMaxFrames
        return kind == .furniture && kept > cap ? "\(kept)장 중 \(cap)장" : "\(kept)장"
    }

    // MARK: 동작

    /// 촬영 중에 닫으면 찍은 사진이 지워지므로 한 번 묻는다
    private func requestClose() {
        if model.phase == .recording || model.isReviewing, model.stats.kept > 0 { confirmClose = true } else { close() }
    }

    /// 처음 촬영할 때 한 번은 촬영 팁을 저절로 띄운다 (방, 가구 따로). 그 뒤로는 위 왼쪽 '촬영 팁'
    private func showTipsFirstTime() async {
        let seen = model.kind == .room ? roomTipsSeen : furnitureTipsSeen
        guard !seen else { return }
        try? await Task.sleep(for: .milliseconds(600))                    // 전체 화면이 다 올라온 뒤에
        guard model.phase == .ready else { return }
        if model.kind == .room { roomTipsSeen = true } else { furnitureTipsSeen = true }
        showTips = true
    }

    /// 잠깐 뜨는 알림은 정해진 시간 뒤에 지운다 (그 사이 새 알림이 오면 새 알림의 시간으로)
    private func expireFlash() async {
        guard let flash = model.flash else { return }
        try? await Task.sleep(for: .seconds(flash.seconds))
        if model.flash?.id == flash.id { model.flash = nil }
    }

    private var statusCard: AnyView? {
        let content: AnyView
        switch model.phase {
        case .ready, .recording, .review, .wideShot, .finishing:   // 저장 중은 카메라 화면을 흐리게 하고 위에 알림 (viewportOverlay)
            return nil
        case .uploading(let p):
            content = AnyView(VStack(spacing: DB.Space.m) {
                Text("업로드 중")
                ProgressView(value: p).frame(width: 220)
                Text("\(Int(p * 100))%").font(.caption.monospacedDigit())
            })
        case .processing(let msg):
            content = AnyView(VStack(spacing: DB.Space.m) {
                ProgressView()
                Text(msg).multilineTextAlignment(.center)
                Text(model.jobQueued
                     ? "AI 서버 대기열에서 차례를 기다리는 중이에요. 닫아도 서버에서 계속 기다리고,\n오래 걸리면 작업을 취소하고 나중에 다시 올릴 수 있어요."
                     : "3D 생성에는 몇 분 이상 걸릴 수 있습니다.\n닫아도 서버에서 계속 처리됩니다.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                jobIdLine
                Button("닫기") { close() }.buttonStyle(.bordered)
                if model.jobQueued {
                    Button("대기 중인 작업 취소", role: .destructive) { confirmCancelJob = true }
                        .font(.footnote)
                }
            })
        case .done:
            content = AnyView(VStack(spacing: DB.Space.m) {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(DB.success)
                Text(model.kind == .room ? "3D 공간이 준비되었습니다" : "3D 가구가 준비되었습니다")
                jobIdLine
                Button("완료") { close() }.buttonStyle(.borderedProminent)
            })
        case .captured(let c):
            content = AnyView(VStack(spacing: DB.Space.m) {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(DB.accent)
                Text("촬영을 마쳤습니다").font(.headline)
                Text("\(c.frameCount)장, \(String(format: "%.0f", c.sizeMB)) MB\n깊이 \(c.hasDepth ? "있음" : "없음"), 방 구조 \(c.hasRoomPlan ? "있음" : "없음")")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("이 촬영본 사용") {
                    onCaptured?(c)
                    dismiss()
                }
                .buttonStyle(.dbPrimary)
                Button("다시 촬영") { model.retry() }.buttonStyle(.bordered)
            })
        case .share(let url):
            content = AnyView(VStack(spacing: DB.Space.m) {
                Image(systemName: "doc.zipper").font(.largeTitle)
                Text("capture.zip 을 만들었어요 (\(String(format: "%.0f", CapturePackager.sizeMB(url))) MB)")
                Text("AirDrop 으로 노트북에 보내 AI 팀원에게 전달하세요.\n파일 앱의 ‘나의 iPhone/둘러방/captures’ 폴더에도 남아 있습니다.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                ShareLink(item: url) { Label("공유 / AirDrop", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent)
                Button("닫기") { close() }
            })
        case .failed(let msg):
            content = AnyView(VStack(spacing: DB.Space.m) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(DB.warning)
                Text(msg).multilineTextAlignment(.center)
                jobIdLine
                HStack {
                    if model.canRetryUpload { Button("업로드 재시도") { model.retryUpload() }.buttonStyle(.borderedProminent) }
                    Button("다시 촬영") { model.retry() }.buttonStyle(.bordered)
                    Button("닫기") { close() }
                }
            })
        }
        return AnyView(
            ZStack {
                DB.scrim.ignoresSafeArea()
                content.padding(DB.Space.xxl).frame(maxWidth: 340)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.l))
            }
        )
    }

    /// 업로드 뒤 받은 AI 작업 번호 (길게 눌러 선택 · 복사 버튼). 백엔드에 처리 상태를 물을 때 쓴다
    @ViewBuilder private var jobIdLine: some View {
        if let id = model.jobId {
            HStack(spacing: DB.Space.xs) {
                Text("작업 번호 \(id)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Button { UIPasteboard.general.string = id } label: { Image(systemName: "doc.on.doc") }
                    .font(.caption)
                    .accessibilityLabel("작업 번호 복사")
            }
        }
    }

    private func close() {
        let finished: Bool
        switch model.phase {
        case .done, .processing: finished = true
        case .captured: model.discardCaptured(); finished = false     // 사용하지 않고 닫으면 촬영본 삭제
        default: finished = false
        }
        dismiss()
        if finished { onFinish() }
    }
}

// MARK: - 촬영 화면 조각 (Polycam 의 공간 촬영 화면을 따름, 12.04)

/// 카메라 화면 왼쪽 위 흰 표시 (Polycam 의 'est 12 m²' 자리)
private struct CameraChip: View {
    let icon: String
    let text: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(DB.ink)
            .lineLimit(1)
            .padding(.horizontal, DB.Space.m)
            .frame(minHeight: 36)
            .background(DB.cameraNote, in: Capsule())
            .dbShadow(.pin)
    }
}

/// 카메라 화면 가운데 위 짧은 알림 (Polycam 의 'Slow down', 'capture paused', 'Saving data' 자리). 흰 바탕에 검은 글자
private struct CaptureNote: View {
    let text: String
    var detail: String? = nil
    var icon: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DB.Space.s) {
            if let icon { Image(systemName: icon) }
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(text)
                if let detail { Text(detail).font(.caption).foregroundStyle(DB.sub) }
            }
        }
        .font(.subheadline)
        .foregroundStyle(DB.ink)
        .padding(.horizontal, DB.Space.m)
        .padding(.vertical, DB.Space.s)
        .background(DB.cameraNote, in: RoundedRectangle(cornerRadius: DB.Radius.s))
        .dbShadow(.card)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// 오른쪽 위 경고 아이콘 하나 (Polycam 처럼). 빨강 = 지금 찍히는 사진이 망가지는 중(흔들림, 추적 끊김), 주황 = 결과가 나빠지는 촬영 습관.
/// 새 경고가 뜨면 가운데 위 알림으로 한 번 알려 주고, 아이콘을 누르면 고치는 방법을 다시 띄운다
private struct WarningButton: View {
    let alert: CaptureAlert
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: DB.minTap, height: DB.minTap)
                .background(alert.isSevere ? DB.dangerFill : DB.warningFill, in: Circle())
        }
        .dbShadow(.pin)
        .accessibilityLabel("경고, \(alert.title)")
        .accessibilityHint("두 번 탭하면 고치는 방법을 다시 보여 줘요")
    }
}

/// 카메라 화면 아래쪽 안내 (지금 할 일 한두 줄): 아직 전체 사진이 없는 가구, 덜 찍힌 곳(가야 할 쪽 화살표), 광각 사진, 그 밖의 안내
private struct GuideBar: View {
    let icon: String?
    var rotation: Double = 0
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: DB.Space.s) {
            if let icon {
                Image(systemName: icon)
                    .font(.headline)
                    .rotationEffect(.degrees(rotation))
                    .frame(width: DB.Space.xxl)
            }
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(title).font(.subheadline)
                if let detail { Text(detail).font(.caption).foregroundStyle(DB.nightSub) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(DB.Space.m)
        .background(DB.scrim, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .accessibilityElement(children: .combine)
    }
}

/// 아래 가운데 둥근 버튼 (Polycam 과 같은 모양): 시작 전 흰 원, 촬영 중 일시정지, 멈춘 동안 흰 원(이어서 찍기), 저장 중 도는 고리,
/// 광각 사진 셔터. 바깥 흰 고리 위의 초록 = 촬영 진행 (방: 12방향 중 비춘 비율, 가구: 둘레와 내려다보기)
private struct RecordButton: View {
    enum Mode { case record, pause, resume, saving, shutter }
    let mode: Mode
    var progress: Double = 0
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4)
                if progress > 0 {
                    Circle().trim(from: 0, to: min(progress, 1))
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                inner
            }
            .frame(width: 80, height: 80)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(mode == .saving || busy)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var inner: some View {
        switch mode {
        case .record, .resume, .shutter:
            Circle().fill(busy ? DB.faint : Color.white).padding(DB.Space.s)
        case .pause:
            Image(systemName: "pause").font(.largeTitle).foregroundStyle(.white)
        case .saving:
            SavingRing().padding(DB.Space.l)
        }
    }

    private var label: String {
        switch mode {
        case .record: return "촬영 시작"
        case .pause: return "일시정지"
        case .resume: return "이어서 촬영"
        case .saving: return "저장 중"
        case .shutter: return "광각 사진 찍기"
        }
    }
}

/// 저장 중 버튼 안에서 도는 고리 (움직임 줄이기를 켜면 iOS 기본 표시)
private struct SavingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        if reduceMotion {
            ProgressView().tint(.white)
        } else {
            Circle().trim(from: 0, to: 0.7)
                .stroke(DB.nightSub, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .onAppear {
                    withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spinning = true }
                }
        }
    }
}

/// 오른쪽 아래 완료 버튼 (Polycam 의 Done): 사진이 끝낼 만큼 모이면 초록으로 켜진다. 그 전에 누르면 몇 장 더 필요한지 알려 준다
private struct DoneButton: View {
    let active: Bool          // 촬영 중일 때만 누를 수 있다
    let ready: Bool           // 사진이 끝낼 만큼 모임
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("완료", systemImage: "checkmark")
                .font(.subheadline)
                .foregroundStyle(ready ? Color.white : DB.nightSub)
                .padding(.horizontal, DB.Space.l)
                .frame(minHeight: DB.minTap)
                .background(ready ? DB.accent : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(ready ? Color.clear : DB.nightSub, lineWidth: 1))
                .contentShape(Capsule())
        }
        .disabled(!active)
        .accessibilityLabel("촬영 완료")
        .accessibilityHint(ready ? "지금까지 찍은 곳을 3D 로 보여 줘요" : "사진이 조금 더 모이면 끝낼 수 있어요")
    }
}

/// 촬영 팁 (위 왼쪽 '촬영 팁', 처음 촬영할 때는 저절로): 찍기 전에 부탁할 것과 촬영 화면 읽는 법
private struct CaptureTipsSheet: View {
    let kind: CaptureKind
    let roomPlan: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("찍기 전에") {
                    ForEach(PreScanChecklist.items(for: kind)) { item in
                        Label(item.text, systemImage: item.icon)
                    }
                    if kind == .room, !roomPlan {
                        Label("창문, 문, 구석이 모두 보이게 찍어 주세요", systemImage: "door.left.hand.open")
                    }
                }
                Section("촬영 화면") {
                    Label("아래 가운데 버튼을 누르면 시작하고, 다시 누르면 잠시 멈춰요. 멈춘 동안에는 사진을 저장하지 않아요",
                          systemImage: "pause.circle")
                    Label("사진이 끝낼 만큼 모이면 오른쪽 아래 완료 버튼이 초록으로 켜져요", systemImage: "checkmark.circle")
                    Label("완료를 누르면 지금까지 찍은 곳을 3D 로 보여 줘요. 빈 곳이 있으면 '더 찍기'로 이어 찍어요", systemImage: "cube.transparent")
                    Label("오른쪽 위에 경고가 뜨면 눌러서 고치는 방법을 볼 수 있어요", systemImage: "exclamationmark.triangle")
                    if kind == .room, roomPlan {
                        Label("시작하면 화면이 파랗게 덮여요. 비춘 곳은 파란색이 걷히고 흰 그물이 보여요. 파란 곳이 남지 않게 둘러 찍어 주세요",
                              systemImage: "square.grid.3x3.fill")
                        Label("굵은 흰 선은 찾아낸 벽, 문, 창, 가구예요", systemImage: "cube")
                        Label("가구는 하나씩 전체가 한 화면에 들어오게도 찍어 주세요. 왼쪽 위 가구 표시를 누르면 다 찍은 가구를 볼 수 있어요",
                              systemImage: "sofa")
                    }
                }
            }
            .navigationTitle("촬영 팁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("확인") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 화면 위 가구 목록: RoomPlan 이 찾은 가구마다 전체 사진 여부. 초록 ✓ = 전체 사진 있음 (뒤의 숫자 = 서로 다른 방향 수), 민트 ✓ = 같은 모양 가구의 사진으로 대신, 회색 = 아직
private struct FurnitureChecklist: View {
    let chips: [FurnitureChip]
    var showsCount = true                 // 앞의 '가구 2/5' (촬영 화면은 왼쪽 위 표시가 이미 보여 줘서 끈다)

    var body: some View {
        let done = chips.filter { $0.state != .pending }.count
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DB.Space.xs) {
                if showsCount {
                Text("가구 \(done)/\(chips.count)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, DB.Space.m).padding(.vertical, DB.Space.s)
                    .background(done == chips.count ? DB.accent : DB.scrim, in: Capsule())
                    .accessibilityLabel("가구 \(chips.count)개 중 \(done)개 전체 사진 있음")
                }
                ForEach(chips) { chip in
                    HStack(spacing: DB.Space.xs) {
                        Image(systemName: chip.symbol)
                        Text(chip.label)
                        Image(systemName: icon(chip.state)).foregroundStyle(color(chip.state))
                        if chip.state == .done, chip.views > 0 {
                            Text("\(chip.views)방향").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, DB.Space.m).padding(.vertical, DB.Space.s)
                    .background(.ultraThinMaterial, in: Capsule())
                    .opacity(chip.state == .pending ? 0.8 : 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(chip.label), \(spoken(chip.state))"
                        + (chip.state == .done && chip.views > 0 ? ", \(chip.views)방향에서 찍음" : ""))
                }
            }
            .padding(.horizontal, DB.Space.xxs)
        }
        .animation(.easeInOut(duration: 0.25), value: chips)
    }

    private func icon(_ s: FurnitureShotState) -> String {
        switch s {
        case .done: return "checkmark.circle.fill"
        case .shared: return "checkmark.circle"
        case .pending: return "circle.dashed"
        }
    }

    private func color(_ s: FurnitureShotState) -> Color {
        switch s {
        case .done: return .green
        case .shared: return .mint
        case .pending: return .secondary
        }
    }

    private func spoken(_ s: FurnitureShotState) -> String {
        switch s {
        case .done: return "전체 사진 있음"
        case .shared: return "같은 모양 가구의 사진으로 대신"
        case .pending: return "아직 전체 사진 없음"
        }
    }
}

/// 촬영 전 확인 (촬영 화면의 촬영 팁, 매물 등록 화면). 찍는 사람에게는 두세 가지만 부탁하고 나머지(초점 · 저장 · 흔들림 · 덜 찍힌 곳)는 앱 · 서버가 맡는다 (AI 팀과 합의)
struct PreScanChecklist: View {
    struct Item: Identifiable {
        let icon: String
        let text: String
        var id: String { text }
    }

    let kind: CaptureKind

    static func items(for kind: CaptureKind) -> [Item] {
        switch kind {
        case .room:
            // AI 팀 11.30: 쪼그려 찍은 사진 · 책상 밑 사진이 밝기 어긋남과 바닥의 주황 반사를 만들고, 빨리 걸으면 저장하려던 사진의 43 % 가 흔들려 버려졌다
            return [Item(icon: "figure.walk", text: "선 자세로 천천히 걸으며 방 전체를 한 바퀴 돌아요. 욕실이나 주방 같은 좁은 곳도 한 번씩 찍어요"),
                    Item(icon: "figure.stand", text: "쪼그려 앉거나 책상 밑은 찍지 않아도 돼요. 다른 사람은 화면 밖으로 비켜 달라고 해 주세요"),
                    Item(icon: "lightbulb.fill", text: "가능하면 불을 켜 주세요")]
        case .furniture:
            // AI 팀 11.30: 위에서 내려다보기만 하면 모양이 틀어진다 → 옆(좌석 높이)에서 한 바퀴가 먼저. 가구 위 물건 · 촬영 중 가구 이동은 실패 원인
            return [Item(icon: "figure.walk", text: "1~2 m 떨어져 옆에서(의자는 좌석 높이쯤) 천천히 한 바퀴 돈 다음, 위에서 내려다보며 찍어요"),
                    Item(icon: "shippingbox", text: "가구 위 물건은 치우고 찍는 동안 가구를 옮기지 않아요. 사람이 돌기만 해요"),
                    Item(icon: "lightbulb.fill", text: "다른 가구가 가리지 않는 넓은 곳에서 찍고, 가능하면 불을 켜 주세요")]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.xs) {
            Text("촬영 전 확인").font(.caption.weight(.semibold))
            ForEach(Self.items(for: kind)) { item in
                Label(item.text, systemImage: item.icon).font(.caption)
            }
        }
        .padding(DB.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .accessibilityElement(children: .combine)
    }
}

/// 가구 촬영 → 3D 의 알려진 한계 (AI 팀 11.21). 가구 등록 화면에 보여 준다 (촬영 화면에도 한 줄 있었는데 같은 말이라 뺐다)
enum FurnitureCaptureLimits {
    struct Item: Identifiable {
        let icon: String
        let text: String
        var id: String { text }
    }
    static let items = [
        Item(icon: "xmark.circle", text: "유리 상판 탁자는 3D 로 만들지 못해요"),
        Item(icon: "chair", text: "다리가 별 모양인 사무용 의자는 폭이 실제보다 좁게 나올 수 있어요"),
        Item(icon: "cabinet", text: "벽에 붙은 가구는 뒤쪽을 못 찍어 깊이가 정확하지 않을 수 있어요"),
    ]
}

/// 덜 찍힌 곳 미니맵 (방 촬영 · RoomPlan): 벽을 초록(사진 3장 이상) · 노랑 · 주황(덜 찍힘)으로, 파란 점 = 내 위치(위쪽이 바라보는 방향),
/// 주황 동그라미 = 지금 안내하는 가장 덜 찍힌 곳. 바라보는 방향이 위로 오게 돌려 '오른쪽 벽' 안내와 화면 방향이 같다 (magicplan 의 초록/주황 벽 참고)
private struct CoverageMiniMap: View {
    let map: CoverageMap
    let share: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.xs) {
            HStack {
                Text("촬영 지도").font(.caption2.weight(.bold))
                Spacer(minLength: DB.Space.xs)
                if let share {
                    Text("\(Int((share * 100).rounded()))%").font(.caption2.weight(.bold).monospacedDigit())
                }
            }
            Canvas { context, size in draw(&context, size: size) }
                .frame(width: 124, height: 124)
        }
        .padding(DB.Space.s)
        .frame(width: 140)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private var spokenLabel: String {
        var text = "촬영 지도"
        if let share { text += ", 벽과 바닥 \(Int((share * 100).rounded()))퍼센트 찍힘" }
        if map.gap != nil { text += ", 주황색 동그라미 쪽이 덜 찍힌 곳" }
        return text
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let project = map.projector(size: size, padding: 10)
        if map.floor.count >= 3 {
            var floor = Path()
            floor.addLines(map.floor.map(project))
            floor.closeSubpath()
            context.fill(floor, with: .color(DB.nightFill))
        }
        for point in map.floorGaps {
            let c = project(point)
            context.fill(Path(ellipseIn: CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)), with: .color(.orange))
        }
        for piece in map.pieces {
            var line = Path()
            line.move(to: project(piece.a))
            line.addLine(to: project(piece.b))
            let color: Color = piece.covered >= 0.8 ? .green : (piece.covered >= 0.4 ? .yellow : .orange)
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        let me = project(map.camera)
        if let gap = map.gap {
            let g = project(gap)
            var path = Path()
            path.move(to: me)
            path.addLine(to: g)
            context.stroke(path, with: .color(DB.nightSub), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            context.stroke(Path(ellipseIn: CGRect(x: g.x - 8, y: g.y - 8, width: 16, height: 16)), with: .color(.orange), lineWidth: 2.5)
        }
        var cone = Path()                                                   // 바라보는 방향 (지도에서는 늘 위쪽)
        cone.addLines([me, CGPoint(x: me.x - 11, y: me.y - 22), CGPoint(x: me.x + 11, y: me.y - 22)])
        cone.closeSubpath()
        context.fill(cone, with: .color(DB.here.opacity(0.35)))
        let dot = Path(ellipseIn: CGRect(x: me.x - 5, y: me.y - 5, width: 10, height: 10))
        context.fill(dot, with: .color(DB.here))
        context.stroke(dot, with: .color(.white), lineWidth: 2)
    }
}

// MARK: - 저장된 촬영본 올리기 (개발용)

/// 기기에 남은 촬영본(오프라인 촬영 · 업로드 실패)을 매물에 올린다. 같은 방을 다시 찍지 않고 예전 촬영본으로
/// 실서버 처리(업로드 → AI → 3D 공간)를 시험할 때 쓴다 (11.19, 촬영본 ca022c68). 올린 뒤에도 기기의 촬영본은 지우지 않는다
@MainActor
final class SavedCaptureUploader: ObservableObject {
    enum Phase: Equatable { case idle, zipping, uploading(Double), processing(String), done, failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var jobId: String?
    private var work: Task<Void, Never>?

    var isBusy: Bool {
        switch phase {
        case .zipping, .uploading: return true
        default: return false
        }
    }

    func upload(_ capture: SavedCapture, to listingId: String) {
        work?.cancel()
        jobId = nil
        work = Task { [weak self] in
            guard let self else { return }
            do {
                var zip = capture.zipURL
                if !FileManager.default.fileExists(atPath: zip.path) {
                    self.phase = .zipping
                    zip = try await CapturePackager.zip(capture.captureDir)
                }
                self.phase = .uploading(0)
                let acc = try await ListingAPI.uploadCapture(listingId, zip: zip) { [weak self] p in
                    Task { @MainActor in self?.phase = .uploading(p) }
                }
                self.jobId = acc.jobId
                self.phase = .processing("업로드 완료, AI 처리 대기 중")
                let job = try await JobAPI.wait(acc.jobId) { [weak self] j in
                    self?.phase = .processing("AI 처리 중" + (j.percent.map { " \($0)%" } ?? ""))
                }
                self.phase = job.isDone ? .done : .failed(job.failureMessage ?? "AI 처리에 실패했습니다")
            } catch {
                if error.isCancellation { return }
                self.phase = .failed(error.userMessage)
            }
        }
    }

    func cancel() { work?.cancel() }

    func reset() {
        work?.cancel()
        phase = .idle
        jobId = nil
    }
}

struct SavedCaptureUploadView: View {
    let listingId: String
    @StateObject private var uploader = SavedCaptureUploader()
    @State private var captures: [SavedCapture] = []
    @State private var confirm: SavedCapture?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if uploader.phase == .idle {
                    Section {
                        if captures.isEmpty {
                            Text("이 기기에 남은 촬영본이 없습니다. 오프라인 촬영본과 업로드에 실패한 촬영본만 남습니다.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(captures) { c in
                            Button { confirm = c } label: { row(c) }
                                .disabled(c.isFurniture)
                        }
                    } footer: {
                        Text("고른 촬영본으로 이 매물의 3D 공간을 서버에서 다시 만듭니다. 공간이 바뀌면 입주 예상과 가구 구분은 새로 해야 합니다. 기기의 촬영본은 지우지 않습니다.")
                    }
                } else {
                    Section { status }
                }
            }
            .navigationTitle("저장된 촬영본 올리기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
            .confirmationDialog("이 촬영본을 올릴까요?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                titleVisibility: .visible, presenting: confirm) { c in
                Button("\(String(c.id.prefix(8))) 올리기") { uploader.upload(c, to: listingId) }
                Button("취소", role: .cancel) {}
            } message: { _ in
                Text("이 매물의 3D 공간이 이 촬영본으로 바뀝니다.")
            }
        }
        .interactiveDismissDisabled(uploader.isBusy)
        .onAppear { captures = SavedCapture.list() }
    }

    private func row(_ c: SavedCapture) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.xxs) {
            HStack(spacing: DB.Space.s) {
                Text(String(c.id.prefix(8))).font(.subheadline.monospaced().weight(.semibold))
                Text(c.isFurniture ? "가구" : "방")
                    .font(.caption)
                    .foregroundStyle(DB.sub)
                Spacer(minLength: 0)
                if let d = c.createdAt {
                    Text(d.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text([c.frameCount.map { "\($0)장" }, c.zipMB.map { String(format: "%.0f MB", $0) } ?? "zip 은 올릴 때 만듦",
                  c.isFurniture ? "가구 촬영본은 매물에 올릴 수 없음" : nil].compactMap { $0 }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: DB.Space.s) {
            switch uploader.phase {
            case .idle:
                EmptyView()
            case .zipping:
                HStack { ProgressView(); Text("zip 만드는 중") }
            case .uploading(let p):
                ProgressView(value: p) { Text("업로드 중 \(Int(p * 100))%") }
            case .processing(let msg):
                HStack { ProgressView(); Text(msg) }
                Text("3D 생성에는 몇 분 이상 걸릴 수 있습니다. 닫아도 서버에서 계속 처리됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            case .done:
                Label("3D 공간이 준비되었습니다", systemImage: "checkmark.circle.fill").foregroundStyle(DB.success)
            case .failed(let msg):
                Label(msg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(DB.warning)
                Button("다시 고르기") { uploader.reset() }
            }
            if let id = uploader.jobId {
                HStack(spacing: DB.Space.s) {
                    Text("작업 번호 \(id)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = id
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel("작업 번호 복사")
                }
            }
        }
    }
}
