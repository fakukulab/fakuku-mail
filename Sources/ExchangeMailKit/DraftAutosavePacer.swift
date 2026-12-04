import Foundation

/// 작성 중인 메시지를 언제 저장할지 정한다 (자동 저장).
/// 저장 표시는 없다. 쓰다가 잠깐 멈추면 바로 저장하고, 계속 쓰고 있어도 일정 시간마다 저장한다.
/// - 이 Mac: 1초 쉬면, 또는 8초 넘게 계속 쓰면.
/// - 임시 보관함(서버): 2초 쉬면, 또는 20초 넘게 계속 쓰면. 서버 저장은 5초 안에 두 번 하지 않고, 실패하면 30초 쉰다.
public struct DraftAutosavePacer: Sendable {
    public struct Decision: Equatable, Sendable {
        public var local: Bool
        public var server: Bool
    }

    public static let localQuiet: TimeInterval = 1
    public static let localMax: TimeInterval = 8
    public static let serverQuiet: TimeInterval = 2
    public static let serverMax: TimeInterval = 20
    public static let serverGap: TimeInterval = 5
    public static let failureBackoff: TimeInterval = 30

    private var lastFingerprint: String?
    private var lastChange = Date.distantPast
    private var dirtySince: Date?
    private var serverNotBefore = Date.distantPast

    public init() {}

    /// 일정한 간격(0.5초쯤)으로 부른다. `localDirty`는 이 Mac에 저장 안 한 변경, `serverDirty`는 서버에 저장 안 한 변경.
    public mutating func decide(now: Date, fingerprint: String, localDirty: Bool, serverDirty: Bool,
                                serverEnabled: Bool) -> Decision {
        if fingerprint != lastFingerprint {
            lastFingerprint = fingerprint
            lastChange = now
        }
        guard localDirty || serverDirty else {
            dirtySince = nil
            return Decision(local: false, server: false)
        }
        if dirtySince == nil { dirtySince = lastChange }
        let quiet = now.timeIntervalSince(lastChange)
        let held = now.timeIntervalSince(dirtySince ?? now)
        let local = localDirty && (quiet >= Self.localQuiet || held >= Self.localMax)
        let server = serverEnabled && serverDirty && now >= serverNotBefore
            && (quiet >= Self.serverQuiet || held >= Self.serverMax)
        return Decision(local: local, server: server)
    }

    /// 서버에 저장을 시도한 뒤 부른다.
    public mutating func serverSaveFinished(now: Date, succeeded: Bool) {
        serverNotBefore = now.addingTimeInterval(succeeded ? Self.serverGap : Self.failureBackoff)
        if succeeded { dirtySince = nil }
    }
}
