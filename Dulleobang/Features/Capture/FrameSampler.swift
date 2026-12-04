import Foundation
import simd

enum CaptureKind: String, Codable { case room, furniture }

enum TrackingState: String, Codable { case normal, limited, none }

/// ARKit 이 추적이 불안정하다고 알려 준 이유 (ARCamera.TrackingState.Reason 을 ARKit 없이 쓰기 위한 사본)
enum TrackingReason: String, Codable, Equatable { case initializing, excessiveMotion, insufficientFeatures, relocalizing, other }

struct CaptureStats: Equatable {
    var kept = 0
    var spanM: Float = 0              // 카메라가 실제로 움직인 범위 (바닥 기준 가로·세로 상자의 대각선)
    var coverage: Double = 0          // 0…1, 12방향 중 촬영된 비율
    var tracking: TrackingState = .none
    var hasDepth = false
    var alert: CaptureAlert?          // 지금 화면에 띄울 경고 (없으면 nil)
    var floorCoverage: Double?        // 걸어온 길 중 바닥 사진을 찍은 곳의 비율 (LiDAR 없으면 nil)
    var ceilingCoverage: Double?      // 걸어온 길 위의 천장을 찍은 곳의 비율 (첫 바퀴를 마친 뒤부터, LiDAR 없으면 nil)
    var ceilingLow = false            // 천장이 기준(CaptureCoach.Config.ceilingAlertBelow) 미만이라 진행률을 주황으로 (안내를 포기했으면 false)
    var surfaceCoverage: Double?      // 벽 · 바닥 중 사진 3장 이상에 나온 곳의 비율 (방 촬영 · RoomPlan, 모르면 nil)
    var surfaceLow = false            // 첫 바퀴 뒤인데 기준(CoverageConfig.targetShare) 미만 → 주황
    var torchAvailable = false        // 손전등이 있는 기기 (화면 오른쪽 위 버튼)
    var torchOn = false               // 지금 손전등이 켜져 있음
    var coverageMap: CoverageMap?     // 덜 찍힌 곳 미니맵 (방 촬영 · RoomPlan 벽을 안 뒤)
    var coverageGap: CoverageGapInfo? // 지금 안내가 '덜 찍힌 곳' 이면 화살표 배너 (방향 · 종류 · 진행률)
    var furniture: [FurnitureChip] = []  // 가구별 전체 사진 상태 (방 촬영 · RoomPlan 이 찾은 가구, FurnitureShotTracker)
    var furnitureTip: FurnitureTip?   // 첫 바퀴 뒤, 아직 전체 사진이 없는 가구 하나를 안내 (없으면 nil)
    var hint = "시작 버튼을 눌러 촬영을 시작하세요"
}

/// 어떤 AR 프레임을 저장할지 결정하고(이동·회전·간격 기준), 촬영 가이드용 커버리지를 집계한다.
/// 흔들림 · 제자리 촬영 같은 실시간 경고는 아래 CaptureCoach 가 맡는다. ARKit 에 의존하지 않아 테스트 가능.
struct FrameSampler {
    static let yawBinCount = 12

    let minTranslation: Float
    let minRotationRad: Float
    let minInterval: Double

    private(set) var kept = 0
    private(set) var distance: Float = 0          // 저장한 프레임 사이 이동 거리의 합 (손떨림도 쌓이므로 가이드에는 쓰지 않음)
    private var last: simd_float4x4?
    private var lastTime = -Double.infinity
    private var yawBins = [Bool](repeating: false, count: FrameSampler.yawBinCount)

    init(minTranslation: Float, minRotationDeg: Float, minInterval: Double) {
        self.minTranslation = minTranslation
        self.minRotationRad = minRotationDeg * .pi / 180
        self.minInterval = minInterval
    }

    var coverage: Double { Double(yawBins.filter { $0 }.count) / Double(Self.yawBinCount) }

    /// 저장해야 하면 true 를 반환하고 내부 상태(누적 거리, 커버리지)를 갱신한다.
    /// force = 이동 · 회전 기준을 건너뛰고 저장 (아직 전체 사진이 없는 가구가 지금 화면에서 통과할 때). 간격 · 추적 상태는 그대로 본다
    mutating func shouldKeep(_ T: simd_float4x4, time: Double, tracking: TrackingState, force: Bool = false) -> Bool {
        guard wouldKeep(T, time: time, tracking: tracking, force: force) else { return false }
        if let last { distance += simd_distance(T.columns.3.xyz, last.columns.3.xyz) }
        last = T
        lastTime = time
        kept += 1
        yawBins[Self.yawBin(T)] = true
        return true
    }

    /// shouldKeep 과 같은 판정이지만 상태를 바꾸지 않는다 (흔들림 · 쓰기 대기로 건너뛴 프레임을 capture_log.json 에 세려고)
    func wouldKeep(_ T: simd_float4x4, time: Double, tracking: TrackingState, force: Bool = false) -> Bool {
        guard tracking == .normal, time - lastTime >= minInterval else { return false }
        if let last {
            let dT = simd_distance(T.columns.3.xyz, last.columns.3.xyz)
            let dR = Self.rotationAngle(last, T)
            guard force || dT >= minTranslation || dR >= minRotationRad else { return false }
        }
        return true
    }

    /// 카메라 forward(-Z 열)를 XZ 평면에 투영한 방향의 12등분 인덱스
    static func yawBin(_ T: simd_float4x4) -> Int {
        let f = -T.columns.2.xyz
        let yaw = atan2(f.x, -f.z)                                   // -π…π
        let bin = Int(((yaw + .pi) / (2 * .pi)) * Float(yawBinCount))
        return min(max(bin, 0), yawBinCount - 1)
    }

    /// 두 포즈 사이 회전각 (라디안, 0…π)
    static func rotationAngle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let qa = simd_quatf(simd_float3x3(a.columns.0.xyz, a.columns.1.xyz, a.columns.2.xyz))
        let qb = simd_quatf(simd_float3x3(b.columns.0.xyz, b.columns.1.xyz, b.columns.2.xyz))
        var ang = (qa.inverse * qb).angle
        if ang > .pi { ang = 2 * .pi - ang }
        return ang
    }

    /// 화면 아래 안내 문구. spanM = 카메라가 실제로 움직인 범위, floorCoverage = 걸어온 길 중 바닥을 찍은 곳의 비율 (CaptureCoach),
    /// furnitureMissing = 아직 전체 사진이 없고 안내도 포기하지 않은 가구 수 (FurnitureShotTracker, 같은 모양 가구로 대신할 수 있는 것은 뺌),
    /// furnitureFewViews = 전체 사진은 있지만 서로 다른 방향 사진이 적은 가구 수 (끝낼 수 있을 때 덧붙이기만 한다 — 끝내는 것을 막지 않는다),
    /// ceilingCoverage = 걸어온 길 위의 천장을 찍은 곳의 비율 — 천장 단계를 안내할 때만 넘긴다 (첫 바퀴 전 · 안내를 포기함 · LiDAR 없음이면 nil → 이 단계를 건너뜀)
    /// coveragePrompt = 벽 · 바닥 중 덜 찍힌 곳 안내 (첫 바퀴 뒤), coverageKnown = 커버리지로 끝을 판단할 수 있음 (그러면 '한 바퀴 더' 를 묻지 않는다),
    /// turnHeavy = 많이 돌기만 할 때 → 경고 대신 팁
    func hint(kind: CaptureKind, tracking: TrackingState, spanM: Float, minSpanM: Float, goodFrames: Int,
              floorCoverage: Double? = nil, floorTarget: Double = 0.85,
              ceilingCoverage: Double? = nil, ceilingTarget: Double = 0.7,
              furnitureMissing: Int = 0, furnitureFewViews: Int = 0,
              coveragePrompt: String? = nil, coverageKnown: Bool = false, turnHeavy: Bool = false) -> String {
        switch tracking {
        case .none: return "카메라를 천천히 움직여 주변을 비춰 주세요"
        case .limited: return "위치를 잡는 중이에요. 천천히 움직여 주세요"
        case .normal: break
        }
        let covered = Int((coverage * Double(Self.yawBinCount)).rounded())
        switch kind {
        case .furniture:
            if covered < Self.yawBinCount { return "가구 주위를 한 바퀴 돌아 주세요 (\(covered)/\(Self.yawBinCount) 방향)" }
            return "충분합니다. 위에서 내려다보는 각도를 추가하면 더 좋아요"
        case .room:
            if spanM < minSpanM {
                return "벽을 따라 걸으면서 찍어 주세요 (이동 범위 \(String(format: "%.1f", spanM))/\(String(format: "%.0f", minSpanM)) m)"
            }
            if turnHeavy { return "벽을 바라보며 옆으로 걸으면 제자리에서 돌 때보다 3D 가 더 선명해요" }
            if covered < Self.yawBinCount { return "아직 비추지 않은 방향이 있어요 (\(covered)/\(Self.yawBinCount))" }
            if let floor = floorCoverage, floor < floorTarget {
                return "이제 폰을 아래로 30~45° 기울여 걸어온 길의 바닥을 찍어 주세요 (바닥 \(Int((floor * 100).rounded()))%)"
            }
            if let ceiling = ceilingCoverage, ceiling < ceilingTarget {
                return "이제 폰을 위로 30~45° 기울여 걸어온 길 위의 천장을 찍어 주세요. 벽 모서리나 조명이 같이 보이면 위치를 덜 놓쳐요 (천장 \(Int((ceiling * 100).rounded()))%)"
            }
            if let prompt = coveragePrompt { return prompt }                 // 벽 · 바닥 중 덜 찍힌 곳 (첫 바퀴 뒤)
            if furnitureMissing > 0 {
                return "가구 \(furnitureMissing)개는 아직 전체 사진이 없어요. 왼쪽 위 가구 표시를 누르면 어떤 가구인지 보여요. 하나씩 전체가 한 화면에 들어오게 찍어 주세요 (일부가 가려져도 괜찮아요)"
            }
            if !coverageKnown, kept < goodFrames { return "좋아요. 방을 한 바퀴 더 천천히 둘러보면 더 선명해져요 (\(kept)/\(goodFrames)장)" }   // 커버리지를 모를 때만 (LiDAR 없는 기기)
            if furnitureFewViews > 0 {
                return "충분히 촬영했습니다. 종료할 수 있어요 (가구 \(furnitureFewViews)개는 다른 방향에서도 찍으면 더 좋아요)"
            }
            return "충분히 촬영했습니다. 종료할 수 있어요"
        }
    }
}

// MARK: - 촬영 중 경고

/// 촬영 중 화면에 띄우는 경고. allCases 순서 = 우선순위 (앞일수록 먼저 보여 준다)
enum CaptureAlert: String, CaseIterable, Equatable {
    case trackingLost        // 위치 추적이 끊김
    case tooDark             // tooFast 와 같은 조건인데 셔터가 길다(어둡다) → "불을 켜거나" 를 덧붙인다
    case tooFast             // 너무 빨리 돌리거나 움직여서 흔들림
    case manyBlurry          // 최근 10초 동안 저장하려던 사진의 35 % 넘게 흔들려 버려짐 (AI 팀 11.30: 팀플실 촬영에서 43 %). 순간 경고(tooFast)가 깜빡이고 지나가도 남는다
    case featureless         // 무늬 없는 면(흰 벽 · 화이트보드)만 화면에 가득
    case tooClose            // 벽 · 물체에 너무 가까움
    case standingStill       // 제자리에서 돌리기만 함 (방 촬영)
    case lowPosture          // 쪼그려 앉은 낮은 자세로 오래 찍음 (방 촬영). 낮은 사진은 벽 · 천장 밝기를 어긋나게 하고, 광택 바닥에 벽 색이 비친 얼룩을 만든다 (AI 팀 셔터 상한 A/B, 11.19)
    case floorMissing        // 첫 바퀴를 돌았는데 바닥 사진(LiDAR 로 확인)이 걸어온 길 대부분에서 없음 (방 촬영)

    var title: String {
        switch self {
        case .trackingLost: return "위치를 놓쳤어요"
        case .tooDark: return "어두워서 사진이 흔들려요"
        case .tooFast: return "너무 빨라서 사진이 흔들려요"
        case .manyBlurry: return "흔들린 사진이 많아요"
        case .featureless: return "무늬 없는 면만 보여요"
        case .tooClose: return "너무 가까워요"
        case .standingStill: return "제자리에서만 찍고 있어요"
        case .lowPosture: return "낮은 자세로 찍고 있어요"
        case .floorMissing: return "바닥이 거의 안 찍혔어요"
        }
    }

    var detail: String {
        switch self {
        case .trackingLost: return "조금 뒤로 가서 방금 찍은 곳을 천천히 다시 비춰 주세요"
        case .tooDark: return "불을 켜거나 더 천천히 움직여 주세요"
        case .tooFast: return "천천히 움직여 주세요. 많이 흔들린 사진은 저장하지 않아요"
        case .manyBlurry: return "걸음을 줄이고, 돌 때는 더 천천히 돌아 주세요. 흔들린 사진은 저장하지 않아요"
        case .featureless: return "가구나 문, 모서리가 함께 보이게 조금 물러나 비춰 주세요"
        case .tooClose: return "한 걸음 물러나 넓게 비춰 주세요"
        case .standingStill: return "방을 따라 한 바퀴 걸으면서 찍어야 3D가 선명하게 나와요"
        case .lowPosture: return "쪼그려 앉거나 책상 밑은 찍지 않아도 돼요. 일어서서 찍어 주세요"
        case .floorMissing: return "폰을 아래로 30~45° 기울여 걸어온 길의 바닥이 화면 절반쯤 보이게 찍어 주세요"
        }
    }

    var icon: String {
        switch self {
        case .trackingLost: return "location.slash.fill"
        case .tooDark: return "lightbulb.fill"
        case .tooFast: return "tortoise.fill"
        case .manyBlurry: return "tortoise"
        case .featureless: return "square.dashed"
        case .tooClose: return "hand.raised.fill"
        case .standingStill: return "figure.walk"
        case .lowPosture: return "figure.stand"
        case .floorMissing: return "arrow.down.to.line"
        }
    }

    /// 빨강 = 지금 찍히는 사진이 망가지는 중, 주황 = 결과가 나빠지는 촬영 습관
    var isSevere: Bool { self == .trackingLost || self == .tooDark || self == .tooFast }

    /// 조건이 이만큼(초) 이어져야 띄운다 — 잠깐 스치는 동작으로 깜빡이지 않게
    var onDelay: Double {
        switch self {
        case .trackingLost: return 0.5
        case .tooDark, .tooFast: return 0.4
        case .featureless, .tooClose, .standingStill, .manyBlurry: return 1.0
        case .lowPosture: return 5.0                       // 낮게 스치는 것은 괜찮다. 11.30 AI 팀(쪼그려 · 책상 밑 사진이 밝기 어긋남 · 바닥 주황 반사의 원인) → 8 → 5초
        case .floorMissing: return 6.0                     // 안내 문구를 보고 폰을 기울일 시간을 준다
        }
    }

    /// 조건이 사라지고 이만큼(초) 지나야 내린다
    var offDelay: Double {
        switch self {
        case .standingStill, .floorMissing, .lowPosture: return 2.0
        case .manyBlurry: return 3.0                       // 천천히 걷기 시작해도 비율이 바로 내려가지 않으니 조금 더 보여 준다
        default: return 1.0
        }
    }
}

/// 촬영 중 실시간 점검. CaptureRecorder 가 폴링(10 Hz)마다 update 를 부른다. ARKit 에 의존하지 않는 순수 로직이라 테스트 가능.
///  - 흔들림: 직전 폴링과의 움직임으로 구한 화면 가운데 점의 이동 속도 × 셔터 시간 = 사진에서 번지는 픽셀 수(예상)
///    (회전과 옆 이동이 서로 상쇄되는 경우 — 가구 주위를 돌며 가구를 계속 바라볼 때 — 도 반영)
///  - 제자리: 15초가 지나도 이동 범위가 1 m 미만이고 걷지 않거나, 최근 8초 동안 35 cm 도 안 움직이고 60° 이상 돌아섬
///  - 옆걸음 팁(경고 아님): 최근 8초 동안 90° 넘게 돌면서 1° 에 0.5 cm 도 안 움직이면 turnHeavy → 안내 문구에 팁만 (AI 팀: new1 도 도는 쪽이 많았지만 사진이 많으면 괜찮음)
///  - 무늬 없음 / 너무 가까움: 화면 밝기 변화 점수, LiDAR 가운데 깊이
///  - 바닥: 저장한 프레임의 LiDAR 점으로 바닥 높이(가장 낮은 수평면)를 찾고, 바닥이 화면의 25% 이상인 '바닥 사진'이
///    걸어온 길(카메라가 지나간 자리) 곳곳에서 찍혔는지 센다. 첫 바퀴가 끝났는데 60% 미만이고 폰이 수평이면 '바닥이 거의 안 찍혔어요'
///    (실제 촬영본 capture 3: 바닥 사진 152장 중 2장 → 걸어온 길의 18% → 3DGS 바닥에 구멍. 이 경고가 93초에 떴을 것)
struct CaptureCoach {
    struct Config {
        var warnBlurPx = 2.5             // 예상 흔들림(px, 컬러 1920 폭 기준)이 이 이상이면 '너무 빨라요' — 사진을 버리기(skipBlurPx) 직전에만 (1/120초면 초당 약 13°)
        var skipBlurPx = 3.0             // 이 이상 흔들린 프레임은 저장하지 않는다 (CaptureRecorder 가 사용. 가구 전체 사진 기준 maxBlurPx 와 같음). 2026-11-18 AI 팀 요청으로 6 → 3 (경고는 5 → 2.5)
        var darkExposureS = 1.0 / 75     // 흔들릴 때 셔터(평활)가 이보다 길면 '어두워서 흔들려요'. ARKit 은 60 fps 라 최대 1/60초. 셔터 상한(1/120초)이 걸려 있으면 여기까지 길어지지 않아 '너무 빨라요' 만 뜬다
        var darkAlertISO = 400.0         // '어두워서' 라고 하려면 1/60초로 환산한 ISO(= ISO × 셔터 × 60)도 이 이상이어야 한다. 셔터 상한이 안 걸리면 밝은 방(ISO 100)에서도
                                         // 셔터가 1/60초라 "어두워서 흔들려요 · 불을 켜세요" 가 떴다 (11.22 실제 촬영: 상한을 꺼 둔 채 찍어 폴링의 74 % 가 버려짐 → 끄는 설정을 없앰)
        var tooCloseM = 0.45             // 화면 가운데 깊이가 이보다 가까우면 '너무 가까워요'
        var featurelessScore = 6.0       // 밝기 변화 점수가 이보다 낮으면 '무늬 없는 면' (화이트보드 3.4 · 보통 장면 10 이상)
        var stillAfterS = 15.0           // 촬영 시작 후 이만큼 지났는데
        var stillSpanM = 1.0             // 이동 범위가 이보다 좁고 요즘 걷지 않으면 '제자리'
        var stillWindowS = 8.0           // 또는 최근 이 시간 동안
        var stillMoveM = 0.35            // 이만큼도 움직이지 않고
        var stillTurnDeg = 60.0          // 바라보는 방향(수평)이 이 이상 바뀌었으면 '제자리'
        var turnHeavyMinDeg = 90.0       // 최근 창(stillWindowS)에서 이만큼 넘게 돌았는데
        var turnHeavyCmPerDeg = 0.5      // 1° 돌 때 이만큼(cm)도 안 움직였으면 '옆으로 걸으면 더 선명해요' 팁 (경고 아님. 10월 8일 촬영본 평균 0.96 · AI 팀 new1 0.8)
        var recentWalkM = 0.5            // 최근 창에서 이만큼 움직였으면 지금 걷는 중으로 본다
        var blurWindowS = 10.0           // 흔들려 버린 사진 비율을 이 시간(초) 동안 센다
        var blurMinAttempts = 8          // 그동안 저장하려던 사진이 이보다 적으면 판단하지 않는다
        var blurAlertShare = 0.35        // 이 비율 이상이 흔들려 버려지면 '흔들린 사진이 많아요' (AI 팀 11.30: 팀플실 촬영 43 %)
        var lowAboveFloorM: Float = 0.95 // 카메라가 바닥에서 이보다 낮으면 낮은 자세 (서서 들면 보통 1.2~1.5 m)
        var lowBelowStartM: Float = 0.35 // 바닥 높이를 아직 모를 때: 촬영을 시작한 높이보다 이만큼 낮으면 낮은 자세 (AI 팀 A/B 기준)
        var fallbackExposureS = 1.0 / 60 // 셔터 시간을 모를 때
        var fallbackDepthM = 2.0         // 깊이를 모를 때 (LiDAR 없는 기기)
        // 바닥 (LiDAR)
        var floorCellM: Float = 0.2      // 걸어온 길 칸 크기
        var floorBinM: Float = 0.02      // 바닥 높이 찾기용 높이 칸
        var floorTolM: Float = 0.05      // 바닥 높이 ± 이만큼 = 바닥 점
        var floorLookShare = 0.25        // LiDAR 점 중 바닥이 이 비율 이상이면 '바닥 사진' (수평으로 들면 보통 5% 안팎)
        var floorClusterMin = 150        // 가장 낮은 수평면으로 인정할 최소 점 수
        var floorMinBelowCamM: Float = 0.5   // 바닥은 카메라보다 0.5 ~ 2.2 m 아래
        var floorMaxBelowCamM: Float = 2.2
        var floorResetM: Float = 0.08    // 바닥 높이 추정이 이만큼 바뀌면 다시 센다
        var floorLevelWindowM: Float = 0.25  // 바로 위 25 cm 안에 3배 넘게 큰 수평면이 있으면 그쪽이 방 바닥 (현관 · 욕실 · 베란다는 아래 단으로)
        var walkRadiusM: Float = 0.25    // 카메라가 지나간 자리 ± 이만큼 = 걸어온 길
        var floorPassRadiusM: Float = 0.5    // 바닥 사진을 찍은 자리 ± 이만큼은 바닥을 찍은 것으로 본다
        var floorMinWalkedCells = 10     // 걸어온 칸이 이보다 적으면 아직 판단하지 않음
        var floorAlertBelow = 0.6        // 걸어온 길 중 바닥 사진을 찍은 곳이 이보다 적으면 경고 · 끝낼 때 확인
        var floorHintBelow = 0.85        // 이보다 적으면 안내 문구에 '바닥 찍기' 단계
        var floorAfterS = 60.0           // 첫 바퀴를 못 끝내도 이 시간이 지나면 바닥 경고를 본다
        var loopSpanM: Float = 2.0       // 첫 바퀴 완료 = 12방향 + 이동 범위 이만큼 (AppConfig.roomMinSpanM 과 같게)
        var lookingDownDeg: Float = -20  // 이보다 아래를 보고 있으면 바닥을 찍는 중으로 본다
        // 천장 (LiDAR) — 바닥과 같은 방식. 선택 사항이라 경고 띠 · 진동은 없고 안내 문구와 진행률만 보여 준다
        var lookingUpDeg: Float = 20     // 이보다 위를 보고 있어야 천장을 찍는 중으로 본다 ('무늬 없는 면' 경고도 이때는 끈다 — 천장은 대개 흰색)
        var ceilingMinAboveCamM: Float = 0.4  // 천장은 카메라보다 0.4 ~ 3.5 m 위
        var ceilingMaxAboveCamM: Float = 3.5
        var ceilingTolM: Float = 0.05    // 천장 높이 ± 이만큼 = 천장 점
        var ceilingResetM: Float = 0.08  // 천장 높이 추정이 이만큼 바뀌면 다시 센다
        var ceilingLookShare = 0.25      // LiDAR 점 중 천장이 이 비율 이상이면서 위를 보고 있으면 '천장 사진' (수평으로 들어도 넓은 방이면 먼 천장이 25~30% 까지 나와서 위를 보고 있는지(lookingUpDeg)도 같이 본다)
        var ceilingPassRadiusM: Float = 0.5  // 천장 사진을 찍은 자리 ± 이만큼은 천장을 찍은 것으로 본다
        var ceilingHintBelow = 0.7       // 이보다 적으면 안내 문구에 '천장 찍기' 단계 (첫 바퀴 · 바닥 단계를 마친 뒤)
        var ceilingAlertBelow = 0.4      // 이보다 적으면 진행률을 주황으로, 끝낼 때 한 번 묻는다
        var ceilingStallS = 40.0         // 안내하는 동안 천장 비율이 이만큼(초) 안 늘면 포기 — LiDAR 로 안 잡히는 천장 · 비스듬한 천장에서 계속 재촉하지 않게
        var ceilingProgress = 0.02       // 이만큼 늘어야 '늘었다' 로 본다
    }

    struct Sample {
        var time: Double                     // ARFrame.timestamp (초)
        var transform: simd_float4x4         // 카메라 → 월드 (ARKit: x 오른쪽, y 위, -z 정면)
        var tracking: TrackingState
        var reason: TrackingReason? = nil    // tracking == .limited 일 때 ARKit 이 알려 준 이유
        var exposureS: Double? = nil         // ARCamera.exposureDuration (초)
        var fx: Double = 1340                // 컬러 해상도 기준 초점거리 (px)
        var depthM: Double? = nil            // 화면 가운데 깊이 중앙값 (미터, LiDAR 없으면 nil)
        var textureScore: Double? = nil      // 화면 밝기 변화 점수 (FrameProbe.textureScore)
        var directionsCovered: Double = 0    // 12방향 중 찍은 비율 (FrameSampler.coverage) → 첫 바퀴 완료 판단
        var iso: Double? = nil               // ISO (ARFrame.exifData). 셔터가 긴 것이 정말 어두워서인지 볼 때 쓴다 (모르면 셔터만 본다)
    }

    /// 바닥 칸 (월드 x · z 를 floorCellM 로 나눈 정수 좌표)
    struct Cell: Hashable { var x: Int32; var z: Int32 }

    let config: Config
    let checksWalking: Bool                  // 방 촬영만 '제자리' 를 본다

    private(set) var blurPx = 0.0            // 예상 흔들림 (px), 지수 평활 → 경고용
    private(set) var frameBlurPx = 0.0       // 이번 폴링의 예상 흔들림 (px) → 저장 여부 · poses.json 용
    private(set) var spanM = 0.0             // 추적이 정상일 때 카메라가 지나간 범위 (바닥 기준 상자의 대각선, m)
    private(set) var alert: CaptureAlert?
    private(set) var turnHeavy = false       // 최근 8초 동안 걸은 거리에 비해 많이 돌았음 → 안내 문구에 '옆으로 걷기' 팁 (경고 아님)
    /// 마지막으로 받은 샘플 시각 (같은 프레임을 두 번 넣지 않도록 CaptureRecorder 가 본다)
    private(set) var lastSampleTime: Double?

    private var startTime: Double?
    private var startY: Float?               // 추적이 처음 정상일 때의 카메라 높이 (서서 시작한다고 본다)
    private var last: (time: Double, transform: simd_float4x4)?
    private var box: (minX: Float, maxX: Float, minZ: Float, maxZ: Float)?
    private var exposureEMA = 0.0            // 셔터 시간(초), 평활 → tooFast 를 tooDark 로 보여 줄지
    private var isoEMA: Double?              // ISO, 평활 (모르면 nil)
    private var window: [(time: Double, xz: SIMD2<Float>, heading: Double)] = []   // 최근 stillWindowS 초 (추적 정상일 때만)
    private var attempts: [(time: Double, blurry: Bool)] = []   // 최근 blurWindowS 초 동안 저장할 차례였던 폴링 (흔들려 버렸는지)
    private var onSince: [CaptureAlert: Double] = [:]
    private var offSince: [CaptureAlert: Double] = [:]
    private var active: Set<CaptureAlert> = []
    // 바닥 (LiDAR)
    private(set) var floorY: Float?          // 추정한 방 바닥 높이 (ARKit 월드 y, m)
    private(set) var lowerFloors: [Float] = []   // 방 바닥보다 6~25 cm 낮은 바닥 (현관 · 욕실 · 베란다)
    private var countedFloors: [Float] = []  // 바닥 사진을 마지막으로 다시 셀 때 쓴 바닥 높이들
    private(set) var hasDepth = false        // LiDAR 점이 한 번이라도 들어왔는지
    private var heightBins: [Int: Int] = [:] // 저장한 프레임의 LiDAR 점 높이 히스토그램
    private var heightTotal = 0
    private var camYSum = 0.0, camYCount = 0
    private var savedFrames: [(id: Int, cam: SIMD3<Float>, heights: [Float], samples: Int, pitch: Float)] = []   // 바닥 · 천장 높이가 바뀌면 다시 세려고 보관
    private var floorPassed: Set<Cell> = []  // 바닥 사진을 찍은 자리 주변 칸
    private(set) var floorPhotos = 0         // 바닥 사진(바닥이 화면의 25% 이상) 수
    private var walked: Set<Cell> = []
    // 천장 (LiDAR)
    private(set) var ceilingY: Float?        // 추정한 천장 높이 (ARKit 월드 y, m)
    private var countedCeiling: Float?       // 천장 사진을 마지막으로 다시 셀 때 쓴 천장 높이
    private var ceilingPassed: Set<Cell> = []   // 천장 사진을 찍은 자리 주변 칸
    private(set) var ceilingPhotos = 0       // 천장 사진(천장이 LiDAR 점의 25% 이상이고 폰을 위로 듦) 수
    private(set) var ceilingGaveUp = false   // 안내했는데도 천장 비율이 안 늘어 포기함 (안내 · 끝낼 때 확인에서 뺀다)
    private var ceilingBest = 0.0            // 안내하는 동안의 최고 천장 비율
    private var ceilingBestAt: Double?       // 그 비율에 처음 닿은 시각 (nil = 지금 천장을 안내하는 중이 아님)

    init(config: Config = Config(), checksWalking: Bool) {
        self.config = config
        self.checksWalking = checksWalking
    }

    @discardableResult
    mutating func update(_ s: Sample) -> CaptureAlert? {
        if startTime == nil { startTime = s.time }
        if startY == nil, s.tracking == .normal { startY = s.transform.columns.3.y }
        lastSampleTime = s.time
        if let e = s.exposureS, e > 0 { exposureEMA = exposureEMA == 0 ? e : 0.8 * exposureEMA + 0.2 * e }
        if let i = s.iso, i > 0 { isoEMA = isoEMA.map { 0.8 * $0 + 0.2 * i } ?? i }
        updateMotion(s)
        if s.tracking == .normal { updatePlace(s) }
        turnHeavy = checksWalking && s.tracking == .normal && isTurnHeavyNow()
        updateCeilingAsk(s)
        debounce(conditions(s), at: s.time)
        let shown = active
        var top = CaptureAlert.allCases.first { shown.contains($0) }
        // 흔들림 경고는 하나의 조건으로 켜고 끄고, 보여 줄 때만 셔터 길이로 문구를 고른다 (깜빡임 방지)
        // 셔터가 길어도 ISO 가 낮으면 어두운 것이 아니라 셔터 상한이 꺼져 있을 뿐이다 → '너무 빨라요' 그대로
        let dim = isoEMA.map { $0 * exposureEMA * 60 >= config.darkAlertISO } ?? true
        if top == .tooFast, exposureEMA >= config.darkExposureS, dim { top = .tooDark }
        alert = top
        return alert
    }

    // MARK: 흔들림

    /// CaptureRecorder 가 저장할 차례였던 폴링마다 알려 준다 (흔들려서 버렸으면 blurry). 다음 update 부터 비율을 본다
    mutating func noteSaveAttempt(time: Double, blurry: Bool) {
        attempts.append((time: time, blurry: blurry))
        let keep = config.blurWindowS
        attempts.removeAll { time - $0.time > keep }
    }

    /// 최근 blurWindowS 초 동안 저장하려던 사진 중 흔들려 버린 비율. 적게 모였으면 nil
    func recentBlurryShare(at t: Double) -> Double? {
        let recent = attempts.filter { t - $0.time <= config.blurWindowS }
        guard recent.count >= config.blurMinAttempts else { return nil }
        return Double(recent.filter { $0.blurry }.count) / Double(recent.count)
    }

    private mutating func updateMotion(_ s: Sample) {
        // 추적이 불안정할 때의 포즈는 튈 수 있어 속도를 재지 않고, 다시 정상이 되면 새로 시작한다
        guard s.tracking == .normal else {
            last = nil
            frameBlurPx = 0
            blurPx *= 0.5
            return
        }
        defer { last = (time: s.time, transform: s.transform) }
        guard let prev = last else { return }
        let dt = s.time - prev.time
        guard dt > 0.001, dt < 0.5 else {                  // 같은 프레임이거나 한참 끊겼으면 속도를 재지 않는다
            frameBlurPx = 0
            return
        }
        let r0 = Self.rotation(prev.transform), r1 = Self.rotation(s.transform)
        // 카메라 좌표계(x 오른쪽, y 위, -z 정면)에서 본 각속도 · 이동 속도
        let w = Self.rotationVector(r0.transpose * r1) / Float(dt)
        let v = r1.transpose * (s.transform.columns.3.xyz - prev.transform.columns.3.xyz) / Float(dt)
        // 화면 가운데(거리 depth)에 있는 점이 화면에서 움직이는 속도 (rad/s). z 축 회전(화면 중심)은 가운데를 움직이지 않고,
        // 왼쪽으로 돌면서 오른쪽으로 옮기면(가구를 바라보며 주위를 돌 때) 서로 상쇄된다
        let depth = max(s.depthM ?? config.fallbackDepthM, 0.3)
        let fu = Double(w.y) - Double(v.x) / depth
        let fv = Double(w.x) + Double(v.y) / depth
        let exposure = s.exposureS.flatMap { $0 > 0 ? $0 : nil } ?? config.fallbackExposureS
        frameBlurPx = (fu * fu + fv * fv).squareRoot() * exposure * s.fx
        blurPx = 0.5 * blurPx + 0.5 * frameBlurPx
    }

    // MARK: 이동 범위

    private mutating func updatePlace(_ s: Sample) {
        let p = s.transform.columns.3
        if var b = box {
            b.minX = min(b.minX, p.x); b.maxX = max(b.maxX, p.x)
            b.minZ = min(b.minZ, p.z); b.maxZ = max(b.maxZ, p.z)
            box = b
        } else {
            box = (minX: p.x, maxX: p.x, minZ: p.z, maxZ: p.z)
        }
        if let b = box { spanM = Double(hypot(b.maxX - b.minX, b.maxZ - b.minZ)) }
        markWalked(SIMD2(p.x, p.z))
        let f = -s.transform.columns.2
        window.append((time: s.time, xz: SIMD2(p.x, p.z), heading: Double(atan2(f.x, -f.z)) * 180 / .pi))
        let now = s.time, keep = config.stillWindowS          // 클로저 안에서 self 를 읽지 않게 (배타적 접근)
        window.removeAll { now - $0.time > keep }
    }

    private func isStandingStill(at t: Double) -> Bool {
        guard let first = window.first, let newest = window.last,
              newest.time - first.time >= config.stillWindowS * 0.9 - Self.eps else { return false }
        let moved = Double(window.map { simd_distance($0.xz, first.xz) }.max() ?? 0)
        // 창의 처음 대비 바라보는 방향이 가장 많이 바뀐 각도 (-180…180 으로 감아서). 위아래로 흔든 것 · 손떨림은 쌓이지 않는다
        let turned = window.map { abs(($0.heading - first.heading).remainder(dividingBy: 360)) }.max() ?? 0
        if moved < config.stillMoveM && turned >= config.stillTurnDeg { return true }
        if let start = startTime, t - start >= config.stillAfterS - Self.eps, spanM < config.stillSpanM,
           moved < config.recentWalkM {
            return true
        }
        return false
    }

    /// 창이 거의 찼을 때만 판단한다 (처음 몇 초는 판단하지 않음)
    private func isTurnHeavyNow() -> Bool {
        guard let first = window.first, let newest = window.last,
              newest.time - first.time >= config.stillWindowS * 0.9 - Self.eps else { return false }
        return isTurnHeavy()
    }

    /// 최근 창에서 걸은 거리에 비해 많이 돌았는지 (옆으로 걷지 않고 제자리에서 돌며 찍음 → 3DGS 가 깊이를 알아낼 시차가 없다).
    /// 0.5초 간격으로 솎은 샘플 사이의 이동 거리 · 방향 변화를 더한다 (손떨림이 쌓이지 않게)
    private func isTurnHeavy() -> Bool {
        var path = 0.0, turn = 0.0
        var prev: (time: Double, xz: SIMD2<Float>, heading: Double)?
        for s in window {
            guard let p = prev else { prev = s; continue }
            guard s.time - p.time >= 0.5 - Self.eps else { continue }
            path += Double(simd_distance(s.xz, p.xz))
            turn += abs((s.heading - p.heading).remainder(dividingBy: 360))
            prev = s
        }
        return turn >= config.turnHeavyMinDeg && path * 100 < config.turnHeavyCmPerDeg * turn
    }

    /// 0.1초씩 더한 시각의 부동소수점 오차 때문에 경계에서 한 번 늦게 켜지지 않게
    private static let eps = 1e-6

    // MARK: 경고 판정

    private func conditions(_ s: Sample) -> Set<CaptureAlert> {
        var c: Set<CaptureAlert> = []
        if s.tracking == .none || (s.tracking == .limited && s.reason == .relocalizing) { c.insert(.trackingLost) }
        if blurPx >= config.warnBlurPx || (s.tracking == .limited && s.reason == .excessiveMotion) {
            c.insert(.tooFast)                               // 어두우면 update() 에서 tooDark 로 보여 준다
        }
        if let share = recentBlurryShare(at: s.time), share >= config.blurAlertShare { c.insert(.manyBlurry) }
        let pitch = Self.pitchDeg(s.transform)
        let lookingDown = pitch < config.lookingDownDeg
        let lookingUp = pitch > config.lookingUpDeg
        // 바닥 · 천장을 찍으라고 해 놓고 '무늬 없음' 을 띄우지 않도록, 아래나 위를 볼 때는 밝기 점수로 판단하지 않는다 (천장은 대개 흰색)
        if (s.tracking == .limited && s.reason == .insufficientFeatures)
            || (!lookingDown && !lookingUp && (s.textureScore.map { $0 < config.featurelessScore } ?? false)) {
            c.insert(.featureless)
        }
        if let d = s.depthM, d < config.tooCloseM { c.insert(.tooClose) }
        if checksWalking, s.tracking == .normal, isStandingStill(at: s.time) { c.insert(.standingStill) }
        if checksWalking, s.tracking == .normal, isLow(s.transform.columns.3.y) { c.insert(.lowPosture) }
        if checksWalking, s.tracking == .normal, !lookingDown, let floor = floorCoverage, floor < config.floorAlertBelow {
            let loopDone = s.directionsCovered >= 0.999 && spanM >= Double(config.loopSpanM)
            let late = startTime.map { s.time - $0 >= config.floorAfterS - Self.eps } ?? false
            if loopDone || late { c.insert(.floorMissing) }
        }
        return c
    }

    /// 낮은 자세인가: 바닥 높이를 알면 바닥에서 잰 카메라 높이로, 모르면 촬영을 시작한 높이와 비교한다
    func isLow(_ cameraY: Float) -> Bool {
        if let floor = floorY { return cameraY - floor < config.lowAboveFloorM }
        if let start = startY { return cameraY < start - config.lowBelowStartM }
        return false
    }

    // MARK: 바닥 (LiDAR)

    /// 걸어온 길(카메라가 지나간 자리 ± walkRadiusM) 중 바닥 사진을 찍은 곳(± floorPassRadiusM)의 비율.
    /// LiDAR 점이 없거나 아직 걸은 곳이 적으면 nil, 바닥 높이를 아직 못 찾았으면 0
    var floorCoverage: Double? {
        guard hasDepth, walked.count >= config.floorMinWalkedCells else { return nil }
        guard floorY != nil else { return 0 }
        let passed = floorPassed
        let covered = walked.reduce(0) { $0 + (passed.contains($1) ? 1 : 0) }
        return Double(covered) / Double(walked.count)
    }

    /// 저장한 프레임의 LiDAR 점(월드 좌표, FrameProbe.worldPoints)을 넣는다. samples = 격자에서 뽑은 전체 점 수
    /// (먼 벽 · 낮은 신뢰도로 빠진 점도 분모에 넣어야 넓은 방에서 수평으로 든 프레임이 '바닥 사진'이 되지 않는다).
    /// 돌려주는 값 = 이 프레임에서 바닥 점의 비율 (바닥 높이를 아직 모르면 nil). 최종값은 floorShares() 로 다시 구한다
    @discardableResult
    /// confident = 점마다 LiDAR 신뢰도 medium 이상인지 (nil = 모두). 바닥 높이 찾기에는 믿을 만한 점만 쓴다
    mutating func addSavedFrame(points: [SIMD3<Float>], confident: [Bool]? = nil, samples: Int? = nil,
                                camera: simd_float4x4, frameId: Int = -1) -> Double? {
        guard !points.isEmpty else { return nil }
        hasDepth = true
        let cam = camera.columns.3.xyz
        camYSum += Double(cam.y); camYCount += 1
        let bin = config.floorBinM
        for (i, p) in points.enumerated() where confident.map({ i < $0.count ? $0[i] : true }) ?? true {
            heightBins[Int((p.y / bin).rounded(.down)), default: 0] += 1
            heightTotal += 1
        }
        savedFrames.append((id: frameId, cam: cam, heights: points.map(\.y), samples: max(samples ?? points.count, points.count),
                            pitch: Self.pitchDeg(camera)))
        if let levels = estimateFloorLevels() {                  // 못 찾으면 이전 추정을 그대로 둔다
            floorY = levels.main
            lowerFloors = levels.lower
        }
        updateCeiling()                                          // 천장은 바닥을 못 찾았어도 따로 센다
        guard let f = floorY else { return nil }
        let floors = [f] + lowerFloors
        let moved = countedFloors.isEmpty || countedFloors.count != floors.count
            || zip(countedFloors, floors).contains { abs($0 - $1) > config.floorResetM }
        if moved {                                               // 처음 찾았거나 크게 바뀜 → 보관한 프레임으로 다시 센다
            countedFloors = floors
            floorPassed = []
            floorPhotos = 0
            let frames = savedFrames.dropLast()
            for frame in frames { markFloorPhoto(frame.heights, samples: frame.samples, cam: frame.cam) }
        }
        let last = savedFrames[savedFrames.count - 1]
        return markFloorPhoto(last.heights, samples: last.samples, cam: last.cam)
    }

    /// 지금 바닥 추정으로 저장한 프레임마다 바닥 점 비율 (frameId → 비율). 촬영을 끝낼 때 poses.json 의 floorShare 로 쓴다
    func floorShares() -> [Int: Double] {
        guard floorY != nil else { return [:] }
        var out: [Int: Double] = [:]
        for frame in savedFrames where frame.id >= 0 { out[frame.id] = floorShare(frame.heights, samples: frame.samples) }
        return out
    }

    private func floorShare(_ heights: [Float], samples: Int) -> Double {
        guard let f = floorY else { return 0 }
        let tol = config.floorTolM, floors = [f] + lowerFloors
        let n = heights.reduce(0) { acc, y in acc + (floors.contains { abs(y - $0) < tol } ? 1 : 0) }
        return Double(n) / Double(max(samples, 1))
    }

    /// 이 프레임의 바닥 점 비율을 구하고, 바닥 사진이면 찍은 자리 주변을 '바닥을 찍은 곳' 으로 표시한다
    @discardableResult
    private mutating func markFloorPhoto(_ heights: [Float], samples: Int, cam: SIMD3<Float>) -> Double {
        let share = floorShare(heights, samples: samples)
        if share >= config.floorLookShare, let f = floorY, cam.y - f > 0.3 {
            floorPhotos += 1
            for c in Self.cells(around: SIMD2(cam.x, cam.z), radius: config.floorPassRadiusM, cell: config.floorCellM) {
                floorPassed.insert(c)
            }
        }
        return share
    }

    /// 방 바닥 = 가장 낮은 '점이 많이 모인' 높이. 탁자 · 침대 윗면은 바닥보다 위라 걸러지고,
    /// 바로 위 25 cm 안에 3배 넘게 큰 수평면이 있으면(방 바닥보다 낮은 현관 · 욕실 · 베란다) 그 위쪽을 방 바닥으로 보고 아래 단으로 둔다.
    /// (바닥에 깐 요 · 토퍼처럼 26 cm 아래로 낮고 바닥보다 3배 넘게 많이 보인 면이면 그 면이 main 이 되지만, 바닥도 아래 단으로 세므로 비율은 맞다)
    private func estimateFloorLevels() -> (main: Float, lower: [Float])? {
        guard camYCount > 0 else { return nil }
        let camY = Float(camYSum / Double(camYCount)), bin = config.floorBinM
        let need = max(config.floorClusterMin, heightTotal / 250)
        let bins = heightBins
        let count = { (b: Int) -> Int in bins[b] ?? 0 }
        let window = { (b: Int) -> Int in count(b - 1) + count(b) + count(b + 1) }
        let reach = max(Int((config.floorLevelWindowM / bin).rounded()), 1)
        let center = { (b: Int) -> Float in
            let peak = (b - 1...b + 2).max { count($0) < count($1) } ?? b
            let sum = (peak - 1...peak + 1).reduce(Float(0)) { $0 + Float(count($1)) * (Float($1) + 0.5) * bin }
            return sum / Float(max(window(peak), 1))
        }
        var lowerCandidates: [Float] = []
        for b in bins.keys.sorted() {
            let y = (Float(b) + 0.5) * bin
            if y < camY - config.floorMaxBelowCamM { continue }      // 너무 낮음 = 잡음
            if y > camY - config.floorMinBelowCamM { break }         // 바닥이라기엔 너무 높음
            guard window(b) >= need else { continue }
            if (b + 1...b + reach).contains(where: { window($0) > 3 * window(b) }) {
                lowerCandidates.append(center(b))                    // 더 큰 바닥이 바로 위에 있음 → 아래 단
                continue
            }
            let main = center(b)
            var lower: [Float] = []
            for y in lowerCandidates where main - y >= 0.06 && main - y <= config.floorLevelWindowM {
                if !lower.contains(where: { abs($0 - y) < 0.04 }) { lower.append(y) }
            }
            return (main, lower)
        }
        return nil
    }

    // MARK: 천장 (LiDAR)

    /// 걸어온 길 위의 천장을 찍은 곳(천장 사진을 찍은 자리 ± ceilingPassRadiusM)의 비율. 바닥(floorCoverage)과 같은 방식.
    /// LiDAR 점이 없거나 아직 걸은 곳이 적으면 nil, 천장 높이를 아직 못 찾았으면 0
    var ceilingCoverage: Double? {
        guard hasDepth, walked.count >= config.floorMinWalkedCells else { return nil }
        guard ceilingY != nil else { return 0 }
        let passed = ceilingPassed
        let covered = walked.reduce(0) { $0 + (passed.contains($1) ? 1 : 0) }
        return Double(covered) / Double(walked.count)
    }

    /// 지금 천장 추정으로 저장한 프레임마다 천장 점 비율 (frameId → 비율). 촬영을 끝낼 때 poses.json 의 ceilingShare 로 쓴다
    func ceilingShares() -> [Int: Double] {
        guard ceilingY != nil else { return [:] }
        var out: [Int: Double] = [:]
        for frame in savedFrames where frame.id >= 0 { out[frame.id] = ceilingShare(frame.heights, samples: frame.samples) }
        return out
    }

    private func ceilingShare(_ heights: [Float], samples: Int) -> Double {
        guard let c = ceilingY else { return 0 }
        let tol = config.ceilingTolM
        let n = heights.reduce(0) { acc, y in acc + (abs(y - c) < tol ? 1 : 0) }
        return Double(n) / Double(max(samples, 1))
    }

    /// 방금 넣은 프레임까지 반영해 천장 높이를 다시 추정하고, 천장 사진이면 찍은 자리 주변을 '천장을 찍은 곳' 으로 표시한다
    private mutating func updateCeiling() {
        if let level = estimateCeilingLevel() { ceilingY = level }       // 못 찾으면 이전 추정을 그대로 둔다
        guard let c = ceilingY else { return }
        let reset = config.ceilingResetM
        let moved = countedCeiling.map { abs($0 - c) > reset } ?? true
        if moved {                                                       // 처음 찾았거나 크게 바뀜 → 보관한 프레임으로 다시 센다
            countedCeiling = c
            ceilingPassed = []
            ceilingPhotos = 0
            let frames = savedFrames.dropLast()
            for frame in frames { markCeilingPhoto(frame.heights, samples: frame.samples, cam: frame.cam, pitch: frame.pitch) }
        }
        if let last = savedFrames.last {
            markCeilingPhoto(last.heights, samples: last.samples, cam: last.cam, pitch: last.pitch)
        }
    }

    /// 천장이 화면(LiDAR 격자)의 25% 이상이고 폰을 위로 들고 찍은 프레임이면 찍은 자리 주변을 '천장을 찍은 곳' 으로 표시한다
    private mutating func markCeilingPhoto(_ heights: [Float], samples: Int, cam: SIMD3<Float>, pitch: Float) {
        guard let c = ceilingY, pitch >= config.lookingUpDeg, c - cam.y > 0.3,
              ceilingShare(heights, samples: samples) >= config.ceilingLookShare else { return }
        ceilingPhotos += 1
        for cell in Self.cells(around: SIMD2(cam.x, cam.z), radius: config.ceilingPassRadiusM, cell: config.floorCellM) {
            ceilingPassed.insert(cell)
        }
    }

    /// 천장 = 카메라 위쪽에서 '점이 많이 모인' 가장 높은 높이. 벽 점은 천장에서 끝나므로 맨 위가 천장이고, 옷장 · 선반 윗면은 천장보다 낮아 걸러진다.
    /// 바로 아래 25 cm 안에 3배 넘게 큰 수평면이 있으면(채광창 · 다락 · 우물천장의 높은 부분) 그 아래 면을 천장으로 본다
    private func estimateCeilingLevel() -> Float? {
        guard camYCount > 0 else { return nil }
        let camY = Float(camYSum / Double(camYCount)), bin = config.floorBinM
        let need = max(config.floorClusterMin, heightTotal / 250)
        let bins = heightBins
        let count = { (b: Int) -> Int in bins[b] ?? 0 }
        let window = { (b: Int) -> Int in count(b - 1) + count(b) + count(b + 1) }
        let reach = max(Int((config.floorLevelWindowM / bin).rounded()), 1)
        let center = { (b: Int) -> Float in
            let peak = (b - 2...b + 1).max { count($0) < count($1) } ?? b
            let sum = (peak - 1...peak + 1).reduce(Float(0)) { $0 + Float(count($1)) * (Float($1) + 0.5) * bin }
            return sum / Float(max(window(peak), 1))
        }
        for b in bins.keys.sorted(by: >) {
            let y = (Float(b) + 0.5) * bin
            if y > camY + config.ceilingMaxAboveCamM { continue }      // 너무 높음 = 잡음
            if y < camY + config.ceilingMinAboveCamM { break }         // 천장이라기엔 너무 낮음
            guard window(b) >= need else { continue }
            if (b - reach...b - 1).contains(where: { window($0) > 3 * window(b) }) { continue }   // 바로 아래에 더 큰 면 → 이쪽은 높은 틈
            return center(b)
        }
        return nil
    }

    /// 천장 단계(첫 바퀴를 마쳤고, 바닥 단계도 마쳤고, 천장이 hint 기준 미만)를 안내하는 동안 천장 비율이 ceilingStallS 초 안 늘면 포기한다.
    /// 천장이 LiDAR 로 안 잡히거나(어둡고 반들반들한 · 아주 높은 · 비스듬한 천장) 사진을 찍어도 안 차는 방에서 같은 안내를 계속하지 않게 — 한 번 포기하면 이번 촬영에서는 다시 안내하지 않는다.
    /// (안내 문구의 순서 '바닥 → 천장' 은 FrameSampler.hint 와 같게 둔다)
    private mutating func updateCeilingAsk(_ s: Sample) {
        let loopDone = s.directionsCovered >= 0.999 && spanM >= Double(config.loopSpanM)
        let floorDone = floorCoverage.map { $0 >= config.floorHintBelow } ?? true
        guard checksWalking, s.tracking == .normal, !ceilingGaveUp, loopDone, floorDone,
              let cov = ceilingCoverage, cov < config.ceilingHintBelow else {
            ceilingBestAt = nil                                          // 안내 중이 아님 → 다음에 안내를 시작할 때 처음부터 센다
            return
        }
        guard let since = ceilingBestAt else {                           // 안내를 시작한 순간
            ceilingBest = cov
            ceilingBestAt = s.time
            return
        }
        if cov > ceilingBest + config.ceilingProgress {
            ceilingBest = cov
            ceilingBestAt = s.time
        } else if s.time - since >= config.ceilingStallS - Self.eps {
            ceilingGaveUp = true
            ceilingBestAt = nil
        }
    }

    /// 카메라가 지나간 자리 ± walkRadiusM 의 칸 = 걸어온 길
    private mutating func markWalked(_ xz: SIMD2<Float>) {
        for c in Self.cells(around: xz, radius: config.walkRadiusM, cell: config.floorCellM) { walked.insert(c) }
    }

    /// 점 xz 에서 radius 안에 중심이 있는 칸들
    static func cells(around xz: SIMD2<Float>, radius r: Float, cell: Float) -> [Cell] {
        let ix = Int32((xz.x / cell).rounded(.down)), iz = Int32((xz.y / cell).rounded(.down))
        let reach = Int32((r / cell).rounded(.up))
        var out: [Cell] = []
        for dx in -reach...reach {
            for dz in -reach...reach {
                let c = Cell(x: ix + dx, z: iz + dz)
                let center = SIMD2((Float(c.x) + 0.5) * cell, (Float(c.z) + 0.5) * cell)
                if simd_distance(center, xz) <= r { out.append(c) }
            }
        }
        return out
    }

    /// 카메라가 수평선보다 얼마나 아래를 보는지 (도, 음수 = 아래)
    static func pitchDeg(_ T: simd_float4x4) -> Float {
        asin(min(max(-T.columns.2.y, -1), 1)) * 180 / .pi
    }

    private mutating func debounce(_ now: Set<CaptureAlert>, at t: Double) {
        for a in CaptureAlert.allCases {
            if now.contains(a) {
                offSince[a] = nil
                let since = onSince[a] ?? t
                onSince[a] = since
                if t - since >= a.onDelay - Self.eps { active.insert(a) }
            } else {
                onSince[a] = nil
                guard active.contains(a) else { continue }
                let since = offSince[a] ?? t
                offSince[a] = since
                if t - since >= a.offDelay - Self.eps {
                    active.remove(a)
                    offSince[a] = nil
                }
            }
        }
    }

    // MARK: 수학

    static func rotation(_ T: simd_float4x4) -> simd_float3x3 {
        simd_float3x3(T.columns.0.xyz, T.columns.1.xyz, T.columns.2.xyz)
    }

    /// 회전 행렬 → 회전 벡터 (축 × 각도, 라디안). 가장 짧은 쪽 회전
    static func rotationVector(_ r: simd_float3x3) -> SIMD3<Float> {
        var q = simd_quatf(r)
        if q.real < 0 { q = simd_quatf(real: -q.real, imag: -q.imag) }
        let n = simd_length(q.imag)
        guard n > 1e-7 else { return .zero }
        return q.imag / n * (2 * atan2(n, q.real))
    }
}

/// 가구 촬영 진행 (11.20). 카메라가 바라본 선들이 모이는 점으로 가구 가운데를 어림하고, 그 둘레를 몇 도나 이어서 돌았는지 ·
/// 위에서 내려다본 사진이 몇 장인지 센다. 예전에는 카메라가 바라보는 방향 12개를 다 채워야(한 바퀴) 원이 찼는데,
/// 벽에 붙은 가구는 한 바퀴를 돌 수 없어서 아무리 찍어도 12/12 가 안 됐다 → 반 바퀴(180°)를 이어서 돌기 + 위에서 내려다보기를 목표로 했다.
/// 11.21 (AI 팀: 가구를 화면 가운데 두고 한 바퀴): 반 바퀴만 돌아도 원이 차서 혼자 서 있는 가구도 반 바퀴에서 멈췄다 → 목표를 다시 한 바퀴(360°,
/// 15° 한 칸은 놓쳐도 됨)로. 벽에 붙은 가구는 반 바퀴(wallArcDeg)를 넘기면 '여기서 끝내도 돼요' 라고 안내한다 (원은 다 차지 않는다).
/// 11.22 (실제 촬영본: "360도 돌아도 안 채워진다"): 둘레를 카메라 위치의 15° 칸 대신 **사진이 바라본 방향**으로 재고, 이웃한 사진이 45° 까지 벌어져도
/// 이어진 것으로 본다 (viewAngles · measure). 아직 안 찍힌 쪽이 왼쪽인지 오른쪽인지도 알려 준다 (turn)
/// 11.30 (AI 팀, 실제 의자 촬영본 e9216910): 위에서 내려다본 사진만으로는 만든 모양이 틀어진다(좌석이 8 cm 낮게 나오고 크기 검사가 통과/거절 경계).
/// 그 촬영본은 사진 127장 중 114장이 내려다본 것이었는데 한 바퀴로 쳐 줬다 → 둘레(한 바퀴)는 **옆모습**(가구 가운데를 sideMaxElevationDeg 이하 높이에서 본 사진)만으로 센다.
/// 폰을 높이 든 채로 돌면 '폰을 낮춰 옆모습을' 이라고 안내하고, 위에서 내려다보기는 한 바퀴를 마친 뒤에 따로 센다 (topShots)
struct ObjectOrbitTracker {
    struct Config {
        var binDeg: Double = 15              // 사진 한 장이 덮는 폭 (그 방향 ±7.5°)
        var maxGapDeg: Double = 45           // 이웃한 사진의 방향이 이만큼까지 벌어져도 이어진 것으로 본다 (흔들려서 몇 장이 빠져도 끊기지 않게)
        var targetArcDeg: Double = 360       // 한 바퀴 (AI 팀 11.21)
        var wallArcDeg: Double = 180         // 벽에 붙어 다 못 돌 때 이만큼 돌았으면 끝내도 된다고 안내 (벽 쪽 깊이는 AI 쪽에서도 확인되지 않음)
        var enoughArcDeg: Double { targetArcDeg - binDeg }
        var topElevationDeg: Double = 35     // 가구 가운데를 이보다 위에서 내려다본 사진
        var topShotsWanted = 8
        var nearM: Float = 0.5, farM: Float = 3.5   // 너무 가깝거나 멀면 안내
        var warmupFrames = 8                 // 가운데를 어림하기 전에 모을 프레임
        var minCenterDistM: Float = 0.3      // 가운데에서 이보다 가까운 사진은 둘레로 세지 않는다 (제자리에서 돌기만 하면 가운데 = 카메라 자리가 된다)
        var maxAimMissM: Float = 0.75        // 바라보는 선이 가운데에서 이보다 멀리 지나가면 가구를 찍은 사진이 아니다
        var sideMaxElevationDeg: Double = 30 // 옆모습: 가구 가운데를 이보다 낮은 높이 각도에서 본 사진만 둘레로 센다 (0° = 옆에서 수평, 90° = 바로 위).
                                             // 의자 좌석 높이에서 1~2 m 떨어지면 0~15°, 서서 2 m 떨어지면 29°, 서서 1 m 면 48° (AI 팀 11.30)
        var sparseGapDeg: Double = 25        // 한 바퀴를 채웠어도 이웃한 사진이 이보다 벌어진 곳이 있으면 '한 바퀴 더 돌면 좋다' 고 덧붙인다
    }

    /// 가구를 바라본 사진들이 가구 둘레를 얼마나 덮었는지
    struct Coverage: Equatable {
        /// from 방향에서 각도가 커지는 쪽으로 to 까지 사진이 없다 (to > from, to 는 180 을 넘을 수 있다)
        struct Gap: Equatable { var from: Double; var to: Double }
        var arcDeg = 0.0                     // 이어서 덮은 가장 긴 구간 (도, 0…360)
        var gaps: [Gap] = []                 // 사진이 없는 구간 (maxGapDeg 보다 넓은 것만)
        var largestGapDeg = 360.0            // 이웃한 사진 사이의 가장 넓은 간격 (도)
    }

    /// 아직 사진이 없는 쪽으로 가려면 (가구를 바라보고 섰을 때) 어느 쪽으로 돌아야 하는지. here = 지금 서 있는 쪽이 비어 있다
    enum Turn: Equatable { case left, right, here }

    var config = Config()
    private var A = simd_double3x3()         // Σ (I − d dᵀ) + 작은 정규화
    private var b = SIMD3<Double>()
    private(set) var positions: [SIMD3<Float>] = []
    private var forwards: [SIMD3<Float>] = []        // positions 와 같은 순서 (단위 벡터)
    private(set) var center: SIMD3<Float>?

    /// 저장한 프레임의 카메라 자세. 바라보는 선(위치 p, 방향 d)에 가장 가까운 점 = 가구 가운데
    mutating func add(camera T: simd_float4x4) {
        let p = T.columns.3.xyz, f = -T.columns.2.xyz
        guard simd_length(f) > 1e-6 else { return }
        let unit = simd_normalize(f)
        let d = SIMD3<Double>(unit), pd = SIMD3<Double>(p)
        let M = matrix_identity_double3x3 - simd_double3x3(columns: (d * d.x, d * d.y, d * d.z))
        let lam = 0.02                                   // 거의 나란한 선만 있을 때 풀이가 튀지 않게 1.5 m 앞 점으로 살짝 당긴다
        A += M + matrix_identity_double3x3 * lam
        b += M * pd + (pd + d * 1.5) * lam
        positions.append(p)
        forwards.append(unit)
        if positions.count >= config.warmupFrames, abs(A.determinant) > 1e-9 {
            center = SIMD3<Float>(A.inverse * b)
        }
    }

    /// 가구 가운데를 바라본 높이 각도 (도): 0 = 옆에서 수평으로, 90 = 바로 위에서 (음수 = 아래에서 올려다봄)
    static func elevationDeg(_ p: SIMD3<Float>, _ c: SIMD3<Float>) -> Double {
        let h = Double(p.y - c.y), r = Double(simd_length(SIMD2<Float>(p.x - c.x, p.z - c.z)))
        return atan2(h, r) * 180 / .pi
    }

    /// 옆모습 사진마다(가구 가운데를 sideMaxElevationDeg 이하에서 바라봄), 가구에서 카메라 쪽을 본 수평 방향 (도, −180…180) = 바라보는 방향의 반대.
    /// 11.22 까지는 카메라 위치를 가운데에서 잰 각도를 15° 칸에 넣었다. 좁은 방에서 가구 30~50 cm 위에 폰을 들고 돌면 (실제 촬영본 e9216910)
    /// 어림한 가운데가 5 cm 만 움직여도 칸이 다시 나뉘어 진행 각도가 135° → 75° → 285° → 195° 로 오르내렸고, 흔들려서 빠진 사진 때문에
    /// 15° 칸 하나만 비어도 끊겼다. 바라보는 방향은 가운데가 바뀌어도 그대로라 한번 찍은 방향은 계속 남는다
    private func viewAngles() -> [Double] {
        guard let c = center else { return [] }
        var out: [Double] = []
        out.reserveCapacity(positions.count)
        for i in positions.indices {
            let p = positions[i], f = forwards[i]
            guard Self.elevationDeg(p, c) <= config.sideMaxElevationDeg else { continue }         // 위에서 내려다본 사진 (옆모습이 아님)
            guard simd_length(SIMD2<Float>(f.x, f.z)) > 1e-3 else { continue }                    // 바로 아래 · 위를 봄 (수평 방향이 없음)
            let v = c - p
            guard simd_length(v) >= config.minCenterDistM else { continue }                       // 제자리에서 돌기
            let along = simd_dot(v, f)
            guard along > 0, simd_length(v - f * along) <= config.maxAimMissM else { continue }   // 가구 쪽을 보고 있지 않음
            out.append(Double(atan2(-f.z, -f.x)) * 180 / .pi)
        }
        return out
    }

    /// 방향들(도)이 덮은 구간. 이웃 사이가 maxGap 이하면 이어진 것으로 보고, 이어진 구간의 양 끝에 pad/2 씩 더한다
    static func measure(_ angles: [Double], maxGap: Double, pad: Double) -> Coverage {
        let a = angles.sorted()
        guard let first = a.first else { return Coverage() }
        var gaps: [Coverage.Gap] = []
        var largest = 0.0
        for i in a.indices {
            let next = i + 1 < a.count ? a[i + 1] : first + 360
            largest = max(largest, next - a[i])
            if next - a[i] > maxGap { gaps.append(.init(from: a[i], to: next)) }
        }
        guard !gaps.isEmpty else { return Coverage(arcDeg: 360, gaps: [], largestGapDeg: largest) }
        var best = 0.0
        for k in gaps.indices {                              // 한 빈 구간의 끝(to)부터 다음 빈 구간의 시작(from)까지가 이어진 구간
            var run = gaps[(k + 1) % gaps.count].from - gaps[k].to
            if k == gaps.count - 1 { run += 360 }
            best = max(best, run)
        }
        return Coverage(arcDeg: min(360, best + pad), gaps: gaps, largestGapDeg: largest)
    }

    var coverage: Coverage { Self.measure(viewAngles(), maxGap: config.maxGapDeg, pad: config.binDeg) }

    /// 옆모습으로 가구 둘레를 이어서 돈 각도 (도, 0…360). 가운데를 아직 모르면 0
    var arcDeg: Double { coverage.arcDeg }

    /// 둘레로 센 옆모습 사진 수 (meta.json objectOrbit.sideShots)
    var sideShots: Int { viewAngles().count }

    /// 지금 카메라에서, 아직 사진이 없는 가장 가까운 쪽. 한 바퀴를 다 덮었으면 nil.
    /// 가구를 보고 왼쪽으로 옮기면 방향 각도가 커진다 (위에서 보면 시계 방향) → 빈 구간의 시작(from)에 먼저 닿고, 오른쪽으로 옮기면 끝(to)에 닿는다
    func turn(camera T: simd_float4x4) -> Turn? {
        let gaps = coverage.gaps
        let f = -T.columns.2.xyz
        guard !gaps.isEmpty, simd_length(SIMD2<Float>(f.x, f.z)) > 1e-3 else { return nil }
        let now = Double(atan2(-f.z, -f.x)) * 180 / .pi
        func wrap(_ x: Double) -> Double {
            let r = x.truncatingRemainder(dividingBy: 360)
            return r < 0 ? r + 360 : r
        }
        var best: (turn: Turn, deg: Double)?
        for g in gaps {
            let into = wrap(now - g.from)                    // 빈 구간의 시작에서 지금 방향까지
            if into > 0, into < g.to - g.from { return .here }
            let left = wrap(g.from - now), right = wrap(now - g.to)
            if left < (best?.deg ?? .infinity) { best = (.left, left) }
            if right < (best?.deg ?? .infinity) { best = (.right, right) }
        }
        return best?.turn
    }

    /// 가구 가운데를 topElevationDeg 보다 위에서 내려다본 사진 수
    var topShots: Int {
        guard let c = center else { return 0 }
        return positions.filter { Self.elevationDeg($0, c) >= config.topElevationDeg }.count
    }

    var done: Bool { arcDeg >= config.enoughArcDeg && topShots >= config.topShotsWanted }

    /// 진행 원 (0…1): 둘레 75 % + 위에서 내려다보기 25 %
    var progress: Double {
        min(1, arcDeg / config.enoughArcDeg) * 0.75 + min(1, Double(topShots) / Double(max(1, config.topShotsWanted))) * 0.25
    }

    /// 화면 아래 안내 문구
    func hint(tracking: TrackingState, camera: simd_float4x4) -> String {
        switch tracking {
        case .none: return "카메라를 천천히 움직여 가구를 비춰 주세요"
        case .limited: return "위치를 잡는 중이에요. 천천히 움직여 주세요"
        case .normal: break
        }
        guard let c = center else { return "가구를 화면 가운데에 두고, 1~2 m 떨어져 옆에서(의자는 좌석 높이쯤) 비춰 주세요" }
        let dist = simd_distance(camera.columns.3.xyz, c)
        if dist < config.nearM { return "조금 뒤로 물러나 가구 전체가 화면에 들어오게 해 주세요" }
        if dist > config.farM { return "가구에 조금 더 다가가 주세요 (1~2 m)" }
        let cover = coverage, top = topShots
        let arc = cover.arcDeg
        let turned = "\(Int(arc.rounded()))°/\(Int(config.targetArcDeg))°", looked = "\(top)/\(config.topShotsWanted)"
        if arc < config.wallArcDeg {
            // 높이 든 채로 돌면 사진이 둘레로 세지지 않는다 (위에서 내려다본 사진). 반 바퀴를 넘긴 뒤에는 벽에 붙은 가구라
            // 내려다보라고 할 수도 있어서 여기서만 낮추라고 한다
            if Self.elevationDeg(camera.columns.3.xyz, c) > config.sideMaxElevationDeg {
                return "폰을 낮춰 가구 옆모습을 비춰 주세요. 의자는 좌석 높이쯤이에요 (\(turned))"
            }
            return "가구를 화면 가운데에 두고 둘레를 옆으로 천천히 돌아 주세요 (\(turned))"
        }
        if arc < config.enoughArcDeg {                       // 반 바퀴는 넘었고 한 바퀴는 아직 (벽에 붙은 가구면 여기까지)
            let side = turn(camera: camera)
            if side == .here {
                return "이쪽이 아직 안 찍혔어요. 천천히 움직이며 찍어 주세요 (\(turned))"
                    + (top < config.topShotsWanted ? ". 위에서 내려다본 사진도 필요해요 (\(looked))" : "")
            }
            let go = side == .left ? "아직 안 찍힌 쪽이 있어요. 왼쪽으로 더 돌아 주세요"
                : side == .right ? "아직 안 찍힌 쪽이 있어요. 오른쪽으로 더 돌아 주세요" : "한 바퀴를 마저 돌아 주세요"
            return "\(go) (\(turned)). "
                + (top < config.topShotsWanted ? "벽에 붙어 못 돌면 폰을 높이 들어 위에서 내려다봐 주세요 (\(looked))" : "벽에 붙어 못 돌면 여기서 끝내도 돼요")
        }
        if top < config.topShotsWanted {
            return "이제 폰을 높이 들어 위에서 내려다보며 가구를 비춰 주세요 (\(looked))"
        }
        return cover.largestGapDeg > config.sparseGapDeg
            ? "충분합니다. 종료할 수 있어요 (천천히 한 바퀴 더 돌면 사진이 촘촘해져 더 정확해요)"
            : "충분합니다. 종료할 수 있어요"
    }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension simd_float4x4 {
    /// JSON 용 row-major 4×4 (simd 는 column-major: self[col][row])
    var rowMajor: [[Double]] {
        (0..<4).map { r in (0..<4).map { c in Double(self[c][r]) } }
    }
}
