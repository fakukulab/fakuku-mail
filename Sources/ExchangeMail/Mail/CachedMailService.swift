import ExchangeMailKit
import Foundation

/// 오프라인 캐시를 끼운 메일 서비스 (S-026). 읽기는 성공하면 저장하고, 네트워크가 없으면 저장된 것을 돌려준다.
/// 쓰기(보내기, 옮기기, 읽음 표시)는 오프라인이면 하지 않고 `OfflineError`를 던진다.
final class CachedMailService: MailService {
    let remote: any MailService
    private let base: URL
    private let account: () -> String?
    /// 설정 > 계정 > "최근 메일을 이 Mac에 저장"
    private let enabled: () -> Bool
    /// 오프라인 상태가 바뀔 때 (AppModel이 막대를 띄운다)
    var onOfflineChange: ((Bool) -> Void)?
    private(set) var isOffline = false
    /// 캐시 파일 쓰기용 (메인 스레드 밖, 순서대로)
    private static let writer = DispatchQueue(label: "FAKUKUMail.cache-writer", qos: .utility)

    init(remote: any MailService, base: URL, account: @escaping () -> String?, enabled: @escaping () -> Bool) {
        self.remote = remote
        self.base = base
        self.account = account
        self.enabled = enabled
    }

    /// 지금 계정의 캐시. 로그인 전이면 nil.
    var cache: MailCache? {
        guard let email = account(), !email.isEmpty else { return nil }
        return MailCache.forAccount(email, base: base)
    }

    private var writableCache: MailCache? { enabled() ? cache : nil }

    private func setOffline(_ offline: Bool) {
        guard offline != isOffline else { return }
        isOffline = offline
        onOfflineChange?(offline)
    }

    /// 서버에서 읽고 저장한다. 오프라인이면 `fallback`(저장된 것)을, 그것도 없으면 오류를 던진다.
    private func read<T: Sendable>(_ load: () async throws -> T, save: @escaping @Sendable (MailCache, T) -> Void,
                                   fallback: (MailCache) -> T?) async throws -> T {
        do {
            let value = try await load()
            setOffline(false)
            // 저장(JSON 만들기, 파일 쓰기, 오래된 것 정리)은 메인 스레드 밖에서 한다: 화면이 멈추지 않게.
            // 한 줄로 차례대로 쓴다 (본문을 쓴 뒤에 그 메일의 첨부를 쓰도록).
            if let c = writableCache { Self.writer.async { save(c, value) } }
            return value
        } catch let error where OfflineError.isOffline(error) {
            setOffline(true)
            if let c = cache, let saved = fallback(c) { return saved }
            throw error
        }
    }

    /// 쓰기: 오프라인이면 하지 않는다.
    private func write<T>(_ what: String, _ action: () async throws -> T) async throws -> T {
        do {
            let value = try await action()
            setOffline(false)
            return value
        } catch let error where OfflineError.isOffline(error) {
            setOffline(true)
            throw OfflineError.unavailable(what)
        }
    }

    // MARK: 읽기

    /// 한 번 열었던 메일은 서버를 기다리지 않고 이 Mac에 저장된 것으로 바로 보인다 (받은 메일은 바뀌지 않는다).
    func cachedMessageReader(id: String) -> (@Sendable () -> CachedMessage?)? {
        guard PendingDrafts.id(fromMessageID: id) == nil, enabled(), let c = cache else { return nil }
        return {
            guard let saved = c.message(id: id), saved.message.body != nil else { return nil }
            return CachedMessage(message: saved.message, attachments: saved.attachments)
        }
    }

    func folderSizes(_ folderIDs: [String]) async throws -> [String: Int64] {
        try await write(L("크기를 셀")) { try await remote.folderSizes(folderIDs) }
    }

    func folders() async throws -> [MailFolder] {
        try await read({ try await remote.folders() }, save: { $0.saveFolders($1) }, fallback: { $0.folders() })
    }

    func messages(folderID: String, search: String?, filter: MailFilter?, oldestFirst: Bool) async throws -> MessagePage {
        // 검색은 서버에서만 된다.
        if let search, !search.isEmpty {
            return try await write(L("검색할")) {
                try await remote.messages(folderID: folderID, search: search, filter: filter, oldestFirst: oldestFirst)
            }
        }
        // 거르거나 뒤집은 목록은 폴더 목록으로 저장하지 않는다. 오프라인이면 저장된 목록을 앱이 거른다.
        let plain = !(filter?.isActive ?? false) && !oldestFirst
        return try await read({ try await remote.messages(folderID: folderID, search: nil, filter: filter, oldestFirst: oldestFirst) },
                              save: { if plain { $0.saveList(folderID: folderID, messages: $1.messages, nextLink: $1.nextLink) } },
                              fallback: { c in
                                  c.list(folderID: folderID).map { MessagePage(messages: $0.messages, nextLink: nil, serverFiltered: false) }
                              })
    }

    func categories() async throws -> [String] {
        try await write(L("범주를 불러올")) { try await remote.categories() }
    }

    func nextPage(_ link: String) async throws -> MessagePage {
        try await write(L("더 불러올")) { try await remote.nextPage(link) }
    }

    func message(id: String) async throws -> MailMessage {
        // 이 Mac에만 저장된 초안 (S-072)
        if let p = PendingDrafts.id(fromMessageID: id) {
            guard let saved = PendingDrafts.load(p) else { throw GraphError(status: 404, code: nil, message: "") }
            return saved.message
        }
        return try await read({ try await remote.message(id: id) }, save: { $0.saveMessage($1) },
                       fallback: { $0.message(id: id)?.message })
    }

    func attachments(messageID: String) async throws -> [FileAttachment] {
        if PendingDrafts.id(fromMessageID: messageID) != nil { return [] }
        return try await read({ try await remote.attachments(messageID: messageID) },
                       save: { $0.saveAttachments($1, messageID: messageID) },
                       fallback: { $0.message(id: messageID)?.attachments })
    }

    func attachmentContent(messageID: String, attachmentID: String) async throws -> Data {
        try await write(L("첨부를 받을")) { try await remote.attachmentContent(messageID: messageID, attachmentID: attachmentID) }
    }

    func conversation(id: String) async throws -> [MailMessage] {
        try await write(L("대화를 불러올")) { try await remote.conversation(id: id) }
    }

    func searchAll(_ text: String) async throws -> MessagePage {
        try await write(L("검색할")) { try await remote.searchAll(text) }
    }

    /// 스마트 메일상자 (S-079): 한 번 찾은 결과를 저장해 두고, 다음에는 그 뒤에 받은 메일만 서버에 물어 더한다.
    /// 앱을 다시 열어도 모든 메일을 다시 훑지 않는다. 새로 고침(`fullRescan`)이면 처음부터 찾는다.
    /// 읽지 않음·깃발 조건은 매번 찾는다 (`SmartMailbox.reusesResults`).
    func collectMessages(folderID: String?, query: SmartQuery) async throws -> MessagePage {
        let what = L("스마트 메일상자를 불러올")
        guard let smart = query.smart, smart.reusesResults, let c = writableCache else {
            return try await write(what) { try await remote.collectMessages(folderID: folderID, query: query) }
        }
        let key = smart.resultKey(vips: query.vips, folderID: folderID)
        let started = Date()
        let saved = query.fullRescan ? nil : c.smartList(key: key)
        var ask = query
        // 서버 시각과 이 Mac 시각이 조금 달라도 놓치지 않게 한 시간 겹쳐 찾는다 (같은 메일은 합칠 때 하나가 된다)
        ask.since = saved.map { $0.scannedAt.addingTimeInterval(-Self.smartOverlap) }
        let page: MessagePage
        do {
            page = try await write(what) { try await remote.collectMessages(folderID: folderID, query: ask) }
        } catch let error where OfflineError.isOffline(error) || error is OfflineError {
            // 인터넷이 없으면 저장된 결과를 그대로 보인다
            if let saved { return MessagePage(messages: saved.messages, nextLink: nil, serverFiltered: false) }
            throw error
        }
        let merged = saved.map { SmartMailbox.merge($0.messages, page.messages) } ?? page.messages
        let list = MailCache.SmartList(messages: merged, scannedAt: started)
        Self.writer.async { c.saveSmartList(list, key: key) }
        return MessagePage(messages: merged, nextLink: nil, serverFiltered: false)
    }

    /// VIP·스마트 메일상자·깃발 같은 가상 메일상자의 마지막 결과를 저장해 둔다: 다음에 누르면 서버를 기다리지 않고 바로 보인다.
    /// 설정 > 계정 > "최근 메일을 이 Mac에 저장"을 끄면 저장하지 않는다.
    func rememberList(folderID: String, messages: [MailMessage]) {
        guard let c = writableCache else { return }
        Self.writer.async { c.saveList(folderID: folderID, messages: messages, nextLink: nil) }
    }

    /// 새 메일만 찾을 때 앞으로 겹쳐 찾는 시간
    static let smartOverlap: TimeInterval = 3600

    /// 저장된 스마트 메일상자 결과도 바로 고친다 (옮기기·지우기는 빼고, 읽음·깃발은 바꾼다)
    private func patchSmart(_ change: @escaping @Sendable (inout [MailMessage]) -> Bool) {
        guard let c = writableCache else { return }
        Self.writer.async { c.updateSmartLists(change) }
    }

    private func dropFromSmart(_ ids: Set<String>) {
        patchSmart { list in
            let before = list.count
            list.removeAll { ids.contains($0.id) }
            return list.count != before
        }
    }

    /// 저장된 스마트 메일상자 결과와 폴더 목록의 읽음 상태를 바꾼다 (S-079, S-081)
    private func setReadInSmart(_ ids: Set<String>, read: Bool) {
        guard !ids.isEmpty, let c = writableCache else { return }
        let change: @Sendable (inout [MailMessage]) -> Bool = { list in
            var changed = false
            for i in list.indices where ids.contains(list[i].id) && list[i].isRead != read {
                list[i].isRead = read
                changed = true
            }
            return changed
        }
        Self.writer.async {
            c.updateSmartLists(change)
            c.updateLists(change)
        }
    }

    func messages(fromSender address: String) async throws -> MessagePage {
        try await write(L("VIP 메일을 불러올")) { try await remote.messages(fromSender: address) }
    }

    func flaggedMessages() async throws -> MessagePage {
        try await read({ try await remote.flaggedMessages() },
                       save: { $0.saveList(folderID: FolderOrder.flaggedID, messages: $1.messages, nextLink: nil) },
                       fallback: { c in c.list(folderID: FolderOrder.flaggedID).map { MessagePage(messages: $0.messages, nextLink: nil) } })
    }

    // MARK: 쓰기

    func setFlag(id: String, flagged: Bool) async throws {
        try await write(L("깃발을 바꿀")) { try await remote.setFlag(id: id, flagged: flagged) }
        patchSmart { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
            list[i].flag = flagged ? .flagged : .notFlagged
            return true
        }
    }

    func copy(id: String, to destination: String) async throws {
        try await write(L("복사할")) { try await remote.copy(id: id, to: destination) }
    }

    func setImportance(id: String, importance: String) async throws {
        try await write(L("우선 순위를 바꿀")) { try await remote.setImportance(id: id, importance: importance) }
    }

    func markReplyState(id: String, state: ReplyState) async throws {
        try await write(L("답장 표시를 남길")) { try await remote.markReplyState(id: id, state: state) }
        patchSmart { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
            list[i].replyState = state
            return true
        }
    }

    func mimeContent(id: String) async throws -> Data {
        if let p = PendingDrafts.id(fromMessageID: id), let saved = PendingDrafts.load(p) { return saved.mime }
        return try await write(L("원본을 불러올")) { try await remote.mimeContent(id: id) }
    }

    func scheduleDraft(id: String, at date: Date) async throws {
        try await write(L("예약할")) { try await remote.scheduleDraft(id: id, at: date) }
    }

    func rules() async throws -> [MessageRule] {
        try await write(L("규칙을 불러올")) { try await remote.rules() }
    }

    func createRule(_ rule: MessageRule) async throws -> MessageRule {
        try await write(L("규칙을 만들")) { try await remote.createRule(rule) }
    }

    func setRule(id: String, enabled: Bool) async throws {
        try await write(L("규칙을 바꿀")) { try await remote.setRule(id: id, enabled: enabled) }
    }

    func deleteRule(id: String) async throws {
        try await write(L("규칙을 지울")) { try await remote.deleteRule(id: id) }
    }

    func updateRule(id: String, displayName: String?, sequence: Int?) async throws {
        try await write(L("규칙을 바꿀")) { try await remote.updateRule(id: id, displayName: displayName, sequence: sequence) }
    }

    func setCategories(id: String, categories: [String]) async throws {
        try await write(L("범주를 바꿀")) { try await remote.setCategories(id: id, categories: categories) }
    }

    func automaticReplies() async throws -> AutomaticReplies {
        try await write(L("자동 응답을 불러올")) { try await remote.automaticReplies() }
    }

    func setAutomaticReplies(_ settings: AutomaticReplies) async throws {
        try await write(L("자동 응답을 저장할")) { try await remote.setAutomaticReplies(settings) }
    }

    func event(id: String) async throws -> MailEvent {
        try await write(L("일정을 확인할")) { try await remote.event(id: id) }
    }

    func meetingCheck(eventID: String) async throws -> MeetingCheck {
        try await write(L("일정을 확인할")) { try await remote.meetingCheck(eventID: eventID) }
    }

    func respond(toEvent eventID: String, with response: MeetingResponse) async throws {
        try await write(L("회의 초대에 답할")) { try await remote.respond(toEvent: eventID, with: response) }
    }

    func createFolder(name: String, parentID: String?) async throws -> MailFolder {
        try await write(L("폴더를 만들")) { try await remote.createFolder(name: name, parentID: parentID) }
    }

    func renameFolder(id: String, name: String) async throws {
        try await write(L("폴더 이름을 바꿀")) { try await remote.renameFolder(id: id, name: name) }
    }

    func deleteFolder(id: String) async throws {
        try await write(L("폴더를 지울")) { try await remote.deleteFolder(id: id) }
    }

    func setRead(id: String, read: Bool) async throws {
        if PendingDrafts.id(fromMessageID: id) != nil { return }
        try await write(L("읽음 상태를 바꿀")) { try await remote.setRead(id: id, read: read) }
        setReadInSmart([id], read: read)
    }

    func setRead(ids: [String], read: Bool) async throws -> [String] {
        let done = try await write(L("읽음 상태를 바꿀")) { try await remote.setRead(ids: ids, read: read) }
        setReadInSmart(Set(done), read: read)
        return done
    }

    func move(id: String, to destination: String) async throws -> String {
        // 이 Mac에만 저장된 초안 (S-072): 지운 편지함으로 보내면 버린다. 다른 곳으로는 서버에 올라간 뒤에 옮긴다.
        if let p = PendingDrafts.id(fromMessageID: id) {
            let kind = cache?.folders()?.first { $0.id == destination }?.kind ?? destination
            guard kind == "deleteditems" else { throw PendingDrafts.Problem.cannotMove }
            PendingDrafts.remove(p)
            return id
        }
        let newID = try await write(L("옮길")) { try await remote.move(id: id, to: destination) }
        // 옮긴 메일은 id와 폴더가 바뀐다 (지운 편지함·정크로 옮긴 것은 스마트 메일상자가 빼고 보인다)
        patchSmart { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
            list[i].id = newID
            list[i].parentFolderId = destination
            return true
        }
        return newID
    }

    func sendMIME(_ mime: Data) async throws {
        try await write(L("보낼")) { try await remote.sendMIME(mime) }
    }

    func saveDraft(_ mime: Data, preview: DraftPreview, replacing oldID: String?) async throws -> String {
        try await write(L("메시지를 저장할")) { try await remote.saveDraft(mime, preview: preview, replacing: oldID) }
    }

    func deleteMessage(id: String) async throws {
        // 이 Mac에만 저장된 초안은 그 파일을 지운다 (인터넷 없이도)
        if let p = PendingDrafts.id(fromMessageID: id) { PendingDrafts.remove(p); return }
        try await write(L("지울")) { try await remote.deleteMessage(id: id) }
        dropFromSmart([id])
    }

    func uploadAttachment(_ attachment: OutgoingAttachment, toMessage id: String,
                          progress: @escaping (Double) -> Void) async throws {
        try await write(L("첨부를 올릴")) { try await remote.uploadAttachment(attachment, toMessage: id, progress: progress) }
    }

    func sendDraft(id: String) async throws {
        try await write(L("보낼")) { try await remote.sendDraft(id: id) }
    }

    /// 다시 연결: 폴더를 한 번 읽어 본다.
    func retry() async -> Bool {
        _ = try? await folders()
        return !isOffline
    }

    /// 저장된 메일을 지운다. 쓰기 줄(writer)에 남은 저장이 다 끝난 뒤에 지운다:
    /// 바로 지우면 줄에 있던 저장이 그 뒤에 다시 써서 사본이 남았다 (계정 빼기, 설정의 저장된 메일 지우기).
    func clearCache() {
        guard let c = cache else { return }
        Self.writer.sync { c.clear() }
    }
}
