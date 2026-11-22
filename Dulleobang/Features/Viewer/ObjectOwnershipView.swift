import SwiftUI

// 입주 상태 (명세 v1 방식)
//  - 가구 구분: 매물을 올린 중개사가 인식된 가구마다 "개인 가구(이사 때 빠짐) / 임대 옵션(남음)" 을 정한다 → ObjectOwnershipView
//  - 가구 빼 보기: 매물을 보는 사람(임차인 · 중개사)이 개인 가구를 하나씩 켜고 꺼서 3D 에서 빼 본다 → FurnitureRemovalView
//    (서버에 입주 상태를 만들지 않는다, 11.20. 예전에 만든 입주 상태는 "입주 예상 보기"로 열 수 있다)
//  입주 상태는 매물에 붙지 않고 만든 사람만 볼 수 있다. 다른 사람이 만든 입주 상태는 보이지 않는다.

/// 중개사(매물 등록자): 가구 구분만 한다.  PATCH /listings/{id}/objects {objects:[{objectId, ownershipType}]}
struct ObjectOwnershipView: View {
    let listingId: String
    let objectsVersion: Int?                            // 연 시점의 구분 버전 (If-Match)
    let onPreview: (String, String?) -> Void            // 3D 뷰어 색 미리보기
    let onSaved: (String) -> Void                       // 저장 결과 문구 (토스트)
    let onStale: (String) -> Void                       // 그 사이 다른 곳에서 구분이 바뀜(412) → 닫고 새로 불러온다
    let names: [String: String]                         // 가구 이름 (같은 이름이 둘이면 번호: 수납장 1 · 수납장 2)
    @ObservedObject var shots: ObjectShots              // 가구마다 방 안에서 비춘 그림

    @State private var objects: [SceneObject]
    /// 개인 가구로 정한 가구를 내 가구에도 넣기 (내가 쓰는 가구를 촬영한 경우. 인증 중개사의 매물이면 처음엔 끔)
    @State private var addToMine: Bool
    @State private var saving = false
    @State private var error: String?
    @State private var zoom: ShotZoom?
    @Environment(\.dismiss) private var dismiss

    init(listingId: String, objects: [SceneObject], objectsVersion: Int?,
         names: [String: String], shots: ObjectShots, addToMineByDefault: Bool = true,
         onPreview: @escaping (String, String?) -> Void, onSaved: @escaping (String) -> Void,
         onStale: @escaping (String) -> Void) {
        self.listingId = listingId
        _addToMine = State(initialValue: addToMineByDefault)
        self.objectsVersion = objectsVersion
        self.names = names
        _shots = ObservedObject(wrappedValue: shots)
        self.onPreview = onPreview
        self.onSaved = onSaved
        self.onStale = onStale
        // 서버가 미분류를 "UNKNOWN" 으로 주든 null 로 주든 화면에서는 nil(미분류)로 다룬다.
        // 고를 수 없는 고정 설비는 목록 맨 아래로 (나머지는 3D 라벨 번호 순서 그대로)
        let all = objects.map { o in
            var o = o
            if o.isUnclassified { o.ownershipType = nil }
            return o
        }
        _objects = State(initialValue: all.filter { !$0.isFixture } + all.filter(\.isFixture))
    }

    /// 고정 설비는 구분을 못 바꾸므로 미분류로 세지 않는다
    private var unclassified: Int { objects.filter { $0.isUnclassified && !$0.isFixture }.count }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($objects) { $obj in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                ObjectShotThumb(image: shots.images[obj.objectId]) { showZoom(obj) }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(name(obj)).font(.subheadline.weight(.semibold))
                                    Text(Fmt.dims(obj.dimensions)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            if obj.isFixture {
                                // 서버가 뺄 수 없다고 정한 가구(고정 설비): 무엇으로 정해도 남으므로 고르지 못하게 고정한다
                                Label("고정 설비 · 입주할 때도 그대로 남아요", systemImage: "lock.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                            } else {
                                Picker("구분", selection: $obj.ownershipType) {
                                    Text("미분류").tag(String?.none)
                                    Text("개인 가구 (빠짐)").tag(String?.some("PERSONAL"))
                                    Text("임대 옵션 (남음)").tag(String?.some("RENTAL_OPTION"))
                                }
                                .pickerStyle(.segmented)
                                .disabled(saving)
                                .onChange(of: obj.ownershipType) { _, new in onPreview(obj.objectId, new) }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("인식된 가구 \(objects.count)개")
                } footer: {
                    Text("개인 가구로 정한 가구는 매물을 보는 사람이 ‘가구 빼 보기’에서 빼 볼 수 있습니다. 임대 옵션과 미분류 가구는 입주할 때도 그대로 남는 것으로 보여요. 고정 설비(서버가 뺄 수 없다고 정한 가구)는 구분을 바꿀 수 없습니다.")
                }

                Section {
                    Toggle("개인 가구를 내 가구에도 넣기", isOn: $addToMine)
                        .tint(DB.accent)
                } footer: {
                    Text("내가 쓰는 가구를 개인 가구로 정해 저장하면 내 가구에도 들어가서, 다른 매물에 실제 크기로 놓아 볼 수 있어요. 전 세입자의 가구를 구분할 때는 끄세요.")
                }

                Section {
                    Button {
                        Task { await save() }
                    } label: {
                        HStack {
                            Spacer()
                            if saving { ProgressView() } else { Text("구분 저장") }
                            Spacer()
                        }
                    }
                    .disabled(saving)
                    if unclassified > 0 {
                        Text("미분류 \(unclassified)개는 아무도 뺄 수 없습니다").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("가구 구분")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
            .errorAlert($error)
            .sheet(item: $zoom) { z in ObjectShotZoomView(zoom: z) }
        }
    }

    private func name(_ o: SceneObject) -> String { names[o.objectId] ?? Fmt.objectLabel(o.category) }

    private func showZoom(_ o: SceneObject) {
        if let image = shots.images[o.objectId] { zoom = ShotZoom(id: o.objectId, name: name(o), image: image) }
    }

    /// 구분을 저장한 뒤: 켜 두었으면 개인 가구(고정 설비 제외)를 내 가구로 가져온다. 결과는 토스트 문구로
    private func addPersonalToMine() async -> String {
        let mine = objects.filter(\.canRemove)
        guard addToMine, !mine.isEmpty else { return "가구 구분을 저장했습니다" }
        do {
            try await FurnitureAPI.importFromSpace(listingId: listingId, objects: mine, names: names)
            return "가구 구분을 저장했고, 개인 가구 \(mine.count)개를 내 가구에 넣었습니다"
        } catch let e as APIError where [404, 405, 501].contains(e.status) {
            return "가구 구분은 저장했어요. 내 가구에 넣는 기능은 아직 서버에 없어요"
        } catch {
            return "가구 구분은 저장했어요. 내 가구에는 넣지 못했습니다 (\(error.userMessage))"
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await ListingAPI.patchObjects(listingId, objects.map {
                .init(objectId: $0.objectId, ownershipType: $0.ownershipType ?? "UNKNOWN")
            }, objectsVersion: objectsVersion)
            onSaved(await addPersonalToMine())
            dismiss()
        } catch let e as APIError where e.status == 412 {
            // 다른 기기에서 먼저 구분을 바꿈: 덮어쓰지 않고 닫은 뒤 새로 불러온다
            onStale("그 사이 다른 곳에서 가구 구분이 바뀌었습니다. 다시 열어 확인해 주세요")
            dismiss()
        } catch {
            if error.isCancellation { return }
            self.error = error.userMessage
        }
    }
}

/// 가구 빼 보기: 전 세입자의 개인 가구를 하나씩 켜고 끈다 (켜짐 = 방에 있음, 꺼짐 = 3D 에서 뺀다, 11.20).
/// 서버에 보내지 않고 이 기기의 3D 에서만 바꿔 본다. 스캔(리콘)에는 가구가 모두 들어 있으므로 처음에는 모두 켜져 있고,
/// 창을 닫아도 끈 가구는 계속 빠져 있다 (다시 열면 끈 그대로)
struct FurnitureRemovalView: View {
    let objects: [SceneObject]
    let names: [String: String]
    @ObservedObject var shots: ObjectShots
    let onChange: ([String]) -> Void                    // 끈(뺀) 가구 → 3D 에서 숨긴다

    @State private var zoom: ShotZoom?
    @State private var off: Set<String>

    /// removed: 지금 3D 에서 빠져 있는 가구 (지난번에 끈 것 · 보고 있는 입주 예상에서 빠진 것). 처음이면 없음 → 모두 켜짐
    init(objects: [SceneObject], removed: [String], names: [String: String], shots: ObjectShots,
         onChange: @escaping ([String]) -> Void) {
        self.objects = objects
        self.names = names
        _shots = ObservedObject(wrappedValue: shots)
        self.onChange = onChange
        _off = State(initialValue: Set(objects.filter(\.canRemove).map(\.objectId).filter(removed.contains)))
    }

    private var removable: [SceneObject] { objects.filter(\.canRemove) }
    /// 그대로 남는 가구. 고정 설비는 맨 아래로
    private var staying: [SceneObject] {
        let s = objects.filter { !$0.canRemove }
        return s.filter { !$0.isFixture } + s.filter(\.isFixture)
    }
    private var offIds: [String] { removable.map(\.objectId).filter { off.contains($0) } }

    var body: some View {
        NavigationStack {
            List {
                if removable.isEmpty {
                    Section {
                        Text("중개사가 개인 가구로 정한 가구가 없어서 뺄 수 있는 가구가 없습니다. 지금 보이는 모습이 입주할 때의 모습이에요.")
                            .font(.subheadline)
                    }
                } else {
                    Section {
                        ForEach(removable) { o in
                            HStack(spacing: 12) {
                                ObjectShotThumb(image: shots.images[o.objectId]) { showZoom(o) }     // 사진을 누르면 크게
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(name(o)).font(.subheadline.weight(.semibold))
                                    Text(Fmt.dims(o.dimensions)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Toggle(name(o), isOn: Binding(
                                    get: { !off.contains(o.objectId) },
                                    set: { on in if on { off.remove(o.objectId) } else { off.insert(o.objectId) } }))
                                    .labelsHidden()
                                    .tint(DB.accent)
                            }
                        }
                    } header: {
                        Text("전 세입자의 개인 가구")
                    } footer: {
                        Text("끄면 그 가구가 3D 에서 빠지고, 다시 켜면 돌아옵니다. 창을 닫아도 끈 그대로예요.")
                    }
                }

                if !staying.isEmpty {
                    Section {
                        ForEach(staying) { o in
                            HStack(spacing: 12) {
                                ObjectShotThumb(image: shots.images[o.objectId], width: 56) { showZoom(o) }
                                Text(name(o)).font(.subheadline)
                                Spacer()
                                Text(Self.reason(o)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("그대로 남는 가구")
                    }
                }
            }
            .navigationTitle("가구 빼 보기")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $zoom) { z in ObjectShotZoomView(zoom: z) }
            .onChange(of: off) { _, _ in onChange(offIds) }     // 여는 것만으로는 3D 를 바꾸지 않는다
        }
    }

    private func name(_ o: SceneObject) -> String { names[o.objectId] ?? Fmt.objectLabel(o.category) }

    private func showZoom(_ o: SceneObject) {
        if let image = shots.images[o.objectId] { zoom = ShotZoom(id: o.objectId, name: name(o), image: image) }
    }

    private static func reason(_ o: SceneObject) -> String {
        if o.isFixture { return "고정 설비" }
        if o.isRentalOption { return "임대 옵션" }
        return "미분류"
    }
}

// MARK: - 가구 사진

/// 크게 볼 가구 사진
struct ShotZoom: Identifiable {
    let id: String
    let name: String
    let image: UIImage
}

/// 가구 사진 칸: 3D 방 안에서 그 가구 쪽을 비춘 그림 (노란 상자가 그 가구). 아직 안 왔으면 빈 칸. 누르면 크게 본다
struct ObjectShotThumb: View {
    let image: UIImage?
    var width: CGFloat = 76
    var onTap: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "cube.transparent").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width * 0.75)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { if image != nil { onTap?() } }
        .accessibilityElement()
        .accessibilityLabel(image == nil ? "가구 사진 준비 중" : "가구 위치 사진, 누르면 크게 보기")
    }
}

/// 가구 사진 크게 보기
struct ObjectShotZoomView: View {
    let zoom: ShotZoom
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Image(uiImage: zoom.image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Text("노란 상자가 이 가구입니다. 3D 방 안에서 이 가구 쪽을 비춘 그림이에요.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(zoom.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
