import AVFoundation
import SwiftUI

/// 전체 화면 촬영 UI. 방(중개사) / 가구(임차인) / 오프라인(zip 만들기) / 매물 등록용(촬영본만 돌려줌) 공용.
struct CaptureFlowView: View {
    @StateObject private var model: CaptureFlowModel
    private let onFinish: () -> Void
    private let onCaptured: ((CapturedSpace) -> Void)?
    @State private var confirmCancelJob = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(target: CaptureFlowModel.Target, onFinish: @escaping () -> Void = {},
         onCaptured: ((CapturedSpace) -> Void)? = nil) {
        _model = StateObject(wrappedValue: CaptureFlowModel(target: target))
        self.onFinish = onFinish
        self.onCaptured = onCaptured
    }

    var body: some View {
        ZStack {
            camera.ignoresSafeArea()

            if case .wideShot(let step) = model.phase {               // 촬영을 마친 뒤 0.5× 광각 사진 (RoomPlan 화면 위에 덮음)
                WideShotScreen(step: step, session: model.wideCamera.session, busy: model.wideBusy,
                               onShoot: { model.shootWide() }, onSkip: { model.skipWide() },
                               onSkipAll: { model.skipAllWide() })
            }

            VStack(spacing: DB.Space.m) {
                topBar
                if model.phase == .recording, !model.stats.furniture.isEmpty {
                    FurnitureChecklist(chips: model.stats.furniture)
                }
                if model.phase == .recording, let map = model.stats.coverageMap {      // 덜 찍힌 곳 미니맵 (오른쪽 위)
                    HStack {
                        Spacer()
                        CoverageMiniMap(map: map, share: model.stats.surfaceCoverage)
                    }
                }
                Spacer()
                if model.phase == .ready || model.phase == .recording { controls }
            }
            .padding()
            .alert(model.stopWarning?.title ?? "",
                   isPresented: Binding(get: { model.stopWarning != nil }, set: { if !$0 { model.stopWarning = nil } })) {
                Button("더 찍기", role: .cancel) {}
                if model.stopWarning?.offersWide == true {
                    Button("끝내고 0.5× 광각으로 찍기") { model.stop(force: true, wide: true) }
                }
                Button("그대로 끝내기") { model.stop(force: true) }
            } message: {
                Text(model.stopWarning?.message ?? "")
            }

            if let card = statusCard { card }
        }
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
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

    @ViewBuilder private var camera: some View {
        if model.useRoomPlan {
            RoomPlanCaptureView(session: model.session, controller: model.roomPlan)
        } else {
            ARCameraView(session: model.session)
        }
    }

    private var title: String {
        if case .wideShot = model.phase { return "0.5× 광각 사진" }
        switch model.target {
        case .listing: return model.useRoomPlan ? "방 촬영 (RoomPlan)" : "방 촬영"
        case .furniture: return "가구 촬영"
        case .localOnly(let k): return k == .room ? "오프라인 방 촬영" : "오프라인 가구 촬영"
        case .deferred(let k): return k == .room ? (model.useRoomPlan ? "공간 촬영 (RoomPlan)" : "공간 촬영") : "가구 촬영"
        }
    }

    private var topBar: some View {
        HStack {
            Button { close() } label: {
                Image(systemName: "xmark").font(.headline).padding(DB.Space.m).background(.ultraThinMaterial, in: Circle())
            }
            Spacer()
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, DB.Space.m).padding(.vertical, DB.Space.s).background(.ultraThinMaterial, in: Capsule())
            Spacer()
            if model.phase == .recording, model.stats.torchAvailable {     // 손전등 (어두우면 앱이 켬 · 눌러서 켜고 끔)
                Button { model.toggleTorch() } label: {
                    Image(systemName: model.stats.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.headline)
                        .foregroundStyle(model.stats.torchOn ? DB.warning : Color.primary)
                        .frame(width: DB.minTap, height: DB.minTap)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(model.stats.torchOn ? "손전등 끄기" : "손전등 켜기")
            } else {
                Color.clear.frame(width: DB.minTap, height: DB.minTap)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: DB.Space.m) {
            if model.phase == .recording, let alert = model.stats.alert {
                CaptureAlertBanner(alert: alert)
                    .id(alert)                                            // 종류가 바뀌면 다시 나타나는 애니메이션
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if model.phase == .recording, let tip = model.stats.furnitureTip {
                FurnitureTipBanner(tip: tip)                              // 경고가 없을 때만: 아직 전체 사진이 없는 가구
                    .id(tip.objectId)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            if model.phase == .ready { PreScanChecklist(kind: model.kind) }   // 촬영 전 확인 (시작 전 화면만)
            if model.phase == .recording, let gap = model.stats.coverageGap {
                CoverageGapBanner(info: gap)                                 // 덜 찍힌 곳: 화살표 + 한 줄 (미니맵의 주황색 동그라미 쪽)
            } else if let text = model.phase == .ready ? readyHint : model.stats.hint {
                Text(text)
                    .font(.callout).multilineTextAlignment(.center)
                    .padding(DB.Space.m).frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
            }

            if model.phase == .recording {
                HStack(spacing: DB.Space.l) {
                    Label(Self.keptText(model.stats.kept, kind: model.kind), systemImage: "photo.stack")
                    Label(String(format: "%.1f m", model.stats.spanM), systemImage: "figure.walk")
                        .accessibilityLabel("이동 범위 \(String(format: "%.1f", model.stats.spanM)) 미터")
                    if let floor = model.stats.floorCoverage {
                        Label("바닥 \(Int((floor * 100).rounded()))%", systemImage: "square.bottomhalf.filled")
                            .foregroundStyle(floor < CaptureCoach.Config().floorAlertBelow ? DB.warning : Color.primary)
                            .accessibilityLabel("걸어온 길 중 바닥을 찍은 곳 \(Int((floor * 100).rounded()))퍼센트")
                    } else {
                        Label(model.stats.hasDepth ? "깊이 있음" : "깊이 없음", systemImage: "sensor.tag.radiowaves.forward")
                    }
                    if let ceiling = model.stats.ceilingCoverage {            // 첫 바퀴를 마친 뒤부터 (LiDAR 기기만)
                        Label("천장 \(Int((ceiling * 100).rounded()))%", systemImage: "square.tophalf.filled")
                            .foregroundStyle(model.stats.ceilingLow ? DB.warning : Color.primary)
                            .accessibilityLabel("걸어온 길 위의 천장을 찍은 곳 \(Int((ceiling * 100).rounded()))퍼센트")
                    }
                    if let surface = model.stats.surfaceCoverage {                // 벽 · 바닥 중 사진 3장 이상에 나온 곳 (RoomPlan)
                        Label("전체 \(Int((surface * 100).rounded()))%", systemImage: "square.grid.3x3")
                            .foregroundStyle(model.stats.surfaceLow ? DB.warning : Color.primary)
                            .accessibilityLabel("벽과 바닥 중 사진 세 장 이상에 나온 곳 \(Int((surface * 100).rounded()))퍼센트")
                    }
                    Circle().fill(trackingColor).frame(width: 10, height: 10)
                }
                .font(.caption.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75)                         // 항목이 늘어도 좁은 화면에서 줄바꿈 없이 줄어들게
                .padding(.horizontal, DB.Space.m).padding(.vertical, DB.Space.s)
                .background(.ultraThinMaterial, in: Capsule())
            }

            ZStack {
                Circle().stroke(DB.nightFill, lineWidth: 6)
                Circle().trim(from: 0, to: model.stats.coverage)
                    .stroke(.green, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Button {
                    model.phase == .ready ? model.start() : model.stop()
                } label: {
                    Group {
                        if model.phase == .ready { Circle().fill(.red) }
                        else { RoundedRectangle(cornerRadius: DB.Radius.s).fill(.red).padding(DB.Space.l) }
                    }
                    .frame(width: 62, height: 62)
                }
                .accessibilityLabel(model.phase == .ready ? "촬영 시작" : "촬영 종료")
            }
            .frame(width: 84, height: 84)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.stats.alert)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.stats.furnitureTip)
    }

    /// 촬영 중 사진 수. 가구는 서버 한도(300장)를 넘으면 '312장 중 300장'. 끝낼 때 고르게 솎아 300장만 보낸다
    nonisolated static func keptText(_ kept: Int, kind: CaptureKind) -> String {
        let cap = AppConfig.shared.furnitureMaxFrames
        return kind == .furniture && kept > cap ? "\(kept)장 중 \(cap)장" : "\(kept)장"
    }

    /// 시작 전 화면의 한 줄. 위 '촬영 전 확인' 과 같은 말은 적지 않는다 (가구 촬영은 그래서 없다, 11.22)
    private var readyHint: String? {
        switch model.kind {
        case .room:
            return model.useRoomPlan
                ? "가구는 하나씩 전체가 한 화면에 들어오게도 찍어 주세요 (다 찍은 가구는 위 목록에 체크 표시가 생겨요)"
                : "창문, 문, 구석이 모두 보이게 찍어 주세요"
        case .furniture:
            return nil
        }
    }

    private var trackingColor: Color {
        switch model.stats.tracking {
        case .normal: return DB.success
        case .limited: return DB.warning
        case .none: return DB.danger
        }
    }

    private var statusCard: AnyView? {
        let content: AnyView
        switch model.phase {
        case .ready, .recording, .wideShot:
            return nil
        case .finishing(let msg):
            content = AnyView(VStack(spacing: DB.Space.m) { ProgressView(); Text(msg) })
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

/// 촬영 중 경고 띠. 빨강 = 지금 찍히는 사진이 망가지는 중(흔들림 · 추적 끊김), 주황 = 결과가 나빠지는 촬영 습관
private struct CaptureAlertBanner: View {
    let alert: CaptureAlert

    var body: some View {
        HStack(spacing: DB.Space.m) {
            Image(systemName: alert.icon)
                .font(.title2.weight(.semibold))
                .frame(width: 32)
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(alert.title).font(.headline)
                Text(alert.detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(DB.Space.l)
        .frame(maxWidth: .infinity)
        .background(alert.isSevere ? DB.dangerFill : DB.warningFill, in: RoundedRectangle(cornerRadius: DB.Radius.l))
        .dbShadow(.card)
        .accessibilityElement(children: .combine)
    }
}

/// 화면 위 가구 목록: RoomPlan 이 찾은 가구마다 전체 사진 여부. 초록 ✓ = 전체 사진 있음 (뒤의 숫자 = 서로 다른 방향 수), 민트 ✓ = 같은 모양 가구의 사진으로 대신, 회색 = 아직
private struct FurnitureChecklist: View {
    let chips: [FurnitureChip]

    var body: some View {
        let done = chips.filter { $0.state != .pending }.count
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DB.Space.xs) {
                Text("가구 \(done)/\(chips.count)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, DB.Space.m).padding(.vertical, DB.Space.s)
                    .background(done == chips.count ? DB.accent : DB.scrim, in: Capsule())
                    .accessibilityLabel("가구 \(chips.count)개 중 \(done)개 전체 사진 있음")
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

/// 첫 바퀴 뒤 '아직 전체 사진이 없는 가구' 안내 띠 (초록). 촬영 경고 띠가 떠 있으면 경고가 먼저다
private struct FurnitureTipBanner: View {
    let tip: FurnitureTip

    var body: some View {
        HStack(spacing: DB.Space.m) {
            Image(systemName: tip.icon)
                .font(.title2.weight(.semibold))
                .frame(width: 32)
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(tip.title).font(.headline)
                Text(tip.detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(DB.Space.l)
        .frame(maxWidth: .infinity)
        .background(DB.accent, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .dbShadow(.card)
        .accessibilityElement(children: .combine)
    }
}

/// 촬영을 마친 뒤 0.5× 광각 사진 화면: 가구 하나씩 전체가 들어오게 찍는다 (ARSession 은 멈춘 상태라 포즈 · 깊이는 없음)
private struct WideShotScreen: View {
    let step: CaptureFlowModel.WideStep
    let session: AVCaptureSession
    let busy: Bool
    let onShoot: () -> Void
    let onSkip: () -> Void
    let onSkipAll: () -> Void

    private var guide: String {
        "벽 쪽으로 최대한 물러나 \(Josa.eulReul(step.label)) 화면 가운데에 두고, 전체가 다 들어오게 찍어 주세요"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            UltraWidePreview(session: session).ignoresSafeArea()
            VStack(spacing: DB.Space.m) {
                VStack(spacing: DB.Space.xs) {
                    Text("0.5× 광각 \(step.index + 1)/\(step.total)").font(.caption.weight(.bold).monospacedDigit())
                    Text(step.alsoCount > 0 ? "\(step.label) (같은 모양 \(step.alsoCount)개도 이 사진으로)" : step.label)
                        .font(.headline)
                    Text(guide).font(.subheadline).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white)
                .padding(DB.Space.l)
                .frame(maxWidth: .infinity)
                .background(DB.accent, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                .padding(.top, DB.minTap + DB.Space.m)                    // 위쪽 닫기 버튼과 제목 아래
                Spacer()
                HStack {
                    Button("모두 건너뛰기", action: onSkipAll)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 96)
                    Spacer()
                    Button(action: onShoot) {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 5).frame(width: 78, height: 78)
                            Circle().fill(busy ? DB.faint : Color.white).frame(width: 64, height: 64)
                        }
                    }
                    .disabled(busy)
                    .accessibilityLabel("광각 사진 찍기")
                    Spacer()
                    Button("건너뛰기", action: onSkip)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 96)
                }
                .foregroundStyle(.white)
                .padding(.bottom, DB.Space.xxl)
            }
            .padding(.horizontal)
        }
    }
}

/// 촬영 전 확인 (시작 전 화면에만). 찍는 사람에게는 두세 가지만 부탁하고 나머지(초점 · 저장 · 흔들림 · 덜 찍힌 곳)는 앱 · 서버가 맡는다 (AI 팀과 합의)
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

/// 덜 찍힌 곳 안내: 가야 할 쪽을 가리키는 화살표 + 한 줄 (미니맵의 주황색 동그라미 쪽, Object Capture 의 화살표 참고)
private struct CoverageGapBanner: View {
    let info: CoverageGapInfo

    var body: some View {
        HStack(spacing: DB.Space.m) {
            Image(systemName: info.near ? "arrow.down.to.line" : "arrow.up")   // 발밑이면 '아래로 기울이기'
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(info.near ? 0 : info.bearingDeg))
                .frame(width: 44, height: 44)
                .background(DB.warningFill, in: Circle())
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(info.title).font(.headline)
                Text(info.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(DB.Space.m)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .accessibilityElement(children: .combine)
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
