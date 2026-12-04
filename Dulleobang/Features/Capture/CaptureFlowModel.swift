import ARKit
import Combine
import Foundation
import UIKit

/// 촬영을 마치고 아직 업로드하지 않은 결과 (매물 등록 화면에서 매물을 만든 뒤 올린다)
struct CapturedSpace: Equatable {
    let captureDir: URL            // …/captures/<id>/capture
    let zipURL: URL                // …/captures/<id>/capture.zip
    let frameCount: Int
    let hasDepth: Bool
    let hasRoomPlan: Bool
    let sizeMB: Double
    var coverPhotos: [URL] = []    // 촬영 사진에서 고른 방 사진 (매물 등록에서 사진을 고르지 않았으면 매물 사진으로)
}

/// 촬영 → (RoomPlan 후처리) → 파일 정리 → zip → 업로드 → AI 작업 대기 흐름.
@MainActor
final class CaptureFlowModel: ObservableObject {
    enum Target: Equatable {
        case listing(String)            // 중개사: 매물 방 촬영 → POST /listings/{id}/captures
        case furniture(String)          // 임차인: 보유 가구 촬영 → POST /furniture/{id}/captures
        case localOnly(CaptureKind)     // 백엔드 없이 zip 만 만들기 (AirDrop 으로 AI 팀원에게 전달)
        case deferred(CaptureKind)      // zip 까지만 만들고 돌려준다 (매물 등록 화면이 매물 생성 후 업로드)
    }

    enum Phase: Equatable {
        case ready
        case recording
        case finishing(String)
        case uploading(Double)
        case processing(String)         // 업로드 완료, AI 처리 중 (닫아도 서버에서 계속됨)
        case captured(CapturedSpace)    // .deferred: 촬영본 준비됨
        case done
        case share(URL)
        case failed(String)
        case wideShot(WideStep)         // 촬영을 마친 뒤 0.5× 광각으로 가구 사진 (ARSession 은 멈춘 상태)
        case review(wide: Bool)         // 완료를 누른 뒤 3D 미리보기에서 '더 찍기' 또는 '올리기' (wide = 올릴 때 0.5× 광각 단계를 거침)
    }

    @Published var phase: Phase = .ready
    /// 업로드 뒤 서버가 준 AI 작업 번호 (백엔드에 처리 상태를 물을 때 쓴다)
    @Published private(set) var jobId: String?
    /// 업로드한 작업이 아직 대기열에 있음 (AI 가 손대기 전) → 취소 버튼
    @Published private(set) var jobQueued = false
    @Published var stats = CaptureStats()
    @Published var notice: String?
    /// 정지를 눌렀는데 제자리에서만 찍었거나 바닥 · 천장이 덜 찍혔을 때 확인 (더 찍기 / 그대로 끝내기)
    struct StopWarning: Equatable {
        let title: String
        let message: String
        var offersWide = false          // "끝내고 0.5× 광각으로 찍기" 버튼을 함께 보여 줌
    }
    @Published var stopWarning: StopWarning?
    /// 0.5× 광각 사진 단계의 한 장 (화면 표시용)
    struct WideStep: Equatable {
        let index: Int
        let total: Int
        let label: String               // "소파"
        let alsoCount: Int              // 같은 모양이라 이 사진을 함께 쓰는 가구 수
        let problem: String             // notWhole
    }
    @Published private(set) var wideBusy = false
    /// 일시정지 (촬영 화면 가운데 버튼). 사진 저장만 멈추고 ARSession, RoomPlan 은 그대로 돌아 이어 찍어도 좌표계가 같다
    @Published private(set) var paused = false
    /// RoomPlan 이 지금까지 찾은 벽으로 잰 넓이 (㎡, 촬영 화면 왼쪽 위 '약 12㎡'). 벽이 셋 미만이면 nil
    @Published private(set) var areaM2: Double?
    /// 카메라 화면 가운데 위에 잠깐 띄우는 알림 (새 경고, 가구 전체 사진, 아직 끝낼 수 없을 때). 화면이 seconds 뒤에 지운다
    struct Flash: Equatable, Identifiable {
        let id = UUID()
        let icon: String
        let text: String
        var detail: String?
        var seconds: Double = 3
    }
    @Published var flash: Flash?
    /// 끝내기 전 3D 미리보기에 그릴 것 (phase == .review 동안, 만드는 중이면 nil)
    @Published private(set) var preview: ScanPreviewContent?
    /// 시작 전 카메라 화면이 들어왔는지 (위치 추적이 시작됨). 들어오기 전에는 시작 버튼을 막는다. 12.04 녹화: 화면을 열었는데 카메라가
    /// 8초 동안 까맣고, 그때 시작을 누르자 앱이 멈췄다가 앱을 나갔다 오니 풀렸다
    @Published private(set) var cameraReady = false
    /// 카메라가 오래 안 들어옴 (세션을 한 번 다시 돌려도). 화면을 닫았다 다시 열라고 안내한다
    @Published private(set) var cameraStuck = false

    let target: Target
    let session = ARSession()
    let roomPlan = RoomPlanController()
    let wideCamera = UltraWideCamera()
    let useRoomPlan: Bool

    private var recorder: CaptureRecorder?
    private var work: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var cameraWatch: Task<Void, Never>?
    private var zipDir: URL?
    private let haptics = UINotificationFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .medium)     // 일시정지, 이어 찍기
    private var lastBuzz: [CaptureAlert: Date] = [:]
    private var wideTargets: [WideShotTarget] = []
    private var wideShots: [WideShotsFile.Shot] = []
    private var wideIndex = 0
    private var wideDir: URL?
    private var wideContinuation: CheckedContinuation<Void, Never>?
    private var wideOffered = false                          // 끝낼 때 0.5× 광각 촬영을 이미 제안했는지 (한 번만)
    private var warnedMissing: Set<String> = []              // 끝낼 때 "전체 사진이 없는 가구" 로 이미 물어본 가구 (같은 가구를 또 묻지 않는다)
    private var warnedCeiling = false                        // 끝낼 때 "천장이 덜 찍혔어요" 를 이미 물어봤는지 (한 번만)
    private var warnedCoverage = false                       // 끝낼 때 "덜 찍힌 곳이 있어요" 를 이미 물어봤는지 (한 번만)
    private var lastTip: [String: Date] = [:]                // RoomPlan 안내를 마지막으로 띄운 때 (같은 안내는 tipRepeatS 에 한 번)

    var kind: CaptureKind {
        switch target {
        case .listing: return .room
        case .furniture: return .furniture
        case .localOnly(let k), .deferred(let k): return k
        }
    }

    /// 같은 경고가 이어질 때 가운데 위 알림을 다시 띄우는 간격 (초)
    static let alertRepeatS = 8.0
    /// RoomPlan 의 같은 안내('천천히 움직여 주세요' 등)를 다시 띄우는 가장 짧은 간격 (초)
    static let tipRepeatS = 6.0
    /// 시작 전 카메라가 이만큼 (초) 안 들어오면 세션을 한 번 다시 돌리고, cameraStuckS 가 지나면 다시 열라고 안내한다
    static let cameraRestartS = 3.0
    static let cameraStuckS = 7.0

    /// 카메라 화면의 파란 덮개(아직 안 찍힌 곳)와 흰 그물, 흰 선을 보이는지. RoomPlan 방 촬영 중과 끝내는 동안
    var showsScanCover: Bool {
        guard useRoomPlan else { return false }
        switch phase {
        case .recording, .review, .finishing: return true
        default: return false
        }
    }

    /// 완료를 누른 뒤 3D 미리보기를 보는 중 ('더 찍기' 또는 '올리기' 를 고를 때까지)
    var isReviewing: Bool {
        if case .review = phase { return true }
        return false
    }

    var minFrames: Int { kind == .room ? 80 : 30 }      // 초당 약 5장 저장 기준 (방 약 16초 · 가구 약 6초)
    /// 오른쪽 아래 완료 버튼이 켜지는지 (사진이 끝낼 만큼 모임). 바닥, 천장, 가구 같은 나머지 점검은 누른 뒤에 묻는다
    var canFinish: Bool { phase == .recording && stats.kept >= minFrames }

    init(target: Target) {
        self.target = target
        let k: CaptureKind
        switch target {
        case .listing: k = .room
        case .furniture: k = .furniture
        case .localOnly(let kk), .deferred(let kk): k = kk
        }
        useRoomPlan = k == .room && RoomPlanController.isSupported && AppConfig.shared.useRoomPlan
        if useRoomPlan { roomPlan.attach(session) }              // 카메라 화면과 같은 세션 위의 RoomPlan
    }

    func appear() {
        // 시작 전에도 카메라가 보이게 세션을 바로 실행한다 (Polycam 처럼). RoomPlan 은 시작 버튼을 누를 때 같은 세션에
        // 자기 설정으로 다시 실행한다 (여러 방 촬영에서 이미 도는 세션 위에 다음 방을 시작하는 것과 같은 방식).
        // 그 뒤 LiDAR 그물을 더해 다시 돌리므로 (RoomPlanController.addMeshAndDepth) 파란 덮개는 촬영을 시작할 때 화면 전체에서 시작한다
        ARCameraView.run(session)
        watchCamera()
        UIApplication.shared.isIdleTimerDisabled = true            // 촬영 중에는 화면을 만지지 않으므로 화면이 어두워지거나 잠기지 않게
    }

    func disappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        work?.cancel()
        previewTask?.cancel()
        cameraWatch?.cancel()
        endWideShots()
        wideCamera.stop()
        if phase == .recording || isReviewing { recorder?.discard() }
        recorder?.stopSampling()
        if useRoomPlan { roomPlan.cancel() }
        session.pause()
    }

    /// 시작 전: 카메라 화면이 들어올 때까지 지켜본다. 위치 추적이 notAvailable 을 벗어나면 준비됨. 오래 안 들어오면 세션을 한 번 다시
    /// 돌려 본다 (앱을 나갔다 오면 풀리던 것과 같은 효과)
    private func watchCamera() {
        cameraWatch?.cancel()
        cameraReady = false
        cameraStuck = false
        cameraWatch = Task { [weak self] in
            let started = Date()
            var restarted = false
            while !Task.isCancelled {
                guard let self else { return }
                if let frame = self.session.currentFrame, Self.cameraIsUp(frame.camera.trackingState) {
                    self.cameraReady = true
                    self.cameraStuck = false
                    return
                }
                let waited = Date().timeIntervalSince(started)
                if waited > Self.cameraRestartS, !restarted {
                    restarted = true
                    self.session.pause()
                    ARCameraView.run(self.session)
                }
                self.cameraStuck = waited > Self.cameraStuckS
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    nonisolated static func cameraIsUp(_ state: ARCamera.TrackingState) -> Bool {
        if case .notAvailable = state { return false }
        return true
    }

    func start() {
        guard cameraReady else { return }
        cameraWatch?.cancel()
        do {
            let r = try CaptureRecorder(session: session, kind: kind)
            r.onStats = { [weak self] s in self?.apply(s) }
            recorder = r
            lastBuzz = [:]
            wideOffered = false
            warnedMissing = []
            warnedCeiling = false
            warnedCoverage = false
            lastTip = [:]
            paused = false
            areaM2 = nil
            flash = nil
            stats.hint = ""                                     // 첫 통계가 오기 전에 기본 문구('시작 버튼을 눌러')가 잠깐 보이지 않게
            haptics.prepare()
            if useRoomPlan {
                // 스캔 중 RoomPlan 가구 상자 → 가구 전체 사진 점검
                roomPlan.onFurniture = { [weak self] boxes in self?.recorder?.updateFurniture(boxes) }
                roomPlan.onWalls = { [weak self] walls in self?.recorder?.updateSurfaces(walls) }   // 벽 · 바닥 커버리지
                roomPlan.onArea = { [weak self] area in if let area { self?.areaM2 = area } }   // 왼쪽 위 '약 12㎡'
                roomPlan.onTip = { [weak self] tip in self?.showRoomPlanTip(tip) }                 // 벽에 가까이, 천천히 등
                roomPlan.start()
                // 파란 덮개가 처음 뜰 때 한 번 (덮개가 무엇인지)
                flash = Flash(icon: "square.grid.3x3.fill", text: "파란 곳을 비춰 주세요",
                              detail: "비춘 곳은 파란색이 걷히고 흰 그물이 보여요", seconds: 4)
            }
            r.start()
            phase = .recording
        } catch {
            phase = .failed("촬영 폴더를 만들 수 없습니다. \(error.localizedDescription)")
        }
    }

    /// 카메라 화면 오른쪽 가운데 손전등 버튼
    func toggleTorch() { recorder?.toggleTorch() }

    /// 가운데 버튼: 촬영 중이면 잠시 멈추고, 멈춘 동안이면 이어서 찍는다
    func togglePause() { paused ? resume() : pause() }

    func pause() {
        guard phase == .recording, !paused, let recorder else { return }
        recorder.pause()
        paused = true
        stats.alert = nil                                    // 멈춘 동안에는 경고와 덜 찍힌 곳 안내를 띄우지 않는다
        stats.coverageGap = nil
        flash = nil
        impact.impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "촬영을 잠시 멈췄어요")
    }

    func resume() {
        guard phase == .recording, paused, let recorder else { return }
        recorder.resume()
        paused = false
        impact.impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "이어서 찍어요")
    }

    /// 오른쪽 위 경고 아이콘을 누르면 고치는 방법을 다시 띄운다
    func explain(_ alert: CaptureAlert) {
        flash = Flash(icon: alert.icon, text: alert.title, detail: alert.detail, seconds: 5)
    }

    /// RoomPlan 의 촬영 안내 (벽에 가까이, 천천히 등)를 가운데 위 짧은 알림으로 띄운다. 우리 경고나 다른 알림이 떠 있거나 멈춘 동안에는
    /// 띄우지 않고, 같은 안내는 tipRepeatS 초에 한 번만 띄운다 (RoomCaptureView 를 쓰지 않으므로 이 알림이 RoomPlan 안내를 대신한다)
    private func showRoomPlanTip(_ tip: RoomPlanController.Tip) {
        guard phase == .recording, !paused, flash == nil, stats.alert == nil else { return }
        let now = Date()
        guard now.timeIntervalSince(lastTip[tip.text] ?? .distantPast) > Self.tipRepeatS else { return }
        lastTip[tip.text] = now
        flash = Flash(icon: tip.icon, text: tip.text, seconds: 3)
        UIAccessibility.post(notification: .announcement, argument: tip.text)
    }

    /// 가구 촬영을 목표(한 바퀴 + 위에서 내려다보기) 전에 끝낼 때 묻는 말 (그대로 끝내기 가능)
    nonisolated static func orbitWarning(arcDeg: Int, topShots: Int, config: ObjectOrbitTracker.Config) -> StopWarning {
        var lines = ["옆에서 가구 둘레를 \(arcDeg)° 돌았고, 위에서 내려다본 사진이 \(topShots)장이에요."]
        if Double(arcDeg) < config.enoughArcDeg {
            lines.append("폰을 낮춰(의자는 좌석 높이쯤) 옆으로 한 바퀴를 다 돌면 3D 모양이 더 정확해져요. 위에서 내려다본 사진만으로는 모양이 틀어져요. "
                         + "벽에 붙어 더 못 돈다면 그대로 끝내도 돼요 (벽 쪽 깊이는 정확하지 않을 수 있어요).")
        }
        if topShots < config.topShotsWanted {
            lines.append("폰을 높이 들어 위에서도 \(config.topShotsWanted)장쯤 내려다보면 더 좋아요.")
        }
        return StopWarning(title: "조금 더 찍으면 좋아요", message: lines.joined(separator: "\n"))
    }

    /// force = 제자리 경고를 보고도 "그대로 끝내기" 를 고름
    /// wide = 끝낸 뒤 0.5× 광각 사진 단계로 (가구 경고에서 "끝내고 0.5× 광각으로 찍기")
    func stop(force: Bool = false, wide: Bool = false) {
        guard let recorder, phase == .recording else { return }
        guard recorder.frameCount >= minFrames else {
            flash = Flash(icon: "photo.stack", text: "조금 더 찍어 주세요",
                          detail: "사진이 \(minFrames)장 모이면 끝낼 수 있어요. 지금 \(recorder.frameCount)장이에요")
            return
        }
        if !force, kind == .furniture, !recorder.orbitDone {
            stopWarning = Self.orbitWarning(arcDeg: recorder.orbitArcDeg, topShots: recorder.orbitTopShots, config: recorder.orbitConfig)
            return
        }
        if !force, kind == .room {
            if recorder.spanM < recorder.stillSpanM {
                stopWarning = StopWarning(
                    title: "제자리에서만 찍었어요",
                    message: "카메라가 \(String(format: "%.1f", recorder.spanM)) m 범위 안에서만 움직였어요.\n"
                        + "제자리에서 찍으면 3D가 흐릿하게 나와요. 벽을 따라 걸으면서 조금 더 찍을까요?")
                return
            }
            if let floor = recorder.floorCoverage, floor < recorder.floorAlertBelow {
                stopWarning = StopWarning(
                    title: "바닥이 덜 찍혔어요",
                    message: "걸어온 길 중 바닥을 찍은 곳이 \(Int((floor * 100).rounded()))%뿐이에요. 바닥이 비면 3D 바닥에 구멍이 생겨요.\n"
                        + "폰을 아래로 30~45° 기울여 바닥이 화면 절반쯤 보이게 한 바퀴 더 찍을까요?")
                return
            }
            // 천장은 선택 사항이라 한 번만 묻는다. 안내를 오래 했는데도 안 늘어 포기했으면 묻지 않는다
            if !warnedCeiling, !recorder.ceilingGaveUp, let ceiling = recorder.ceilingCoverage,
               ceiling < recorder.ceilingAlertBelow {
                warnedCeiling = true
                stopWarning = StopWarning(
                    title: "천장이 덜 찍혔어요",
                    message: "걸어온 길 위의 천장을 찍은 곳이 \(Int((ceiling * 100).rounded()))%뿐이에요. 천장이 비면 3D 천장에 구멍이 생길 수 있어요.\n"
                        + "폰을 위로 30~45° 기울여 천장이 화면에 크게 보이게 한 바퀴 더 찍을까요? (벽 모서리나 조명이 같이 보이면 위치를 덜 놓쳐요)")
                return
            }
            // 벽 · 바닥 중 사진 3장 미만에 나온 곳이 많으면 한 번만 묻는다 (덜 찍힌 곳은 화면 아래 안내가 가리킨다)
            if !warnedCoverage, let share = recorder.surfaceCoverage, share < recorder.surfaceCoverageTarget {
                warnedCoverage = true
                stopWarning = StopWarning(
                    title: "덜 찍힌 곳이 있어요",
                    message: "벽과 바닥 중 사진 3장 이상에 나온 곳이 \(Int((share * 100).rounded()))%예요. 덜 찍힌 곳은 3D 가 흐리거나 비어요.\n"
                        + "화면 아래 안내를 따라 조금 더 찍을까요?")
                return
            }
            // 아직 전체 사진이 없고 안내도 포기하지 않은 가구가 있으면 한 번 묻는다. 안내를 오래 했는데도 안 되던 가구와
            // 이미 물어본 가구는 다시 묻지 않는다 (같은 가구를 계속 재촉하지 않는다)
            let missing = recorder.furnitureMissing
            let wideOK = recorder.furnitureNeedsWide
            if !missing.isEmpty, !Set(missing).isSubset(of: warnedMissing) {
                warnedMissing.formUnion(missing)
                if wideOK { wideOffered = true }
                let names = missing.prefix(4).joined(separator: ", ") + (missing.count > 4 ? " 외 \(missing.count - 4)개" : "")
                stopWarning = StopWarning(
                    title: "전체 사진이 없는 가구가 있어요",
                    message: "전체가 한 화면에 나온 사진이 아직 없는 가구가 있어요 (\(names)).\n"
                        + "가구를 따로 3D 로 만들려면 가구마다 전체가 한 화면에 나온 사진이 필요해요 (다른 가구에 가려지는 건 괜찮아요). "
                        + "화면 아래 안내를 따라 조금 더 찍을까요?"
                        + (wideOK ? "\n방이 좁아 물러설 수 없었다면, 끝낸 뒤 0.5× 광각으로 한 장씩 찍을 수 있어요." : ""),
                    offersWide: wideOK)
                return
            }
            // 방이 좁아 한 화면에 다 안 들어온 가구만 남았으면 0.5× 광각 촬영을 한 번만 제안한다
            if wideOK, !wideOffered {
                wideOffered = true
                stopWarning = StopWarning(
                    title: "방이 좁아 다 못 찍은 가구가 있어요",
                    message: "물러설 곳이 없어 한 화면에 다 안 들어온 가구가 있어요. 끝낸 뒤 0.5× 광각으로 가구마다 한 장씩 찍을 수 있어요 (건너뛰어도 돼요).",
                    offersWide: true)
                return
            }
        }
        stopWarning = nil
        enterReview(recorder, wide: wide)
    }

    /// 완료 (점검을 다 지난 뒤): 사진 저장을 멈추고 지금까지 찍은 것을 3D 로 보여 준다. '더 찍기' 는 멈춘 자리에서 이어 찍고 '올리기' 는
    /// 끝내고 파일을 정리해 올린다 (Polycam 의 Extend, Process). ARSession 과 RoomPlan 은 그대로 돌아 이어 찍어도 같은 좌표계다
    private func enterReview(_ recorder: CaptureRecorder, wide: Bool) {
        recorder.pause()
        paused = false
        flash = nil
        preview = nil
        phase = .review(wide: wide)
        impact.impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "지금까지 찍은 곳을 3D 로 보여 드려요")
        let anchors = session.currentFrame?.anchors ?? []
        let outline = useRoomPlan ? roomPlan.latestOutline : RoomPlanExport.Outline()
        let path = recorder.cameraPath
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            let content = await Task.detached(priority: .userInitiated) {
                ScanPreviewContent(meshes: ScanPreviewContent.meshes(from: anchors), outline: outline, path: path)
            }.value
            guard !Task.isCancelled, let self, case .review = self.phase else { return }
            self.preview = content
        }
    }

    /// 미리보기에서 '더 찍기': 멈춘 자리에서 이어서 찍는다
    func continueCapture() {
        guard isReviewing, let recorder else { return }
        previewTask?.cancel()
        preview = nil
        phase = .recording
        recorder.resume()
        impact.impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "이어서 찍어요")
    }

    /// 미리보기에서 '올리기' (매물 등록 중이거나 오프라인이면 '끝내기'): 촬영을 끝내고 파일을 정리한다
    func confirmFinish() {
        guard case .review(let wide) = phase, let recorder else { return }
        previewTask?.cancel()
        preview = nil
        phase = .finishing(useRoomPlan ? "방 구조를 분석하는 중…" : "파일 정리 중…")
        work = Task { await finish(recorder, wide: wide) }
    }

    /// 녹화 중 통계 반영. 새 경고가 뜨면 진동(같은 경고는 4초에 한 번) + VoiceOver 안내,
    /// 가구 전체 사진이 새로 찍히면 '성공' 진동 + "소파 전체 사진 ✓", 가구 안내 대상이 바뀌면 VoiceOver 로 읽는다
    private func apply(_ s: CaptureStats) {
        if phase == .recording, let alert = s.alert, alert != stats.alert {
            let now = Date()
            if now.timeIntervalSince(lastBuzz[alert] ?? .distantPast) > 4 {
                haptics.notificationOccurred(alert.isSevere ? .error : .warning)
                haptics.prepare()
                UIAccessibility.post(notification: .announcement, argument: alert.title)
                flash = Flash(icon: alert.icon, text: alert.title, detail: alert.detail, seconds: 4)   // 가운데 위에 한 번 (아이콘은 남는다)
                lastBuzz[alert] = now
            }
        }
        // 같은 경고가 오래 이어지면 8초마다 가운데 위 알림을 다시 띄운다 (진동은 처음에만). 12.04 녹화: '너무 빨라요' 가 52초 동안
        // 꺼지지 않았는데 알림은 처음 한 번뿐이라 아이콘만 남았다 (Polycam 은 'Slow down' 을 여러 번 띄운다)
        if phase == .recording, let alert = s.alert, alert == stats.alert, flash == nil,
           Date().timeIntervalSince(lastBuzz[alert] ?? .distantPast) > Self.alertRepeatS {
            flash = Flash(icon: alert.icon, text: alert.title, detail: alert.detail, seconds: 4)
            lastBuzz[alert] = Date()
        }
        if phase == .recording {
            let before = Dictionary(stats.furniture.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            if let fresh = s.furniture.first(where: { $0.state == .done && before[$0.id] != nil && before[$0.id] != .done }) {
                haptics.notificationOccurred(.success)
                haptics.prepare()
                UIAccessibility.post(notification: .announcement, argument: "\(fresh.label) 전체 사진을 찍었어요")
                flash = Flash(icon: "checkmark.circle.fill", text: "\(fresh.label) 전체 사진을 찍었어요", seconds: 2.5)
            } else if s.alert == nil, let tip = s.furnitureTip, tip.objectId != stats.furnitureTip?.objectId {
                UIAccessibility.post(notification: .announcement, argument: tip.title)
            }
        }
        stats = s
    }

    func retry() {
        recorder?.discard()
        recorder = nil
        stats = CaptureStats()
        stopWarning = nil
        paused = false
        areaM2 = nil
        flash = nil
        preview = nil
        phase = .ready
        ARCameraView.run(session)                                  // 시작 전 카메라 미리보기 (appear 와 같음)
        watchCamera()
    }

    private func finish(_ recorder: CaptureRecorder, wide: Bool = false) async {
        do {
            recorder.stopSampling()
            var extras: [String: Data] = [:]
            var furniture: [FurnitureBox]?
            if useRoomPlan {
                phase = .finishing("방 구조를 분석하는 중…")
                roomPlan.onFurniture = nil                      // 가구 점검은 아래 최종 상자로 다시 한다
                roomPlan.onWalls = nil
                roomPlan.onArea = nil
                roomPlan.onTip = nil
                roomPlan.stop()
                if let room = await roomPlan.waitForResult() {
                    extras = RoomPlanExport.files(from: room)
                    furniture = RoomPlanExport.furniture(from: room)
                } else if let msg = roomPlan.errorMessage {
                    notice = "방 구조 분석 없이 진행합니다. \(msg)"
                }
            }
            session.pause()

            phase = .finishing("파일 정리 중…")
            let dir = try await recorder.finalize(extraFiles: extras, roomplan: !extras.isEmpty, furniture: furniture)
            // 0.5× 광각 사진 (가구 경고에서 고른 경우): ARSession 을 멈춘 지금 광각 카메라를 연다
            if wide {
                let targets = recorder.wideShotTargets()
                if !targets.isEmpty {
                    let shots = await runWideShots(targets, in: dir)
                    try Task.checkCancellation()
                    if !shots.isEmpty {
                        try WideShotsFile.write(shots, to: dir)
                        if let info = wideCamera.cameraInfo { try recorder.addUltraWide(info) }     // meta.json 의 cameras.ultraWide
                    }
                    phase = .finishing("파일 정리 중…")
                }
            }
            // 매물 대표 사진 후보 (방 촬영): 흔들리지 않고 서로 다른 방향을 본 방 사진 몇 장. 매물 등록은 사진을 고르지 않았으면
            // 이것을 넣고, 상세 화면에서는 올린 사람이 '매물 사진 바꾸기' 로 쓴다 (12.04)
            var covers: [URL] = []
            if kind == .room {
                let dest: URL?
                switch target {
                case .listing(let id): dest = CoverPhotos.folder(listingId: id)
                case .deferred: dest = dir.deletingLastPathComponent().appendingPathComponent("covers", isDirectory: true)
                default: dest = nil
                }
                if let dest {
                    phase = .finishing("매물에 쓸 방 사진 고르는 중…")
                    covers = await Self.makeCovers(dir, into: dest)
                }
            }
            let zip = try await CapturePackager.zip(dir)
            zipDir = dir

            let progress: @Sendable (Double) -> Void = { [weak self] p in
                Task { @MainActor in self?.phase = .uploading(p) }
            }
            switch target {
            case .localOnly:
                phase = .share(zip)
                return
            case .deferred:
                phase = .captured(CapturedSpace(captureDir: dir, zipURL: zip, frameCount: recorder.frameCount,
                                                hasDepth: recorder.hasDepth, hasRoomPlan: !extras.isEmpty,
                                                sizeMB: CapturePackager.sizeMB(zip), coverPhotos: covers))
                return
            case .listing(let id):
                phase = .uploading(0)
                let acc = try await ListingAPI.uploadCapture(id, zip: zip, progress: progress)
                CapturePackager.cleanup(dir); zipDir = nil
                try await waitJob(acc.jobId)
            case .furniture(let id):
                phase = .uploading(0)
                let acc = try await FurnitureAPI.uploadCapture(id, zip: zip, progress: progress)
                FurnitureCaptureJobs.remember(acc.jobId, for: id)
                CapturePackager.cleanup(dir); zipDir = nil
                try await waitJob(acc.jobId)
            }
        } catch is CancellationError {
            // 화면을 닫음 — 업로드가 끝났다면 서버 작업은 계속된다
        } catch {
            phase = .failed("업로드하지 못했습니다. \(error.userMessage)\n촬영 파일은 기기에 남아 있어 다시 시도할 수 있습니다.")
        }
    }

    /// 대표 사진 고르기는 사진 열몇 장을 읽고 사람을 찾느라 1~2초 걸려서 메인 스레드 밖에서 한다
    nonisolated private static func makeCovers(_ dir: URL, into dest: URL) async -> [URL] {
        await Task.detached(priority: .userInitiated) { CoverPhotos.prepare(captureDir: dir, into: dest) }.value
    }

    private func waitJob(_ jobId: String) async throws {
        self.jobId = jobId
        phase = .processing("업로드 완료, AI 처리 대기 중")
        let job = try await JobAPI.wait(jobId) { [weak self] j in
            self?.jobQueued = j.isQueued
            self?.phase = .processing(j.processingText)
        }
        jobQueued = false
        phase = job.isDone ? .done : .failed(job.failureMessage ?? "AI 처리에 실패했습니다")
    }

    /// 대기열에 머문 작업 취소. 다음 상태 확인(3초 안)에서 '취소됨'으로 끝난다
    func cancelJob() async {
        guard let jobId else { return }
        do {
            try await JobAPI.cancel(jobId)
            jobQueued = false
            phase = .processing("작업을 취소하는 중…")
        } catch {
            if let e = error as? APIError, e.isMissingEndpoint {
                notice = "지금은 앱에서 작업을 취소할 수 없어요"
            } else {
                notice = "작업을 취소하지 못했어요. \(error.userMessage)"
            }
        }
    }

    // MARK: 0.5× 광각 사진 (촬영을 마친 뒤)

    /// 가구마다 한 장씩 (건너뛸 수 있음). 화면은 phase = .wideShot 으로 그리고, 마지막 장을 찍거나 건너뛰면 돌아온다
    private func runWideShots(_ targets: [WideShotTarget], in dir: URL) async -> [WideShotsFile.Shot] {
        wideTargets = targets
        wideShots = []
        wideDir = dir
        wideCamera.start()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            wideContinuation = cont
            showWideStep(0)
        }
        wideCamera.stop()
        return wideShots
    }

    private func showWideStep(_ i: Int) {
        guard i < wideTargets.count else { endWideShots(); return }
        wideIndex = i
        let t = wideTargets[i]
        phase = .wideShot(WideStep(index: i, total: wideTargets.count, label: t.label,
                                   alsoCount: t.alsoFor.count, problem: t.problem))
    }

    /// 셔터
    func shootWide() {
        guard case .wideShot = phase, !wideBusy, let dir = wideDir, wideIndex < wideTargets.count else { return }
        let target = wideTargets[wideIndex], index = wideIndex
        wideBusy = true
        Task {
            defer { wideBusy = false }
            do {
                let photo = try await wideCamera.capture()
                guard case .wideShot = phase, wideIndex == index else { return }
                wideShots.append(try WideShotsFile.save(photo, index: wideShots.count, target: target, in: dir))
                haptics.notificationOccurred(.success)
                haptics.prepare()
                showWideStep(index + 1)
            } catch is CancellationError {
            } catch {
                notice = "광각 사진을 찍지 못했어요. \(error.localizedDescription)"
            }
        }
    }

    func skipWide() {
        guard case .wideShot = phase, !wideBusy else { return }
        showWideStep(wideIndex + 1)
    }

    func skipAllWide() {
        guard case .wideShot = phase, !wideBusy else { return }
        endWideShots()
    }

    private func endWideShots() {
        let cont = wideContinuation
        wideContinuation = nil
        cont?.resume()
    }

    /// 업로드 실패 후 같은 zip 으로 재시도
    func retryUpload() {
        guard let dir = zipDir else { return }
        let zip = dir.deletingLastPathComponent().appendingPathComponent("capture.zip")
        work = Task {
            do {
                let progress: @Sendable (Double) -> Void = { [weak self = self] p in Task { @MainActor in self?.phase = .uploading(p) } }
                phase = .uploading(0)
                let acc: Accepted
                switch target {
                case .listing(let id): acc = try await ListingAPI.uploadCapture(id, zip: zip, progress: progress)
                case .furniture(let id):
                    acc = try await FurnitureAPI.uploadCapture(id, zip: zip, progress: progress)
                    FurnitureCaptureJobs.remember(acc.jobId, for: id)
                case .localOnly: phase = .share(zip); return
                case .deferred: return          // 업로드는 매물 등록 화면이 한다
                }
                CapturePackager.cleanup(dir); zipDir = nil
                try await waitJob(acc.jobId)
            } catch is CancellationError {
            } catch {
                phase = .failed("업로드하지 못했습니다. \(error.userMessage)")
            }
        }
    }

    var canRetryUpload: Bool {
        if case .deferred = target { return false }
        return zipDir != nil
    }

    /// .deferred 결과를 쓰지 않고 닫을 때 파일 정리
    func discardCaptured() {
        if case .captured(let c) = phase { CapturePackager.cleanup(c.captureDir) }
        zipDir = nil
        recorder = nil
        phase = .ready
    }
}

/// 이 기기에서 올린 가구 촬영의 마지막 처리 작업 번호 (가구 번호 → 작업 번호). 3D 를 못 만든 가구에 서버가 작업 번호(activeJobId)를
/// 남기지 않아도 내 가구 목록에서 실패 이유(작업의 error.message)를 보여 주려고 (AI 팀 11.30: 실패 메시지를 그대로 보여 주고 다시 촬영으로)
enum FurnitureCaptureJobs {
    private static let key = "furnitureCaptureJobs"
    static func remember(_ jobId: String, for furnitureId: String) {
        var map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        map[furnitureId] = jobId
        if map.count > 100 { map = map.filter { $0.key == furnitureId } }   // 끝없이 쌓이지 않게 (가구 100개쯤이면 처음부터)
        UserDefaults.standard.set(map, forKey: key)
    }
    static func jobId(for furnitureId: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[furnitureId]
    }
}
