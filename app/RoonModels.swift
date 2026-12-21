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
    let canPrevious: Bool
    let canNext: Bool
    let track: String
    let artist: String
    let album: String
    // Roon's text for two-line displays: the artist, or for radio "Artist - Song".
    let subtitle: String
    let imageKey: String?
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
        canPrevious = value["is_previous_allowed"] as? Bool ?? false
        canNext = value["is_next_allowed"] as? Bool ?? false
        track = value["track"] as? String ?? ""
        artist = value["artist"] as? String ?? ""
        album = value["album"] as? String ?? ""
        subtitle = value["subtitle"] as? String ?? artist
        imageKey = value["image_key"] as? String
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
    let discoveryStarted: Bool
    let coresFound: Int
    let coreName: String?
    let discoveredCoreName: String?
    let unpairedSeconds: Int?
    let everPaired: Bool

    init(_ value: [String: Any]) {
        ok = value["ok"] as? Bool ?? false
        paired = value["paired"] as? Bool ?? false
        selectedZone = RoonZoneSnapshot(value["selected_zone"] as? [String: Any] ?? [:])
        playingZones = (value["playing_zones"] as? [[String: Any]] ?? []).map(RoonZoneSnapshot.init)
        availableZones = (value["available_zones"] as? [[String: Any]] ?? []).map(RoonZoneSnapshot.init)
        transferredFromZoneIDs = Set(value["transferred_from_zone_ids"] as? [String] ?? [])
        playingZoneCount = (value["playing_zone_count"] as? NSNumber)?.intValue ?? 0
        openAtLogin = (value["settings"] as? [String: Any])?["openAtLogin"] as? Bool ?? false
        // Older helpers do not report these; treat them as searching already.
        discoveryStarted = value["discovery_started"] as? Bool ?? true
        coresFound = (value["cores_found"] as? NSNumber)?.intValue ?? 0
        coreName = value["core_name"] as? String
        discoveredCoreName = value["discovered_core_name"] as? String
        unpairedSeconds = (value["unpaired_seconds"] as? NSNumber)?.intValue
        everPaired = value["ever_paired"] as? Bool ?? paired
        setupNeeded = (value["setup_needed"] as? [String: Any] ?? [:]).reduce(into: [:]) { result, item in
            result[item.key] = item.value as? Bool ?? false
        }
    }
}

// Where Volume for Roon is in getting connected, from the helper's status.
enum RoonSetupPhase: Equatable {
    case waitingToSearch
    case searching
    case notFound
    case waitingForEnable
    case chooseZone
    case ready
}

extension RoonStatusSnapshot {
    var setupPhase: RoonSetupPhase {
        if !paired {
            if !discoveryStarted { return .waitingToSearch }
            if coresFound > 0 { return .waitingForEnable }
            return setupNeeded["roonNotFound"] == true ? .notFound : .searching
        }
        if ok, setupNeeded["zoneSelection"] != true, setupNeeded["zoneMissing"] != true { return .ready }
        return .chooseZone
    }

    // The name of the Core that is paired, or the one that is waiting to be enabled.
    var visibleCoreName: String? {
        let name = (coreName ?? discoveredCoreName)?.trimmingCharacters(in: .whitespaces)
        return name?.isEmpty == false ? name : nil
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

// How a zone shows in the menu and the mini player, chosen per zone in
// Settings or from a zone's right-click menu.
enum ZoneShowRule: String, CaseIterable {
    // Shown once music plays there, until it stops with nothing loaded.
    case whilePlaying
    // Shown even when nothing plays there.
    case always
    // Never shown, even while playing.
    case never

    var title: String {
        switch self {
        case .whilePlaying: return "When playing"
        case .always: return "Always"
        case .never: return "Never"
        }
    }
}

// Which zones the menu and the mini player show. Separate from the views so
// the rules can be tested.
struct ZoneVisibility {
    var rules: [String: ZoneShowRule] = [:]
    // Hidden from the menu with Hide until music next plays there.
    var hiddenUntilPlayed: Set<String> = []
    // Settings → Hide automatically: seconds a zone set to When playing may
    // sit quiet before the menu drops it. Nil keeps it until it stops with
    // nothing loaded.
    var autoHideAfter: Int?

    // Whether the menu drops a quiet zone on its own.
    func isAutoHidden(_ zone: RoonZoneSnapshot) -> Bool {
        guard let autoHideAfter, !zone.isPlayingOrLoading else { return false }
        return zone.inactiveSeconds >= autoHideAfter
    }

    func rule(for identifier: String) -> ZoneShowRule {
        rules[identifier] ?? .whilePlaying
    }

    // Whether a zone may appear at all.
    func allows(_ identifier: String) -> Bool {
        rule(for: identifier) != .never && !hiddenUntilPlayed.contains(identifier)
    }

    // The menu's zones: those set to Always, by name, then the zones music
    // has played in, in the order it started. With none of those, whatever
    // is playing, or else the zone the menu bar controls.
    func menuZones(
        available: [RoonZoneSnapshot],
        playOrder: [String],
        playing: [RoonZoneSnapshot],
        controlled: RoonZoneSnapshot?
    ) -> [RoonZoneSnapshot] {
        // The first zone wins if the service ever reports an identifier twice.
        var byID: [String: RoonZoneSnapshot] = [:]
        var unique: [RoonZoneSnapshot] = []
        for zone in available {
            guard let identifier = zone.identifier, byID[identifier] == nil else { continue }
            byID[identifier] = zone
            unique.append(zone)
        }
        let pinned = unique
            .filter { zone in
                guard let identifier = zone.identifier else { return false }
                return rule(for: identifier) == .always && allows(identifier)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var shown = pinned
        var seen = Set(pinned.compactMap(\.identifier))
        for identifier in playOrder where !seen.contains(identifier) {
            guard rule(for: identifier) == .whilePlaying, allows(identifier),
                  let zone = byID[identifier], !isAutoHidden(zone) else { continue }
            shown.append(zone)
            seen.insert(identifier)
        }
        if !shown.isEmpty { return shown }
        let visiblePlaying = playing.filter { zone in
            guard let identifier = zone.identifier else { return true }
            return allows(identifier)
        }
        if !visiblePlaying.isEmpty { return visiblePlaying }
        if let controlled, let identifier = controlled.identifier, allows(identifier) {
            return [byID[identifier] ?? controlled]
        }
        return []
    }

    // The mini player's zones: the menu's, then with showsAll every other
    // zone allowed to show, by name.
    func miniPlayerZones(menuZones: [RoonZoneSnapshot], available: [RoonZoneSnapshot],
                         showsAll: Bool) -> [RoonZoneSnapshot] {
        var zones = menuZones
        guard showsAll else { return zones }
        var seen = Set(menuZones.compactMap(\.identifier))
        let others = available
            .filter { zone in
                guard let identifier = zone.identifier, allows(identifier) else { return false }
                return seen.insert(identifier).inserted
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        zones.append(contentsOf: others)
        return zones
    }

    // Hide until it plays is for zones that are quiet and are not the zone
    // the menu bar controls: either would come straight back.
    static func canHideUntilPlayed(_ zone: RoonZoneSnapshot) -> Bool {
        !zone.isDefault && !zone.isPlayingOrLoading
    }

    // The Hide button over a zone's artwork appears once the zone has been
    // quiet this long. Nil turns it off; the right-click menu still hides.
    static func offersHoverHide(_ zone: RoonZoneSnapshot, after delay: Int?) -> Bool {
        guard let delay, canHideUntilPlayed(zone) else { return false }
        return zone.inactiveSeconds >= delay
    }

    // Playing zones and the controlled zone come back from Hide.
    mutating func restore(_ zones: [RoonZoneSnapshot]) -> Bool {
        let protected = Set(zones.compactMap { zone -> String? in
            guard zone.isPlaying || zone.isDefault else { return nil }
            return zone.identifier
        })
        let next = hiddenUntilPlayed.subtracting(protected)
        guard next != hiddenUntilPlayed else { return false }
        hiddenUntilPlayed = next
        return true
    }

    // Stored as ["zone-id": "always"]; zones set to When playing are left out.
    init(rules: [String: ZoneShowRule] = [:], hiddenUntilPlayed: Set<String> = [], autoHideAfter: Int? = nil) {
        self.rules = rules.filter { $0.value != .whilePlaying }
        self.hiddenUntilPlayed = hiddenUntilPlayed
        self.autoHideAfter = autoHideAfter
    }

    init(storedRules: [String: String], hiddenUntilPlayed: Set<String>, autoHideAfter: Int? = nil) {
        self.init(rules: storedRules.compactMapValues(ZoneShowRule.init(rawValue:)),
                  hiddenUntilPlayed: hiddenUntilPlayed, autoHideAfter: autoHideAfter)
    }

    var storedRules: [String: String] {
        rules.filter { $0.value != .whilePlaying }.mapValues(\.rawValue)
    }
}

// The choices for Settings → Hiding Quiet Zones, in
// seconds. Stored as numbers; -1 stands for Never.
enum ZoneTiming {
    static let off = -1
    static let hoverHideDefault = 10 * 60
    static let hoverHideChoices: [(seconds: Int, title: String)] = [
        (0, "When playback stops"), (60, "After 1 minute"), (5 * 60, "After 5 minutes"),
        (10 * 60, "After 10 minutes"), (30 * 60, "After 30 minutes"), (off, "Never"),
    ]
    static let autoHideChoices: [(seconds: Int, title: String)] = [
        (off, "Never"), (5 * 60, "After 5 minutes"), (15 * 60, "After 15 minutes"),
        (30 * 60, "After 30 minutes"), (60 * 60, "After 1 hour"), (3 * 60 * 60, "After 3 hours"),
    ]

    // A stored value, or the default when none is stored or it is not a choice.
    static func hoverHideDelay(stored: Int?) -> Int? {
        let value = stored.flatMap { stored in hoverHideChoices.contains { $0.seconds == stored } ? stored : nil }
            ?? hoverHideDefault
        return value == off ? nil : value
    }

    static func autoHideAfter(stored: Int?) -> Int? {
        guard let stored, stored != off, autoHideChoices.contains(where: { $0.seconds == stored }) else { return nil }
        return stored
    }
}
