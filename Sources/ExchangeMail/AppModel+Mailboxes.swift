import ExchangeMailKit
import Foundation

/// VIP (S-045)와 스마트 메일상자 (S-046): 사이드바의 서버 폴더가 아닌 상자.
extension AppModel {

    /// 지금 고른 상자가 서버 폴더가 아니면 그 종류
    var selectedVirtual: VirtualMailbox? { selectedFolderID.flatMap { VirtualMailbox(id: $0) } }

    /// 목록 제목
    var listTitle: String {
        switch selectedVirtual {
        case .flagged: L("깃발 표시")
        case .flagColor(let c): L("\(c.label) 깃발")
        case .allVIPs: "VIP"
        case .allInboxes: L("모든 받은 편지함")
        case .vip(let address): mailboxes.vip(address: address)?.title ?? address
        case .smart(let id): mailboxes.smart.first { $0.id == id }?.name ?? L("스마트 메일상자")
        case nil: selectedLocalBox?.name ?? selectedFolder?.displayName ?? L("메일")
        }
    }

    /// 서버 폴더가 아닌 상자의 메일
    func loadVirtual(_ box: VirtualMailbox) async throws -> MessagePage {
        switch box {
        case .flagged:
            return try await service.flaggedMessages()
        case .flagColor(let color):
            let page = try await service.flaggedMessages()
            return MessagePage(messages: page.messages.filter { flagColor(for: $0) == color }, nextLink: nil, serverFiltered: false)
        case .vip(let address):
            return try await service.messages(fromSender: address)
        case .allInboxes:
            // 모든 받은 편지함 (M23): 계정마다 받은 편지함 첫 쪽을 합친다
            return try await router.allInboxes(inboxIDs: inboxIDs)
        case .allVIPs:
            // VIP마다 따로 찾아야 하므로 동시에 묻는다 (한 명씩 차례로 기다리면 사람 수만큼 느렸다)
            let searches = mailboxes.vips.map { vip in
                Task { try await self.service.messages(fromSender: vip.address).messages }
            }
            var all: [MailMessage] = []
            for search in searches { all += try await search.value }
            let sorted = all.sorted { ($0.receivedDateTime ?? .distantPast) > ($1.receivedDateTime ?? .distantPast) }
            return MessagePage(messages: sorted, nextLink: nil, serverFiltered: false)
        case .smart(let id):
            guard let smart = mailboxes.smart.first(where: { $0.id == id }) else {
                return MessagePage(messages: [], nextLink: nil, serverFiltered: false)
            }
            let vips = mailboxes.vipAddresses
            progressText = L("'\(smart.name)'에 맞는 메일을 찾는 중…")
            defer { progressText = nil }
            // 한 번 찾은 결과는 저장해 두고 새로 받은 메일만 더 찾는다 (S-079). 새로 고침을 눌렀으면 처음부터.
            var query = SmartQuery(smart: smart, vips: vips)
            query.fullRescan = smartRescanRequested
            smartRescanRequested = false
            let page = try await service.collectMessages(folderID: smart.serverFolderID, query: query)
            // 폴더를 고르지 않았으면 지운 편지함과 정크 메일은 뺀다 (맥 Mail과 같다).
            let skipped = smart.usable.contains { $0.field == .folder } ? Set<String>() : skippedFolderIDs
            let kept = page.messages.filter { m in
                !(m.parentFolderId.map { skipped.contains($0) } ?? false) && smart.matches(m, vips: vips)
            }
            return MessagePage(messages: kept, nextLink: nil, serverFiltered: false)
        }
    }

    /// 지운 편지함과 정크 메일 폴더의 id
    var skippedFolderIDs: Set<String> {
        Set(folders.filter { ["deleteditems", "junkemail"].contains($0.kind ?? "") }.map(\.id)
            + ["deleteditems", "junkemail"])
    }

    // MARK: VIP

    /// 보낸 사람을 VIP 편집기에 연다 (새로 지정하거나 이름·아이콘을 바꾼다).
    func editVIP(for m: MailMessage) {
        guard let address = m.from?.emailAddress.address, !address.isEmpty else { return }
        editingVIP = mailboxes.vip(address: address) ?? VIP(address: address, name: m.from?.emailAddress.name ?? "")
    }

    /// 주소 하나로 VIP 편집기를 연다 (머리글 주소 메뉴)
    func editVIP(address: String, name: String?) {
        editingVIP = mailboxes.vip(address: address) ?? VIP(address: address, name: name ?? "")
    }

    func saveVIP(_ vip: VIP) {
        mailboxes.save(vip)
        editingVIP = nil
        updateMenu()
        if selectedVirtual == .allVIPs { Task { await loadMessages(keepSelection: true) } }
    }

    func removeVIP(address: String) {
        mailboxes.removeVIP(address: address)
        updateMenu()
        if selectedVirtual == .vip(address: address.lowercased()) {
            selectedFolderID = "inbox"
        } else if selectedVirtual == .allVIPs {
            Task { await loadMessages(keepSelection: true) }
        }
    }

    // MARK: 스마트 메일상자

    func newSmartMailbox() {
        editingSmart = SmartMailbox(name: "", conditions: [.init(field: .unread)])
    }

    func saveSmart(_ box: SmartMailbox) {
        mailboxes.save(box)
        editingSmart = nil
        if selectedFolderID == box.id {
            Task { await loadMessages(keepSelection: true) }
        } else {
            // 사이드바에 줄이 생긴 다음 차례에 고른다: 줄을 넣으면서 바로 고르면 표가 재진입 경고를 냈다
            let id = box.id
            Task { @MainActor in self.selectedFolderID = id }
        }
    }

    func removeSmart(id: String) {
        // 골라져 있는 상자면 받은 편지함을 먼저 고르고 다음 차례에 지운다: 골라진 줄을 먼저 없애면 사이드바 표가
        // 선택을 바꾸는 도중에 앱이 또 선택을 바꿔 재진입 경고가 났다.
        guard selectedFolderID == id else {
            mailboxes.removeSmart(id: id)
            return
        }
        selectedFolderID = folders.first { $0.kind == "inbox" }?.id ?? "inbox"
        Task { @MainActor in self.mailboxes.removeSmart(id: id) }
    }
}
