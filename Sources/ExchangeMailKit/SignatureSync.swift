import Foundation

/// 지운 서명의 기록. 다른 기기에도 "지웠다"는 것이 전해지게 남겨 둔다 (없으면 다른 기기가 다시 살려 낸다).
public struct DeletedSignature: Codable, Hashable, Sendable {
    public var id: UUID
    public var at: Date

    public init(id: UUID, at: Date = Date()) {
        self.id = id
        self.at = at
    }
}

/// 기기끼리 맞추는 서명 묶음: 서명들, 기본 서명 규칙, 지운 서명 기록.
/// iCloud의 `signatures.json`에 이 모양으로 저장하고, 각 기기의 저장 파일도 같은 모양이다.
public struct SignatureSyncState: Codable, Equatable, Sendable {
    public var signatures: [Signature]
    public var rules: SignatureRules
    /// 기본 서명 규칙을 마지막으로 고친 때. 규칙은 이 시각이 새것인 쪽을 따른다.
    public var rulesUpdatedAt: Date
    public var deleted: [DeletedSignature]

    public init(signatures: [Signature] = [], rules: SignatureRules = SignatureRules(),
                rulesUpdatedAt: Date = .distantPast, deleted: [DeletedSignature] = []) {
        self.signatures = signatures
        self.rules = rules
        self.rulesUpdatedAt = rulesUpdatedAt
        self.deleted = deleted
    }

    // 예전 파일(서명과 규칙만 있다)도 읽는다
    enum CodingKeys: String, CodingKey { case signatures, rules, rulesUpdatedAt, deleted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signatures = try c.decode([Signature].self, forKey: .signatures)
        rules = try c.decodeIfPresent(SignatureRules.self, forKey: .rules) ?? SignatureRules()
        rulesUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .rulesUpdatedAt) ?? .distantPast
        deleted = try c.decodeIfPresent([DeletedSignature].self, forKey: .deleted) ?? []
    }
}

public enum SignatureSync {
    /// 지운 기록을 남겨 두는 기간. 이보다 오래 꺼져 있던 기기가 돌아오면 지운 서명이 살아날 수 있다.
    public static let tombstoneLifetime: TimeInterval = 90 * 24 * 3600

    /// 이 기기(`local`)와 iCloud의 것(`remote`)을 합친다. 어느 쪽 내용도 잃지 않는다.
    /// - 서명: 같은 서명(id)이 양쪽에 있으면 나중에 고친 쪽. 한쪽에만 있으면 그대로 (새로 만든 것).
    /// - 지움: 지운 기록이 있고 그 시각이 서명을 마지막으로 고친 때보다 늦으면 지운다. 지운 뒤에 고쳤다면 서명이 산다.
    /// - 규칙: `rulesUpdatedAt`이 나중인 쪽. 지워진 서명을 가리키는 규칙은 뺀다.
    /// - 차례: iCloud의 차례를 따르고, 이 기기에만 있는 서명은 뒤에 붙인다 (기기마다 차례가 달라 계속 되풀이하지 않게).
    public static func merge(local: SignatureSyncState, remote: SignatureSyncState, now: Date = Date()) -> SignatureSyncState {
        var tombstones: [UUID: Date] = [:]
        for d in local.deleted + remote.deleted { tombstones[d.id] = max(tombstones[d.id] ?? .distantPast, d.at) }

        var byID: [UUID: Signature] = [:]
        for s in remote.signatures { byID[s.id] = s }
        for s in local.signatures {
            if let other = byID[s.id] { byID[s.id] = newer(s, other) } else { byID[s.id] = s }
        }
        var order: [UUID] = []
        for s in remote.signatures + local.signatures where !order.contains(s.id) { order.append(s.id) }

        var signatures: [Signature] = []
        for id in order {
            guard let s = byID[id] else { continue }
            if let at = tombstones[id], at >= s.updatedAt { continue }   // 지운 뒤에 고치지 않았다
            signatures.append(s)
            tombstones[id] = nil                                         // 다시 살았으니 지운 기록은 필요 없다
        }

        var rules = localRulesWin(local, remote) ? local.rules : remote.rules
        let rulesUpdatedAt = max(local.rulesUpdatedAt, remote.rulesUpdatedAt)
        let alive = Set(signatures.map(\.id))
        for id in Set(tombstones.keys).subtracting(alive) { rules.forget(id) }

        let deleted = tombstones
            .filter { now.timeIntervalSince($0.value) < tombstoneLifetime }
            .map { DeletedSignature(id: $0.key, at: $0.value) }
            .sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
        return SignatureSyncState(signatures: signatures, rules: rules, rulesUpdatedAt: rulesUpdatedAt, deleted: deleted)
    }

    /// 규칙은 나중에 고친 쪽. 시각이 같으면 내용으로 정해 어느 기기에서 합쳐도 같은 쪽이 되게 한다.
    private static func localRulesWin(_ local: SignatureSyncState, _ remote: SignatureSyncState) -> Bool {
        if local.rulesUpdatedAt != remote.rulesUpdatedAt { return local.rulesUpdatedAt > remote.rulesUpdatedAt }
        return canonical(local.rules) >= canonical(remote.rules)
    }

    private static func canonical(_ rules: SignatureRules) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(rules)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// 같은 서명의 두 판 중 나중에 고친 것. 시각이 같으면 어느 기기에서 합쳐도 같은 쪽이 되게 내용으로 정한다.
    private static func newer(_ a: Signature, _ b: Signature) -> Signature {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        return (a.name, a.html) >= (b.name, b.html) ? a : b
    }
}
