import ExchangeMailKit
import Foundation
import Observation

/// 서명 여러 개와 상황별 기본 규칙. `<Store.directory>/signatures.json`에 바로 저장한다.
/// iCloud 동기화(`SignatureCloudSync`)를 위해 규칙을 고친 시각과 지운 서명의 기록도 함께 저장한다.
@Observable
final class SignatureStore {
    var signatures: [Signature] = [] { didSet { save() } }
    var rules = SignatureRules() {
        didSet {
            if !loading { rulesUpdatedAt = Date() }
            save()
        }
    }

    @ObservationIgnored private let url: URL
    @ObservationIgnored private var loading = false
    @ObservationIgnored private(set) var rulesUpdatedAt = Date.distantPast
    @ObservationIgnored private(set) var deleted: [DeletedSignature] = []
    /// 사람이 서명이나 규칙을 바꿀 때마다 불린다 (iCloud 동기화가 받는다). 동기화가 값을 넣을 때는 부르지 않는다.
    @ObservationIgnored var onLocalChange: (() -> Void)?

    init(url: URL) {
        self.url = url
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SignatureSyncState.self, from: data) else { return }
        loading = true
        signatures = state.signatures
        rules = state.rules
        rulesUpdatedAt = state.rulesUpdatedAt
        deleted = state.deleted
        // 규칙을 고친 시각이 없는 예전 파일: 파일을 마지막으로 쓴 때로 본다 (기기마다 시각이 달라야 어느 쪽이 새것인지 정할 수 있다)
        if rulesUpdatedAt == .distantPast, rules != SignatureRules(),
           let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
            rulesUpdatedAt = modified
        }
        loading = false
    }

    /// 동기화할 때 넘기는 지금 상태
    var syncState: SignatureSyncState {
        SignatureSyncState(signatures: signatures, rules: rules, rulesUpdatedAt: rulesUpdatedAt, deleted: deleted)
    }

    /// 동기화가 합친 결과를 넣는다. 사람이 바꾼 것으로 치지 않는다 (규칙 시각을 바꾸지 않고, 동기화를 다시 부르지 않는다).
    func apply(_ state: SignatureSyncState) {
        loading = true
        if signatures != state.signatures { signatures = state.signatures }
        if rules != state.rules { rules = state.rules }
        rulesUpdatedAt = state.rulesUpdatedAt
        deleted = state.deleted
        loading = false
        write()
    }

    private func save() {
        guard !loading else { return }
        write()
        onLocalChange?()
    }

    private func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(syncState) else { return }
        try? data.write(to: url, options: .atomic)
    }

    var fileExists: Bool { FileManager.default.fileExists(atPath: url.path) }

    func signature(id: UUID?) -> Signature? {
        guard let id else { return nil }
        return signatures.first { $0.id == id }
    }

    func defaultSignature(kind: ComposeKind, account: String?) -> Signature? {
        signature(id: rules.signatureID(kind: kind, account: account))
    }

    @discardableResult
    func add(name: String? = nil) -> Signature {
        let s = Signature(name: name ?? nextName(),
                          html: L("<div style=\"font-family:-apple-system,'Apple SD Gothic Neo';font-size:13px\">이름<br>회사 · 직함</div>"))
        signatures.append(s)
        return s
    }

    private func nextName() -> String {
        let names = Set(signatures.map(\.name))
        var n = signatures.count + 1
        while names.contains(L("서명 \(n)")) { n += 1 }
        return L("서명 \(n)")
    }

    func delete(id: UUID) {
        deleted.removeAll { $0.id == id }
        deleted.append(DeletedSignature(id: id))   // 다른 기기에서도 지워지도록 기록한다
        signatures.removeAll { $0.id == id }
        rules.forget(id)
    }

    func update(id: UUID, name: String? = nil, html: String? = nil) {
        guard let i = signatures.firstIndex(where: { $0.id == id }) else { return }
        var s = signatures[i]
        if let name { s.name = name }
        if let html { s.html = html }
        guard s != signatures[i] else { return }
        s.updatedAt = Date()
        signatures[i] = s
    }

    /// 설정 화면의 "기본 서명" 고르기: nil은 "없음".
    func ruleSelection(_ kind: ComposeKind) -> UUID? {
        guard let id = rules.defaults[kind.ruleKind.rawValue], id != SignatureRules.noneID else { return nil }
        return signature(id: id)?.id
    }

    func setRule(_ kind: ComposeKind, to id: UUID?) {
        rules.defaults[kind.ruleKind.rawValue] = id ?? SignatureRules.noneID
    }

    /// 규칙 한 줄 (S-021). `account`가 nil이면 모든 계정. 지워진 서명을 가리키면 "없음"으로 보인다.
    func choice(_ kind: ComposeKind, account: String?) -> RuleChoice {
        let c = rules.choice(kind: kind, account: account)
        if case .signature(let id) = c, signature(id: id) == nil { return .none }
        return c
    }

    func setChoice(_ choice: RuleChoice, kind: ComposeKind, account: String?) {
        rules.setChoice(choice, kind: kind, account: account)
    }
}
