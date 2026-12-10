import Foundation

// Which zones the menu and the mini player show, for every show rule.
enum ZoneVisibilityTests {
    static func zone(_ id: String, _ name: String, state: String = "stopped", track: String = "",
                     isDefault: Bool = false, idle: Int = 0) -> RoonZoneSnapshot {
        RoonZoneSnapshot(["zone_id": id, "display_name": name, "state": state, "track": track,
                          "is_default": isDefault, "inactive_seconds": idle])
    }

    static func ids(_ zones: [RoonZoneSnapshot]) -> [String] { zones.compactMap(\.identifier) }

    static func run() {
        let kitchen = zone("k", "Kitchen", state: "playing", track: "A")
        let office = zone("o", "Office", state: "paused", track: "B")
        let bedroom = zone("b", "Bedroom")
        let study = zone("s", "Study", isDefault: true)
        let all = [kitchen, office, bedroom, study]

        // While playing, the default: zones music has played in, in that order.
        var visibility = ZoneVisibility()
        precondition(ids(visibility.menuZones(available: all, playOrder: ["o", "k"], playing: [kitchen],
                                              controlled: study)) == ["o", "k"])

        // Always: shown though nothing plays there, first and by name, once each.
        visibility = ZoneVisibility(rules: ["s": .always, "b": .always, "o": .always])
        precondition(ids(visibility.menuZones(available: all, playOrder: ["o", "k"], playing: [kitchen],
                                              controlled: study)) == ["b", "o", "s", "k"])

        // Never: left out even while playing, from the fallbacks and the mini player too.
        visibility = ZoneVisibility(rules: ["k": .never])
        precondition(ids(visibility.menuZones(available: all, playOrder: ["k"], playing: [kitchen],
                                              controlled: nil)).isEmpty)
        visibility = ZoneVisibility(rules: ["k": .never, "s": .never])
        precondition(ids(visibility.menuZones(available: all, playOrder: [], playing: [kitchen],
                                              controlled: study)).isEmpty)
        let menu = visibility.menuZones(available: all, playOrder: ["o"], playing: [kitchen], controlled: study)
        precondition(ids(visibility.miniPlayerZones(menuZones: menu, available: all, showsAll: true)) == ["o", "b"])
        precondition(ids(visibility.miniPlayerZones(menuZones: menu, available: all, showsAll: false)) == ["o"])

        // With nothing retained, whatever plays, or else the controlled zone.
        visibility = ZoneVisibility()
        precondition(ids(visibility.menuZones(available: all, playOrder: [], playing: [kitchen],
                                              controlled: study)) == ["k"])
        precondition(ids(visibility.menuZones(available: all, playOrder: [], playing: [],
                                              controlled: study)) == ["s"])

        // Hide until it plays: hidden, also when set to Always, until it plays.
        visibility = ZoneVisibility(rules: ["b": .always], hiddenUntilPlayed: ["b", "o"])
        precondition(ids(visibility.menuZones(available: all, playOrder: ["o", "k"], playing: [kitchen],
                                              controlled: nil)) == ["k"])
        precondition(!visibility.restore(all), "quiet zones stay hidden")
        let bedroomPlaying = zone("b", "Bedroom", state: "playing", track: "C")
        precondition(visibility.restore([kitchen, office, bedroomPlaying, study]))
        precondition(visibility.hiddenUntilPlayed == ["o"])
        // The controlled zone always comes back from Hide.
        visibility = ZoneVisibility(hiddenUntilPlayed: ["s"])
        precondition(visibility.restore(all) && visibility.hiddenUntilPlayed.isEmpty)

        // Hide is offered only for quiet zones other than the controlled one.
        precondition(ZoneVisibility.canHideUntilPlayed(bedroom))
        precondition(ZoneVisibility.canHideUntilPlayed(office), "paused zones can be hidden")
        precondition(!ZoneVisibility.canHideUntilPlayed(kitchen))
        precondition(!ZoneVisibility.canHideUntilPlayed(zone("l", "Lounge", state: "loading")))
        precondition(!ZoneVisibility.canHideUntilPlayed(study))

        // A zone set to Always that Roon no longer reports is not shown.
        visibility = ZoneVisibility(rules: ["gone": .always])
        precondition(ids(visibility.menuZones(available: all, playOrder: [], playing: [],
                                              controlled: nil)).isEmpty)

        // The first of two zones with one identifier wins.
        visibility = ZoneVisibility(rules: ["k": .always])
        let twice = [kitchen, zone("k", "Kitchen copy")]
        let shown = visibility.menuZones(available: twice, playOrder: ["k"], playing: [], controlled: nil)
        precondition(shown.map(\.name) == ["Kitchen"])
        precondition(visibility.miniPlayerZones(menuZones: shown, available: twice, showsAll: true).count == 1)

        // Stored rules: While playing is the default and is not stored;
        // unknown values from a later version are ignored.
        visibility = ZoneVisibility(storedRules: ["k": "always", "o": "never", "b": "whilePlaying", "s": "sometimes"],
                                    hiddenUntilPlayed: [])
        precondition(visibility.rule(for: "k") == .always && visibility.rule(for: "o") == .never)
        precondition(visibility.rule(for: "b") == .whilePlaying && visibility.rule(for: "s") == .whilePlaying)
        precondition(visibility.storedRules == ["k": "always", "o": "never"])
        visibility.rules["k"] = .whilePlaying
        precondition(visibility.storedRules == ["o": "never"])

        // Hide quiet zones: While playing zones quiet for long enough leave
        // the menu, and come back when they play. Always zones stay. The
        // mini player still lists them.
        let quiet = zone("q", "Quiet", state: "paused", track: "D", idle: 20 * 60)
        let recent = zone("r", "Recent", state: "paused", track: "E", idle: 2 * 60)
        let pinnedQuiet = zone("p", "Pinned", idle: 5 * 60 * 60)
        let loadingQuiet = zone("l", "Loading", state: "loading", idle: 20 * 60)
        let timed = [kitchen, quiet, recent, pinnedQuiet, loadingQuiet]
        visibility = ZoneVisibility(rules: ["p": .always], autoHideAfter: 15 * 60)
        let timedMenu = visibility.menuZones(available: timed, playOrder: ["k", "q", "r", "l"],
                                             playing: [kitchen], controlled: nil)
        precondition(ids(timedMenu) == ["p", "k", "r", "l"])
        precondition(ids(visibility.miniPlayerZones(menuZones: timedMenu, available: timed, showsAll: true)) == ["p", "k", "r", "l", "q"])
        visibility.autoHideAfter = nil
        precondition(ids(visibility.menuZones(available: timed, playOrder: ["k", "q", "r"],
                                              playing: [kitchen], controlled: nil)) == ["p", "k", "q", "r"])
        // Everything quiet: the controlled zone still shows.
        visibility.autoHideAfter = 60
        precondition(ids(visibility.menuZones(available: [quiet], playOrder: ["q"], playing: [],
                                              controlled: quiet)) == ["q"])

        // Hide on hover: after the chosen wait, never for playing or the
        // controlled zone, and not at all when turned off.
        precondition(ZoneVisibility.offersHoverHide(recent, after: 0))
        precondition(ZoneVisibility.offersHoverHide(recent, after: 60))
        precondition(!ZoneVisibility.offersHoverHide(recent, after: 10 * 60))
        precondition(!ZoneVisibility.offersHoverHide(recent, after: nil))
        precondition(!ZoneVisibility.offersHoverHide(kitchen, after: 0))
        precondition(!ZoneVisibility.offersHoverHide(zone("d", "Default", isDefault: true, idle: 3600), after: 0))

        // Stored timings: unknown values fall back to the defaults.
        precondition(ZoneTiming.hoverHideDelay(stored: nil) == 10 * 60)
        precondition(ZoneTiming.hoverHideDelay(stored: 0) == 0)
        precondition(ZoneTiming.hoverHideDelay(stored: -1) == nil)
        precondition(ZoneTiming.hoverHideDelay(stored: 42) == 10 * 60)
        precondition(ZoneTiming.autoHideAfter(stored: nil) == nil)
        precondition(ZoneTiming.autoHideAfter(stored: -1) == nil)
        precondition(ZoneTiming.autoHideAfter(stored: 15 * 60) == 15 * 60)
        precondition(ZoneTiming.autoHideAfter(stored: 7) == nil)
    }
}
