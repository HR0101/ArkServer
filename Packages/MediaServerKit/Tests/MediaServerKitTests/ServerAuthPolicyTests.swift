import MediaServerKit
import XCTest

final class ServerAuthPolicyTests: XCTestCase {

    private func settings(auth: Bool = true, pin: String = "123456", deletion: Bool = true) -> ServerAuthSettings {
        ServerAuthSettings(authEnabled: auth, pin: pin, requirePINForDeletion: deletion)
    }

    // MARK: - requiresPIN

    func testStandardRequiresPINOnlyWhenAuthIsOn() {
        XCTAssertTrue(ServerAuthPolicy.requiresPIN(.standard, settings: settings(auth: true)))
        XCTAssertFalse(ServerAuthPolicy.requiresPIN(.standard, settings: settings(auth: false)))
    }

    func testDestructiveRequiresPINWhenAuthIsOff_butDeletionProtectionIsOn() {
        XCTAssertTrue(ServerAuthPolicy.requiresPIN(.destructive, settings: settings(auth: false, deletion: true)))
        XCTAssertFalse(ServerAuthPolicy.requiresPIN(.destructive, settings: settings(auth: false, deletion: false)))
        XCTAssertTrue(ServerAuthPolicy.requiresPIN(.destructive, settings: settings(auth: true, deletion: false)))
    }

    func testDestructiveDoesNotLockEveryoneOutWhenPINIsEmpty() {
        XCTAssertFalse(ServerAuthPolicy.requiresPIN(.destructive, settings: settings(auth: false, pin: "", deletion: true)))
    }

    // MARK: - authorize

    func testAuthorizeAllowsWhenPINIsNotRequired() {
        let lockout = PINLockoutTracker()
        XCTAssertTrue(ServerAuthPolicy.authorize(level: .standard, settings: settings(auth: false), presentedPIN: nil, ip: "10.0.0.1", lockout: lockout))
    }

    func testAuthorizeRejectsMissingPINWithoutCountingAFailure() {
        let lockout = PINLockoutTracker()
        for _ in 0..<20 {
            XCTAssertFalse(ServerAuthPolicy.authorize(level: .standard, settings: settings(), presentedPIN: nil, ip: "10.0.0.1", lockout: lockout))
        }
        XCTAssertFalse(lockout.isLockedOut("10.0.0.1"), "PIN 未提示（ログイン前の初回アクセス）は失敗として数えない")
        XCTAssertTrue(ServerAuthPolicy.authorize(level: .standard, settings: settings(), presentedPIN: "123456", ip: "10.0.0.1", lockout: lockout))
    }

    func testAuthorizeLocksOutAfterRepeatedWrongPINs() {
        let lockout = PINLockoutTracker()
        for _ in 0..<5 {
            XCTAssertFalse(ServerAuthPolicy.authorize(level: .destructive, settings: settings(), presentedPIN: "000000", ip: "10.0.0.2", lockout: lockout))
        }
        XCTAssertFalse(ServerAuthPolicy.authorize(level: .destructive, settings: settings(), presentedPIN: "123456", ip: "10.0.0.2", lockout: lockout), "ロック中は正しい PIN でも拒否")
    }

    // MARK: - extractPIN

    func testHeaderWinsOverBearerAndCookie() {
        let pin = ServerAuthPolicy.extractPIN(headerValue: "111111", authorizationHeader: "Bearer 444444", cookieHeader: "pin=222222")
        XCTAssertEqual(pin, "111111")
    }

    func testBearerAuthorizationWinsOverCookie() {
        XCTAssertEqual(ServerAuthPolicy.extractPIN(headerValue: nil, authorizationHeader: "Bearer 444444", cookieHeader: "pin=222222"), "444444")
        XCTAssertNil(ServerAuthPolicy.extractPIN(headerValue: nil, authorizationHeader: "Basic abc", cookieHeader: nil))
    }

    func testCookiePINIsParsedAndPercentDecoded() {
        XCTAssertEqual(ServerAuthPolicy.extractPIN(headerValue: nil, cookieHeader: "a=1; pin=123456; b=2"), "123456")
        XCTAssertEqual(ServerAuthPolicy.extractPIN(headerValue: nil, cookieHeader: "pin=12%3B34"), "12;34")
    }

    func testEmptyValuesAreIgnored() {
        XCTAssertNil(ServerAuthPolicy.extractPIN(headerValue: "", authorizationHeader: "Bearer ", cookieHeader: "pin="))
        XCTAssertNil(ServerAuthPolicy.extractPIN(headerValue: nil, cookieHeader: nil))
    }

    // MARK: - Cookie

    func testAuthCookieAttributes() {
        let cookie = ServerAuthPolicy.authCookie(pin: "123456")
        XCTAssertTrue(cookie.hasPrefix("pin=123456;"))
        XCTAssertTrue(cookie.contains("HttpOnly"))
        XCTAssertTrue(cookie.contains("SameSite=Strict"))
        XCTAssertEqual(ServerAuthPolicy.authCookie(pin: "12;34 56").prefix(18), "pin=12%3B34%2056; ")
    }

    func testSecurityHeaderPolicyContainsTheRequiredHeaders() {
        let headers = SecurityHeaderPolicy.headers(scriptHash: "sha256-abc=")
        XCTAssertEqual(headers["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(headers["X-Frame-Options"], "DENY")
        XCTAssertEqual(headers["Referrer-Policy"], "no-referrer")
        XCTAssertTrue(headers["Content-Security-Policy"]?.contains("frame-ancestors 'none'") == true)
    }

    func testContentSecurityPolicyAllowsOnlyTheGivenScriptHash() {
        let policy = SecurityHeaderPolicy.contentSecurityPolicy(scriptHash: "sha256-abc=")
        XCTAssertTrue(policy.contains("script-src 'self' 'sha256-abc='"))
        let scriptDirective = policy.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("script-src") }
        XCTAssertEqual(scriptDirective, "script-src 'self' 'sha256-abc='")
        XCTAssertFalse(scriptDirective?.contains("unsafe-inline") == true)
    }

    func testContentSecurityPolicyAllowsNoScriptWhenTheHashIsUnknown() {
        let policy = SecurityHeaderPolicy.contentSecurityPolicy(scriptHash: nil)
        let scriptDirective = policy.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("script-src") }
        XCTAssertEqual(scriptDirective, "script-src 'self'")
    }
}
