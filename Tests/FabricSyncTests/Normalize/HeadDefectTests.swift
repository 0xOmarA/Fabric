import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// A head section of the wrong shape is left out of the batch (backbone 2.2), and only an unreadable `device_lists`
/// reaches the key metadata as lost changes, so every tracked list is fetched again (audit once-and-order-2, G1-3).
/// An absent section and a readable one are not lost; another unreadable head section says nothing about device lists.
struct HeadDefectTests {
    /// What the response carries besides `next_batch`, `to_device` and `account_data`.
    enum Head: CaseIterable, CustomTestStringConvertible {
        case deviceListsOfTheWrongShape
        case deviceListsWithChangedOfTheWrongShape
        case readableDeviceLists
        case noDeviceLists
        case keyCountsOfTheWrongShape

        var testDescription: String {
            switch self {
            case .deviceListsOfTheWrongShape: "device_lists an array"
            case .deviceListsWithChangedOfTheWrongShape: "device_lists.changed a string"
            case .readableDeviceLists: "readable device_lists"
            case .noDeviceLists: "no device_lists"
            case .keyCountsOfTheWrongShape: "device_one_time_keys_count an array"
            }
        }

        /// The extra head sections.
        var sections: [JSONObject.Member] {
            switch self {
            case .deviceListsOfTheWrongShape: [JSONObject.Member(key: "device_lists", value: ["@bob:example.org"])]
            case .deviceListsWithChangedOfTheWrongShape: [JSONObject.Member(key: "device_lists", value: ["changed": "@bob:example.org"])]
            case .readableDeviceLists: [JSONObject.Member(key: "device_lists", value: ["changed": ["@bob:example.org"], "left": []])]
            case .noDeviceLists: []
            case .keyCountsOfTheWrongShape: [JSONObject.Member(key: "device_one_time_keys_count", value: [50])]
            }
        }

        /// Whether the key metadata must report device-list changes as lost.
        var losesDeviceLists: Bool {
            switch self {
            case .deviceListsOfTheWrongShape, .deviceListsWithChangedOfTheWrongShape: true
            case .readableDeviceLists, .noDeviceLists, .keyCountsOfTheWrongShape: false
            }
        }
    }

    /// The final head unit's key metadata says the device lists were lost exactly when `device_lists` was unreadable,
    /// and then carries no lists.
    @Test(arguments: Head.allCases)
    func onlyAnUnreadableDeviceListsSectionIsReportedLost(head: Head) throws {
        // Arrange
        let body = SyncBodies.response(rooms: [], headSections: head.sections)

        // Act
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental())
        let metadata = try #require(units.compactMap(\.finalHeadMetadata).last)

        // Assert
        #expect(metadata.deviceListsUnreadable == head.losesDeviceLists)
        if head.losesDeviceLists {
            guard case .unknown = metadata.deviceLists else {
                Issue.record("an unreadable device_lists still reported lists")
                return
            }
        }
        if head == .readableDeviceLists {
            guard case .known(let lists) = metadata.deviceLists else {
                Issue.record("a readable device_lists was not reported")
                return
            }
            let changed = lists.changed.compactMap { decoded -> String? in
                if case .valid(let user, _) = decoded { user.rawValue } else { nil }
            }
            #expect(changed == ["@bob:example.org"])
        }
    }
}

/// The key metadata a unit's complete head portion carries.
extension SyncUnit {
    /// The key metadata of the head portion that completes the head, `nil` for any other unit.
    fileprivate var finalHeadMetadata: KeyMetadata? {
        let head: HeadUnit? =
            switch content {
            case .head(let head): head
            case .rooms(let head, _): head
            case .statePart: nil
            }
        guard let head, case .complete = head.portion else {
            return nil
        }
        return head.segment.keyMetadata
    }
}
