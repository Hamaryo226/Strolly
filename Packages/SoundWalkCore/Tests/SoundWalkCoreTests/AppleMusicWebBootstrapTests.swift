import XCTest
@testable import SoundWalkCore

final class AppleMusicWebBootstrapTests: XCTestCase {
    func testOnlyAppleIndexBundleIsAccepted() {
        XCTAssertEqual(AppleMusicWebBootstrap.bundleURL(in: #"<script type="module" src="/assets/index~1234.js"></script>"#)?.absoluteString,
                       "https://music.apple.com/assets/index~1234.js")
        XCTAssertNil(AppleMusicWebBootstrap.bundleURL(in: #"<script src="https://example.com/assets/index.js"></script>"#))
        XCTAssertNil(AppleMusicWebBootstrap.bundleURL(in: #"<script src="/assets/index.js/../../other.js"></script>"#))
    }

    func testExpiredTokenIsSkippedAndValidTokenExpiryIsKept() throws {
        let now = Date(timeIntervalSince1970: 10000)
        let expired = try token(expiry: 9999)
        let valid = try token(expiry: 20000)
        let result = AppleMusicWebBootstrap.token(in: "let old='\(expired)'; let current='\(valid)'", now: now)
        XCTAssertEqual(result?.value, valid)
        XCTAssertEqual(result?.expires, Date(timeIntervalSince1970: 20000))
        XCTAssertNil(AppleMusicWebBootstrap.token(in: expired, now: now))
        XCTAssertNil(AppleMusicWebBootstrap.token(in: "not a token", now: now))
    }

    private func token(expiry: Int) throws -> String {
        func encoded(_ object: [String: Any]) throws -> String {
            try JSONSerialization.data(withJSONObject: object).base64EncodedString()
                .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }
        return try encoded(["alg": "ES256", "typ": "JWT"]) + "." + encoded(["exp": expiry]) + ".syntheticSignature"
    }
}
