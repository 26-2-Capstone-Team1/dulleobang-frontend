import SwiftUI

// 디자인 토큰과 공용 컴포넌트 (처음엔 StayView 데모 화면을 따랐고, 색은 둘러방 아이콘 · 지도에 맞춰 바꿈).
// 흰 배경 · 세이지 그린 포인트 · 따뜻한 베이지 회색 입력칸/선 · 굵은 한글 제목.

extension Color {
    init(rgb r: Double, _ g: Double, _ b: Double) { self.init(red: r / 255, green: g / 255, blue: b / 255) }

    /// 밝은 화면과 어두운 화면(3D 뷰어)에서 다른 값을 쓰는 색
    init(light: (Double, Double, Double), dark: (Double, Double, Double)) {
        self.init(uiColor: UIColor { t in
            let c = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
        })
    }
}

enum DB {
    // 색. 화면에서는 이 값들만 쓴다. 글자 색은 흰 바탕에서 4.5:1 이상이 되게 골랐다.
    static let accent = Color(rgb: 87, 128, 73)          // #578049 세이지 그린: 버튼, 선택, 3D 표시, 지도 핀 (흰 바탕에서 4.6:1)
    static let accentInk = Color(rgb: 74, 110, 63)       // #4A6E3F 연한 초록 바탕 위의 초록 글자 (accentSoft 위에서 5.2:1)
    static let accentSoft = Color(rgb: 237, 244, 233)    // #EDF4E9 연한 초록 바탕 (보조 버튼, 바로가기)
    static let accentLine = Color(rgb: 210, 228, 201)    // #D2E4C9 연한 초록 테두리
    static let ink = Color(rgb: 28, 28, 30)              // 본문 글자
    static let sub = Color(rgb: 111, 105, 95)            // #6F695F 따뜻한 회색 보조 글자 (흰 바탕 5.4:1, 입력칸 4.8:1)
    static let faint = Color(rgb: 179, 173, 163)         // #B3ADA3 아이콘과 자리표시 전용. 글자에는 쓰지 않는다 (2.2:1)
    static let field = Color(rgb: 243, 240, 234)         // #F3F0EA 입력칸, 칩 바탕
    static let group = Color(rgb: 248, 246, 242)         // #F8F6F2 묶음 바탕
    static let line = Color(rgb: 236, 231, 223)          // #ECE7DF 선, 테두리
    static let kakao = Color(rgb: 254, 229, 0)
    static let kakaoInk = Color.black.opacity(0.85)      // 카카오 버튼 글자 (카카오 로그인 버튼 가이드의 검정 85%)

    // 상태 색. 글자와 아이콘은 화면 밝기에 맞춰 바뀌고(…Text 없이 이름만), 흰 글자를 올리는 바탕은 Fill 을 쓴다
    static let danger = Color(light: (200, 48, 61), dark: (255, 107, 107))    // 오류, 지우기, 관심 하트 (흰 바탕 5.3:1)
    static let warning = Color(light: (166, 88, 0), dark: (255, 179, 64))     // 기다림, 덜 찍힘 (흰 바탕 5.2:1)
    static let success = Color(light: (74, 110, 63), dark: (140, 199, 122))   // 완료, 들어감 (흰 바탕 5.8:1)
    static let dangerFill = Color(rgb: 200, 48, 61)      // 흰 글자를 올리는 빨강 (5.3:1)
    static let warningFill = Color(rgb: 166, 88, 0)      // 흰 글자를 올리는 주황 (5.2:1)
    static let planDoor = Color(rgb: 166, 88, 0)         // 평면도의 문
    static let planWindow = Color(rgb: 90, 170, 230)     // 평면도의 창
    static let here = Color(rgb: 10, 132, 255)           // 촬영 지도의 내 위치

    // 3D 뷰어 (어두운 화면)
    static let night = Color(rgb: 18, 18, 18)            // 아래 도구 막대 바탕
    static let nightFill = Color.white.opacity(0.14)     // 어두운 바탕 위 버튼
    static let scrim = Color.black.opacity(0.55)         // 카메라 화면 위에 띄운 안내 뒤
    static let toast = Color.black.opacity(0.78)         // 잠깐 뜨는 알림 바탕
    static let nightSub = Color.white.opacity(0.7)       // 어두운 바탕 위 보조 글자, 고르지 않은 칸 글자, 눈높이 바
    static let photoShade = Color.black.opacity(0.3)     // 사진 위아래 그늘 (사진 위 버튼과 칩이 보이게)
    static let cameraNote = Color.white.opacity(0.94)    // 촬영 화면의 흰 표시와 짧은 알림 바탕 (Polycam 처럼 흰 바탕에 잉크 글자, 12.04)
    static let scanCover = Color(rgb: 72, 84, 214)       // #4854D6 촬영 화면에서 아직 안 찍힌 곳을 덮는 파랑 (62% 로 덮는다, Polycam 처럼, 12.04)

    /// 그림자. 지도, 사진, 3D, 카메라 화면 위에 떠 있는 것에만 쓰고 이 세 값만 쓴다 (`.dbShadow(.card)`)
    struct Shadow {
        let color: Color
        let radius: CGFloat
        let y: CGFloat
        static let card = Shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)   // 떠 있는 카드, 알림, 촬영 안내
        static let pin = Shadow(color: Color.black.opacity(0.25), radius: 4, y: 2)     // 지도 핀, 지도와 사진 위 작은 버튼
        static let bar = Shadow(color: Color.black.opacity(0.08), radius: 8, y: -2)    // 화면 아래에 붙은 막대와 시트 (위로 드리운다)
        var style: ShadowStyle { .drop(color: color, radius: radius, y: y) }
    }

    /// 간격 (padding, spacing). 이 값들만 쓴다
    enum Space {
        static let xxs: CGFloat = 2     // 위아래로 붙은 글자 줄
        static let xs: CGFloat = 4      // 아이콘과 글자, 한 묶음 안
        static let s: CGFloat = 8       // 칩 사이, 작은 묶음 사이
        static let m: CGFloat = 12      // 목록 행과 카드 안쪽
        static let l: CGFloat = 16      // 묶음 사이, 목록 화면 가장자리
        static let xl: CGFloat = 20     // 기본 화면 가장자리
        static let xxl: CGFloat = 24    // 구역 사이
        static let xxxl: CGFloat = 32   // 큰 구역 사이
        static let huge: CGFloat = 40   // 빈 화면과 불러오는 중 표시의 위아래
    }

    /// 모서리. 작은 사진 s, 버튼과 입력칸과 카드 m, 화면 위에 뜬 큰 묶음 l. 누르는 칩만 Capsule
    enum Radius {
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
    }

    /// 누르는 것의 최소 크기 (Apple HIG 44 pt)
    static let minTap: CGFloat = 44
}

extension View {
    /// 그림자는 DB.Shadow 값만 쓴다. on 이 false 면 그리지 않는다
    func dbShadow(_ s: DB.Shadow, on: Bool = true) -> some View {
        shadow(color: on ? s.color : Color.clear, radius: s.radius, x: 0, y: s.y)
    }
}

// MARK: - 로고 · 검색

/// 앱 아이콘과 같은 마크(회색빛 베이지 타일) + 앱 이름
struct LogoView: View {
    var size: CGFloat = 22
    var color: Color = DB.ink

    var body: some View {
        HStack(spacing: size * 0.32) {                      // 로고는 그림이라 글자 크기도 로고 크기를 따른다
            LogoMark().frame(width: size * 1.3, height: size * 1.3)
            Text(AppConfig.shared.brandName)
                .font(.system(size: size, weight: .heavy))
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppConfig.shared.brandName)
    }
}

/// 둘러방 마크 = 앱 아이콘(Assets › AppIcon)과 같은 그림.
/// 회색빛 베이지 타일 위에, 처음 방 큐브에 천장을 덮어 왼쪽 벽 · 천장 · 바닥이 ‘ㄷ’ 으로 이어진 흰 방 (안쪽 벽은 진한 베이지).
/// 100×100 칸 좌표. tile = false 면 타일 없이 방만 그린다(진한 바탕 위에 올릴 때).
struct LogoMark: View {
    var tile = true

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 100
            let ox = (size.width - 100 * s) / 2, oy = (size.height - 100 * s) / 2
            if tile {
                let rect = CGRect(x: ox, y: oy, width: 100 * s, height: 100 * s)
                let shape = Path(roundedRect: rect, cornerRadius: 22.37 * s, style: .continuous)
                ctx.fill(shape, with: .linearGradient(Gradient(colors: [Self.color(0xECE7DF), Self.color(0xDDD6CA)]),
                                                      startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
            }
            for face in Self.faces {
                var path = Path()
                path.addLines(stride(from: 0, to: face.xy.count, by: 2).map {
                    CGPoint(x: ox + face.xy[$0] * s, y: oy + face.xy[$0 + 1] * s)
                })
                path.closeSubpath()
                let color = Self.color(face.rgb)
                ctx.fill(path, with: .color(color))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 0.3 * s, lineJoin: .round))   // 면 사이 실금 가리기
            }
        }
        .accessibilityHidden(true)
    }

    private struct Face {
        let rgb: UInt32; let xy: [CGFloat]
        init(_ rgb: UInt32, _ xy: [CGFloat]) { self.rgb = rgb; self.xy = xy }
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(rgb: Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF))
    }

    /// 뒤에서 앞으로 그리는 순서
    private static let faces: [Face] = [
        Face(0xBEB19B, [50, 52.81, 79.45, 67.53, 79.45, 36.3, 50, 21.58]),   // 뒷벽 (ㄷ 안쪽)
        Face(0xF7F4EE, [64.72, 53.3, 75.32, 58.6, 75.32, 49.23, 64.72, 43.93]),   // 창
        Face(0xFFFFFF, [20.55, 67.53, 50, 52.81, 50, 21.58, 20.55, 36.3]),   // 왼쪽 벽
        Face(0xF8F6F1, [20.55, 67.53, 50, 52.81, 79.45, 67.53, 50, 82.25]),   // 바닥
        Face(0xE2B22A, [28.8, 64.58, 39.4, 69.88, 39.4, 63.64, 28.8, 58.34]),   // 침대 옆
        Face(0xC99A17, [39.4, 69.88, 54.12, 62.52, 54.12, 56.28, 39.4, 63.64]),   // 침대 앞
        Face(0xFFD84D, [28.8, 58.34, 43.52, 50.98, 54.12, 56.28, 39.4, 63.64]),   // 침대 위
        Face(0xFFFFFF, [39.99, 53.6, 43.52, 51.83, 52.36, 56.25, 48.82, 58.01]),   // 베개
        Face(0xEDE8DF, [16.73, 69.36, 50, 86, 50, 82.25, 16.73, 65.62]),   // 바닥 두께 (왼쪽 앞)
        Face(0xD4CBBB, [50, 86, 83.27, 69.36, 83.27, 65.62, 50, 82.25]),   // 바닥 두께 (오른쪽 앞)
        Face(0xEDE8DF, [16.73, 65.62, 20.55, 67.53, 20.55, 36.3, 16.73, 34.38]),   // 왼쪽 벽 끝
        Face(0xAC9D84, [79.45, 67.53, 83.27, 65.62, 83.27, 34.38, 79.45, 36.3]),   // 뒷벽 끝
        Face(0xEDE8DF, [16.73, 34.38, 50, 51.02, 50, 47.27, 16.73, 30.64]),   // 천장 두께 (왼쪽 앞)
        Face(0xD4CBBB, [50, 51.02, 83.27, 34.38, 83.27, 30.64, 50, 47.27]),   // 천장 두께 (오른쪽 앞)
        Face(0xFFFFFF, [16.73, 30.64, 50, 14, 83.27, 30.64, 50, 47.27]),   // 천장
    ]
}

struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    var cornerRadius: CGFloat = DB.minTap / 2
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: DB.Space.s) {
            Image(systemName: "magnifyingglass").foregroundStyle(DB.faint)
            TextField(placeholder, text: $text)
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(DB.faint)
                        .frame(width: DB.minTap, height: DB.minTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("검색어 지우기")
            }
        }
        .font(.subheadline)
        .padding(.leading, DB.Space.l)
        .padding(.trailing, text.isEmpty ? DB.Space.l : 0)
        .frame(height: DB.minTap)
        .background(DB.field, in: RoundedRectangle(cornerRadius: cornerRadius))
    }
}

// MARK: - 버튼

/// 초록 큰 버튼 ("채팅하기", "매물 등록하기", "인증 신청하기")
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.bold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(DB.accent.opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: DB.Radius.m))
    }
}

/// 연한 초록 보조 버튼 ("입주 예상 공간", "내 가구 놓아보기")
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(DB.accentInk.opacity(isEnabled ? 1 : 0.4))
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(DB.accentSoft.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: DB.Radius.m))
    }
}

/// 작은 알약 버튼. filled = 초록("매물 등록"), dark = 3D 뷰어 헤더("초기화", "평면뷰"), 기본 = 회색("전체 선택")
struct PillButtonStyle: ButtonStyle {
    var filled = false
    var dark = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.bold))
            .lineLimit(1)
            .padding(.horizontal, DB.Space.m)
            .padding(.vertical, DB.Space.s)
            .foregroundStyle(filled || dark ? Color.white : DB.ink)
            .background(background, in: Capsule())
            .frame(minHeight: DB.minTap)                    // 보이는 알약은 작아도 누르는 곳은 44 pt
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
    private var background: Color { filled ? DB.accent : (dark ? Color.white.opacity(0.16) : DB.field) }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var dbPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}
extension ButtonStyle where Self == SecondaryButtonStyle {
    static var dbSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}
extension ButtonStyle where Self == PillButtonStyle {
    static func dbPill(filled: Bool = false, dark: Bool = false) -> PillButtonStyle { PillButtonStyle(filled: filled, dark: dark) }
}

// MARK: - 입력 폼

/// 굵은 제목 + (설명) + 내용. 등록/인증 폼의 한 칸
struct FieldBlock<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.s) {
            VStack(alignment: .leading, spacing: DB.Space.xs) {
                Text(title).font(.title3.weight(.bold)).foregroundStyle(DB.ink)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(DB.sub) }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 회색 둥근 입력칸 ("입력하기")
struct DBTextField: View {
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(keyboard)
            .textInputAutocapitalization(Self.capitalization(for: keyboard))
            .autocorrectionDisabled(keyboard != .default)
            .font(.body)
            .padding(.horizontal, DB.Space.l)
            .frame(height: 50)
            .background(DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.m))
    }

    /// 이메일·URL 입력은 첫 글자 대문자 자동 변환을 끈다
    static func capitalization(for keyboard: UIKeyboardType) -> TextInputAutocapitalization {
        switch keyboard {
        case .emailAddress, .URL: return .never
        default: return .sentences
        }
    }
}

/// 둘 중 하나 고르기 ("월세 | 전세", "m² | 평"). iOS 기본 분할 컨트롤을 쓴다
struct SegmentedPills<T: Hashable>: View {
    let options: [(value: T, label: String)]
    @Binding var selection: T

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options.indices, id: \.self) { i in
                Text(options[i].label).tag(options[i].value)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// 선택 칩 (필터 · 방 종류). 선택 = 검정
struct Chip: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, DB.Space.l)
                .frame(height: 36)
                .foregroundStyle(selected ? Color.white : DB.ink)
                .background(selected ? DB.ink : DB.field, in: Capsule())
                .frame(minHeight: DB.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 체크박스 행 (옵션 선택 · 약관 동의)
struct CheckRow: View {
    let label: String
    let checked: Bool
    var bold = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DB.Space.s) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(checked ? DB.accent : DB.faint)
                Text(label)
                    .font(bold ? Font.body.weight(.bold) : Font.subheadline)
                    .foregroundStyle(DB.ink)
                Spacer(minLength: 0)
            }
            .frame(minHeight: DB.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

// MARK: - 카드 · 행

/// 마이페이지의 연회색 둥근 묶음
struct GroupCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(DB.group, in: RoundedRectangle(cornerRadius: DB.Radius.l))
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(Color.white).frame(height: 1).padding(.horizontal, DB.Space.l) }
}

/// "관심 매물 >" 같은 이동 행
struct NavRowLabel: View {
    let title: String
    var value: String? = nil
    var valueColor: Color = DB.ink
    var titleColor: Color = DB.ink
    var showsChevron = true

    var body: some View {
        HStack(spacing: DB.Space.s) {
            Text(title).foregroundStyle(titleColor)
            Spacer(minLength: DB.Space.s)
            if let value { Text(value).font(.subheadline).foregroundStyle(valueColor) }
            if showsChevron {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(DB.faint)
            }
        }
        .font(.body)
        .padding(.horizontal, DB.Space.xl)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

/// "월세        500/31" 두 칸 정보 행
struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(.subheadline).foregroundStyle(DB.sub)
                .frame(width: 112, alignment: .leading)
            Text(value).font(.subheadline).foregroundStyle(DB.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: DB.Space.s) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(DB.faint)
            Text(title).font(.headline).foregroundStyle(DB.ink)
            if let message {
                Text(message).font(.subheadline).foregroundStyle(DB.sub).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DB.Space.huge)
    }
}

// MARK: - 이미지 · 매물

/// 서버 이미지 (상대 경로도 AssetURL 로 해석). 주어진 프레임을 채우고 잘라낸다.
/// 데모 데이터 사진(bundle:// · mockfile://)은 기기 파일이라 LocalImage 로 바로 읽는다.
struct RemoteImage: View {
    let uri: String?
    var placeholderIcon = "photo"

    var body: some View {
        let url = AssetURL.resolve(uri)
        Color.clear
            .overlay {
                if let url, url.isFileURL {
                    LocalImage(url: url, placeholderIcon: placeholderIcon)
                } else {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            ImagePlaceholder(icon: placeholderIcon)
                        }
                    }
                }
            }
            .clipped()
    }
}

struct ImagePlaceholder: View {
    let icon: String
    var body: some View {
        ZStack {
            DB.field
            Image(systemName: icon).font(.title3).foregroundStyle(DB.faint)
        }
    }
}

/// 기기 안의 사진 파일 (앱 번들 · 데모 데이터). 한 번 읽은 사진은 메모리에 캐시한다.
struct LocalImage: View {
    let url: URL
    var placeholderIcon = "photo"
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    init(url: URL, placeholderIcon: String = "photo") {
        self.url = url
        self.placeholderIcon = placeholderIcon
        let cached = LocalImageCache.shared.cached(url)
        _image = State(initialValue: cached)
        _loadedURL = State(initialValue: cached == nil ? nil : url)
    }

    var body: some View {
        ZStack {
            if let image, loadedURL == url {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ImagePlaceholder(icon: placeholderIcon)
            }
        }
        .task(id: url) {
            guard loadedURL != url else { return }
            let img = await LocalImageCache.shared.load(url)
            image = img
            loadedURL = url
        }
    }
}

final class LocalImageCache {
    static let shared = LocalImageCache()
    private let cache = NSCache<NSURL, UIImage>()

    init() { cache.countLimit = 120 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let img = cached(url) { return img }
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
            return img.preparingForDisplay() ?? img             // 디코딩을 백그라운드에서 끝내 둔다
        }.value
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }
}

/// 데모 모드 표시 (홈 로고 옆. 누르면 설정)
struct DemoBadge: View {
    var body: some View {
        Text("데모")
            .font(.caption2.weight(.bold))
            .foregroundStyle(DB.accentInk)
            .padding(.horizontal, DB.Space.s)
            .padding(.vertical, DB.Space.xs)
            .background(DB.accentSoft, in: Capsule())
            .overlay(Capsule().stroke(DB.accentLine))
    }
}

/// 사진 위의 3D 표시 (카드, 목록, 지도, 채팅의 사진). 사진 위 글자는 바탕이 있어야 읽혀서 알약 모양을 쓴다.
/// 사진 밖에서는 StatusLabel("3D 공간") 을 쓴다. generating = 3D 를 만드는 중 (12.04): 초록 대신 가림막 바탕에 모래시계와
/// '3D 생성 중' (작은 사진은 compact 로 '생성 중')
struct ThreeDBadge: View {
    var generating = false
    var compact = false

    var body: some View {
        HStack(spacing: DB.Space.xxs) {
            Image(systemName: generating ? "hourglass" : "cube.fill")
            Text(generating ? (compact ? "생성 중" : "3D 생성 중") : "3D")
        }
        .font(.caption2.weight(.bold))
        .lineLimit(1)
        .fixedSize()
        .dynamicTypeSize(...(compact ? DynamicTypeSize.large : DynamicTypeSize.xLarge))   // 사진을 덮지 않게 너무 커지지 않는다
        .foregroundStyle(Color.white)
        .padding(.horizontal, DB.Space.s)
        .padding(.vertical, DB.Space.xxs)
        .background(generating ? DB.scrim : DB.accent, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(generating ? "3D 생성 중" : "3D 공간 있음")
    }
}

/// 중개사 인증을 받은 사람이 올린 매물 표시 (집주인이 직접 올린 매물에는 붙지 않는다)
struct VerifiedBrokerBadge: View {
    var compact = false
    var body: some View {
        if compact {
            Image(systemName: "checkmark.seal.fill")
                .font(.footnote.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(Color.white, DB.accent)
                .padding(DB.Space.xxs)
                .background(Color.white, in: Circle())
                .accessibilityLabel("인증 중개사")
        } else {
            StatusLabel(text: "인증 중개사", icon: "checkmark.seal.fill")
        }
    }
}

/// 상태 표시: 아이콘 + 글자, 바탕 없음 (3D 공간, LiDAR 실측, 인증 중개사, 3D 생성 상태)
struct StatusLabel: View {
    let text: String
    let icon: String
    var color: Color = DB.accentInk

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// 관심 매물 하트. framed = 상세 화면 하단의 네모 버튼, onPhoto = 사진 위 (안 눌렸으면 흰 하트 + 그림자)
struct HeartButton: View {
    let listingId: String
    var font: Font = .title2
    var framed = false
    var onPhoto = false
    @EnvironmentObject private var session: Session

    var body: some View {
        let on = session.isFavorite(listingId)
        Button {
            Task { await session.toggleFavorite(listingId) }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(font.weight(onPhoto ? .semibold : .regular))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(onPhoto && !on ? Color.white : DB.danger)
                .dbShadow(.pin, on: onPhoto)
                .frame(width: framed ? 54 : DB.minTap, height: framed ? 54 : DB.minTap)
                .background {
                    if framed {
                        RoundedRectangle(cornerRadius: DB.Radius.m).fill(Color.white)
                        RoundedRectangle(cornerRadius: DB.Radius.m).stroke(DB.line)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "관심 매물 해제" : "관심 매물 추가")
    }
}

/// 홈 2열 카드: 큰 사진(3D 표시), "월세 1000/57", "원룸, 7평, 4층", "관리비 7만, 흑석동". 하트는 ListingTile 이 사진 위에 얹는다
struct ListingCard: View {
    let listing: Listing
    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.xxs) {
            RemoteImage(uri: listing.coverUri, placeholderIcon: "house")
                .aspectRatio(4 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: DB.Radius.m))
                .overlay(alignment: .topLeading) {
                    if listing.isSpaceReady || listing.isSpaceGenerating {
                        ThreeDBadge(generating: !listing.isSpaceReady).padding(DB.Space.s)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if listing.agent?.isVerified == true { VerifiedBrokerBadge(compact: true).padding(DB.Space.s) }
                }
                .padding(.bottom, DB.Space.s)
            Text(Fmt.price(listing)).font(.callout.weight(.bold)).foregroundStyle(DB.ink).lineLimit(1)
            Text(Fmt.cardFacts(listing).ifEmpty(" ")).font(.footnote).foregroundStyle(DB.ink).lineLimit(1)
            Text(Fmt.cardSub(listing)).font(.caption).foregroundStyle(DB.sub).lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

/// 카드 + 사진 위 ♡. ♡ 는 NavigationLink 밖(겹쳐 놓기)이라 누르면 저장만 되고 상세로 넘어가지 않는다
struct ListingTile: View {
    let listing: Listing
    var body: some View {
        NavigationLink(value: AppRoute.listing(listing.listingId)) { ListingCard(listing: listing) }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                HeartButton(listingId: listing.listingId, font: .title3, onPhoto: true)
            }
    }
}

/// 최근 본 매물 (옆으로 넘기는 한 줄): 작은 사진, "월세 500/31", "상도동, 원룸"
struct ListingMiniCard: View {
    let listing: Listing
    var body: some View {
        VStack(alignment: .leading, spacing: DB.Space.xxs) {
            RemoteImage(uri: listing.coverUri, placeholderIcon: "house")
                .frame(width: 128, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
                .overlay(alignment: .topLeading) {
                    if listing.isSpaceReady || listing.isSpaceGenerating {
                        ThreeDBadge(generating: !listing.isSpaceReady).padding(DB.Space.xs)
                    }
                }
                .padding(.bottom, DB.Space.xs)
            Text(Fmt.price(listing)).font(.footnote.weight(.bold)).foregroundStyle(DB.ink).lineLimit(1)
            Text([Fmt.dong(listing.location), Fmt.roomType(listing.roomType)].filter { !$0.isEmpty }.joined(separator: ", ").ifEmpty(" "))
                .font(.caption2).foregroundStyle(DB.sub).lineLimit(1)
        }
        .frame(width: 128, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 목록 행 (지도 시트, 관심 매물, 검색 결과): 사진, "500/31", "월세, 원룸, 7평, 3층", "관리비 5만, 흑석동", 하트
struct ListingRow: View {
    static let thumb: CGFloat = 72
    let listing: Listing
    var body: some View {
        HStack(spacing: DB.Space.m) {
            NavigationLink(value: AppRoute.listing(listing.listingId)) {
                HStack(spacing: DB.Space.m) {
                    RemoteImage(uri: listing.coverUri, placeholderIcon: "house")
                        .frame(width: Self.thumb, height: Self.thumb)
                        .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
                        .overlay(alignment: .topLeading) {
                            if listing.isSpaceReady || listing.isSpaceGenerating {        // 작은 사진이라 만드는 중은 '생성 중' 만
                                ThreeDBadge(generating: !listing.isSpaceReady, compact: true).padding(DB.Space.xs)
                            }
                        }
                    VStack(alignment: .leading, spacing: DB.Space.xs) {
                        HStack(spacing: DB.Space.s) {
                            Text(Fmt.priceShort(listing)).font(.headline).foregroundStyle(DB.ink)
                            if listing.agent?.isVerified == true { VerifiedBrokerBadge() }     // 방 정보 줄에 두면 층이 잘린다
                        }
                        Text([Fmt.dealLabel(listing), Fmt.cardFacts(listing)].filter { !$0.isEmpty }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(DB.ink).lineLimit(1)
                        Text(Fmt.cardSub(listing)).font(.caption).foregroundStyle(DB.sub).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HeartButton(listingId: listing.listingId)
        }
    }
}

/// 3D 처리 상태 배지 (내 매물)
struct StatusBadge: View {
    let status: String?
    init(status: String?) { self.status = status }
    /// 실서버는 만드는 동안 상태를 NONE 으로 주고 jobId 만 붙여서 매물로 판단한다 (Listing.isSpaceGenerating)
    init(listing: Listing) { status = listing.isSpaceGenerating ? "RUNNING" : listing.space3DInfo?.status }

    var body: some View {
        let style: (text: String, icon: String, color: Color) = {
            switch status ?? "NONE" {
            case "COMPLETED": return ("3D 준비됨", "cube.fill", DB.accentInk)
            case "QUEUED", "RUNNING": return ("3D 생성 중", "hourglass", DB.warning)
            case "FAILED": return ("3D 실패", "exclamationmark.triangle.fill", DB.danger)
            default: return ("사진만", "photo", DB.sub)
            }
        }()
        StatusLabel(text: style.text, icon: style.icon, color: style.color)
    }
}

// MARK: - 줄바꿈 배치

/// 칩·태그를 폭에 맞춰 줄바꿈하며 배치
struct FlowLayout: Layout {
    var spacing: CGFloat = DB.Space.s
    var lineSpacing: CGFloat = DB.Space.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            widest = max(widest, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// FlowLayout 을 뷰처럼 쓰기 위한 래퍼: `FlowStack { Chip(...); Chip(...) }`
struct FlowStack<Content: View>: View {
    var spacing: CGFloat = DB.Space.s
    @ViewBuilder var content: Content

    var body: some View {
        let layout = FlowLayout(spacing: spacing, lineSpacing: spacing)
        layout { content }
    }
}

// MARK: - 알림

struct ToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, DB.Space.l)
            .padding(.vertical, DB.Space.m)
            .background(DB.toast, in: Capsule())
            .padding(.top, DB.Space.s)
            .transition(.opacity)
    }
}

extension View {
    /// `@State var error: String?` 를 알림으로 보여준다
    func errorAlert(_ error: Binding<String?>) -> some View {
        alert("문제가 발생했습니다", isPresented: Binding(get: { error.wrappedValue != nil },
                                                  set: { if !$0 { error.wrappedValue = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }
}

extension Error {
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let u = self as? URLError, u.code == .cancelled { return true }
        return false
    }

    var userMessage: String {
        if let api = self as? APIError { return api.displayMessage }
        if let url = self as? URLError {
            switch url.code {
            case .cannotConnectToHost, .cannotFindHost, .timedOut, .notConnectedToInternet, .networkConnectionLost:
                return "서버에 연결할 수 없습니다. 설정의 서버 주소(\(AppConfig.shared.baseURL.absoluteString))를 확인해 주세요."
            default: return url.localizedDescription
            }
        }
        if let d = self as? DecodingError {
            #if DEBUG
            return "서버 응답을 읽지 못했습니다. (\(Self.describe(d)))"
            #else
            return "서버 응답을 읽지 못했습니다. 잠시 후 다시 시도해 주세요."
            #endif
        }
        return localizedDescription
    }

    /// 서버는 422 VALIDATION_FAILED 에서 어느 칸이 틀렸는지 알려 주지 않는다. 그래서 화면이 자기 칸의 규칙(hint)을 대신 알려 준다
    func validationAwareMessage(hint: String) -> String {
        if let api = self as? APIError, api.serverCode == "VALIDATION_FAILED" { return hint }
        return userMessage
    }

    private static func describe(_ e: DecodingError) -> String {
        func path(_ ctx: DecodingError.Context) -> String {
            ctx.codingPath.map { k in k.intValue.map { "[\($0)]" } ?? k.stringValue }.joined(separator: ".")
        }
        switch e {
        case .keyNotFound(let key, let ctx):
            return "‘\(key.stringValue)’ 필드가 없습니다 (\(path(ctx)))"
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
            return "‘\(path(ctx))’ 값의 형식이 다릅니다. \(ctx.debugDescription)"
        case .dataCorrupted(let ctx):
            return ctx.debugDescription
        @unknown default:
            return "\(e)"
        }
    }
}

// MARK: - 빠른 필터 · 가구 비교 바로가기 (앱 화면 개선)

/// 검색창 아래 · 지도 위의 빠른 필터 한 줄: 3D로 보기 · 월세 · 전세 · 방 종류 (한 번 더 누르면 해제).
/// 보증금 · 월세 상한은 필터 시트에서. floating = 지도 위 (칩마다 그림자)
struct QuickFilterBar: View {
    @Binding var query: ListingQuery
    var floating = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DB.Space.s) {
                chip("3D로 보기", icon: "cube.fill", on: query.spaceOnly) { query.spaceOnly.toggle() }
                chip("월세", on: query.dealType == "MONTHLY") {
                    query.dealType = query.dealType == "MONTHLY" ? nil : "MONTHLY"
                }
                chip("전세", on: query.dealType == "JEONSE") {
                    if query.dealType == "JEONSE" {
                        query.dealType = nil
                    } else {
                        query.dealType = "JEONSE"
                        query.maxMonthly = nil
                    }
                }
                ForEach(Fmt.roomTypes.indices, id: \.self) { i in
                    let key = Fmt.roomTypes[i].key
                    chip(Fmt.roomTypes[i].label, on: query.roomType == key) {
                        query.roomType = query.roomType == key ? nil : key
                    }
                }
            }
            .padding(.horizontal, floating ? DB.Space.l : DB.Space.xl)
        }
    }

    private func chip(_ label: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DB.Space.xs) {
                if let icon { Image(systemName: icon).font(.caption2.weight(.bold)) }
                Text(label)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, DB.Space.m)
            .frame(height: 34)
            .foregroundStyle(on ? Color.white : DB.ink)
            .background(on ? DB.accent : Color.white, in: Capsule())
            .overlay(Capsule().stroke(on ? Color.clear : DB.line))
            .dbShadow(.pin, on: floating)
            .frame(minHeight: DB.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// "내 가구가 들어가는 방 찾기" 바로가기 (홈) → 가구로 매물 비교
struct CompareBanner: View {
    var title = "내 가구가 들어가는 방만 보기"
    var subtitle = "내 가구를 3D 매물에 자동으로 놓아 비교해요"

    var body: some View {
        NavigationLink(value: AppRoute.compare([])) {
            HStack(spacing: DB.Space.m) {
                Image(systemName: "sofa")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 40, height: 40)
                    .background(DB.accent, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                VStack(alignment: .leading, spacing: DB.Space.xxs) {
                    Text(title).font(.subheadline.weight(.bold)).foregroundStyle(DB.ink)
                    Text(subtitle).font(.caption).foregroundStyle(DB.sub)
                }
                Spacer(minLength: DB.Space.xs)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(DB.accentInk)
            }
            .padding(DB.Space.m)
            .background(DB.accentSoft, in: RoundedRectangle(cornerRadius: DB.Radius.m))
            .overlay(RoundedRectangle(cornerRadius: DB.Radius.m).stroke(DB.accentLine))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
