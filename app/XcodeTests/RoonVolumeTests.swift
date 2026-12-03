import XCTest
@testable import RoonVolume

final class RoonVolumeTests: XCTestCase {
    func testFormatsNativeRoonVolumeTypes() {
        XCTAssertEqual(formattedRoonVolume(30, type: "number", minimum: 0, maximum: 100), "30%")
        XCTAssertEqual(formattedRoonVolume(-50.5, type: "db", minimum: -80, maximum: 0), "-50.5 dB")
        XCTAssertEqual(formattedRoonVolume(65, type: "number", minimum: 1, maximum: 99), "65")
    }

    func testParsesZoneStatus() {
        let status = RoonStatusSnapshot([
            "ok": true,
            "paired": true,
            "playing_zone_count": 1,
            "transferred_from_zone_ids": ["zone-old"],
            "selected_zone": [
                "zone_id": "zone-1",
                "display_name": "KEF",
                "state": "playing",
                "volume": -50.5,
                "volume_type": "db",
            ],
        ])

        XCTAssertTrue(status.ok)
        XCTAssertEqual(status.selectedZone.identifier, "zone-1")
        XCTAssertEqual(status.selectedZone.volume, -50.5)
        XCTAssertTrue(status.selectedZone.isPlaying)
        XCTAssertEqual(status.transferredFromZoneIDs, Set(["zone-old"]))
    }
}
