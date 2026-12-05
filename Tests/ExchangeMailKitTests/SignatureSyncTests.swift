import Foundation
import Testing
@testable import ExchangeMailKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
private func sig(_ name: String, _ id: UUID = UUID(), updated: Double = 0, html: String = "") -> Signature {
    Signature(id: id, name: name, html: html.isEmpty ? name : html, updatedAt: at(updated))
}
private func state(_ s: [Signature], rules: SignatureRules = SignatureRules(), rulesAt: Double = -1, deleted: [DeletedSignature] = []) -> SignatureSyncState {
    SignatureSyncState(signatures: s, rules: rules, rulesUpdatedAt: rulesAt < 0 ? .distantPast : at(rulesAt), deleted: deleted)
}

@Test("양쪽에서 새로 만든 서명은 둘 다 남는다")
func syncKeepsBothNew() {
    let a = sig("회사"), b = sig("개인")
    let merged = SignatureSync.merge(local: state([a]), remote: state([b]), now: at(10))
    #expect(Set(merged.signatures.map(\.name)) == ["회사", "개인"])
}

@Test("같은 서명을 양쪽에서 고치면 나중에 고친 것이 남는다")
func syncNewerWins() {
    let id = UUID()
    let old = sig("서명", id, updated: 1, html: "예전")
    let new = sig("서명", id, updated: 5, html: "새것")
    #expect(SignatureSync.merge(local: state([old]), remote: state([new]), now: at(10)).signatures.first?.html == "새것")
    #expect(SignatureSync.merge(local: state([new]), remote: state([old]), now: at(10)).signatures.first?.html == "새것")
}

@Test("한 기기에서 지우면 다른 기기에서도 지워진다")
func syncDeletePropagates() {
    let s = sig("지울 서명", updated: 1)
    let deviceA = state([], deleted: [DeletedSignature(id: s.id, at: at(5))])
    let merged = SignatureSync.merge(local: state([s]), remote: deviceA, now: at(10))
    #expect(merged.signatures.isEmpty)
    #expect(merged.deleted.map(\.id) == [s.id])
}

@Test("지운 뒤에 다른 기기에서 고친 서명은 살아난다")
func syncEditAfterDeleteWins() {
    let id = UUID()
    let edited = sig("서명", id, updated: 9)
    let merged = SignatureSync.merge(local: state([edited]), remote: state([], deleted: [DeletedSignature(id: id, at: at(5))]), now: at(10))
    #expect(merged.signatures.map(\.id) == [id])
    #expect(merged.deleted.isEmpty)
}

@Test("기본 서명 규칙은 나중에 고친 쪽을 따르고, 지워진 서명을 가리키지 않는다")
func syncRules() {
    let a = sig("A", updated: 1), b = sig("B", updated: 1)
    var localRules = SignatureRules(); localRules.defaults["new"] = a.id
    var remoteRules = SignatureRules(); remoteRules.defaults["new"] = b.id
    let merged = SignatureSync.merge(local: state([a, b], rules: localRules, rulesAt: 3), remote: state([a, b], rules: remoteRules, rulesAt: 8), now: at(10))
    #expect(merged.rules.defaults["new"] == b.id)
    #expect(merged.rulesUpdatedAt == at(8))
    let afterDelete = SignatureSync.merge(local: merged, remote: state([a], rules: remoteRules, rulesAt: 8, deleted: [DeletedSignature(id: b.id, at: at(9))]), now: at(10))
    #expect(afterDelete.rules.defaults["new"] == nil)
}

@Test("합치기는 되풀이해도 같고 순서가 달라도 같은 결과다 (기기끼리 계속 서로 고치지 않는다)")
func syncConverges() {
    let id = UUID()
    let a = state([sig("1"), sig("공통", id, updated: 2, html: "가")])
    let b = state([sig("공통", id, updated: 2, html: "가"), sig("2")])
    let ab = SignatureSync.merge(local: a, remote: b, now: at(10))
    let ba = SignatureSync.merge(local: b, remote: a, now: at(10))
    #expect(Set(ab.signatures) == Set(ba.signatures))
    // 합친 결과를 다시 합쳐도 그대로
    #expect(SignatureSync.merge(local: ab, remote: ab, now: at(10)) == ab)
    // 한 기기가 쓴 결과를 다른 기기가 받아 합치면 같은 차례가 된다
    #expect(SignatureSync.merge(local: b, remote: ab, now: at(10)).signatures.map(\.id) == ab.signatures.map(\.id))
}

@Test("오래된 지운 기록은 정리한다")
func syncPrunesTombstones() {
    let old = DeletedSignature(id: UUID(), at: at(0))
    let merged = SignatureSync.merge(local: state([], deleted: [old]), remote: state([]), now: at(SignatureSync.tombstoneLifetime + 100))
    #expect(merged.deleted.isEmpty)
}

@Test("예전 서명 파일(서명과 규칙만 있다)도 읽는다")
func syncReadsOldFile() throws {
    let json = #"{"signatures":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"서명","html":"<p>a</p>","updatedAt":800000000}],"rules":{"defaults":{},"perAccount":{}}}"#
    let state = try JSONDecoder().decode(SignatureSyncState.self, from: Data(json.utf8))
    #expect(state.signatures.count == 1)
    #expect(state.deleted.isEmpty)
    #expect(state.rulesUpdatedAt == .distantPast)
}

@Test("규칙을 고친 시각이 같아도 어느 쪽에서 합쳐도 같은 규칙이 된다")
func syncRulesTie() {
    let a = sig("A"), b = sig("B")
    var r1 = SignatureRules(); r1.defaults["new"] = a.id
    var r2 = SignatureRules(); r2.defaults["new"] = b.id
    let x = SignatureSync.merge(local: state([a, b], rules: r1, rulesAt: 5), remote: state([a, b], rules: r2, rulesAt: 5), now: at(10))
    let y = SignatureSync.merge(local: state([a, b], rules: r2, rulesAt: 5), remote: state([a, b], rules: r1, rulesAt: 5), now: at(10))
    #expect(x.rules == y.rules)
}
