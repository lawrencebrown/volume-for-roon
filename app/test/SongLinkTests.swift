import Foundation

// Which song in Apple's results is the one playing, and when none is.
enum SongLinkTests {
    static func song(_ id: Int, _ title: String, _ artist: String, _ album: String) -> SongLinkSong {
        SongLinkSong(trackId: id, trackName: title, artistName: artist, collectionName: album)
    }

    static func match(_ title: String, _ artist: String, _ album: String, _ songs: [SongLinkSong]) -> Int? {
        SongLinkQuery(title: title, artist: artist, album: album)?.bestMatch(in: songs)?.trackId
    }

    static func zone(_ track: String, _ artist: String, _ album: String, _ subtitle: String) -> RoonZoneSnapshot {
        RoonZoneSnapshot(["zone_id": "z", "track": track, "artist": artist, "album": album, "subtitle": subtitle])
    }

    static func run() {
        // The album being played, not the first result or a rework.
        let burnt = [
            song(1, "Burnt (Lubomyr Melnyk Rework)", "Kiasmos", "Looped - EP"),
            song(2, "Burnt", "Kiasmos", "Erased Tapes Collection VI"),
            song(3, "Burnt", "Kiasmos", "Kiasmos"),
        ]
        precondition(match("Burnt", "Kiasmos", "Kiasmos", burnt) == 3)
        precondition(match("Burnt", "Kiasmos", "Unknown", burnt) == 2)
        // Never a near miss.
        precondition(match("Burnt (Live)", "Kiasmos", "Kiasmos", burnt) == nil)
        precondition(match("Burnt", "Usher", "Kiasmos", burnt) == nil)
        precondition(match("Again", "Prince", "", [song(4, "Again", "Prince Royce", "")]) == nil)
        precondition(match("Burnt", "Kiasmos", "Kiasmos", []) == nil)
        // An expanded edition beats an unrelated release.
        precondition(match("Ready", "Hot Chip", "Made in the Dark", [
            song(5, "Ready", "Hot Chip", "Ready - EP"),
            song(6, "Ready", "Hot Chip", "Made in the Dark (Expanded Edition)"),
        ]) == 6)

        // Written differently: remasters, features, accents, artists.
        precondition(match("Super Disco Breakin' (Remastered 2009)", "Beastie Boys", "",
                           [song(7, "Super Disco Breakin’", "Beastie Boys", "")]) == 7)
        precondition(match("Heroes - 2017 Remaster", "David Bowie", "", [song(8, "\"Heroes\"", "David Bowie", "")]) == 8)
        precondition(match("Blurred (Bonobo Remix; Mixed)", "Kiasmos", "",
                           [song(9, "Blurred", "Kiasmos", ""), song(10, "Blurred (Bonobo Remix)", "Kiasmos", "")]) == 10)
        precondition(match("Jóga", "Björk", "", [song(11, "Joga", "Bjork", "")]) == 11)
        precondition(match("The Revenant Main Theme", "Ryuichi Sakamoto / Alva Noto", "",
                           [song(12, "The Revenant Main Theme", "Ryuichi Sakamoto & Alva Noto", "")]) == 12)
        precondition(match("Crazy in Love", "Beyoncé", "", [song(13, "Crazy In Love (feat. JAY-Z)", "Beyoncé", "")]) == 13)
        precondition(match("九月", "久石 譲", "", [song(14, "九月", "久石 譲", "")]) == 14)
        precondition(match("33 000 Honeybees", "Minilogue", "", [song(15, "33000 Honeybees", "Minilogue", "")]) == 15)
        precondition(match("Nas - Street Dreams", "Nas", "", [song(16, "Street Dreams", "Nas", "")]) == 16)
        precondition(match("Heroes - Live", "David Bowie", "", [song(17, "Heroes", "David Bowie", "")]) == nil)
        precondition(SongLinkQuery(title: "Agnus Dei", artist: "A / B", album: "Te Deum")?.searchTerms
            == ["a b agnus dei", "a agnus dei", "te deum agnus dei"])
        precondition(SongLinkText.title("Remastered") == "remastered")
        precondition(SongLinkText.artists("The Beatles") == ["beatles"])
        precondition(SongLinkText.artists("Anderson .Paak") == ["anderson paak"])

        // What a zone gives to look up.
        precondition(SongLinkQuery(zone("Burnt", "Kiasmos", "Kiasmos", "Kiasmos"))
            == SongLinkQuery(title: "Burnt", artist: "Kiasmos", album: "Kiasmos"))
        precondition(SongLinkQuery(zone("Radio Swiss Jazz", "Cotton Tail", "Ella Fitzgerald & Ben Webster",
                                        "Ella Fitzgerald & Ben Webster - Cotton Tail"))
            == SongLinkQuery(title: "Cotton Tail", artist: "Ella Fitzgerald & Ben Webster", album: ""))
        precondition(SongLinkQuery(zone("A station", "News", "", "The news")) == nil)
        precondition(SongLinkQuery(zone("", "", "", "")) == nil)
        precondition(SongLinkQuery(title: "Burnt", artist: "", album: "") == nil)
        precondition(burnt[2].link.absoluteString == 
            "https://musiclink.one/resolve?q=https://music.apple.com/us/song/3")
    }
}
