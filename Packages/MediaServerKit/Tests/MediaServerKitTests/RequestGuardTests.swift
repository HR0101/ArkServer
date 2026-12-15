import MediaServerKit
import XCTest

final class RequestGuardTests: XCTestCase {

    // MARK: - Host

    func testLANAndLocalNamesAreAllowed() {
        let allowed = [
            "192.168.1.20:8080", "10.0.0.5", "127.0.0.1:9090", "[::1]:8080", "[fe80::1]",
            "localhost:8080", "LOCALHOST", "mymac", "mymac:8080", "Rharas-MacBook.local:8080", "mymac.local.",
        ]
        for host in allowed {
            XCTAssertTrue(RequestGuard.isAllowedHost(host), "\(host) は許可されるはず")
        }
    }

    func testPublicDomainNamesAreRejected() {
        // DNS Rebinding では攻撃者のドメインが Host に入る．
        let rejected = ["evil.example.com", "evil.example.com:8080", "192.168.1.20.evil.com", "local.evil.com", "attacker.test"]
        for host in rejected {
            XCTAssertFalse(RequestGuard.isAllowedHost(host), "\(host) は拒否されるはず")
        }
    }

    func testExtraAllowedHostsAreAccepted() {
        XCTAssertFalse(RequestGuard.isAllowedHost("ark.example.net:8080"))
        XCTAssertTrue(RequestGuard.isAllowedHost("ark.example.net:8080", extraAllowedHosts: ["Ark.Example.net"]))
    }

    func testMissingHostIsAllowedButMalformedIsRejected() {
        XCTAssertTrue(RequestGuard.isAllowedHost(nil))
        XCTAssertTrue(RequestGuard.isAllowedHost(""))
        XCTAssertFalse(RequestGuard.isAllowedHost("host:notaport"))
        XCTAssertFalse(RequestGuard.isAllowedHost("[::1"))
        XCTAssertFalse(RequestGuard.isAllowedHost("a:b:c"))
    }

    // MARK: - Origin

    func testNoOriginIsAllowed() {
        XCTAssertTrue(RequestGuard.isSameOrigin(nil, hostHeader: "192.168.1.20:8080"))
        XCTAssertTrue(RequestGuard.isSameOrigin("", hostHeader: "192.168.1.20:8080"))
    }

    func testSameOriginIsAllowed() {
        XCTAssertTrue(RequestGuard.isSameOrigin("http://192.168.1.20:8080", hostHeader: "192.168.1.20:8080"))
        XCTAssertTrue(RequestGuard.isSameOrigin("http://mymac.local:8080", hostHeader: "MyMac.local:8080"))
        XCTAssertTrue(RequestGuard.isSameOrigin("http://[::1]:8080", hostHeader: "[::1]:8080"))
        // 既定ポートの省略は同じものとして扱う．
        XCTAssertTrue(RequestGuard.isSameOrigin("http://mymac.local", hostHeader: "mymac.local:80"))
    }

    func testCrossOriginIsRejected() {
        XCTAssertFalse(RequestGuard.isSameOrigin("https://evil.example.com", hostHeader: "192.168.1.20:8080"))
        XCTAssertFalse(RequestGuard.isSameOrigin("http://192.168.1.20:3000", hostHeader: "192.168.1.20:8080"))
        XCTAssertFalse(RequestGuard.isSameOrigin("http://192.168.1.21:8080", hostHeader: "192.168.1.20:8080"))
    }

    func testOpaqueAndMalformedOriginsAreRejected() {
        XCTAssertFalse(RequestGuard.isSameOrigin("null", hostHeader: "192.168.1.20:8080"))
        XCTAssertFalse(RequestGuard.isSameOrigin("file://", hostHeader: "192.168.1.20:8080"))
        XCTAssertFalse(RequestGuard.isSameOrigin("http://192.168.1.20:8080/path", hostHeader: "192.168.1.20:8080"))
        XCTAssertFalse(RequestGuard.isSameOrigin("http://192.168.1.20:8080", hostHeader: nil))
    }

    // MARK: - ?pin= クエリ（#95 の段階 1: メディア取得だけ）

    func testPINQueryIsAllowedOnlyForMediaFetches() {
        let id = "8F3C2B1A-0000-4000-8000-000000000001"
        XCTAssertTrue(RequestGuard.allowsPINInQuery(method: "GET", path: "/thumbnail/\(id)?pin=123456"))
        XCTAssertTrue(RequestGuard.allowsPINInQuery(method: "GET", path: "/thumbnail/\(id)"))
        XCTAssertTrue(RequestGuard.allowsPINInQuery(method: "get", path: "/video/\(id)?q=1080p&pin=123456"))
    }

    func testPINQueryIsRejectedForEverythingElse() {
        let id = "8F3C2B1A-0000-4000-8000-000000000001"
        // 状態を変える経路・メソッド
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "POST", path: "/video/\(id)"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "DELETE", path: "/video/\(id)/proxy"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "POST", path: "/deleteVideos?pin=123456"))
        // メディア以外の GET
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/albums?pin=123456"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/sync?pin=123456"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/video/\(id)/prepare?pin=123456"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/thumbnail/"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/thumbnail"))
        XCTAssertFalse(RequestGuard.allowsPINInQuery(method: "GET", path: "/x/thumbnail/\(id)"))
    }
}
