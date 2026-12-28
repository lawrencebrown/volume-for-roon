import Foundation

// Finds the song a zone is playing in Apple's public catalogue and makes a
// link from its number: a MusicLink page that offers the song in Spotify,
// Apple Music and other services. song.link's pages leave out Spotify when
// they start from an Apple number. It asks Apple only when someone chooses to
// copy a link, and never contacts MusicLink itself.
struct SongLinkQuery: Equatable {
    let title: String
    let artist: String
    // Picks between releases of the same song. Empty for radio.
    let album: String

    // Nil when there is no song to look up.
    init?(_ zone: RoonZoneSnapshot) {
        // Radio: the track is the station, and Roon splits "Artist - Song"
        // over the artist and album. See RoonZoneSnapshot.subtitle.
        let isRadio = zone.subtitle != zone.artist
        if isRadio, zone.subtitle != "\(zone.album) - \(zone.artist)" { return nil }
        self.init(title: isRadio ? zone.artist : zone.track,
                  artist: isRadio ? zone.album : zone.artist,
                  album: isRadio ? "" : zone.album)
    }

    init?(title: String, artist: String, album: String) {
        guard !SongLinkText.words(title).isEmpty, !SongLinkText.words(artist).isEmpty else { return nil }
        // Files without tags are often called "Artist - Song".
        let parts = title.components(separatedBy: " - ")
        let named = parts.count > 1
            && SongLinkText.artists(artist).contains(SongLinkText.artists(parts[0]).joined(separator: " and "))
        let rest = parts.dropFirst().joined(separator: " - ")
        self.title = named && !SongLinkText.words(rest).isEmpty ? rest : title
        self.artist = artist
        self.album = album
    }

    // What to search for: every artist, then only the first, as catalogues
    // differ in who they credit. Then the album instead, for classical music,
    // where they differ in how they write the performers' names.
    var searchTerms: [String] {
        let title = SongLinkText.words(SongLinkText.withoutNotes(self.title))
        var terms = [SongLinkText.words(artist) + " " + title]
        if let first = SongLinkText.artists(artist).first, !terms.contains(first + " " + title) {
            terms.append(first + " " + title)
        }
        let album = SongLinkText.title(self.album)
        if !album.isEmpty { terms.append(album + " " + title) }
        return terms
    }

    // The same title by one of the same artists, from the same album if there
    // is one. Nil rather than a near miss: a wrong link is worse than none.
    func bestMatch(in songs: [SongLinkSong]) -> SongLinkSong? {
        let wantedTitle = SongLinkText.title(title)
        let wantedArtists = Set(SongLinkText.artists(artist))
        let wantedAlbum = SongLinkText.title(album)
        var best: (song: SongLinkSong, score: Int)?
        for song in songs {
            guard SongLinkText.title(song.trackName) == wantedTitle,
                  SongLinkText.words(song.artistName) == SongLinkText.words(artist)
                    || !wantedArtists.isDisjoint(with: SongLinkText.artists(song.artistName)) else { continue }
            let foundAlbum = SongLinkText.title(song.collectionName ?? "")
            var score = 0
            if !wantedAlbum.isEmpty, !foundAlbum.isEmpty {
                if foundAlbum == wantedAlbum {
                    score = 2
                } else if " \(foundAlbum) ".contains(" \(wantedAlbum) ") || " \(wantedAlbum) ".contains(" \(foundAlbum) ") {
                    score = 1
                }
            }
            // Between equals, Apple's order stands.
            if score > (best?.score ?? -1) { best = (song, score) }
        }
        return best?.song
    }
}

struct SongLinkSong: Decodable {
    let trackId: Int
    let trackName: String
    let artistName: String
    let collectionName: String?

    // The address MusicLink documents for looking up any link, with no key:
    // https://musiclink.one/llms.txt
    var link: URL { URL(string: "https://musiclink.one/resolve?q=https://music.apple.com/us/song/\(trackId)")! }
}

// Titles and artists written the same way, so catalogues can be compared.
enum SongLinkText {
    // Lower case without accents or punctuation, one space between words.
    static func words(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            // "33 000" and "33,000" are 33000.
            .replacingOccurrences(of: #"(?<=\b\d{1,3})[ ,](?=\d{3}\b)"#, with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func title(_ text: String) -> String { words(withoutNotes(text)) }

    // Drops notes that do not make it another recording to a listener, such
    // as "(Remastered 2009)" or "feat. …". "Live" and "Remix" stay.
    static func withoutNotes(_ text: String) -> String {
        var result = text
        let note = #"(?:feat\.?|ft\.?|featuring)\s[^()\[\];]*|[^()\[\];]*\bremaster(?:ed)?\b[^()\[\];]*|mixed|explicit|album version|deluxe(?: edition| version)?"#
        for (pattern, replacement) in [
            // One note of several: "(Bonobo Remix; Mixed)".
            (#"\s*;\s*(?:"# + note + #")\s*(?=[;)\]])"#, ""),
            (#"\s*[(\[]\s*(?:"# + note + #")\s*[)\]]"#, ""),
            (#"\s+[-–—]\s+(?:[^-–—()\[\]]*\bremaster(?:ed)?\b[^-–—()\[\]]*)$"#, ""),
            (#"\s+(?:feat\.|ft\.|featuring)\s[^()\[\]]*$"#, ""),
        ] {
            result = result.replacingOccurrences(of: pattern, with: replacement,
                                                 options: [.regularExpression, .caseInsensitive])
        }
        // A title that is nothing but a note is a title.
        return words(result).isEmpty ? text : result
    }

    // Each artist credited, without a leading "The".
    static func artists(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"\s*(?:/|,|;|&|\s(?:and|with|feat\.?|ft\.?|featuring)\s)\s*"#, with: "\n",
                                  options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\n")
            .map { words($0) }
            .map { $0.hasPrefix("the ") ? String($0.dropFirst(4)) : $0 }
            .filter { !$0.isEmpty }
    }
}

enum SongLinkResult: Equatable {
    case found(URL)
    // Apple has no song that is clearly this one.
    case notFound
    // Apple could not be asked, for example offline.
    case failed
}

enum SongLinkFinder {
    private struct Response: Decodable { let results: [SongLinkSong] }

    // Nothing is kept on disk or sent along: no cache, no cookies.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration)
    }()

    static func find(_ query: SongLinkQuery) async -> SongLinkResult {
        for term in query.searchTerms {
            guard let songs = await search(term) else { return .failed }
            if let song = query.bestMatch(in: songs) { return .found(song.link) }
        }
        return .notFound
    }

    private static func search(_ term: String) async -> [SongLinkSong]? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let url = components.url,
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Response.self, from: data).results
    }
}
