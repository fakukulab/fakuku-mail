import AppKit
import ExchangeMailKit
import Foundation
import Observation

/// 저장한 서명(과 기본 서명 규칙)을 iCloud로 다른 기기와 맞춘다. 같은 Apple 계정이면 맥, 아이폰, 아이패드에서 같은 서명이 보인다.
/// iCloud 문서 보관함(`iCloud.com.fakukulab.fakukumail`)의 `Documents/signatures.json` 한 파일에 둔다. 메일 서버나 개발자 서버를 거치지 않는다.
///
/// 맞추는 방법: 이 기기의 서명과 iCloud의 것을 합쳐(`SignatureSync.merge`) 양쪽에 같은 결과를 쓴다. 어느 쪽 내용도 잃지 않는다.
/// - 이 기기에서 고치면 1.5초 뒤, 다른 기기에서 고쳐 iCloud 파일이 바뀌면 그때, 앱을 앞으로 가져올 때 맞춘다.
/// - iCloud가 같은 파일을 두 기기에서 동시에 고친 것을 충돌로 알리면(NSFileVersion) 그 판들도 모두 합친다.
/// - iCloud에 로그인하지 않았거나 이 빌드에 iCloud 권한이 없으면 아무것도 하지 않고 "사용할 수 없음"으로 보인다.
@Observable
final class SignatureCloudSync {
    enum Status: Equatable {
        case off
        /// iCloud에 로그인하지 않았거나, iCloud Drive를 껐거나, 이 앱에 iCloud 권한이 없다
        case unavailable
        case syncing
        case synced(Date)
        case failed(String)
    }

    nonisolated static let containerID = "iCloud.com.fakukulab.fakukumail"
    static let fileName = "signatures.json"
    /// 설정 > 서명 > iCloud로 동기화 (기본 켬)
    static let enabledKey = "signatures.icloud"

    private(set) var status = Status.off
    private(set) var isEnabled: Bool

    @ObservationIgnored private let store: SignatureStore
    /// 시험용: iCloud 대신 이 폴더를 쓴다 (두 기기를 한 폴더로 흉내 낸다)
    @ObservationIgnored private let folderOverride: URL?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var needsAnotherRound = false

    init(store: SignatureStore, folder: URL? = nil, enabled: Bool? = nil) {
        self.store = store
        self.folderOverride = folder
        self.isEnabled = enabled ?? (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true)
    }

    // MARK: 켜고 끄기

    func setEnabled(_ on: Bool) async {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { await start() } else { stop() }
    }

    /// 앱을 켤 때 부른다. 꺼져 있으면 아무것도 하지 않는다.
    func start() async {
        guard isEnabled else {
            status = .off
            return
        }
        store.onLocalChange = { [weak self] in self?.scheduleSync() }
        if folder == nil {
            if let folderOverride {
                folder = folderOverride
            } else {
                folder = await Self.resolveContainerFolder()
            }
        }
        guard folder != nil else {
            status = .unavailable
            return
        }
        startWatching()
        await syncNow()
    }

    private func stop() {
        store.onLocalChange = nil
        debounce?.cancel()
        query?.stop()
        query = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        status = .off
    }

    // MARK: 맞추기

    /// 잠깐 모아서(1.5초) 맞춘다: 글자를 칠 때마다 iCloud를 쓰지 않게
    func scheduleSync() {
        guard isEnabled, folder != nil else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// 지금 맞춘다. 이미 맞추는 중이면 끝난 뒤 한 번 더 한다.
    func syncNow() async {
        guard isEnabled, let folder else { return }
        if running {
            needsAnotherRound = true
            return
        }
        running = true
        status = .syncing
        defer { running = false }
        var failure: String?
        repeat {
            needsAnotherRound = false
            let file = folder.appending(path: Self.fileName)
            let local = store.syncState
            let result = await Task.detached(priority: .utility) { Self.exchange(file: file, local: local) }.value
            switch result {
            case .failure(let message):
                failure = message
            case .success(let merged):
                failure = nil
                // 기다리는 사이 사람이 고친 것이 있으면 그것까지 합쳐 넣는다 (합치기는 몇 번을 해도 같다)
                let latest = SignatureSync.merge(local: store.syncState, remote: merged)
                if latest != store.syncState { store.apply(latest) }
                if latest != merged { needsAnotherRound = true }
            }
        } while needsAnotherRound && failure == nil
        status = failure.map(Status.failed) ?? .synced(Date())
    }

    // MARK: iCloud 파일 (메인 스레드 밖)

    private enum Outcome {
        case success(SignatureSyncState)
        case failure(String)
    }

    /// 파일(과 충돌로 남은 판들)을 읽어 이 기기 것과 합치고, 파일이 그와 다르면 합친 것을 쓴다.
    private nonisolated static func exchange(file: URL, local: SignatureSyncState) -> Outcome {
        let manager = FileManager.default
        if manager.isUbiquitousItem(at: file) { waitUntilDownloaded(file) }

        var remote: SignatureSyncState?
        if manager.fileExists(atPath: file.path) {
            guard let data = coordinatedRead(file) else { return .failure(L("iCloud에서 서명 파일을 읽지 못했습니다.")) }
            remote = try? JSONDecoder().decode(SignatureSyncState.self, from: data)
        }
        // 두 기기가 동시에 고쳐 iCloud가 충돌로 남긴 판들도 합친다
        let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []
        var merged = local
        for version in conflicts {
            if let data = try? Data(contentsOf: version.url), let state = try? JSONDecoder().decode(SignatureSyncState.self, from: data) {
                merged = SignatureSync.merge(local: merged, remote: state)
            }
        }
        if let remote { merged = SignatureSync.merge(local: merged, remote: remote) }

        if remote != merged || !conflicts.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(merged), coordinatedWrite(data, to: file) else {
                return .failure(L("iCloud에 서명을 저장하지 못했습니다."))
            }
            for version in conflicts { version.isResolved = true }
            if !conflicts.isEmpty { try? NSFileVersion.removeOtherVersionsOfItem(at: file) }
        }
        return .success(merged)
    }

    private nonisolated static func coordinatedRead(_ url: URL) -> Data? {
        var result: Data?
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &error) { readURL in
            result = try? Data(contentsOf: readURL)
        }
        return error == nil ? result : nil
    }

    private nonisolated static func coordinatedWrite(_ data: Data, to url: URL) -> Bool {
        var ok = false
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &error) { writeURL in
            ok = (try? data.write(to: writeURL, options: .atomic)) != nil
        }
        return ok && error == nil
    }

    /// iCloud에만 있는 파일이면 내려받는다 (최대 20초)
    private nonisolated static func waitUntilDownloaded(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        for _ in 0..<40 {
            let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
            if status == nil || status == .current || status == .downloaded { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// iCloud 문서 보관함의 Documents 폴더. 로그인하지 않았거나 권한이 없으면 nil.
    private nonisolated static func resolveContainerFolder() async -> URL? {
        await Task.detached(priority: .utility) { () -> URL? in
            guard FileManager.default.ubiquityIdentityToken != nil,
                  let container = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else { return nil }
            let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            return documents
        }.value
    }

    // MARK: 다른 기기의 변경을 알아채기

    private func startWatching() {
        guard folderOverride == nil, query == nil else { return }
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, Self.fileName)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleSync() }
            })
        }
        // 앱을 앞으로 가져올 때도 한 번 확인한다
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        })
        q.start()
        query = q
    }
}
