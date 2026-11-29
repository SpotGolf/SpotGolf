import Foundation
import CloudKit
import CoreLocation

/// Where shared pins are kept.
protocol PinSharing: Sendable {
    /// True when the device has an iCloud account, which uploads need.
    func isAccountAvailable() async -> Bool
    /// Every hole's pin on a course on one day.
    func fetch(courseID: UUID, courseDate: String) async throws -> [SharedPin]
    /// Saves the hole's pin, replacing the one stored.
    func upload(_ pin: SharedPin) async throws
    /// Asks for a silent push whenever a pin on the course is saved that day, in place of any
    /// earlier subscription. The phone holds one at most.
    func subscribe(courseID: UUID, courseDate: String) async throws
    /// Stops the pushes. Does nothing without a subscription.
    func unsubscribe() async throws
}

/// For UI tests, which run without iCloud: nothing is shared.
struct NoPinSharing: PinSharing {
    func isAccountAvailable() async -> Bool { false }
    func fetch(courseID: UUID, courseDate: String) async throws -> [SharedPin] { [] }
    func upload(_ pin: SharedPin) async throws {}
    func subscribe(courseID: UUID, courseDate: String) async throws {}
    func unsubscribe() async throws {}
}

/// Shared pins in the app's CloudKit public database. Anyone can read them; signed-in users
/// can write any of them (the `Pin` record type's security roles, set in the CloudKit console).
final class CloudKitPinSharing: PinSharing {
    static let containerID = "iCloud.golf.spot.SpotGolf"
    static let recordType = "Pin"
    /// The same for every course and day: the phone holds one subscription at most.
    static let subscriptionID = "pins"

    private let container: CKContainer

    init(container: CKContainer = CKContainer(identifier: CloudKitPinSharing.containerID)) {
        self.container = container
    }

    private var database: CKDatabase { container.publicCloudDatabase }

    func isAccountAvailable() async -> Bool {
        (try? await container.accountStatus()) == .available
    }

    func fetch(courseID: UUID, courseDate: String) async throws -> [SharedPin] {
        let predicate = Self.predicate(courseID: courseID, courseDate: courseDate)
        // At most one record per hole, well inside one page of results
        let (results, _) = try await database.records(matching: CKQuery(recordType: Self.recordType, predicate: predicate))
        return results.compactMap { try? $0.1.get() }.compactMap(Self.pin(from:))
    }

    func upload(_ pin: SharedPin) async throws {
        // Replaces whatever is stored for the hole: the last pin set wins
        let record = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: pin.recordName))
        record["courseID"] = pin.courseID.uuidString
        record["subCourse"] = pin.subCourse
        record["holeNumber"] = pin.holeNumber
        record["courseDate"] = pin.courseDate
        record["location"] = CLLocation(latitude: pin.latitude, longitude: pin.longitude)
        record["setAt"] = pin.setAt
        _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
    }

    func subscribe(courseID: UUID, courseDate: String) async throws {
        try await unsubscribe()
        let subscription = CKQuerySubscription(recordType: Self.recordType,
                                               predicate: Self.predicate(courseID: courseID, courseDate: courseDate),
                                               subscriptionID: Self.subscriptionID,
                                               options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        // A silent push: it wakes the app and shows the player nothing
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try await database.save(subscription)
    }

    func unsubscribe() async throws {
        do {
            try await database.deleteSubscription(withID: Self.subscriptionID)
        } catch let error as CKError where error.code == .unknownItem {
            // There was none
        }
    }

    /// True for the silent push of the pin subscription.
    static func isPinPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else { return false }
        return notification is CKQueryNotification && notification.subscriptionID == subscriptionID
    }

    /// Every hole's pin on a course on one day.
    private static func predicate(courseID: UUID, courseDate: String) -> NSPredicate {
        NSPredicate(format: "courseID == %@ AND courseDate == %@", courseID.uuidString, courseDate)
    }

    private static func pin(from record: CKRecord) -> SharedPin? {
        guard let courseID = (record["courseID"] as? String).flatMap(UUID.init(uuidString:)),
              let subCourse = record["subCourse"] as? String,
              let holeNumber = record["holeNumber"] as? Int,
              let courseDate = record["courseDate"] as? String,
              let location = record["location"] as? CLLocation,
              let setAt = record["setAt"] as? Date else { return nil }
        return SharedPin(courseID: courseID, subCourse: subCourse, holeNumber: holeNumber, courseDate: courseDate,
                         latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, setAt: setAt)
    }
}
