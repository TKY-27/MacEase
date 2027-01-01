import Foundation
import ImageIO

struct GalleryDownloader: Sendable {
    let tools: MediaDownloadTools
    private static let maximumImages = 512
    private static let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "tif", "tiff", "bmp"]

    func analyze(_ input: URL) async throws -> MediaSource {
        let page = try MediaDownloader.validateURL(input.absoluteString)
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let route = try await Self.routes(of: [page.absoluteString], tools: tools, directory: scratch).first
        guard let route, Self.isSingleGallery(route: route, page: page) else {
            throw EngineError.decodeFailed(Self.directGalleryMessage)
        }
        let reply = try await invoke(["--dump-json", "--", page.absoluteString], directory: scratch)
        return try Self.source(from: reply.stdout, page: page)
    }

    static let directGalleryMessage = "Use a direct post or album URL containing up to 512 images"
    static let missingGalleryMessage = "The gallery was not found; it may have been removed or made private"
    static let unreadableGalleryMessage = "The gallery could not be read from this website"

    /// One post, album or folder; gallery-dl 1.32.20.
    static let allowedRoutes: Set = [
        "2ch:thread", "2chan:thread", "2chen:thread", "35photo:image", "4archive:thread", "4chan:thread",
        "4chanarchives:thread", "500px:gallery", "500px:post", "8chan:thread", "8muses:album",
        "adultempire:gallery", "adultphotosets:gallery", "agnph:post", "ahottie:gallery", "allporncomic:chapter",
        "animepictures:post", "ao3:work", "arcalive:post", "artfight:post", "artstation:image", "aryion:post",
        "batcave:issue", "bbc:gallery", "behance:gallery", "bellazon:post", "bellazon:thread", "bilibili:article",
        "blogger:post", "bluesky:post", "boosty:post", "booth:item", "bunkr:album", "bunkr:media", "cara:post",
        "catbox:album", "catbox:file", "chevereto:album", "chevereto:file", "cien:article", "civitai:image",
        "civitai:post", "comedywildlifephoto:gallery", "comicartfans:artwork", "comicartfans:gallery",
        "coomerfans:post", "cosplayrule34:post", "cyberdrop:album", "cyberdrop:media", "cyberfile:file",
        "danbooru:post", "dandadan:chapter", "dankefuerslesen:chapter", "dcinside:gallery", "deviantart:deviation",
        "deviantart:folder", "directlink:", "dynastyscans:chapter", "dynastyscans:image", "e621:post",
        "eporner:gallery", "erome:album", "everia:post", "exhentai:gallery", "facebook:photo", "facebook:set",
        "facebook:video", "fanbox:post", "fansly:post", "fantia:post", "fapachi:post", "fapello:post",
        "febri:article", "fikfap:post", "filester:file", "fitnakedgirls:gallery", "fitnakedgirls:video",
        "flickr:album", "flickr:gallery", "flickr:image", "foolfuuka:thread", "foolslide:chapter", "foriio:work",
        "framedsc:image", "furaffinity:folder", "furaffinity:post", "furry34:post", "ganknow:post", "gelbooru:post",
        "gelbooru_v01:post", "gelbooru_v02:post", "girlsreleased:set", "girlswithmuscle:post", "goonbox:album",
        "goonbox:image", "hatenablog:entry", "hdoujin:gallery", "hentai2read:chapter", "hentaicosplays:gallery",
        "hentaifoundry:image", "hentaifoundry:story", "hentaihand:gallery", "hentaihere:chapter",
        "hentainexus:gallery", "hiperdex:chapter", "hitomi:gallery", "hotleak:post", "idolcomplex:post",
        "imagebam:gallery", "imagebam:image", "imagechest:gallery", "imagefap:gallery", "imagefap:image",
        "imagehosts:gallery", "imagehosts:image", "imagepond:album", "imagepond:file", "imageshack:gallery",
        "imageshack:image", "imgbb:album", "imgbb:image", "imgbox:gallery", "imgbox:image", "imgpile:post",
        "imgth:gallery", "imgur:album", "imgur:gallery", "imgur:image", "imhentai:gallery", "inkbunny:post",
        "instagram:post", "itaku:image", "itaku:post", "iwara:image", "iwara:video", "joyreactor:post",
        "jschan:thread", "kagane:chapter", "kaliscan:chapter", "kemono:post", "kokonotsuba:thread",
        "komikcast:chapter", "leakgallery:post", "leftybooru:post", "lensdump:album", "lensdump:image",
        "lightroom:gallery", "listal:image", "livedoor:post", "lofter:post", "lolisafe:album", "luscious:album",
        "lynxchan:thread", "mangadex:chapter", "mangafire:chapter", "mangafox:chapter", "mangafreak:chapter",
        "mangahere:chapter", "manganelo:chapter", "mangapark:chapter", "mangaread:chapter", "mangareader:chapter",
        "mangataro:chapter", "mangatown:chapter", "mangayi:chapter", "mangoxo:album", "mastodon:status",
        "mgrenders:post", "misskey:note", "mixdrop:file", "moebooru:post", "motherless:gallery", "motherless:media",
        "myfigurecollection:article", "myfigurecollection:item", "myfigurecollection:picture",
        "myhentaigallery:gallery", "myportfolio:gallery", "naverblog:post", "naverwebtoon:episode",
        "newgrounds:image", "newgrounds:media", "nhentai:gallery", "nijie:image", "nitter:tweet", "nozomi:post",
        "nsfwalbum:album", "nsfwalbum:image", "nudostar:image", "okporn:gallery", "onlyhaven:post", "paheal:post",
        "patreon:post", "pawchive:post", "pexels:image", "philomena:gallery", "philomena:post",
        "pictoa:album", "pictoa:image", "piczel:folder", "piczel:image", "pillowfort:post", "pinterest:pin",
        "pixeldrain:album", "pixeldrain:file", "pixiv:work", "pixnet:image", "pixnet:set", "plurk:post",
        "poipiku:post", "poringa:post", "pornhub:gallery", "pornpics:gallery", "pornstarstube:gallery",
        "postmill:post", "postype:post", "rawkuma:chapter", "reactor:post", "realbooru:post", "reddit:image",
        "reddit:submission", "redgifs:image", "rule34us:post", "rule34vault:post", "rule34xyz:post",
        "s3ndpics:post", "sakuhentai:gallery", "sankaku:post", "sankakucomplex:article", "scatbooru:post",
        "schalenetwork:gallery", "scrolller:post", "seiga:image", "senmanga:chapter", "sexcom:pin",
        "shareimage:gallery", "shimmie2:post", "simplyhentai:gallery", "sizebooru:gallery", "sizebooru:post",
        "skeb:post", "slickpic:album", "smugmug:album", "smugmug:image", "snapchat:story", "sofurry:folder",
        "sofurry:submission", "steamgriddb:asset", "subscribestar:post", "sxypix:gallery", "szurubooru:post",
        "tapas:episode", "tcbscans:chapter", "telegraph:gallery", "tenor:image", "thefap:post",
        "thehentaiworld:post", "tiktok:post", "tiktok:vmpost", "tistory:article", "tmohentai:gallery",
        "toyhouse:image", "tumblr:post", "tumblrgallery:post", "tungsten:post", "turbo:album", "turbo:media",
        "tw6:post", "twibooru:gallery", "twibooru:post", "twitter:image", "twitter:tweet", "unsplash:image",
        "uploadir:file", "urlgalleries:gallery", "vanillarock:post", "vichan:thread", "vipergirls:post",
        "vipergirls:thread", "vk:album", "vk:wall-post", "vsco:image", "vsco:video", "wallhaven:image",
        "wallpapercave:image", "warosu:thread", "weasyl:folder", "weasyl:submission", "webmshare:video",
        "webtoons:episode", "weebcentral:chapter", "weibo:status", "whitekitten:post", "wikiart:image",
        "wikimedia:article", "xasiat:album", "xasiat:video", "xenforo:media-album", "xenforo:media-item",
        "xenforo:post", "xenforo:thread", "xfolio:work", "xhamster:gallery", "yiffverse:post", "yourlesbians:album",
        "zerochan:image",
    ]

    /// The class's route; instances may rename it.
    private static let routeScript = """

        import json
        from gallery_dl import extractor
        def _route(page):
            found = extractor.find(page)
            return '' if found is None else type(found).__module__.rpartition('.')[2] + ':' + type(found).subcategory
        print(json.dumps([_route(page) for page in sys.argv[1:]]))
        """

    static func routes(of pages: [String], tools: MediaDownloadTools, directory: URL) async throws -> [String] {
        let result = try await MediaToolProcess().run(
            executable: tools.python, arguments: ["-I", "-B", "-c", PublicNetwork.pythonGuard + routeScript] + pages,
            directory: directory, tools: tools, noProgressTimeout: StagedMediaFallback.probeNoProgressTimeout,
            watchdogReset: .output)
        let routes = try JSONDecoder().decode([String].self, from: result.stdout)
        guard routes.count == pages.count else { throw EngineError.decodeFailed("Gallery route lookup failed") }
        return routes
    }

    static func isSingleGallery(route: String, page: URL) -> Bool {
        guard allowedRoutes.contains(route) else { return false }
        let path = page.path(percentEncoded: true)
        if route == "myportfolio:gallery" { return path.wholeMatch(of: #//[^/]+/?/#) != nil }
        if route == "wallpapercave:image" { return path.wholeMatch(of: #//w/wp[0-9]+/?/#) != nil }
        // Without an ID it lists every album.
        guard route == "flickr:album" else { return true }
        return path.wholeMatch(of: #//photos/[^/]+/(?:album|set)s/\d+/?/#) != nil
    }

    static func source(from encoded: Data, page: URL) throws -> MediaSource {
        let records = try JSONDecoder().decode([Record].self, from: encoded)
        if let failure = records.lazy.compactMap(\.failure).first {
            throw EngineError.decodeFailed(failureReason(failure))
        }
        guard !records.contains(where: { $0.kind == 6 }) else { throw EngineError.decodeFailed(directGalleryMessage) }
        let images = records.filter { $0.kind == 3 }
        guard !images.isEmpty, images.count <= maximumImages else {
            throw EngineError.decodeFailed("Choose a gallery containing 1 to 512 images")
        }
        for record in images {
            guard let address = record.address, let suffix = record.attributes?.suffix,
                imageExtensions.contains(suffix.lowercased())
            else { throw EngineError.decodeFailed("The gallery contains an unsupported image") }
            _ = try MediaDownloader.validateURL(address)
        }
        let proposed = records.compactMap { $0.attributes?.title }.first { !$0.isEmpty }
        let title = proposed ?? page.host() ?? "Images"
        let thumbnail = images.first?.address.flatMap(URL.init(string:))
        return MediaSource(
            id: page.absoluteString + "#gallery", webpageURL: page, title: MediaDownloader.safeName(title),
            duration: nil, resolutions: [], subtitles: [], isPlaylistEntry: true,
            thumbnailURL: thumbnail.flatMap { MediaDownloader.isThumbnailURL($0) ? $0 : nil },
            galleryCount: images.count)
    }

    /// gallery-dl reports the exception class.
    private static func failureReason(_ failure: Failure) -> String {
        let message = failure.message ?? ""
        if message.contains(PublicNetwork.refusal) { return MediaToolProcess.privateAddressMessage }
        switch failure.error {
        case "AuthenticationError", "AuthorizationError", "AuthRequired": return MediaToolProcess.loginMessage
        case "NotFoundError": return missingGalleryMessage
        case "ChallengeError": return MediaToolProcess.refusedMessage
        case "HttpError":
            switch message.prefixMatch(of: #/'(\d{3}) /#)?.1 {
            case "401": return MediaToolProcess.loginMessage
            case "403": return MediaToolProcess.refusedMessage
            case "429": return MediaToolProcess.rateLimitMessage
            case "404", "410": return missingGalleryMessage
            default: return MediaToolProcess.networkMessage
            }
        default: return unreadableGalleryMessage
        }
    }

    func download(_ selection: MediaDownloadSelection, destination: URL, context: ItemContext) async throws
        -> ItemResult
    {
        let source = selection.source
        let fresh = try await analyze(source.webpageURL)
        guard fresh.galleryCount == source.galleryCount else {
            throw EngineError.decodeFailed("The gallery changed. Analyze it again before downloading")
        }
        let staging = try context.stagingDirectory(for: destination)
        let output = staging.appending(path: "gallery", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        context.phase(.downloading)
        _ = try await invoke(
            [
                "--directory", output.path, "--filename", "image.{extension}", "-o", "skip=enumerate",
                "--child-filter", "False",
                "--", source.webpageURL.absoluteString,
            ], directory: staging, captureOutput: false, watchdogReset: .transfer(staging))
        try await context.beginDownloadProcessing()
        context.phase(.verifying)
        let images = try await Self.verifyImages(in: output, expectedCount: fresh.galleryCount ?? 0)
        let record = GalleryProvenance(
            // Direct image links keep their image extension.
            source: try FileOrigin.durable(source.webpageURL, isPage: true), retrieved: Date(), tool: "gallery-dl",
            files: images.map(\.lastPathComponent))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(
            to: output.appending(path: GalleryProvenance.filename), options: .withoutOverwriting)
        return .created(
            in: destination,
            outputs: [
                StagedFile(
                    url: output, name: MediaDownloader.safeName(selection.customName ?? fresh.title), check: .folder)
            ])
    }

    static func verifyImages(in directory: URL, expectedCount: Int) async throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard files.count == expectedCount, expectedCount > 0, expectedCount <= maximumImages else {
            throw EngineError.decodeFailed("The gallery download is incomplete")
        }
        for file in files {
            try Task.checkCancellation()
            let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                imageExtensions.contains(file.pathExtension.lowercased())
            else { throw EngineError.decodeFailed("The gallery produced an unexpected file") }
            try await OutputVerifier.verify(StagedFile(url: file, name: file.lastPathComponent, check: .image))
        }
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func invoke(
        _ arguments: [String], directory: URL, captureOutput: Bool = true,
        watchdogReset: MediaToolProcess.WatchdogReset = .output
    ) async throws
        -> MediaToolResult
    {
        let filter = "extension in (" + Self.imageExtensions.map { "'" + $0 + "'" }.joined(separator: ",") + ")"
        return try await MediaToolProcess().run(
            executable: tools.python,
            arguments: PublicNetwork.pythonArguments(module: "gallery_dl") + [
                "--config-ignore", "--no-input", "--no-postprocessors",
                "--no-colors", "--retries", "2", "--http-timeout", "30", "--cache-file", ":memory:",
                "--range", "1-\(Self.maximumImages + 1)", "--child-range", "1-\(Self.maximumImages + 1)",
                "--post-range", "1-\(Self.maximumImages + 1)",
                "--filter", filter, "--restrict-filenames", "windows", "-o", "downloader.ytdl.enabled=false",
                "-o", "extractor.netrc=false", "-o", "extractor.proxy-env=false",
            ] + arguments,
            directory: directory, tools: tools, captureOutput: captureOutput,
            noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout, watchdogReset: watchdogReset)
    }

    private struct Record: Decodable {
        let kind: Int
        let address: String?
        let attributes: Attributes?
        let failure: Failure?

        init(from decoder: any Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            kind = try fields.decode(Int.self)
            failure = kind == -1 ? try fields.decode(Failure.self) : nil
            if kind == 3 || kind == 6 {
                address = try fields.decode(String.self)
                attributes = try fields.decode(Attributes.self)
            } else {
                address = nil
                attributes = kind == 2 ? try fields.decode(Attributes.self) : nil
            }
        }
    }

    private struct Failure: Decodable {
        let error: String?
        let message: String?
    }

    private struct Attributes: Decodable {
        let title: String?
        let suffix: String?

        enum CodingKeys: String, CodingKey {
            case title
            case suffix = "extension"
        }
    }
}
