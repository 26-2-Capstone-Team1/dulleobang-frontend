import LinkPresentation
import PhotosUI
import SwiftUI

/// 내 가구 (마이페이지 › 내 가구): GET /users/me/furniture
///  + 새 가구: 웹에서 가져오기(상품 링크 → 카탈로그 3D, 없으면 대표 사진으로 3D) · 직접 촬영해서 등록 · 사진으로 추가(온라인 가구, SAM 3D)
///    · 웹 스튜디오 작업 번호로 가져오기
///  + 지우기 (DELETE /furniture/{id})
struct FurnitureListView: View {
    @State private var items: [Furniture] = []
    @State private var pending: [Sam3DPending] = []
    @State private var loading = false
    @State private var error: String?
    @State private var showWebImport = false
    @State private var showRegister = false
    @State private var showPhotoImport = false
    @State private var photoSeed: PhotoSeed?           // 웹에서 가져오기 → 상품 대표 사진으로 3D 만들기
    @State private var showManualImport = false
    @State private var openPending: Sam3DPending?
    @State private var deleting: Furniture?
    @State private var cancelling: Furniture?          // 대기열에 머문 가구 처리 작업 취소
    @State private var jobs: [String: AIJob] = [:]     // furnitureId → 진행 중인 처리 작업 (activeJobId 로 받음) · 실패한 가구의 마지막 작업
    @State private var capturing: Furniture?           // 촬영하기 · 다시 촬영

    var body: some View {
        List {
            if !loading && items.isEmpty && pending.isEmpty {
                ContentUnavailableView {
                    Label("등록된 가구가 없습니다", systemImage: "sofa")
                } description: {
                    Text("사려는 가구의 상품 링크를 붙여 넣거나 지금 쓰는 침대, 책상, 옷장을 촬영해 두면\n어느 매물에든 실제 크기로 놓아 볼 수 있어요.")
                } actions: {
                    Button("웹에서 가져오기") { showWebImport = true }
                        .buttonStyle(.borderedProminent)
                        .tint(DB.accent)
                }
                .listRowSeparator(.hidden)
            }
            if !pending.isEmpty {
                Section("사진으로 만드는 중") {
                    ForEach(pending) { p in
                        Button { openPending = p } label: { Sam3DPendingRow(pending: p) }
                            .buttonStyle(.plain)
                    }
                }
            }
            Section {
                ForEach(items) { f in
                    VStack(alignment: .leading, spacing: DB.Space.s) {
                        HStack(spacing: DB.Space.s) {
                            FurnitureRow(furniture: f, job: jobs[f.furnitureId])
                            Button { deleting = f } label: {
                                Image(systemName: "trash").font(.subheadline).foregroundStyle(DB.sub)
                                    .frame(width: DB.minTap, height: DB.minTap)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(f.label) 지우기")
                        }
                        // 등록만 하고 안 찍은 가구 · 3D 를 못 만든 가구 (AI 팀 11.30: 실패 이유를 보여 주고 다시 촬영으로)
                        if let action = f.captureAction {
                            Button { capturing = f } label: {
                                Label(action, systemImage: "camera").font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .tint(DB.accent)
                            .padding(.leading, 56 + DB.Space.m)      // 사진(56) + 간격: 이름 아래에 맞춘다
                            .accessibilityLabel("\(f.label) \(action)")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { deleting = f } label: { Label("삭제", systemImage: "trash") }
                        if f.activeJobId != nil && !f.isReady {
                            Button { cancelling = f } label: { Label("처리 취소", systemImage: "xmark.circle") }
                                .tint(DB.warningFill)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("내 가구")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showWebImport = true } label: { Label("웹에서 가져오기", systemImage: "link") }
                    Button { showRegister = true } label: { Label("직접 촬영해서 등록", systemImage: "camera") }
                    Button { showPhotoImport = true } label: { Label("사진으로 추가", systemImage: "photo") }
                    Button { showManualImport = true } label: { Label("작업 번호로 가져오기", systemImage: "number") }
                } label: {
                    Label("가구 추가", systemImage: "plus")
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showWebImport) {
            WebFurnitureImportView(onAdded: { Task { await load() } },
                                   onMakeFromPhoto: { image, name, kind in
                                       Task { @MainActor in
                                           try? await Task.sleep(for: .milliseconds(500))    // 웹에서 가져오기 창이 닫힌 뒤 연다
                                           photoSeed = PhotoSeed(image: image, name: name, category: kind)
                                       }
                                   })
        }
        .sheet(item: $photoSeed) { seed in
            PhotoFurnitureImportView(initialImage: seed.image, initialName: seed.name, initialCategory: seed.category,
                                     onStarted: photoStarted, onManual: openManualImport)
        }
        .sheet(isPresented: $showRegister, onDismiss: { Task { await load() } }) {
            FurnitureRegisterView()
        }
        .fullScreenCover(item: $capturing, onDismiss: { Task { await load() } }) { f in
            CaptureFlowView(target: .furniture(f.furnitureId))
        }
        .sheet(isPresented: $showPhotoImport) {
            PhotoFurnitureImportView(onStarted: photoStarted, onManual: openManualImport)
        }
        .sheet(isPresented: $showManualImport) {
            Sam3DManualImportView { Task { await load() } }
        }
        .sheet(item: $openPending, onDismiss: { pending = Sam3DPendingStore.all() }) { p in
            Sam3DJobView(pending: p,
                         onSaved: { Task { await load() } },
                         onRemove: {
                             Sam3DPendingStore.remove(p.jobId)
                             pending = Sam3DPendingStore.all()
                         })
        }
        .alert("가구 처리 작업을 취소할까요?", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }),
               presenting: cancelling) { f in
            Button("작업 취소", role: .destructive) { Task { await cancelJob(f) } }
            Button("계속 기다리기", role: .cancel) {}
        } message: { f in
            Text("\(f.label)\n대기열에 머문 3D 처리를 취소하면 이 가구를 다시 촬영해 올릴 수 있어요.")
        }
        .alert("가구를 지울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { f in
            Button("지우기", role: .destructive) { Task { await delete(f) } }
            Button("취소", role: .cancel) {}
        } message: { f in
            Text("\(f.label)\n내 가구에서 지우면 되돌릴 수 없고, 매물에 놓아 둔 배치에서도 보이지 않게 됩니다.")
        }
        .errorAlert($error)
    }

    /// 아직 준비 안 된 가구의 처리 작업 상태 (가구 상태는 PROCESSING 이어도 작업은 대기열(QUEUED)에 머물 수 있다, 백엔드 11.20).
    /// 3D 를 못 만든 가구는 서버가 작업 번호를 주지 않으면 이 기기에서 올린 마지막 작업으로 실패 이유를 읽는다 (AI 팀 11.30)
    static func activeJobs(_ items: [Furniture]) async -> [String: AIJob] {
        let pairs = items.compactMap { f -> (String, String)? in
            guard !f.isReady, let job = f.activeJobId ?? (f.isFailed ? FurnitureCaptureJobs.jobId(for: f.furnitureId) : nil) else { return nil }
            return (f.furnitureId, job)
        }
        var out: [String: AIJob] = [:]
        await withTaskGroup(of: (String, AIJob?).self) { group in
            for (fid, jobId) in pairs {
                group.addTask { (fid, try? await JobAPI.get(jobId)) }
            }
            for await (fid, job) in group {
                if let job { out[fid] = job }
            }
        }
        return out
    }

    /// 사진으로 3D 만들기를 시작했다 → 사진 창이 닫힌 뒤 진행 화면을 연다
    private func photoStarted(_ p: Sam3DPending) {
        pending = Sam3DPendingStore.all()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            openPending = p
        }
    }

    private func openManualImport() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            showManualImport = true
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        pending = Sam3DPendingStore.all()
        do { items = try await FurnitureAPI.mine() } catch { if !error.isCancellation { self.error = error.userMessage } }
        jobs = await Self.activeJobs(items)
    }

    private func cancelJob(_ f: Furniture) async {
        guard let jobId = f.activeJobId else { return }
        do {
            try await JobAPI.cancel(jobId)
            await load()
        } catch {
            if error.isCancellation { return }
            if let e = error as? APIError, e.isMissingEndpoint {
                self.error = "지금은 앱에서 작업을 취소할 수 없어요"
            } else {
                self.error = error.userMessage
            }
        }
    }

    private func delete(_ f: Furniture) async {
        do {
            try await FurnitureAPI.delete(f.furnitureId)
            items.removeAll { $0.furnitureId == f.furnitureId }
        } catch let e as APIError where e.status == 404 || e.status == 405 {
            await load()
            if items.contains(where: { $0.furnitureId == f.furnitureId }) {
                error = "아직 가구를 지울 수 없어요"
            }
        } catch {
            if !error.isCancellation { self.error = error.userMessage }
        }
    }
}

struct FurnitureRow: View {
    let furniture: Furniture
    var job: AIJob? = nil                // 진행 중인 처리 작업 (내 가구 목록에서만)
    var body: some View {
        HStack(spacing: DB.Space.m) {
            RemoteImage(uri: furniture.thumbnailUri, placeholderIcon: FurnitureRegisterView.icon(furniture.category))
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(furniture.label).font(.headline)
                if let d = furniture.dimensions {
                    Text("가로 \(Int((d.width * 100).rounded())), 깊이 \(Int((d.depth * 100).rounded())), 높이 \(Int((d.height * 100).rounded())) cm")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if furniture.isFailed, let why = job?.failureMessage {     // AI 가 보낸 실패 이유 그대로 (가구를 못 찾음 · 크기를 못 잼 …)
                    Text(why).font(.caption).foregroundStyle(DB.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if !furniture.isReady, let job, job.isQueued {
                Label("AI 대기 중", systemImage: "clock").font(.caption).foregroundStyle(DB.warning)
            } else if !furniture.isReady {
                switch furniture.status {
                case "FAILED":
                    Label("실패", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(DB.danger)
                case "DRAFT":           // 등록만 하고 아직 촬영을 올리지 않음
                    Label("촬영 전", systemImage: "camera").font(.caption).foregroundStyle(.secondary)
                case "QUEUED", "RETRY_WAIT":   // AI 서버 대기열 (가구 처리 서버가 없으면 3시간 뒤 실패 처리)
                    Label("AI 대기 중", systemImage: "clock").font(.caption).foregroundStyle(DB.warning)
                case "CANCELED", "CANCELLED":
                    Label("취소됨", systemImage: "xmark.circle").font(.caption).foregroundStyle(.secondary)
                default:
                    Label("3D 생성 중", systemImage: "hourglass").font(.caption).foregroundStyle(DB.warning)
                }
            }
        }
    }
}

/// 가구 이름·종류 입력(POST /furniture) → 다각도 촬영
struct FurnitureRegisterView: View {
    @State private var name = ""
    @State private var category = "bed"
    @State private var widthCm = ""                     // 줄자로 잰 크기 (선택, AI 팀 11.30)
    @State private var depthCm = ""
    @State private var heightCm = ""
    @State private var saving = false
    @State private var error: String?
    @State private var captureId: CaptureID?
    @Environment(\.dismiss) private var dismiss

    struct CaptureID: Identifiable { let id: String }
    static let categories: [(key: String, label: String, icon: String)] = [
        ("bed", "침대", "bed.double"), ("desk", "책상", "table.furniture"), ("sofa", "소파", "sofa"),
        ("closet", "옷장", "cabinet"), ("storage", "수납장", "archivebox"), ("chair", "의자", "chair"), ("other", "기타", "shippingbox"),
    ]
    /// 종류 아이콘 (서버 대문자 열거 · 앱 값 모두 → Furniture.kind)
    static func icon(_ key: String?) -> String {
        let k = Furniture.kind(key)
        return categories.first { $0.key == k }?.icon ?? "shippingbox"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("예: 자취방 침대 (슈퍼싱글)", text: $name)
                } header: { Text("이름") } footer: {
                    if name.trimmingCharacters(in: .whitespaces).count > 80 {
                        Text("가구 이름은 80자까지 입력할 수 있습니다").foregroundStyle(DB.danger)
                    }
                }
                Section("종류") {
                    Picker("종류", selection: $category) {
                        ForEach(Self.categories.indices, id: \.self) { i in
                            Label(Self.categories[i].label, systemImage: Self.categories[i].icon).tag(Self.categories[i].key)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                Section {
                    cmField("가로 (W)", $widthCm)
                    cmField("깊이 (D)", $depthCm)
                    cmField("높이 (H)", $heightCm)
                } header: {
                    Text("줄자로 잰 크기 (선택)")
                } footer: {
                    if measuredInvalid {
                        Text("넣으려면 가로, 깊이, 높이를 모두 1~500 cm 로 넣어 주세요").foregroundStyle(DB.danger)
                    } else {
                        Text("넣어 두면 3D 크기를 이 값으로 맞춰요. 촬영만으로 크기를 확실히 재지 못한 경우에도 3D 가 나와요.")
                    }
                }
                Section("이런 가구는 잘 안 될 수 있어요") {
                    ForEach(FurnitureCaptureLimits.items) { item in
                        Label(item.text, systemImage: item.icon).font(.footnote)
                    }
                }
                Section {
                    Button { Task { await submit() } } label: {
                        HStack { Spacer(); if saving { ProgressView() } else { Text("등록하고 가구 촬영하기") }; Spacer() }
                    }
                    .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty
                              || name.trimmingCharacters(in: .whitespaces).count > 80 || measuredInvalid)
                } footer: {
                    Text("옆에서(의자는 좌석 높이쯤) 가구 둘레를 한 바퀴 돈 뒤, 위에서 내려다보며 찍어요. 크기는 자동으로 재요.")
                }
            }
            .navigationTitle("가구 등록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } } }
            .fullScreenCover(item: $captureId, onDismiss: { dismiss() }) { c in
                CaptureFlowView(target: .furniture(c.id))
            }
            .errorAlert($error)
        }
    }

    private func cmField(_ title: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("선택", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
            Text("cm").foregroundStyle(.secondary)
        }
    }

    /// 줄자로 잰 크기 (m). 셋 다 비었으면 nil (넣지 않음)
    private var measured: Dimensions? { PhotoFurnitureImportView.dimensions(width: widthCm, depth: depthCm, height: heightCm) }
    /// 하나라도 넣었는데 셋이 다 맞지 않음 (1~500 cm)
    private var measuredInvalid: Bool {
        ![widthCm, depthCm, heightCm].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } && measured == nil
    }

    private func submit() async {
        saving = true
        defer { saving = false }
        do {
            let res = try await FurnitureAPI.create(name: name.trimmingCharacters(in: .whitespaces), category: category,
                                                    measured: measured)
            captureId = CaptureID(id: res.furnitureId)
        } catch {
            self.error = error.validationAwareMessage(hint: "가구 이름은 80자까지 입력할 수 있습니다.")
        }
    }
}

// MARK: - 사진으로 가구 추가 (온라인 가구 · SAM 3D, 11.20)

/// 가구 종류 고르기 (가구 등록 · 사진으로 추가 · 작업 번호로 가져오기)
struct FurnitureCategoryPicker: View {
    @Binding var selection: String
    var body: some View {
        Picker("종류", selection: $selection) {
            ForEach(FurnitureRegisterView.categories.indices, id: \.self) { i in
                let c = FurnitureRegisterView.categories[i]
                Label(c.label, systemImage: c.icon).tag(c.key)
            }
        }
        .pickerStyle(.navigationLink)
    }
    static func label(_ key: String) -> String { FurnitureRegisterView.categories.first { $0.key == key }?.label ?? "가구" }
}

/// 고른 사진의 가구 부분 (없으면 종류 아이콘)
struct Sam3DThumb: View {
    let data: Data?
    let category: String
    var body: some View {
        ZStack {
            DB.field
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: FurnitureRegisterView.icon(category)).font(.title2).foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
    }
}

/// 내 가구 목록의 "사진으로 만드는 중" 한 줄
struct Sam3DPendingRow: View {
    let pending: Sam3DPending
    var body: some View {
        HStack(spacing: DB.Space.m) {
            Sam3DThumb(data: pending.thumbnail, category: pending.category).frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: DB.Space.xxs) {
                Text(pending.name).font(.headline)
                Text(Self.dimsText(pending.dims)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    static func dimsText(_ d: Dimensions) -> String {
        "가로 \(Int((d.width * 100).rounded())), 깊이 \(Int((d.depth * 100).rounded())), 높이 \(Int((d.height * 100).rounded())) cm"
    }
}

/// 사진으로 가구 추가: 상품 사진 고르기 → 가구 영역 맞추기 → 이름 · 종류 · 크기 → 3D 만들기 시작.
/// 만드는 동안 보기와 저장은 Sam3DJobView (내 가구 › 사진으로 만드는 중에서 다시 열 수 있다)
struct PhotoFurnitureImportView: View {
    let onStarted: (Sam3DPending) -> Void       // 만들기 시작 → 목록이 진행 화면을 연다
    let onManual: () -> Void                     // 작업 번호로 가져오기 (생성 API 가 아직 서버에 없을 때)

    /// initialImage: 웹에서 가져오기에서 넘긴 상품 대표 사진 (없으면 앨범에서 고른다) · 이름 · 종류
    init(initialImage: UIImage? = nil, initialName: String = "", initialCategory: String = "sofa",
         onStarted: @escaping (Sam3DPending) -> Void, onManual: @escaping () -> Void) {
        self.onStarted = onStarted
        self.onManual = onManual
        _image = State(initialValue: initialImage.map { PhotoFurnitureImportView.upright($0) })
        _name = State(initialValue: initialName)
        _category = State(initialValue: FurnitureRegisterView.categories.contains { $0.key == initialCategory } ? initialCategory : "other")
    }

    @State private var pickerItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var loadingPhoto = false
    @State private var strokes: [BrushStroke] = []      // 가구를 칠한 붓질 (사진 기준 0~1)
    @State private var brushSize = 1                     // 0 가늘게 · 1 보통 · 2 굵게
    @State private var erasing = false
    @State private var showDetails = false
    @State private var name = ""
    @State private var category = "sofa"
    @State private var widthCm = ""
    @State private var depthCm = ""
    @State private var heightCm = ""
    @State private var starting = false
    @State private var notConnected = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: DB.Space.m) {
                if let image {
                    Text("가구만 손가락으로 칠해 주세요").font(.subheadline.weight(.semibold))
                    PhotoBrushCanvas(image: image, strokes: $strokes, radius: Self.brushRadii[brushSize], erasing: erasing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    brushTools
                    HStack(spacing: DB.Space.s) {
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            Label("다른 사진", systemImage: "photo")
                        }
                        .buttonStyle(.dbSecondary)
                        Button("다음") { showDetails = true }
                            .buttonStyle(.dbPrimary)
                            .disabled(!strokes.contains { !$0.erase })
                    }
                } else {
                    Spacer()
                    ContentUnavailableView {
                        Label("상품 사진을 골라 주세요", systemImage: "photo.on.rectangle")
                    } description: {
                        Text("가구 하나가 크게 나온 사진이 좋아요.")
                    } actions: {
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            if loadingPhoto { ProgressView() } else { Text("사진 고르기") }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DB.accent)
                    }
                    Spacer()
                }
            }
            .padding(DB.Space.l)
            .navigationTitle("사진으로 가구 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } } }
            .navigationDestination(isPresented: $showDetails) { details }
            .onChange(of: pickerItem) { _, item in Task { await loadPhoto(item) } }
            .errorAlert($error)
        }
        .interactiveDismissDisabled(image != nil)      // 네모를 맞추다가 쓸어내려 닫히지 않게
    }

    /// 붓 굵기 · 지우개 · 되돌리기 · 모두 지우기
    private var brushTools: some View {
        HStack(spacing: DB.Space.s) {
            Picker("붓 굵기", selection: $brushSize) {
                Text("가늘게").tag(0)
                Text("보통").tag(1)
                Text("굵게").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 210)
            Spacer(minLength: 0)
            Button { erasing.toggle() } label: {
                Image(systemName: erasing ? "eraser.fill" : "eraser")
            }
            .buttonStyle(.bordered)
            .tint(erasing ? DB.accent : Color.secondary)
            .accessibilityLabel(erasing ? "지우개 끄기" : "지우개")
            Button { if !strokes.isEmpty { strokes.removeLast() } } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.bordered)
            .tint(Color.secondary)
            .disabled(strokes.isEmpty)
            .accessibilityLabel("한 번 되돌리기")
            Button { strokes.removeAll() } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .tint(Color.secondary)
            .disabled(strokes.isEmpty)
            .accessibilityLabel("모두 지우기")
        }
    }

    /// 붓 반지름 (사진 가로 대비)
    static let brushRadii: [CGFloat] = [0.012, 0.025, 0.05]

    /// 칠한 곳의 범위 (사진 기준 0~1, 지운 곳은 빼고). 아무것도 안 칠했으면 nil
    private var paintedBounds: CGRect? {
        guard let image else { return nil }
        return BrushMask.coverage(strokes, imageSize: image.size)?.bounds
    }

    private var details: some View {
        Form {
            if let image, let bounds = paintedBounds, let crop = Self.crop(image, bounds) {
                Section {
                    Image(uiImage: crop).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 160)
                }
            }
            Section("이름") {
                TextField(FurnitureCategoryPicker.label(category), text: $name)
            }
            Section("종류") {
                FurnitureCategoryPicker(selection: $category)
            }
            Section {
                cmField("가로 (W)", $widthCm)
                cmField("깊이 (D)", $depthCm)
                cmField("높이 (H)", $heightCm)
            } header: {
                Text("크기")
            } footer: {
                Text("상품 상세에 적힌 크기(W × D × H)를 cm 로 넣어 주세요. 3D 모델을 이 크기에 맞춰서 방에 놓습니다.")
            }
            if notConnected {
                Section {
                    Text("앱에서 바로 3D 를 만드는 기능은 아직 서버에 연결되지 않았어요. 웹 스튜디오에서 만든 뒤 작업 번호로 가져올 수 있어요.")
                        .font(.subheadline)
                    Button("작업 번호로 가져오기") {
                        dismiss()
                        onManual()
                    }
                }
            }
            Section {
                Button { Task { await start() } } label: {
                    HStack { Spacer(); if starting { ProgressView() } else { Text("3D 만들기") }; Spacer() }
                }
                .disabled(starting || dims == nil || cleanName.count > 80)
            } footer: {
                if dims == nil {
                    Text("가로, 깊이, 높이를 모두 1~500 cm 로 넣어 주세요")
                } else if cleanName.count > 80 {
                    Text("가구 이름은 80자까지 입력할 수 있습니다").foregroundStyle(DB.danger)
                }
            }
        }
        .navigationTitle("가구 정보")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func cmField(_ title: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
            Text("cm").foregroundStyle(.secondary)
        }
    }

    private var cleanName: String { name.trimmed.isEmpty ? FurnitureCategoryPicker.label(category) : name.trimmed }

    /// 입력한 cm → 미터. 하나라도 비었거나 1~500 cm 밖이면 nil
    private var dims: Dimensions? { Self.dimensions(width: widthCm, depth: depthCm, height: heightCm) }

    static func dimensions(width: String, depth: String, height: String) -> Dimensions? {
        func meters(_ s: String) -> Double? {
            guard let v = Double(s.trimmed.replacingOccurrences(of: ",", with: ".")), v >= 1, v <= 500 else { return nil }
            return v / 100
        }
        guard let w = meters(width), let d = meters(depth), let h = meters(height) else { return nil }
        return Dimensions(width: w, height: h, depth: d)
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingPhoto = true
        defer { loadingPhoto = false }
        guard let data = try? await item.loadTransferable(type: Data.self), let raw = UIImage(data: data) else {
            error = "사진을 읽지 못했습니다"
            return
        }
        image = Self.upright(raw)
        strokes = []
        erasing = false
    }

    private func start() async {
        guard let image, let dims else { return }
        guard let bounds = BrushMask.coverage(strokes, imageSize: image.size)?.bounds,
              let cutout = BrushMask.cutoutPNG(image, strokes: strokes) else {
            error = "사진에서 가구를 손가락으로 칠해 주세요"
            return
        }
        starting = true
        defer { starting = false }
        do {
            // 칠한 범위(bounds)는 앱 안에서만 쓴다 (미리 보기 · 목록 사진). 서버에는 칠한 가구만 남긴 PNG 한 장
            let job = try await Sam3DAPI.start(cutout: cutout, dims: dims, name: cleanName)
            let p = Sam3DPending(jobId: job.jobId, name: cleanName, category: category, dims: dims,
                                 thumbnail: Self.thumbnail(image, bounds), createdAt: Date())
            Sam3DPendingStore.add(p)
            dismiss()
            onStarted(p)
        } catch {
            if error.isCancellation { return }
            if Sam3DAPI.isNotConnected(error) { notConnected = true } else { self.error = error.userMessage }
        }
    }

    /// 사진을 똑바로 세우고 긴 변을 maxSide px 까지 줄인다 (scale 1 → size 가 곧 픽셀. 올리는 사진 · 영역 픽셀의 기준)
    static func upright(_ image: UIImage, maxSide: CGFloat = 2048) -> UIImage {
        let s = min(1, maxSide / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: max(1, (image.size.width * s).rounded()), height: max(1, (image.size.height * s).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// 0~1 영역 → 사진 픽셀 [x0, y0, x1, y1] (SAM 상자 프롬프트 모양)
    static func pixelBox(_ box: CGRect, size: CGSize) -> [Int] {
        [Int((box.minX * size.width).rounded()), Int((box.minY * size.height).rounded()),
         Int((box.maxX * size.width).rounded()), Int((box.maxY * size.height).rounded())]
    }

    static func crop(_ image: UIImage, _ box: CGRect) -> UIImage? {
        let px = pixelBox(box, size: image.size)
        let rect = CGRect(x: px[0], y: px[1], width: px[2] - px[0], height: px[3] - px[1])
        guard rect.width >= 1, rect.height >= 1, let cg = image.cgImage?.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func thumbnail(_ image: UIImage, _ box: CGRect) -> Data? {
        guard let c = crop(image, box) else { return nil }
        return upright(c, maxSide: 240).jpegData(compressionQuality: 0.7)
    }
}

/// 사진이 화면 안에 들어가는 자리 (scaledToFit 과 같음)
enum PhotoFit {
    static func fitRect(_ image: CGSize, in size: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let s = min(size.width / image.width, size.height / image.height)
        let w = image.width * s, h = image.height * s
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

/// 붓질 하나. points = 사진 기준 0~1, radius = 사진 가로 대비 반지름, erase = 지우개
struct BrushStroke {
    var points: [CGPoint]
    var radius: CGFloat
    var erase = false

    /// size 크기(사진 픽셀 · 화면 점)의 경로. 점 하나면 동그랗게 찍히도록 아주 짧은 선
    func path(in size: CGSize, origin: CGPoint = .zero) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        func at(_ q: CGPoint) -> CGPoint { CGPoint(x: origin.x + q.x * size.width, y: origin.y + q.y * size.height) }
        p.move(to: at(first))
        if points.count == 1 {
            p.addLine(to: CGPoint(x: at(first).x + 0.01, y: at(first).y))
        }
        for q in points.dropFirst() { p.addLine(to: at(q)) }
        return p
    }
}

/// 사진 위에 손가락으로 가구를 칠한다 (백엔드 11.20: 가구 표시를 네모 대신 브러시로). 칠한 곳이 SAM 3D 에 넘기는 가구 마스크가 된다
struct PhotoBrushCanvas: View {
    let image: UIImage
    @Binding var strokes: [BrushStroke]
    let radius: CGFloat
    let erasing: Bool
    @State private var current: BrushStroke?

    var body: some View {
        GeometryReader { geo in
            let fit = PhotoFit.fitRect(image.size, in: geo.size)
            let shown = strokes + (current.map { [$0] } ?? [])
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                Canvas { ctx, _ in
                    ctx.clip(to: Path(fit))                       // 사진 밖으로 나간 붓질은 안 보이게 (마스크도 사진 크기라 잘림)
                    for stroke in shown {
                        ctx.blendMode = stroke.erase ? .clear : .normal
                        ctx.stroke(stroke.path(in: fit.size, origin: fit.origin), with: .color(DB.accent),
                                   style: StrokeStyle(lineWidth: stroke.radius * 2 * fit.width, lineCap: .round, lineJoin: .round))
                    }
                }
                .opacity(0.55)                       // 칠한 곳 위로 가구가 비쳐 보이게 (겹쳐 칠해도 진해지지 않음)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard fit.width > 0, fit.height > 0 else { return }
                        let p = CGPoint(x: (v.location.x - fit.minX) / fit.width, y: (v.location.y - fit.minY) / fit.height)
                        if current == nil { current = BrushStroke(points: [], radius: radius, erase: erasing) }
                        current?.points.append(p)
                    }
                    .onEnded { _ in
                        if let c = current, !c.points.isEmpty { strokes.append(c) }
                        current = nil
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("가구를 칠하는 사진")
    }
}

/// 붓질 → 가구 마스크
enum BrushMask {
    /// 칠한 곳 = 흰색(255), 나머지 = 검정(0)인 PNG. 사진과 같은 픽셀 크기. 칠한 곳이 없으면 nil
    static func png(_ strokes: [BrushStroke], size: CGSize) -> Data? {
        guard let mask = maskImage(strokes, size: size) else { return nil }
        return UIImage(cgImage: mask).pngData()
    }

    /// 칠한 가구만 남긴 컬러 RGBA PNG (백엔드 11.21): 흑백 마스크를 원본 사진의 알파로 — 흰색 = 원본 색, 검정 = 투명.
    /// 사진과 같은 크기 (경계는 붓 가장자리처럼 부드럽게). 칠한 곳이 없으면 nil
    static func cutoutPNG(_ image: UIImage, strokes: [BrushStroke]) -> Data? {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard let photo = image.cgImage, let mask = maskImage(strokes, size: size) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let out = UIGraphicsImageRenderer(size: size, format: format).image { r in
            let c = r.cgContext
            c.translateBy(x: 0, y: size.height)            // CG 이미지는 아래가 0 → 사진 · 마스크를 똑바로
            c.scaleBy(x: 1, y: -1)
            let rect = CGRect(origin: .zero, size: size)
            c.clip(to: rect, mask: mask)
            c.draw(photo, in: rect)
        }
        return out.pngData()
    }

    /// 흑백 마스크 이미지 (DeviceGray, 첫 줄 = 사진 위). 칠한 곳이 없으면 nil
    static func maskImage(_ strokes: [BrushStroke], size: CGSize) -> CGImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard strokes.contains(where: { !$0.erase }), w >= 1, h >= 1,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(strokes, in: ctx, size: CGSize(width: w, height: h))
        return ctx.makeImage()
    }

    /// 칠한 곳의 범위(사진 기준 0~1)와 넓이 비율. 지운 곳은 빼고 셈 (가로 sample 픽셀로 줄여 그려서 센다). 칠한 곳이 없으면 nil
    static func coverage(_ strokes: [BrushStroke], imageSize: CGSize, sample: Int = 256) -> (bounds: CGRect, fraction: Double)? {
        guard strokes.contains(where: { !$0.erase }), imageSize.width > 0, imageSize.height > 0 else { return nil }
        let w = sample, h = max(1, Int((CGFloat(sample) * imageSize.height / imageSize.width).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))          // 사진처럼 위가 0 (메모리 첫 줄 = 위)
        ctx.scaleBy(x: 1, y: -1)
        draw(strokes, in: ctx, size: CGSize(width: w, height: h))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        var minX = w, minY = h, maxX = -1, maxY = -1, count = 0
        for y in 0..<h {
            for x in 0..<w where px[y * w + x] > 127 {
                count += 1
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard count > 0 else { return nil }
        let bounds = CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                            width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h))
        return (bounds, Double(count) / Double(w * h))
    }

    /// 검정 바탕에 붓질을 흰색(지우개는 검정)으로
    private static func draw(_ strokes: [BrushStroke], in ctx: CGContext, size: CGSize) {
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in strokes {
            ctx.setStrokeColor(gray: stroke.erase ? 0 : 1, alpha: 1)
            ctx.setLineWidth(stroke.radius * 2 * size.width)
            ctx.addPath(stroke.path(in: size).cgPath)
            ctx.strokePath()
        }
    }
}

/// 사진으로 만드는 가구 하나: 진행 상황을 보다가 완성되면 "내 가구에 저장" (POST /furniture/sam3d-imports)
struct Sam3DJobView: View {
    let pending: Sam3DPending
    let onSaved: () -> Void
    let onRemove: () -> Void

    @State private var job: Sam3DJob?
    @State private var checkError: String?
    @State private var statusMissing = false          // 상태 조회 API 가 서버에 없음 → 완성됐는지 저장으로 확인
    @State private var saving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: DB.Space.m) {
                Sam3DThumb(data: pending.thumbnail, category: pending.category).frame(width: 150, height: 150)
                VStack(spacing: DB.Space.xs) {
                    Text(pending.name).font(.title3.weight(.bold))
                    Text(Sam3DPendingRow.dimsText(pending.dims)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                status
                if let checkError {
                    Text(checkError).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Spacer()
                if job?.isDone == true || (statusMissing && job == nil) {
                    Button { Task { await save() } } label: {
                        if saving { ProgressView().tint(Color.white) } else { Text(job?.isDone == true ? "내 가구에 저장" : "다 만들어졌으면 내 가구에 저장") }
                    }
                    .buttonStyle(.dbPrimary)
                    .disabled(saving)
                } else if job?.isFailed == true {
                    Button("목록에서 지우기", role: .destructive) {
                        onRemove()
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text("닫아도 서버에서 계속 만들어요. 내 가구의 ‘사진으로 만드는 중’에서 다시 열 수 있어요.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(DB.Space.xl)
            .navigationTitle("사진으로 가구 만들기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("목록에서 지우기", role: .destructive) {
                            onRemove()
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .task { await poll() }
            .errorAlert($error)
        }
    }

    @ViewBuilder private var status: some View {
        if let job {
            if job.isDone {
                Label("3D 가구가 완성됐어요", systemImage: "checkmark.circle.fill").foregroundStyle(DB.success)
            } else if job.isFailed {
                Label(job.message ?? "3D 를 만들지 못했어요", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(DB.warning)
                    .multilineTextAlignment(.center)
            } else if job.status.uppercased() == "QUEUED" {
                VStack(spacing: DB.Space.s) {
                    ProgressView()
                    Text("대기 중이에요. AI 서버가 차례대로 만들어요").font(.subheadline)
                }
            } else {
                VStack(spacing: DB.Space.s) {
                    if let p = job.percent {
                        ProgressView(value: Double(min(max(p, 0), 100)), total: 100).tint(DB.accent).frame(maxWidth: 220)
                        Text("만드는 중 \(p)%").font(.subheadline)
                    } else {
                        ProgressView()
                        Text("만드는 중").font(.subheadline)
                    }
                }
            }
        } else {
            ProgressView()
        }
    }

    private func poll() async {
        while !Task.isCancelled {
            do {
                let j = try await Sam3DAPI.status(pending.jobId)
                job = j
                checkError = nil
                if j.isDone || j.isFailed { return }
            } catch {
                if error.isCancellation { return }
                if Sam3DAPI.isNotConnected(error) {
                    statusMissing = true
                    checkError = "진행 상태는 아직 볼 수 없어요. 보통 몇 분 걸리니 조금 뒤에 ‘저장’을 눌러 보세요."
                    return
                }
                checkError = "상태를 확인하지 못했어요. \(error.userMessage)"
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await Sam3DAPI.save(studioJobId: job?.importId ?? pending.jobId, name: pending.name, category: pending.category,
                                    key: pending.saveKey, upperKey: pending.saveKeyUpper)
            Sam3DPendingStore.remove(pending.jobId)
            onSaved()
            dismiss()
        } catch let e as APIError where statusMissing && [404, 409, 422, 425].contains(e.status) {
            self.error = "아직 3D 를 만드는 중이에요. 조금 뒤에 다시 눌러 주세요."
        } catch {
            if !error.isCancellation { self.error = error.userMessage }
        }
    }
}

/// 웹 스튜디오에서 이미 만든 가구를 작업 번호로 내 가구에 저장한다 (POST /furniture/sam3d-imports)
struct Sam3DManualImportView: View {
    let onSaved: () -> Void

    @State private var studioJobId = ""
    @State private var name = ""
    @State private var category = "sofa"
    @State private var saving = false
    @State private var error: String?
    @State private var key = UUID().uuidString.lowercased()
    @State private var upperKey = UUID().uuidString.lowercased()
    @State private var lastRequest = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("작업 번호", text: $studioJobId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } header: {
                    Text("웹 스튜디오 작업 번호")
                } footer: {
                    Text("웹 스튜디오에서 3D 생성이 끝난 작업의 번호예요. 크기는 그때 넣은 값으로 저장됩니다.")
                }
                Section("이름") {
                    TextField(FurnitureCategoryPicker.label(category), text: $name)
                }
                Section("종류") {
                    FurnitureCategoryPicker(selection: $category)
                }
                Section {
                    Button { Task { await save() } } label: {
                        HStack { Spacer(); if saving { ProgressView() } else { Text("내 가구에 저장") }; Spacer() }
                    }
                    .disabled(saving || studioJobId.trimmed.isEmpty || cleanName.count > 80)
                }
            }
            .navigationTitle("작업 번호로 가져오기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } } }
            .errorAlert($error)
        }
    }

    private var cleanName: String { name.trimmed.isEmpty ? FurnitureCategoryPicker.label(category) : name.trimmed }

    private func save() async {
        let request = "\(studioJobId.trimmed)|\(cleanName)|\(category)"
        if request != lastRequest {            // 내용을 바꿨으면 새 요청 (같은 내용을 다시 누르면 같은 키로 한 번만 저장)
            key = UUID().uuidString.lowercased()
            upperKey = UUID().uuidString.lowercased()
            lastRequest = request
        }
        saving = true
        defer { saving = false }
        do {
            try await Sam3DAPI.save(studioJobId: studioJobId.trimmed, name: cleanName, category: category,
                                    key: key, upperKey: upperKey)
            onSaved()
            dismiss()
        } catch let e as APIError where e.status == 404 {
            self.error = "이 작업 번호를 찾지 못했습니다. 웹 스튜디오에서 생성이 끝난 작업인지 확인해 주세요."
        } catch {
            if !error.isCancellation { self.error = error.userMessage }
        }
    }
}

// MARK: - 웹에서 가져오기 (상품 링크 → 내 가구, 11.20)

/// 웹에서 가져오기 → 사진으로 3D 만들기로 넘기는 상품 대표 사진 · 이름 · 종류
struct PhotoSeed: Identifiable {
    let id = UUID()
    let image: UIImage
    let name: String
    let category: String
}

/// 상품 링크 읽기 · 서버 카탈로그에서 찾기 · 링크 미리 보기
enum WebFurnitureLink {
    /// 이케아 품번 (8자리). 조합 상품은 링크에 s 가 붙는다 (…-s39240711/)
    struct Article: Equatable {
        let digits: String
        let combo: Bool

        /// 서버 카탈로그 번호 후보 (ikea-<품번>) — 링크에 적힌 모양을 먼저
        var catalogIds: [String] {
            combo ? ["ikea-s" + digits, "ikea-" + digits] : ["ikea-" + digits, "ikea-s" + digits]
        }
    }

    enum LookupError: Error { case noLink }

    /// 붙여 넣은 글에서 첫 링크. 공유하기로 붙이면 "상품 이름 https://…" 처럼 글이 섞여 오고, https:// 없이 적어도 찾는다
    static func firstURL(in text: String) -> URL? {
        let t = text.trimmed
        guard !t.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for m in detector.matches(in: t, options: [], range: NSRange(t.startIndex..., in: t)) {
            if let u = m.url, let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" { return u }
        }
        return nil
    }

    /// 품번: 링크 경로 끝의 8자리(…-s39240711/ · …-40299698/) 또는 글 속 "402.996.98"
    static func article(in text: String, url: URL?) -> Article? {
        if let url, let last = url.path.split(separator: "/").last.map(String.init),
           let r = last.range(of: #"(^|-)s?[0-9]{8}$"#, options: [.regularExpression, .caseInsensitive]) {
            let token = last[r].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            return Article(digits: String(token.filter { $0.isNumber }), combo: token.hasPrefix("s"))
        }
        if let r = text.range(of: #"[0-9]{3}\.[0-9]{3}\.[0-9]{2}"#, options: .regularExpression) {
            return Article(digits: String(text[r].filter { $0.isNumber }), combo: false)
        }
        return nil
    }

    /// 비교용 주소: 호스트(www. 뺌) + 경로(끝 / 뺌), 소문자. 쿼리 · # 은 버린다
    static func normalized(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path.lowercased()
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// 카탈로그에서 이 링크의 가구: 카탈로그 번호 · 품번 → 상품 주소 순
    static func match(url: URL?, article: Article?, in items: [CatalogItem]) -> CatalogItem? {
        if let a = article {
            let ids = Set(a.catalogIds + [a.digits, "s" + a.digits])
            if let hit = items.first(where: { ids.contains($0.catalogId.lowercased()) }) { return hit }
            if let hit = items.first(where: { ($0.article ?? "").filter { $0.isNumber } == a.digits }) { return hit }
        }
        if let url {
            let key = normalized(url)
            if let hit = items.first(where: { $0.sourceLink.map { normalized($0) } == key }) { return hit }
        }
        if let a = article, let hit = items.first(where: { ($0.sourceUrl ?? "").contains(a.digits) }) { return hit }
        return nil
    }

    /// 서버에서 찾기: 품번이 있으면 카탈로그 번호(ikea-<품번>)를 바로 물어보고, 없으면 카탈로그 전체(catalog)에서 비교한다.
    /// 못 찾으면 nil. 카탈로그 API 자체가 없으면 그 오류를 그대로 던진다
    static func lookup(_ text: String, catalog: () async throws -> [CatalogItem]) async throws -> CatalogItem? {
        let url = firstURL(in: text)
        let art = article(in: text, url: url)
        guard url != nil || art != nil else { throw LookupError.noLink }
        if let art {
            for id in art.catalogIds {
                do {
                    return try await CatalogAPI.item(id)
                } catch let e as APIError where e.status == 404 || e.status == 400 {
                    continue
                }
            }
        }
        return match(url: url, article: art, in: try await catalog())
    }

    /// 상품 이름: 페이지 제목에서 " - IKEA" · " | 쇼핑몰" 같은 꼬리를 떼고 80자까지
    static func cleanTitle(_ title: String) -> String {
        var t = title.trimmed
        while t.hasPrefix("["), let close = t.firstIndex(of: "]") {      // 앞의 [특가~11/23] · [무료배송] 같은 꼬리표
            t = String(t[t.index(after: close)...]).trimmed
        }
        for sep in [" | ", " - ", " – ", " — "] {
            if let r = t.range(of: sep, options: .backwards), t.distance(from: t.startIndex, to: r.lowerBound) >= 2 {
                t = String(t[..<r.lowerBound])
            }
        }
        return String(t.trimmed.prefix(80))
    }

    /// 상품 이름으로 가구 종류 짐작 (사진으로 3D 만들 때 기본값) → bed · sofa · desk · chair · closet · storage · other
    static func guessKind(_ title: String?) -> String {
        let t = (title ?? "").lowercased()
        let table: [(key: String, words: [String])] = [
            ("sofa", ["소파", "sofa", "couch", "암체어", "armchair"]),
            ("bed", ["침대", "bed"]),
            ("chair", ["의자", "체어", "chair", "스툴", "stool"]),
            ("desk", ["책상", "데스크", "desk", "테이블", "table", "식탁"]),
            ("closet", ["옷장", "wardrobe", "closet"]),
            ("storage", ["수납", "서랍", "선반", "책장", "장식장", "shelf", "drawer", "cabinet", "bookcase"]),
        ]
        for entry in table where entry.words.contains(where: { t.contains($0) }) { return entry.key }
        return "other"
    }

    /// 상품 페이지 미리 보기 (제목 · 대표 사진) — 메신저의 링크 미리 보기와 같은 정보 (LinkPresentation)
    struct Preview {
        var title: String?
        var image: UIImage?
    }

    @MainActor
    static func preview(_ url: URL) async -> Preview? {
        let provider = LPMetadataProvider()
        provider.timeout = 12
        guard let meta = try? await provider.startFetchingMetadata(for: url) else { return nil }
        var image: UIImage? = nil
        if let item = meta.imageProvider, item.canLoadObject(ofClass: UIImage.self) {
            image = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                _ = item.loadObject(ofClass: UIImage.self) { object, _ in
                    continuation.resume(returning: object as? UIImage)
                }
            }
        }
        return Preview(title: meta.title, image: image)
    }
}

/// 웹에서 가져오기: 어느 쇼핑몰이든 상품 페이지 링크(URL)를 받아 내 가구로.
///  - 3D 가 미리 준비된 상품(서버 카탈로그 — 지금은 이케아) → 사진 · 이름 · 크기를 보여 주고 ‘내 가구에 넣기’ (POST /furniture/from-catalog, 바로 배치)
///  - 그 밖의 상품 → 링크 미리 보기(제목 · 대표 사진)를 보여 주고, 그 사진으로 3D 만들기(사진으로 추가 화면 · SAM 3D)로 넘긴다
struct WebFurnitureImportView: View {
    var onAdded: () -> Void = {}
    /// 카탈로그에 없는 상품의 대표 사진으로 3D 만들기 (사진 · 이름 · 종류). nil 이면 버튼 대신 안내만 (3D 보기 안에서 열 때)
    var onMakeFromPhoto: ((UIImage, String, String) -> Void)? = nil

    init(onAdded: @escaping () -> Void = {}, onMakeFromPhoto: ((UIImage, String, String) -> Void)? = nil) {
        self.onAdded = onAdded
        self.onMakeFromPhoto = onMakeFromPhoto
    }

    private enum Phase {
        case idle
        case searching
        case found(CatalogItem)
        case added(CatalogItem)
        case notFound(URL?)
        case failed(String)
    }

    @State private var link = ""
    @State private var phase: Phase = .idle
    @State private var preview: WebFurnitureLink.Preview?
    @State private var previewLoading = false
    @State private var catalog: [CatalogItem]?
    @State private var name = ""
    @State private var adding = false
    @State private var error: String?
    @State private var searchID = UUID()
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DB.Space.l) {
                    Text("가구 상품 페이지의 링크를 붙여 넣으면 내 가구로 가져와요.")
                        .font(.subheadline)
                        .foregroundStyle(DB.sub)
                    linkField
                    result
                }
                .padding(DB.Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("웹에서 가져오기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
            .errorAlert($error)
            .onAppear { if link.isEmpty { fieldFocused = true } }
        }
    }

    private var isSearching: Bool {
        if case .searching = phase { return true }
        return false
    }

    private var linkField: some View {
        VStack(alignment: .leading, spacing: DB.Space.s) {
            HStack(spacing: DB.Space.s) {
                Image(systemName: "link").foregroundStyle(DB.faint)
                TextField("상품 페이지 링크 (https://…)", text: $link)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($fieldFocused)
                    .onSubmit { Task { await find() } }
                if !link.isEmpty {
                    Button { reset() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(DB.faint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("링크 지우기")
                }
            }
            .padding(DB.Space.m)
            .background(DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.m))
            HStack(spacing: DB.Space.s) {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in
                        link = text
                        await find()
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                Button("가져오기") { Task { await find() } }
                    .buttonStyle(.dbPrimary)
                    .disabled(link.trimmed.isEmpty || isSearching)
            }
        }
    }

    @ViewBuilder private var result: some View {
        switch phase {
        case .idle:
            help
        case .searching:
            HStack(spacing: DB.Space.s) {
                ProgressView()
                Text("상품을 찾는 중…").foregroundStyle(DB.sub)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, DB.Space.xl)
        case .found(let item):
            foundCard(item)
        case .added(let item):
            addedCard(item)
        case .notFound(let url):
            notFoundCard(url)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(DB.danger)
        }
    }

    /// 데모 모드에서만: 예시 링크 넣기. 링크 복사하는 법 설명은 뺐다 (자리표시자 · 붙여넣기 버튼으로 충분, 11.22)
    @ViewBuilder private var help: some View {
        if AppConfig.shared.useMockData {
            Button("예시 링크 넣기 (데모)") {
                link = MockBackend.demoProductURL
                Task { await find() }
            }
            .font(.footnote)
        }
    }

    private func foundCard(_ item: CatalogItem) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.m) {
            HStack(alignment: .top, spacing: DB.Space.m) {
                RemoteImage(uri: item.thumbnailUri, placeholderIcon: FurnitureRegisterView.icon(item.kind))
                    .frame(width: 110, height: 110)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: DB.Radius.m))
                    .overlay { RoundedRectangle(cornerRadius: DB.Radius.m).stroke(DB.line) }
                VStack(alignment: .leading, spacing: DB.Space.xs) {
                    Label("3D 로 바로 가져올 수 있어요", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DB.accent)
                    Text(item.name).font(.headline).foregroundStyle(DB.ink)
                    if let maker = CatalogText.maker(item) {
                        Text(maker).font(.caption).foregroundStyle(DB.sub)
                    }
                    if let d = item.dimensions {
                        Text(Sam3DPendingRow.dimsText(d)).font(.caption.monospacedDigit()).foregroundStyle(DB.sub)
                    }
                }
            }
            VStack(alignment: .leading, spacing: DB.Space.xs) {
                Text("이름").font(.footnote.weight(.semibold)).foregroundStyle(DB.ink)
                TextField(item.name, text: $name)
                    .padding(DB.Space.m)
                    .background(DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.s))
            }
            Button { Task { await add(item) } } label: {
                if adding { ProgressView() } else { Text("내 가구에 넣기") }
            }
            .buttonStyle(.dbPrimary)
            .disabled(adding)
            if let page = item.sourceLink {
                Button { openURL(page) } label: { Label("상품 페이지 열기", systemImage: "safari") }
                    .font(.footnote)
            }
        }
        .padding(DB.Space.l)
        .background(Color.white, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .overlay { RoundedRectangle(cornerRadius: DB.Radius.m).stroke(DB.line) }
    }

    private func addedCard(_ item: CatalogItem) -> some View {
        VStack(spacing: DB.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(.largeTitle)
                .foregroundStyle(DB.success)
            Text("내 가구에 넣었어요").font(.headline)
            Text(Self.addedMessage(name: name, item: item))
                .font(.subheadline)
                .foregroundStyle(DB.sub)
                .multilineTextAlignment(.center)
            HStack(spacing: DB.Space.s) {
                Button("다른 링크 가져오기") { reset() }
                    .buttonStyle(.dbSecondary)
                Button("닫기") { dismiss() }
                    .buttonStyle(.dbPrimary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, DB.Space.m)
    }

    private func notFoundCard(_ url: URL?) -> some View {
        VStack(alignment: .leading, spacing: DB.Space.m) {
            Label(Self.notFoundTitle(canMake: onMakeFromPhoto != nil), systemImage: "wand.and.stars")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DB.ink)
            if previewLoading {
                HStack(spacing: DB.Space.s) {
                    ProgressView()
                    Text("상품 정보를 읽는 중…").font(.footnote).foregroundStyle(DB.sub)
                }
            } else if let p = preview {
                HStack(alignment: .top, spacing: DB.Space.m) {
                    Group {
                        if let image = p.image {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else {
                            ImagePlaceholder(icon: "photo")
                        }
                    }
                    .frame(width: 96, height: 96)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
                    .overlay { RoundedRectangle(cornerRadius: DB.Radius.s).stroke(DB.line) }
                    VStack(alignment: .leading, spacing: DB.Space.xs) {
                        Text(p.title ?? url?.host ?? "상품").font(.subheadline.weight(.semibold)).lineLimit(3)
                        if let host = url?.host {
                            Text(host).font(.caption).foregroundStyle(DB.sub)
                        }
                    }
                }
            }
            if let make = onMakeFromPhoto {
                if let image = preview?.image {
                    Button {
                        let title = preview?.title
                        dismiss()
                        make(image, WebFurnitureLink.cleanTitle(title ?? ""), WebFurnitureLink.guessKind(title))
                    } label: {
                        Label("이 사진으로 3D 만들기", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.dbPrimary)
                    Text("상품 사진에서 가구만 손가락으로 칠하고 크기(cm)를 넣으면 AI 가 3D 를 만들어요.")
                        .font(.caption)
                        .foregroundStyle(DB.sub)
                } else if !previewLoading {
                    Text("상품 사진을 가져오지 못했어요. 사진을 앨범에 저장한 뒤 ＋ 메뉴의 ‘사진으로 추가’에서 만들 수 있어요.")
                        .font(.caption)
                        .foregroundStyle(DB.sub)
                }
            } else {
                Text("상품 사진으로 3D 를 만들려면 마이페이지의 내 가구에서 ‘웹에서 가져오기’를 써 주세요.")
                    .font(.caption)
                    .foregroundStyle(DB.sub)
            }
        }
        .padding(DB.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: DB.Radius.m))
        .overlay { RoundedRectangle(cornerRadius: DB.Radius.m).stroke(DB.line) }
    }

    static func notFoundTitle(canMake: Bool) -> String {
        canMake ? "상품 사진으로 3D 를 만들 수 있어요" : "바로 넣을 수 있는 3D 가 없는 상품이에요"
    }

    static func addedMessage(name: String, item: CatalogItem) -> String {
        let shown = name.trimmed.isEmpty ? item.name : name.trimmed
        return "\(shown). 매물을 3D 로 볼 때 ‘내 가구’에서 바로 놓아 볼 수 있어요"
    }

    private func reset() {
        searchID = UUID()
        link = ""
        name = ""
        preview = nil
        previewLoading = false
        phase = .idle
        fieldFocused = true
    }

    private func loadCatalog() async throws -> [CatalogItem] {
        if let catalog { return catalog }
        let all = try await CatalogAPI.all()
        catalog = all
        return all
    }

    private func find() async {
        let text = link.trimmed
        guard !text.isEmpty, !isSearching else { return }
        fieldFocused = false
        preview = nil
        phase = .searching
        let id = UUID()
        searchID = id
        let url = WebFurnitureLink.firstURL(in: text)
        do {
            if let item = try await WebFurnitureLink.lookup(text, catalog: { try await loadCatalog() }) {
                name = item.name
                phase = .found(item)
                return
            }
            phase = .notFound(url)
        } catch WebFurnitureLink.LookupError.noLink {
            phase = .failed("링크를 찾지 못했어요. 상품 페이지 주소(https://…)를 붙여 넣어 주세요.")
            return
        } catch {
            if error.isCancellation {
                phase = .idle
                return
            }
            // 카탈로그를 못 봤어도(서버에 아직 없음 — 실서버는 없는 경로도 404 RESOURCE_NOT_FOUND 를 준다 · 네트워크)
            // 상품 사진으로 3D 만들기는 할 수 있다
            phase = .notFound(url)
        }
        guard let url, searchID == id else { return }
        previewLoading = true
        let p = await WebFurnitureLink.preview(url)
        guard searchID == id else { return }          // 그 사이 지웠거나 다른 링크를 찾았다
        preview = p
        previewLoading = false
    }

    private func add(_ item: CatalogItem) async {
        adding = true
        defer { adding = false }
        let custom = String(name.trimmed.prefix(80))
        do {
            try await FurnitureAPI.fromCatalog(item.catalogId, name: custom.isEmpty || custom == item.name ? nil : custom)
            phase = .added(item)
            onAdded()
        } catch {
            if error.isCancellation { return }
            if let e = error as? APIError, e.isMissingEndpoint {
                self.error = "아직 이 상품을 바로 넣을 수 없어요"
            } else {
                self.error = error.userMessage
            }
        }
    }
}

// MARK: - 카탈로그 가구 글자 (웹에서 가져오기 · 테스트)

enum CatalogText {
    /// 70 × 82 × 100 cm (가로 × 깊이 × 높이, 1 cm 단위 반올림)
    static func size(_ d: Dimensions) -> String {
        func cm(_ m: Double) -> Int { Int((m * 100).rounded()) }
        return "\(cm(d.width)) × \(cm(d.depth)) × \(cm(d.height)) cm"
    }

    /// "IKEA 402.996.98" (브랜드 · 품번이 없으면 nil)
    static func maker(_ item: CatalogItem) -> String? {
        let text = [item.brand, item.article].compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}
