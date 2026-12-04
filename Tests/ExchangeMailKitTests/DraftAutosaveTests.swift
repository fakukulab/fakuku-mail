import Foundation
import Testing
@testable import ExchangeMailKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

@Test("쓰다가 1초 쉬면 이 Mac에, 2초 쉬면 서버에 저장한다")
func autosaveAfterPause() {
    var p = DraftAutosavePacer()
    #expect(p.decide(now: at(0), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true) == .init(local: false, server: false))
    #expect(p.decide(now: at(0.5), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true) == .init(local: false, server: false))
    #expect(p.decide(now: at(1.0), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true) == .init(local: true, server: false))
    #expect(p.decide(now: at(2.0), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true) == .init(local: true, server: true))
}

@Test("계속 쓰는 중에는 입력이 이어지는 동안 저장하지 않다가, 오래 이어지면 저장한다")
func autosaveWhileTyping() {
    var p = DraftAutosavePacer()
    var saved: [Double] = []
    var serverSaved: [Double] = []
    var s = 0.0
    while s <= 30 {
        let d = p.decide(now: at(s), fingerprint: "text-\(Int(s * 2))", localDirty: true, serverDirty: true, serverEnabled: true)
        if d.local { saved.append(s) }
        if d.server { serverSaved.append(s); p.serverSaveFinished(now: at(s), succeeded: true) }
        s += 0.5
    }
    #expect(saved.first == 8)
    #expect(serverSaved.first == 20)
    #expect(serverSaved.count == 1)
}

@Test("서버 저장은 5초 안에 두 번 하지 않고, 실패하면 30초 쉰다")
func autosaveServerSpacing() {
    var p = DraftAutosavePacer()
    _ = p.decide(now: at(0), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true)
    #expect(p.decide(now: at(2), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: true).server)
    p.serverSaveFinished(now: at(2), succeeded: true)
    _ = p.decide(now: at(3), fingerprint: "b", localDirty: true, serverDirty: true, serverEnabled: true)
    #expect(!p.decide(now: at(5.5), fingerprint: "b", localDirty: true, serverDirty: true, serverEnabled: true).server)
    #expect(p.decide(now: at(7.5), fingerprint: "b", localDirty: true, serverDirty: true, serverEnabled: true).server)
    p.serverSaveFinished(now: at(7.5), succeeded: false)
    _ = p.decide(now: at(8), fingerprint: "c", localDirty: true, serverDirty: true, serverEnabled: true)
    #expect(!p.decide(now: at(20), fingerprint: "c", localDirty: true, serverDirty: true, serverEnabled: true).server)
    #expect(p.decide(now: at(38), fingerprint: "c", localDirty: true, serverDirty: true, serverEnabled: true).server)
}

@Test("바뀐 것이 없거나 서버 저장을 쓰지 않으면 저장하지 않는다")
func autosaveNothingToDo() {
    var p = DraftAutosavePacer()
    #expect(p.decide(now: at(0), fingerprint: "a", localDirty: false, serverDirty: false, serverEnabled: true) == .init(local: false, server: false))
    #expect(p.decide(now: at(30), fingerprint: "a", localDirty: false, serverDirty: false, serverEnabled: true) == .init(local: false, server: false))
    #expect(p.decide(now: at(60), fingerprint: "a", localDirty: true, serverDirty: true, serverEnabled: false) == .init(local: true, server: false))
}
