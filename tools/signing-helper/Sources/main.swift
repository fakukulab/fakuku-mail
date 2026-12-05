import Foundation

// 서명 확인용: 이 앱의 iCloud 권한으로 컨테이너를 열고, 시험 파일을 쓰고 읽고 지운다 (실제 서명 파일은 건드리지 않는다).
let id = "iCloud.com.fakukulab.fakukumail"
print("iCloud 로그인:", FileManager.default.ubiquityIdentityToken != nil)
guard let container = FileManager.default.url(forUbiquityContainerIdentifier: id) else {
    print("컨테이너: 열지 못함 (권한 또는 iCloud 설정 문제)")
    exit(2)
}
print("컨테이너:", container.path)
let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
let probe = documents.appending(path: "권한-확인-\(UUID().uuidString).txt")
do {
    try Data("ok".utf8).write(to: probe, options: .atomic)
    let back = try String(contentsOf: probe, encoding: .utf8)
    try FileManager.default.removeItem(at: probe)
    print("쓰기·읽기·지우기:", back == "ok" ? "성공" : "내용 다름")
} catch {
    print("쓰기 실패:", error)
    exit(3)
}
