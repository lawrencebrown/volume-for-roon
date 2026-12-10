import Foundation

@main
struct VolumeDisplayTests {
    static func main() {
        ZoneVisibilityTests.run()
        precondition(formattedRoonVolume(30, type: "number", minimum: 0, maximum: 100) == "30%")
        precondition(formattedRoonVolume(-50.5, type: "db", minimum: -80, maximum: 0) == "-50.5 dB")
        precondition(formattedRoonVolume(65, type: "number", minimum: 1, maximum: 99) == "65")
        let status = RoonStatusSnapshot([
            "ok": true,
            "paired": true,
            "playing_zone_count": 1,
            "selected_zone": [
                "zone_id": "zone-1",
                "display_name": "KEF",
                "state": "playing",
                "volume": -50.5,
                "volume_type": "db",
                "volume_min": -80,
                "volume_max": 0,
            ],
            "playing_zones": [],
            "available_zones": [],
            "setup_needed": ["zoneSelection": false],
        ])
        precondition(status.ok && status.selectedZone.identifier == "zone-1")
        precondition(status.setupPhase == .ready)
        // Setup phases from the helper's status.
        precondition(RoonStatusSnapshot(["discovery_started": false]).setupPhase == .waitingToSearch)
        precondition(RoonStatusSnapshot([:]).setupPhase == .searching)
        precondition(RoonStatusSnapshot(["setup_needed": ["roonNotFound": true]]).setupPhase == .notFound)
        let waiting = RoonStatusSnapshot(["cores_found": 1, "discovered_core_name": "Studio Mac"])
        precondition(waiting.setupPhase == .waitingForEnable && waiting.visibleCoreName == "Studio Mac")
        precondition(RoonStatusSnapshot(["paired": true, "setup_needed": ["zoneSelection": true]]).setupPhase == .chooseZone)
        precondition(RoonStatusSnapshot(["ok": true, "paired": true, "setup_needed": ["zoneMissing": true]]).setupPhase == .chooseZone)
        precondition(RoonStatusSnapshot(["paired": true]).everPaired && !RoonStatusSnapshot([:]).everPaired)
        precondition(status.selectedZone.volume == -50.5 && status.selectedZone.isPlaying)
        let now = Date()
        let move = PlaybackMove(source: "KEF", destination: "Bedroom", deadline: now.addingTimeInterval(10))
        precondition(move.replacingSource(in: ["KEF"]) == ["Bedroom"])
        precondition(move.replacingSource(in: ["Kitchen", "KEF", "Office", "Bedroom"]) == ["Kitchen", "Bedroom", "Office"])
        let source = ["zone_id": "KEF", "state": "playing", "track": "LOTF"]
        let origin = RoonZoneSnapshot(source)
        func snapshot(_ track: String, sourcePlaying: Bool = false) -> RoonStatusSnapshot {
            let target = ["zone_id": "Bedroom", "state": "playing", "track": track]
            let playing = sourcePlaying ? [source, target] : [target]
            return RoonStatusSnapshot(["available_zones": playing, "playing_zones": playing])
        }
        precondition(!move.isConfirmed(origin: origin, snapshot: snapshot("LOTF", sourcePlaying: true)))
        precondition(!move.isConfirmed(origin: origin, snapshot: RoonStatusSnapshot([:])))
        precondition(!move.isConfirmed(origin: origin, snapshot: snapshot("Recollection")))
        precondition(move.isConfirmed(origin: origin, snapshot: snapshot("LOTF")))
        precondition(!move.isConfirmed(origin: origin, snapshot: snapshot("Next track")))
        let loading = RoonZoneSnapshot(["zone_id": "KEF", "state": "loading"])
        precondition(loading.isPlayingOrLoading && !loading.isPlaying)
        precondition(!RoonZoneSnapshot(["zone_id": "KEF", "state": "paused"]).isPlayingOrLoading)
        print("Swift volume display tests passed")
    }
}
