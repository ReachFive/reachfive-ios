import XCTest
@testable import Reach5

final class PushDeviceRegistrationRequestTests: XCTestCase {
    func testAnApnsTokenIsSentInHexWithItsEnvironmentAndTopic() throws {
        let request = PushDeviceRegistrationRequest(token: .apns(deviceToken: Data([0x0A, 0xFF]), environment: .sandbox), appVersion: "1.0")
        let dictionary = try XCTUnwrap(request.dictionary())

        XCTAssertEqual(dictionary["platform"] as? String, "IOS")
        XCTAssertEqual(dictionary["provider"] as? String, "apns")
        XCTAssertEqual(dictionary["push_token"] as? String, "0aff")
        XCTAssertEqual(dictionary["environment"] as? String, "sandbox")
        XCTAssertNotNil(dictionary["topic"])
        XCTAssertEqual(dictionary["app_version"] as? String, "1.0")
    }

    func testAnFcmTokenIsSentAsIsWithoutApnsFields() throws {
        let request = PushDeviceRegistrationRequest(token: .fcm(registrationToken: "fcm-token"), appVersion: nil)
        let dictionary = try XCTUnwrap(request.dictionary())

        XCTAssertEqual(dictionary as NSDictionary, [
            "platform": "IOS",
            "provider": "fcm",
            "push_token": "fcm-token",
        ])
    }
}
