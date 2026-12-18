import Foundation
import Testing
@testable import ExchangeMailKit

// 공유 사서함 동기화: 같은 로그인으로 /users/{주소} 아래의 메일을 읽고 보낸다

@Test("사서함 경로: 내 사서함은 /me, 공유 사서함은 /users/{주소}")
func mailboxRoot() {
    #expect(GraphPath.mailboxRoot(nil) == "/me")
    #expect(GraphPath.mailboxRoot("") == "/me")
    #expect(GraphPath.mailboxRoot("  ") == "/me")
    #expect(GraphPath.mailboxRoot("info@fakuku.com") == "/users/info%40fakuku.com")
    #expect(GraphPath.mailboxRoot(" Team+Sales@fakuku.com ") == "/users/team%2Bsales%40fakuku.com")
}

@Test("권한: 공유 사서함 권한은 기본 권한에 .Shared를 더한 것")
func sharedScopes() {
    let base = Set(OAuth.scopes.split(separator: " "))
    let shared = Set(OAuth.sharedScopes.split(separator: " "))
    #expect(base.isSubset(of: shared))
    #expect(shared.subtracting(base) == ["Mail.ReadWrite.Shared", "Mail.Send.Shared"])
    #expect(OAuth.hasSharedAccess(OAuth.sharedScopes))
    #expect(!OAuth.hasSharedAccess(OAuth.scopes))
    #expect(!OAuth.hasSharedAccess(nil))
}

@Test("로그인 주소: 요청한 권한이 scope에 들어간다 (기본은 기본 권한)")
func authorizeScopes() throws {
    func scope(_ url: URL?) throws -> String? {
        let link = try #require(url)
        return URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "scope" }?.value
    }
    let plain = OAuth.authorizeURL(tenant: "", clientID: "c", redirectURI: "r", challenge: "x", state: "s")
    let shared = OAuth.authorizeURL(tenant: "", clientID: "c", redirectURI: "r", challenge: "x", state: "s",
                                    scopes: OAuth.sharedScopes)
    #expect(try scope(plain) == OAuth.scopes)
    #expect(try scope(shared) == OAuth.sharedScopes)
}

@Test("묶음 요청: 공유 사서함 메일은 그 사서함 경로로")
func batchSharedRoot() throws {
    let body = GraphBatch.readRequests(["AAA="], read: false, root: GraphPath.mailboxRoot("info@fakuku.com"))
    let requests = try #require(body["requests"] as? [[String: Any]])
    #expect(requests[0]["url"] as? String == "/users/info%40fakuku.com/messages/AAA=")
}

@Test("공유 사서함 설정: 주소는 소문자·앞뒤 공백 없이, JSON으로 저장된다")
func sharedConfigCodable() throws {
    let config = SharedMailboxConfig(address: "  Info@Fakuku.com ", ownerID: "primary")
    #expect(config.address == "info@fakuku.com")
    let back = try JSONDecoder().decode(SharedMailboxConfig.self, from: JSONEncoder().encode(config))
    #expect(back == config)
}
