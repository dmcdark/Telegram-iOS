import XCTest
import UserNotifications
@testable import NotificationServiceExtensionLib

final class NotificationDeliveryTests: XCTestCase {
    func testInvalidPayloadDeliversOriginalWithoutWaitingForExpiry() {
        let service = NotificationService()
        for payload in [[:], ["p": "%%%"]] as [[String: String]] {
            let original = UNMutableNotificationContent()
            original.body = "Original alert"
            original.badge = 3
            original.userInfo = payload
            let request = UNNotificationRequest(identifier: "test", content: original, trigger: nil)
            let delivered = self.expectation(description: "Original alert delivered")
            delivered.assertForOverFulfill = true
            service.didReceive(request, withContentHandler: { content in
                XCTAssertEqual(content.body, "Original alert")
                XCTAssertEqual(content.badge, 3)
                delivered.fulfill()
            })
            self.wait(for: [delivered], timeout: 2.0)
            service.serviceExtensionTimeWillExpire()
        }
    }

    func testTimeoutKeepsLatestContentAndIgnoresLateCompletion() {
        let original = UNMutableNotificationContent()
        original.body = "Original alert"
        let preview = UNMutableNotificationContent()
        preview.body = "Message preview"
        var bodies: [String] = []
        let delivery = NotificationDelivery(original: original) { bodies.append($0.body) }
        delivery.update { preview }
        delivery.finish()
        delivery.update { UNMutableNotificationContent() }
        delivery.finish()
        XCTAssertEqual(bodies, ["Message preview"])
    }

    func testExplicitFilterDoesNotRestoreOriginalOrPreview() {
        let original = UNMutableNotificationContent()
        original.body = "Original alert"
        let preview = UNMutableNotificationContent()
        preview.body = "Message preview"
        var bodies: [String] = []
        let delivery = NotificationDelivery(original: original) { bodies.append($0.body) }
        delivery.update { preview }
        delivery.update { UNMutableNotificationContent() }
        delivery.finish()
        XCTAssertEqual(bodies, [""])
    }
}
