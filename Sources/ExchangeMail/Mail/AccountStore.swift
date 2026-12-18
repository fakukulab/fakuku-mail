import ExchangeMailKit
import Foundation
import Observation

// M23 계정 여러 개. 계정마다 로그인(GraphAuth, 키체인 항목이 따로)과 메일 서비스(오프라인 캐시 포함)가 있다.
// 계정 목록(키체인 항목 이름)은 UserDefaults "accounts.ids"에. 예전 버전의 계정은 "primary".

/// 계정 하나
final class MailAccount: Identifiable {
    let id: String
    let auth: GraphAuth
    let service: CachedMailService
    /// iCloud·Gmail 같은 IMAP 계정이면 서버 설정 (M24). nil이면 Microsoft Exchange.
    let imap: IMAPAccountConfig?
    /// 공유 사서함이면 주소와 주인 계정. `auth`는 주인 계정의 로그인을 같이 쓴다 (로그아웃하지 않는다).
    let shared: SharedMailboxConfig?

    init(id: String, auth: GraphAuth, service: CachedMailService, imap: IMAPAccountConfig? = nil,
         shared: SharedMailboxConfig? = nil) {
        self.id = id
        self.auth = auth
        self.service = service
        self.imap = imap
        self.shared = shared
    }

    /// 계정 종류 이름 (설정 > 계정 목록)
    var kindName: String { shared != nil ? L("공유 사서함") : imap?.providerName ?? "Exchange" }  // l10n: data

    /// 이 메일상자의 주소. 공유 사서함은 그 사서함 주소 (보낼 때 보낸 사람).
    var email: String { shared?.address ?? auth.email ?? "" }
    /// 보낸 사람 이름. 공유 사서함은 이름을 모르므로 비운다 (Exchange가 사서함 이름을 붙인다).
    var senderName: String? { shared == nil ? auth.displayName : nil }
    var title: String { senderName.map { "\($0) — \(email)" } ?? email }
}

@Observable
final class AccountStore {
    private(set) var accounts: [MailAccount] = []
    /// 사이드바에서 고른 폴더의 계정. 보내기·규칙·자동 응답은 이 계정에.
    var activeID: String?
    /// 새 계정을 더할 때 쓰는 로그인 (계정이 하나도 없으면 로그인 화면이 이것을 쓴다)
    private(set) var pending: GraphAuth

    /// 계정마다 설명 (설정 > 계정 > 설명). 사이드바 구역 이름에 쓴다. 비어 있으면 이메일 주소.
    private(set) var descriptions: [String: String] =
        UserDefaults.standard.dictionary(forKey: "accounts.descriptions") as? [String: String] ?? [:]

    /// 로그인, IMAP 설정(M24), 공유 사서함 주소 → 메일 서비스
    @ObservationIgnored private let makeService: (GraphAuth, IMAPAccountConfig?, String?) -> CachedMailService
    @ObservationIgnored private let persist: Bool
    private static let idsKey = "accounts.ids"

    var active: MailAccount? { accounts.first { $0.id == activeID } ?? accounts.first }

    /// `demoEmail`이 있으면 데모 계정 하나 (스냅숏, 셀프 테스트)
    init(demoEmail: String?, makeService: @escaping (GraphAuth, IMAPAccountConfig?, String?) -> CachedMailService) {
        self.makeService = makeService
        persist = demoEmail == nil && !Store.isOverridden
        if let demoEmail {
            let auth = GraphAuth(accountKey: "demo", demoEmail: demoEmail)
            pending = auth
            accounts = [MailAccount(id: "demo", auth: auth, service: makeService(auth, nil, nil))]
        } else {
            pending = GraphAuth(accountKey: UUID().uuidString)
            var ids = UserDefaults.standard.stringArray(forKey: Self.idsKey) ?? []
            if ids.isEmpty { ids = ["primary"] }   // 예전 버전: 키체인 "primary"에 계정 하나
            let imap = Self.savedIMAP()
            let shared = Self.savedShared()
            for id in ids {
                if let config = imap[id] {
                    let auth = GraphAuth(accountKey: id, identityEmail: config.email, name: config.name)
                    accounts.append(MailAccount(id: id, auth: auth, service: makeService(auth, config, nil), imap: config))
                    continue
                }
                if let config = shared[id] {
                    // 주인 계정이 앞에 있다 (공유 사서함은 주인 뒤에 더해진다). 주인이 없으면 건너뛴다.
                    if let owner = accounts.first(where: { $0.id == config.ownerID }) {
                        accounts.append(MailAccount(id: id, auth: owner.auth,
                                                    service: makeService(owner.auth, nil, config.address), shared: config))
                    }
                    continue
                }
                let auth = GraphAuth(accountKey: id)
                if auth.isSignedIn { accounts.append(MailAccount(id: id, auth: auth, service: makeService(auth, nil, nil))) }
            }
        }
        activeID = accounts.first?.id
    }

    /// 계정 추가: Microsoft 로그인 창으로 로그인하고, 성공하면 목록에 넣는다.
    /// 이미 있는 주소면 넣지 않는다 (그 로그인은 지운다). 더한 계정을 돌려준다.
    @discardableResult
    func addAccount(email: String?) async -> MailAccount? {
        let auth = pending
        await auth.signIn(email: email)
        guard auth.isSignedIn, let address = auth.email?.lowercased(), !address.isEmpty else { return nil }
        if accounts.contains(where: { $0.email.lowercased() == address }) {
            auth.signOut()
            pending = GraphAuth(accountKey: UUID().uuidString)
            pending.lastError = L("이미 추가한 계정입니다: \(address)")
            return nil
        }
        let account = MailAccount(id: auth.accountKey, auth: auth, service: makeService(auth, nil, nil))
        accounts.append(account)
        if activeID == nil { activeID = account.id }
        pending = GraphAuth(accountKey: UUID().uuidString)
        save()
        return account
    }

    /// 계정 빼기: 이 Mac에 저장한 그 계정의 메일과 로그인을 지운다 (서버의 메일은 그대로).
    func remove(_ id: String) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        // 주인 계정을 빼면 그 로그인으로 열던 공유 사서함도 뺀다
        for child in accounts where child.shared?.ownerID == id { remove(child.id) }
        account.service.clearCache()
        if account.shared != nil {
            // 공유 사서함: 주인 계정의 로그인은 그대로 둔다
            var saved = Self.savedShared()
            saved[id] = nil
            if persist { Self.saveShared(saved) }
        } else if account.imap != nil {
            if let s = account.service.remote as? IMAPMailService { Task { await s.close() } }
            Keychain.delete(account: Self.passwordKey(id))
            var saved = Self.savedIMAP()
            saved[id] = nil
            if persist { Self.saveIMAP(saved) }
        } else {
            account.auth.signOut()
        }
        accounts.removeAll { $0.id == id }
        if activeID == id { activeID = accounts.first?.id }
        save()
    }

    /// 사이드바·설정에 보일 계정 이름
    func title(for account: MailAccount) -> String {
        let d = descriptions[account.id]?.trimmingCharacters(in: .whitespaces) ?? ""
        return d.isEmpty ? (account.email.isEmpty ? L("메일상자") : account.email) : d
    }

    func setDescription(_ text: String, for id: String) {
        descriptions[id] = text
        if persist { UserDefaults.standard.set(descriptions, forKey: "accounts.descriptions") }
    }

    // MARK: IMAP 계정 (M24)

    private static let imapKey = "accounts.imap"

    /// 앱 암호를 둘 키체인 항목 이름
    static func passwordKey(_ id: String) -> String { "imap.\(id)" }

    static func password(for id: String) -> String {
        Keychain.load(account: passwordKey(id)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func savedIMAP() -> [String: IMAPAccountConfig] {
        guard let data = UserDefaults.standard.data(forKey: imapKey) else { return [:] }
        return (try? JSONDecoder().decode([String: IMAPAccountConfig].self, from: data)) ?? [:]
    }

    private static func saveIMAP(_ configs: [String: IMAPAccountConfig]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(configs), forKey: imapKey)
    }

    /// iCloud·Gmail 계정 추가: 앱 암호로 로그인되는지 먼저 확인하고, 되면 목록에 넣는다.
    @discardableResult
    func addIMAPAccount(_ config: IMAPAccountConfig, password: String) async throws -> MailAccount {
        let address = config.email.lowercased()
        if accounts.contains(where: { $0.email.lowercased() == address }) {
            throw IMAPError.server(L("이미 추가한 계정입니다: \(address)"))
        }
        try await IMAPMailService.verify(config, password: password)
        let id = UUID().uuidString
        Keychain.save(Data(password.utf8), account: Self.passwordKey(id))
        if persist {
            var saved = Self.savedIMAP()
            saved[id] = config
            Self.saveIMAP(saved)
        }
        let auth = GraphAuth(accountKey: id, identityEmail: config.email, name: config.name)
        let account = MailAccount(id: id, auth: auth, service: makeService(auth, config, nil), imap: config)
        accounts.append(account)
        if activeID == nil { activeID = id }
        save()
        return account
    }

    // MARK: 공유 사서함

    private static let sharedKey = "accounts.shared"

    private static func savedShared() -> [String: SharedMailboxConfig] {
        guard let data = UserDefaults.standard.data(forKey: sharedKey) else { return [:] }
        return (try? JSONDecoder().decode([String: SharedMailboxConfig].self, from: data)) ?? [:]
    }

    private static func saveShared(_ configs: [String: SharedMailboxConfig]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(configs), forKey: sharedKey)
    }

    /// 공유 사서함을 열 수 있는 계정 (Microsoft Exchange 계정)
    var sharedOwners: [MailAccount] { accounts.filter { $0.imap == nil && $0.shared == nil } }

    /// 공유 사서함 추가: 주인 계정이 공유 사서함 권한을 아직 받지 않았으면 Microsoft 로그인 창으로 한 번 더 묻고,
    /// 그 사서함의 폴더를 실제로 열어 본 뒤 목록에 넣는다. 열 수 없으면 오류를 던진다.
    @discardableResult
    func addSharedMailbox(address raw: String, ownerID: String) async throws -> MailAccount {
        let config = SharedMailboxConfig(address: raw, ownerID: ownerID)
        guard AddressParser.parse(config.address).valid.count == 1 else {
            throw SharedMailboxError(L("공유 사서함 주소가 올바르지 않습니다: \(config.address)"))
        }
        guard let owner = sharedOwners.first(where: { $0.id == ownerID }) else {
            throw SharedMailboxError(L("공유 사서함을 열 Microsoft Exchange 계정이 없습니다."))
        }
        if accounts.contains(where: { $0.email.lowercased() == config.address }) {
            throw SharedMailboxError(L("이미 추가한 메일상자입니다: \(config.address)"))
        }
        if !owner.auth.hasSharedAccess {
            await owner.auth.signIn(email: owner.email, scopes: OAuth.sharedScopes, sameAccount: true)
            guard owner.auth.hasSharedAccess else {
                throw SharedMailboxError(owner.auth.lastError
                                         ?? L("공유 사서함 권한을 받지 못했습니다. Microsoft 로그인 창에서 권한을 허용해 주세요."))
            }
        }
        let service = makeService(owner.auth, nil, config.address)
        do {
            _ = try await service.remote.folders()
        } catch let error as GraphError where error.status == 403 || error.status == 404 {
            throw SharedMailboxError(L("\(config.address) 사서함을 열 수 없습니다. 이 계정(\(owner.email))에 그 사서함의 전체 액세스 권한이 있는지 Exchange 관리자에게 확인하세요."))
        }
        let id = "shared.\(UUID().uuidString)"
        if persist {
            var saved = Self.savedShared()
            saved[id] = config
            Self.saveShared(saved)
        }
        let account = MailAccount(id: id, auth: owner.auth, service: service, shared: config)
        accounts.append(account)
        save()
        return account
    }

    private func save() {
        guard persist else { return }
        UserDefaults.standard.set(accounts.map(\.id), forKey: Self.idsKey)
    }
}

struct SharedMailboxError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
