import SwiftUI

/// 채팅 목록 (데모 3번째 화면): 로고 · 검색 · 매물 사진 / 가격 / "지역 · 방종류" / 마지막 메시지
struct ChatListView: View {
    var body: some View { TabStack { ChatListContent() } }
}

private struct ChatListContent: View {
    @EnvironmentObject private var session: Session
    @Environment(\.navigate) private var navigate
    @State private var rooms: [ChatRoomSummary] = []
    @State private var search = ""
    @State private var loaded = false
    @State private var loadError: String?

    private var filtered: [ChatRoomSummary] {
        let q = search.trimmed
        guard !q.isEmpty else { return rooms }
        return rooms.filter { r in
            [r.counterpartName, r.listing?.location, r.lastMessage, r.listing.map { ChatRow.priceText($0) }]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        VStack(spacing: DB.Space.m) {
            LogoView().frame(maxWidth: .infinity).padding(.top, DB.Space.s)
            SearchField(placeholder: "검색", text: $search)
                .padding(.horizontal, DB.Space.xl)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !loaded {
                        ProgressView().padding(.top, DB.Space.huge)
                    } else if let loadError, rooms.isEmpty {
                        EmptyStateView(icon: "wifi.exclamationmark", title: "채팅을 불러오지 못했습니다", message: loadError)
                    } else if filtered.isEmpty {
                        EmptyStateView(icon: "bubble.left.and.bubble.right",
                                       title: search.isEmpty ? "아직 채팅이 없습니다" : "검색 결과가 없습니다",
                                       message: search.isEmpty ? "매물 상세에서 ‘채팅하기’를 눌러 중개사와 대화를 시작하세요." : nil)
                    }
                    ForEach(filtered) { r in
                        NavigationLink(value: AppRoute.chat(r.chatId)) { ChatRow(room: r) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, DB.Space.xl)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await load() }
        .task {
            // 목록이 보이는 동안 10초마다 새 메시지 확인
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onAppear { openPendingChat() }
        .onChange(of: session.pendingChatId) { _, _ in openPendingChat() }
    }

    /// 새 메시지 배너를 눌렀을 때 그 채팅방을 연다
    private func openPendingChat() {
        guard let id = session.pendingChatId else { return }
        session.pendingChatId = nil
        navigate(.chat(id))
    }

    private func load() async {
        do {
            rooms = try await ChatAPI.rooms()
            session.applyChatRooms(rooms)                   // 채팅 탭 배지도 같이 갱신
            loadError = nil
        } catch {
            if !error.isCancellation { loadError = error.userMessage }
        }
        loaded = true
    }
}

struct ChatRow: View {
    let room: ChatRoomSummary

    static func priceText(_ l: ChatListing) -> String {
        guard let p = l.price else { return "매물" }
        return Fmt.price(dealType: l.dealType, price: p)
    }

    var body: some View {
        HStack(alignment: .top, spacing: DB.Space.m) {
            RemoteImage(uri: room.listing?.thumbnailUri, placeholderIcon: "house")
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
            VStack(alignment: .leading, spacing: DB.Space.xs) {
                Text(room.listing.map { Self.priceText($0) } ?? (room.counterpartName ?? "채팅"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DB.ink)
                Text(subtitle).font(.caption.weight(.medium)).foregroundStyle(DB.sub).lineLimit(1)
                Text(room.lastMessage ?? " ").font(.caption).foregroundStyle(DB.sub).lineLimit(1)
            }
            Spacer(minLength: DB.Space.xs)
            VStack(alignment: .trailing, spacing: DB.Space.xs) {
                Text(Fmt.chatTime(room.lastMessageAt)).font(.caption2).foregroundStyle(DB.sub)
                if let n = room.unreadCount, n > 0 {
                    Text("\(n)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, DB.Space.s)
                        .padding(.vertical, DB.Space.xs)
                        .background(DB.accent, in: Capsule())
                }
            }
        }
        .padding(.vertical, DB.Space.m)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        let place = room.listing?.location.map { Fmt.shortLocation($0) } ?? ""
        let type = Fmt.roomType(room.listing?.roomType)
        let parts = [place, type].filter { !$0.isEmpty }
        return parts.isEmpty ? (room.counterpartName ?? "") : parts.joined(separator: ", ")
    }
}

// MARK: - 채팅방

/// 채팅방 (데모 "임차인의 매물 보기" 4번째 화면): 위에 고정한 매물 카드(가격 · 지역 · 3D 보기 · 매물 보기)
/// 위쪽 제목(가격 · "지역 방종류 층 · 중개사무소")은 바로 아래 카드와 같은 말이라 11.22 에 없앴다 — 매물 카드가 없는 채팅에서만 상대 이름을 보여 준다
/// · 날짜 구분선 · 보낸 시각이 붙은 말풍선 · 질문 칩 · 메시지 입력
struct ChatRoomView: View {
    let chatId: String
    @EnvironmentObject private var session: Session
    @Environment(\.navigate) private var navigate
    @State private var detail: ChatRoomDetail?
    @State private var messages: [ChatMessage] = []
    @State private var pending: [ChatMessage] = []
    @State private var text = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var listing: Listing?                  // 위 매물 카드의 3D 보기 · 관리비 (한 번만 받아 온다)
    @State private var viewer: ViewerRoute?

    private var allMessages: [ChatMessage] { messages + pending }
    private var isReadOnly: Bool { detail?.readOnly == true }
    /// 서버는 메시지를 1000자까지 받는다 (UTF-16 단위로 세어 넉넉히 맞춘다)
    private static let maxMessage = 1000
    private var tooLong: Bool { text.trimmed.utf16.count > Self.maxMessage }
    private var canSend: Bool { !text.trimmed.isEmpty && !isReadOnly && !tooLong }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: DB.Space.m) {
                    if loaded && allMessages.isEmpty {
                        Text("궁금한 점을 중개사에게 물어보세요.\n예: 현장과 같은 구조인지 확인해도 될까요?")
                            .font(.footnote).foregroundStyle(DB.sub).multilineTextAlignment(.center)
                            .padding(.top, DB.Space.huge)
                    }
                    ForEach(ChatTimeline.items(allMessages)) { item in
                        switch item {
                        case .day(let label):
                            Text(label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DB.sub)
                                .padding(.horizontal, DB.Space.m)
                                .padding(.vertical, DB.Space.xs)
                                .background(DB.field, in: Capsule())
                                .padding(.vertical, DB.Space.xs)
                        case .message(let m, let time):
                            MessageBubble(message: m, mine: isMine(m), time: time).id(m.id)
                        }
                    }
                }
                .padding(.horizontal, DB.Space.l)
                .padding(.vertical, DB.Space.m)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: allMessages.count) { _, _ in
                if let last = allMessages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { pinnedCard }
        .safeAreaInset(edge: .bottom) { inputBar }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(roomTitle)
        .toolbar(.hidden, for: .tabBar)
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onAppear { session.openChatId = chatId }           // 보고 있는 방은 배지 · 배너에서 뺀다
        .onDisappear {
            if session.openChatId == chatId { session.openChatId = nil }
            Task { await session.checkChats() }              // 읽은 만큼 배지를 바로 줄인다
        }
        .task(id: detail?.listing?.listingId) {
            guard let id = detail?.listing?.listingId, listing?.listingId != id else { return }
            listing = try? await ListingAPI.get(id)
        }
        .fullScreenCover(item: $viewer) { r in SpaceViewerView(route: r, isBroker: isListingOwner) }
        .errorAlert($error)
    }

    /// 대화 위에 고정한 매물 카드: 사진 · 가격 · 방 정보 · [3D 보기] [매물 보기]
    @ViewBuilder private var pinnedCard: some View {
        if let l = detail?.listing {
            HStack(spacing: DB.Space.m) {
                RemoteImage(uri: l.thumbnailUri ?? listing?.coverUri, placeholderIcon: "house")
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: DB.Radius.s))
                VStack(alignment: .leading, spacing: DB.Space.xxs) {
                    Text(ChatRow.priceText(l)).font(.subheadline.weight(.bold)).foregroundStyle(DB.ink)
                    Text(pinnedFacts(l).ifEmpty(" ")).font(.caption).foregroundStyle(DB.sub).lineLimit(1)
                    HStack(spacing: DB.Space.xs) {
                        if let full = listing, full.isSpaceReady {
                            Button {
                                viewer = ViewerRoute(listing: full)
                            } label: {
                                Label("3D 보기", systemImage: "cube.fill")
                            }
                            .buttonStyle(.dbPill(filled: true))
                        } else if let full = listing, full.isSpaceGenerating {
                            StatusLabel(text: "3D 생성 중", icon: "hourglass", color: DB.warning)
                        }
                        if let id = l.listingId {
                            Button("매물 보기") { navigate(.listing(id)) }
                                .buttonStyle(.dbPill())
                        }
                    }
                    .padding(.top, DB.Space.xs)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DB.Space.l)
            .padding(.vertical, DB.Space.m)
            .background(DB.group)
            .overlay(alignment: .bottom) { Rectangle().fill(DB.line).frame(height: 1) }
        }
    }

    /// "상도동 · 원룸 · 2층 · 관리비 5만"
    private func pinnedFacts(_ l: ChatListing) -> String {
        var parts: [String] = []
        if let loc = l.location { parts.append(Fmt.dong(loc)) }
        parts.append(Fmt.roomType(l.roomType))
        if let f = l.floor { parts.append(Fmt.floorLabel(f)) }
        if let fee = listing?.maintenanceFee { parts.append(fee == 0 ? "관리비 없음" : "관리비 \(fee)만") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// 이 매물을 올린 사람(중개사 · 집주인)이 보는 채팅이면 질문 칩을 숨긴다
    private var isListingOwner: Bool {
        guard let me = session.userId, let owner = listing?.agent?.userId else { return false }
        return me == owner
    }

    /// 첫 메시지 부담을 줄이는 질문 칩 (누르면 입력칸에 채워지고, 고쳐서 보낼 수 있다)
    static let quickQuestions = ["실제 구조가 3D랑 같나요?", "관리비에 뭐가 포함돼요?", "방 보러 가도 될까요?",
                                 "입주 날짜 조정되나요?", "주차 되나요?"]

    /// 위쪽 제목: 매물 카드가 있으면 비워 두고, 매물 정보가 없는 채팅에서만 상대 이름
    private var roomTitle: String {
        guard loaded, detail?.listing == nil else { return "" }
        return detail?.counterpartName ?? "채팅"
    }

    private var inputBar: some View {
        VStack(spacing: DB.Space.s) {
            if !isListingOwner && text.isEmpty && !isReadOnly {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DB.Space.xs) {
                        ForEach(Self.quickQuestions, id: \.self) { q in
                            Button { text = q } label: {
                                Text(q)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DB.accent)
                                    .padding(.horizontal, DB.Space.m)
                                    .padding(.vertical, DB.Space.s)
                                    .background(DB.accentSoft, in: Capsule())
                                    .overlay(Capsule().stroke(DB.accentLine))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, DB.Space.m)
                }
            }
            if isReadOnly {
                Label("매물이 내려가 더 이상 메시지를 보낼 수 없습니다", systemImage: "lock.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DB.sub)
                    .padding(.horizontal, DB.Space.m)
            } else if tooLong {
                Text("메시지는 \(Self.maxMessage)자까지 보낼 수 있습니다")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DB.danger)
                    .padding(.horizontal, DB.Space.m)
            }
            HStack(spacing: DB.Space.s) {
                TextField(isReadOnly ? "보낼 수 없는 채팅입니다" : "메시지 보내기", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .disabled(isReadOnly)
                    .font(.subheadline)
                    .padding(.horizontal, DB.Space.l)
                    .padding(.vertical, DB.Space.s)
                    .background(DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.l))

                Button {
                    Task { await send() }
                } label: {
                    Text("전송")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, DB.Space.l)
                        .frame(height: 34)
                        .background(canSend ? DB.accent : DB.accentLine, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            .padding(.horizontal, DB.Space.m)
        }
        .padding(.vertical, DB.Space.s)
        .background(Color.white)
    }


    private func isMine(_ m: ChatMessage) -> Bool {
        guard let me = session.userId, let sender = m.senderId else { return false }
        return me == sender
    }

    private func refresh() async {
        do {
            let d = try await ChatAPI.room(chatId)
            detail = d
            let server = d.messages ?? []
            if server != messages { messages = server }
        } catch {
            if !error.isCancellation && !loaded { self.error = error.userMessage }
        }
        loaded = true
    }

    private func send() async {
        let body = text.trimmed
        guard !body.isEmpty, !isReadOnly, body.utf16.count <= Self.maxMessage else { return }
        text = ""
        let local = ChatMessage(messageId: "local-\(UUID().uuidString)", senderId: session.userId, senderName: session.name,
                                message: body, sentAt: Fmt.nowISO())
        pending.append(local)
        do {
            try await ChatAPI.send(chatId, message: body)
            await refresh()
            pending.removeAll { $0.id == local.id }
        } catch {
            pending.removeAll { $0.id == local.id }
            text = body
            self.error = "메시지를 보내지 못했습니다. " + error.validationAwareMessage(hint: "메시지는 1000자까지 보낼 수 있습니다.")
        }
    }
}

/// 말풍선 (+ 같은 사람이 같은 분에 보낸 묶음의 마지막에만 보낸 시각)
struct MessageBubble: View {
    let message: ChatMessage
    let mine: Bool
    var time: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: DB.Space.s) {
            if !mine {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title)
                    .foregroundStyle(DB.faint)
            }
            HStack(alignment: .bottom, spacing: DB.Space.xs) {
                if mine {
                    Spacer(minLength: DB.Space.huge)
                    if let time { timeLabel(time) }
                }
                Text(message.message)
                    .font(.subheadline)
                    .foregroundStyle(mine ? Color.white : DB.ink)
                    .padding(.horizontal, DB.Space.m)
                    .padding(.vertical, DB.Space.s)
                    .background(mine ? DB.accent : DB.field, in: RoundedRectangle(cornerRadius: DB.Radius.m))
                    .opacity(message.messageId.hasPrefix("local-") ? 0.6 : 1)
                if !mine {
                    if let time { timeLabel(time) }
                    Spacer(minLength: DB.Space.huge)
                }
            }
        }
    }

    private func timeLabel(_ t: String) -> some View {
        Text(t).font(.caption2).foregroundStyle(DB.sub).fixedSize()
    }
}

/// 채팅방 말풍선 배치: 날짜가 바뀌면 구분선, 같은 사람이 같은 분에 연달아 보낸 말풍선은 마지막에만 시각을 붙인다
enum ChatTimeline {
    enum Item: Identifiable, Equatable {
        case day(String)
        case message(ChatMessage, time: String?)

        var id: String {
            switch self {
            case .day(let d): return "day-" + d
            case .message(let m, _): return m.id
            }
        }
    }

    static func items(_ messages: [ChatMessage], now: Date = Date(), calendar: Calendar = .current) -> [Item] {
        var out: [Item] = []
        var lastDay: String?
        let dates = messages.map { Fmt.parseDate($0.sentAt) }
        for (i, m) in messages.enumerated() {
            guard let date = dates[i] else {
                out.append(.message(m, time: nil))          // 보낸 시각을 모르면 구분선 · 시각 없이
                continue
            }
            let day = Fmt.chatDay(date, now: now, calendar: calendar)
            if day != lastDay {
                out.append(.day(day))
                lastDay = day
            }
            var sameGroupNext = false
            if i + 1 < messages.count, messages[i + 1].senderId == m.senderId, let next = dates[i + 1] {
                sameGroupNext = calendar.isDate(next, equalTo: date, toGranularity: .minute)
            }
            out.append(.message(m, time: sameGroupNext ? nil : Fmt.chatClock(date, calendar: calendar)))
        }
        return out
    }
}
