import Foundation

struct RoonZoneSnapshot {
    let zoneID: String?
    let outputID: String?
    let name: String
    let state: String
    let hasVolume: Bool
    let volume: Double?
    let volumeType: String?
    let volumeMinimum: Double?
    let volumeMaximum: Double?
    let volumeStep: Double?
    let isMuted: Bool
    let track: String
    let artist: String
    let album: String
    let imageKey: String?
    let lengthSeconds: Double?
    let seekSeconds: Double?
    let isNextAllowed: Bool
    let isPreviousAllowed: Bool
    let isDefault: Bool
    let inactiveSeconds: Int

    var identifier: String? { zoneID ?? outputID }
    var isPlaying: Bool { state == "playing" }
    // Roon reports "loading" while a new track starts. Show Pause then, as Roon does.
    var isPlayingOrLoading: Bool { isPlaying || state == "loading" }

    init(_ value: [String: Any]) {
        zoneID = value["zone_id"] as? String
        outputID = value["output_id"] as? String
        name = value["display_name"] as? String ?? "Roon zone"
        state = value["state"] as? String ?? "stopped"
        hasVolume = value["has_volume"] as? Bool ?? value["volume"] != nil
        volume = Self.double(value["volume"])
        volumeType = value["volume_type"] as? String
        volumeMinimum = Self.double(value["volume_min"])
        volumeMaximum = Self.double(value["volume_max"])
        volumeStep = Self.double(value["volume_step"])
        isMuted = value["is_muted"] as? Bool ?? false
        track = value["track"] as? String ?? ""
        artist = value["artist"] as? String ?? ""
        album = value["album"] as? String ?? ""
        imageKey = value["image_key"] as? String
        lengthSeconds = Self.double(value["length_seconds"])
        seekSeconds = Self.double(value["seek_seconds"])
        isNextAllowed = value["is_next_allowed"] as? Bool ?? false
        isPreviousAllowed = value["is_previous_allowed"] as? Bool ?? false
        isDefault = value["is_default"] as? Bool ?? false
        inactiveSeconds = (value["inactive_seconds"] as? NSNumber)?.intValue ?? 0
    }

    private static func double(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}

struct RoonStatusSnapshot {
    let ok: Bool
    let paired: Bool
    let selectedZone: RoonZoneSnapshot
    let playingZones: [RoonZoneSnapshot]
    let availableZones: [RoonZoneSnapshot]
    let transferredFromZoneIDs: Set<String>
    let playingZoneCount: Int
    let setupNeeded: [String: Bool]
    let openAtLogin: Bool

    init(_ value: [String: Any]) {
        ok = value["ok"] as? Bool ?? false
        paired = value["paired"] as? Bool ?? false
        selectedZone = RoonZoneSnapshot(value["selected_zone"] as? [String: Any] ?? [:])
        playingZones = (value["playing_zones"] as? [[String: Any]] ?? []).map(RoonZoneSnapshot.init)
        availableZones = (value["available_zones"] as? [[String: Any]] ?? []).map(RoonZoneSnapshot.init)
        transferredFromZoneIDs = Set(value["transferred_from_zone_ids"] as? [String] ?? [])
        playingZoneCount = (value["playing_zone_count"] as? NSNumber)?.intValue ?? 0
        openAtLogin = (value["settings"] as? [String: Any])?["openAtLogin"] as? Bool ?? false
        setupNeeded = (value["setup_needed"] as? [String: Any] ?? [:]).reduce(into: [:]) { result, item in
            result[item.key] = item.value as? Bool ?? false
        }
    }
}

struct PlaybackMove {
    let source: String
    let destination: String
    let deadline: Date

    func replacingSource(in order: [String]) -> [String] {
        order.filter { $0 != destination }.map { $0 == source ? destination : $0 }
    }

    func isConfirmed(origin: RoonZoneSnapshot, snapshot: RoonStatusSnapshot) -> Bool {
        guard let target = snapshot.availableZones.first(where: { $0.identifier == destination }) else { return false }
        if origin.isPlaying {
            if !target.isPlaying || snapshot.playingZones.contains(where: { $0.identifier == source }) {
                return false
            }
        }
        return origin.track.isEmpty || target.track == origin.track
    }
}
