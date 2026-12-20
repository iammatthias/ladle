import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import XCTest
@testable import ApronKit

final class EmbedTests: XCTestCase {
    func testAnUploadIsPendingUntilItsURLThenTakesItsKindFromOG() throws {
        let pending = try XCTUnwrap(Embed(["embed_id": "e1", "kind": "upload", "title": "before.png"]))
        XCTAssertEqual(pending.upload, .pending)
        XCTAssertEqual(pending.name, "before.png")

        let image = try XCTUnwrap(Embed([
            "embed_id": "e1", "kind": "upload", "title": "before.png", "url": "https://chat.example/f/Zr8",
            "og": ["title": "before.png", "image": ["url": "https://chat.example/f/Zr8/thumb", "type": "image/webp", "width": 320, "height": 180, "alt": "Dashboard"]],
        ]))
        guard case .image(let media) = image.upload else { return XCTFail("expected an image, got \(String(describing: image.upload))") }
        XCTAssertEqual(media.url.absoluteString, "https://chat.example/f/Zr8/thumb")
        XCTAssertEqual(media.aspectRatio, 320.0 / 180.0)
        XCTAssertEqual(media.alt, "Dashboard")

        let video = Embed(["kind": "upload", "url": "https://chat.example/f/v", "og": ["video": ["url": "https://chat.example/f/v", "type": "video/mp4"]]])
        XCTAssertEqual(video?.upload, .video(try XCTUnwrap(OpenGraph.Media(["url": "https://chat.example/f/v", "type": "video/mp4"]))))
        let audio = Embed(["kind": "upload", "url": "https://chat.example/f/a", "og": ["audio": ["url": "https://chat.example/f/a"]]])
        guard case .audio = audio?.upload else { return XCTFail("expected audio") }
        let file = Embed(["kind": "upload", "title": "report.pdf", "url": "https://chat.example/f/r"])
        XCTAssertEqual(file?.upload, .file(URL(string: "https://chat.example/f/r")!))
    }

    func testOtherKindsAndUnsafeURLsAreKeptOutOfTheModel() throws {
        XCTAssertNil(Embed(["title": "no kind"]))
        let iframe = try XCTUnwrap(Embed(["kind": "iframe", "url": "javascript:alert(1)", "height": 300]))
        XCTAssertNil(iframe.upload)
        XCTAssertNil(iframe.url, "only http and https links")
        XCTAssertEqual(iframe.json["height"], 300)
        let message = MessageSnapshot(messageID: LogID("1")!, logID: LogID("1")!, roomID: "r", from: UserObject(["user_id": "a"])!,
                                      body: ["text": "", "embeds": [["kind": "upload"], "junk", ["kind": "link"]]])
        XCTAssertEqual(message.embedList.map(\.kind), ["upload", "link"])
    }
}

final class MediaGateTests: XCTestCase {
    private func server(_ ext: JSONValue? = nil, capabilities: [JSONValue] = ["embed:upload"]) -> ServerInfo? {
        var params: [String: JSONValue] = ["apron": 11, "auth": ["guest"], "capabilities": .array(capabilities)]
        if let ext { params["ext"] = ext }
        return ServerInfo(params: .object(params))
    }

    func testALinkCardPlaysOGVideoThenAudioOnlyWhereThePolicyAllowsIt() throws {
        let gate = MediaGate(serverURL: URL(string: "wss://chat.example/ws")!, server: server())
        func og(_ fields: JSONValue) throws -> OpenGraph { try XCTUnwrap(OpenGraph(fields)) }
        let image: JSONValue = ["url": "https://chat.example/f/p/thumb", "width": 640, "height": 360]
        let video: JSONValue = ["url": "https://chat.example/f/p/v.mp4", "type": "video/mp4", "width": 640, "height": 360]
        let audio: JSONValue = ["url": "https://chat.example/f/p/a.m4a", "type": "audio/mp4"]

        guard case .video(let played, let poster)? = try og(["image": image, "video": video, "audio": audio]).player(gate: gate) else {
            return XCTFail("video wins over audio")
        }
        XCTAssertEqual(played.aspectRatio, 640.0 / 360.0)
        XCTAssertEqual(poster?.url.absoluteString, "https://chat.example/f/p/thumb")

        guard case .audio(let sound, let cover)? = try og(["image": image, "audio": audio]).player(gate: gate) else {
            return XCTFail("audio without video")
        }
        XCTAssertEqual(sound.url.absoluteString, "https://chat.example/f/p/a.m4a")
        XCTAssertNotNil(cover)

        XCTAssertNil(try og(["image": image]).player(gate: gate), "an image alone stays the image card")
        let elsewhere: JSONValue = ["url": "https://cdn.example/v.mp4"]
        XCTAssertNil(try og(["image": image, "video": elsewhere]).player(gate: gate), "other origins do not load")
        XCTAssertEqual(try og(["image": image, "audio": audio, "video": elsewhere]).player(gate: gate),
                       .audio(try XCTUnwrap(OpenGraph.Media(audio)), cover: try XCTUnwrap(OpenGraph.Media(image))), "an unplayable video falls back to the audio")
        guard case .video(_, let none)? = try og(["video": video, "image": ["url": "https://cdn.example/p.jpg"]]).player(gate: gate) else {
            return XCTFail("video without an allowed poster")
        }
        XCTAssertNil(none)
        let inline = "data:image/png;base64,AAAA"
        XCTAssertNil(try og(["video": ["url": .string(inline)]]).player(gate: gate), "an inline image is no player")
    }

    func testMediaLoadsFromTheServersOwnOriginAndTheOnesItNames() {
        let gate = MediaGate(serverURL: URL(string: "wss://chat.example/ws")!, server: server())
        XCTAssertEqual(gate.origin, "https://chat.example")
        XCTAssertTrue(gate.allows(URL(string: "https://chat.example/files/e1/s")!))
        XCTAssertTrue(gate.allows(URL(string: "https://CHAT.example:443/files/e1/s")!))
        XCTAssertFalse(gate.allows(URL(string: "http://chat.example/files/e1/s")!))
        XCTAssertFalse(gate.allows(URL(string: "https://tracker.example/pixel.png")!))
        XCTAssertTrue(gate.allows(URL(string: "data:image/png;base64,iVBORw0KGgo=")!))

        let local = MediaGate(serverURL: URL(string: "ws://127.0.0.1:8080/ws")!, server: server())
        XCTAssertTrue(local.allows(URL(string: "http://127.0.0.1:8080/files/e1/s")!))
        XCTAssertFalse(local.allows(URL(string: "http://127.0.0.1:9090/files/e1/s")!))

        let named = server(["media": ["origins": ["https://media.chat.example", "https://x.example/path", "http://evil.example", "http://localhost:9000"]]],
                           capabilities: ["embed:upload", "ext:media"])
        let bucket = MediaGate(serverURL: URL(string: "wss://chat.example/ws")!, server: named)
        XCTAssertEqual(bucket.serverOrigins, ["https://media.chat.example", "http://localhost:9000"])
        XCTAssertTrue(bucket.allows(URL(string: "https://media.chat.example/f/1")!))
        XCTAssertTrue(bucket.allows(URL(string: "https://media.chat.example/a.png")!, for: .avatar))
        XCTAssertFalse(MediaGate(serverURL: URL(string: "wss://chat.example/ws")!, server: server(named?.ext)).allows(URL(string: "https://media.chat.example/f/1")!),
                       "origins count only with capability ext:media")
    }

    func testMediaFromElsewhereWaitsForATapUnderTrustedAndLoadsUnderAny() {
        let serverURL = URL(string: "wss://chat.example/ws")!
        let image = URL(string: "https://shazow.net/images/icon.png")!
        let trusted = MediaGate(serverURL: serverURL, server: server())
        XCTAssertEqual(trusted.decide(image), .ask(MediaAsk(url: image, host: "shazow.net", origin: "https://shazow.net")))
        XCTAssertEqual(trusted.decide(URL(string: "http://plain.example:8080/a.png")!),
                       .ask(MediaAsk(url: URL(string: "http://plain.example:8080/a.png")!, host: "plain.example:8080", origin: nil)),
                       "Always Load only for https")
        XCTAssertEqual(trusted.decide(URL(string: "javascript:alert(1)")!), .hidden)
        XCTAssertEqual(trusted.decide(URL(string: "ftp://files.example/a.png")!), .hidden)

        let mine = MediaGate(serverURL: serverURL, server: server(), viewerOrigins: ["https://shazow.net"])
        XCTAssertEqual(mine.decide(image), .load(image), "a site the viewer trusts")
        XCTAssertEqual(mine.decide(URL(string: "https://other.example/a.png")!), .ask(MediaAsk(URL(string: "https://other.example/a.png")!)))

        let once = MediaGate(serverURL: serverURL, server: server(), loadedOnce: [image])
        XCTAssertEqual(once.decide(image), .load(image), "Load loads that one URL")
        XCTAssertEqual(once.decide(URL(string: "https://shazow.net/images/other.png")!),
                       .ask(MediaAsk(URL(string: "https://shazow.net/images/other.png")!)), "and nothing else on its site")

        let any = MediaGate(serverURL: serverURL, server: server(), policy: .any)
        XCTAssertEqual(any.decide(image), .load(image))
        XCTAssertEqual(any.decide(URL(string: "http://plain.example/a.png")!), .load(URL(string: "http://plain.example/a.png")!))
        XCTAssertEqual(any.decide(URL(string: "data:text/html;base64,PGI+")!), .hidden)
    }

    func testBlockedSitesNeitherLoadNorAskWhateverTrustsThemOrWasTappedByHost() {
        let serverURL = URL(string: "wss://chat.example/ws")!
        let blocked = ["https://tracker.example", "https://media.example"]
        let gate = MediaGate(serverURL: serverURL, server: server(), policy: .any, viewerOrigins: ["https://media.example"],
                             loadedOnce: [URL(string: "https://tracker.example/t.gif")!], blocked: blocked)
        for text in ["https://tracker.example/t.gif", "http://tracker.example/t.gif", "https://media.example/b.png", "https://tracker.example./t.gif",
                     "https://tracker.example:8443/t.gif", "http://tracker.example:443/t.gif", "https://TRACKER.example/t.gif"] {
            let url = URL(string: text)!
            XCTAssertEqual(gate.decide(url), .hidden, text)
            XCTAssertEqual(gate.decide(url, for: .avatar), .hidden, text)
        }
        XCTAssertEqual(MediaGate(serverURL: serverURL, server: server(), blocked: blocked).decide(URL(string: "https://tracker.example/t.gif")!), .hidden,
                       "under This Server and Trusted Sites it does not ask either")
        XCTAssertEqual(gate.decide(URL(string: "https://elsewhere.example/a.png")!), .load(URL(string: "https://elsewhere.example/a.png")!))
        for text in ["https://a.tracker.example/t.gif", "https://x.y.tracker.example./t.gif"] {
            let url = URL(string: text)!
            XCTAssertEqual(gate.decide(url), .hidden, "a block is of that host and every one under it: \(text)")
            XCTAssertEqual(gate.decide(url, for: .avatar), .hidden, text)
        }
        XCTAssertEqual(gate.decide(URL(string: "https://eviltracker.example/t.gif")!), .load(URL(string: "https://eviltracker.example/t.gif")!),
                       "not one that merely ends alike")
        XCTAssertEqual(gate.decide(URL(string: "https://example/t.gif")!), .load(URL(string: "https://example/t.gif")!), "nor one it is under")
        XCTAssertEqual(gate.decide(URL(string: "https://chat.example/a.png")!), .load(URL(string: "https://chat.example/a.png")!))
        let pixel = URL(string: "data:image/png;base64,iVBORw0KGgo=")!
        XCTAssertEqual(gate.decide(pixel), .load(pixel))
        XCTAssertEqual(MediaGate(serverURL: serverURL, server: server(), blocked: ["https://chat.example"]).decide(URL(string: "https://chat.example/a.png")!),
                       .hidden, "over the server's own origin too")
        XCTAssertNotEqual(gate, MediaGate(serverURL: serverURL, server: server(), policy: .any, viewerOrigins: ["https://media.example"],
                                          loadedOnce: [URL(string: "https://tracker.example/t.gif")!]))
    }

    func testAvatarsAndCustomEmojiFromElsewhereShowOnlyFromTrustedSitesOrUnderAny() {
        let serverURL = URL(string: "wss://chat.example/ws")!
        let gravatar = URL(string: "https://gravatar.example/a.png")!
        let inline = URL(string: "data:image/png;base64,iVBORw0KGgo=")!
        let trusted = MediaGate(serverURL: serverURL, server: server())
        XCTAssertEqual(trusted.decide(gravatar, for: .avatar), .hidden, "never asks, and does not show")
        XCTAssertEqual(trusted.decide(URL(string: "https://chat.example/files/a")!, for: .avatar), .load(URL(string: "https://chat.example/files/a")!))
        XCTAssertEqual(trusted.decide(inline, for: .avatar), .load(inline))
        XCTAssertEqual(MediaGate(serverURL: serverURL, server: server(), loadedOnce: [gravatar]).decide(gravatar, for: .avatar), .hidden,
                       "Load is for the timeline")
        XCTAssertEqual(MediaGate(serverURL: serverURL, server: server(), viewerOrigins: ["https://gravatar.example"]).decide(gravatar, for: .avatar),
                       .load(gravatar))

        let any = MediaGate(serverURL: serverURL, server: server(), policy: .any, viewerOrigins: ["https://gravatar.example"])
        XCTAssertEqual(any.decide(gravatar, for: .avatar), .load(gravatar))
        XCTAssertEqual(any.decide(URL(string: "http://elsewhere.example/a.png")!, for: .avatar), .hidden, "only https from elsewhere")
    }

    func testALinkCardAsksForItsVideoEvenWhenItsImageShows() throws {
        let gate = MediaGate(serverURL: URL(string: "wss://chat.example/ws")!, server: server())
        func og(_ fields: JSONValue) throws -> OpenGraph { try XCTUnwrap(OpenGraph(fields)) }
        let image: JSONValue = ["url": "https://chat.example/f/p/thumb"]
        let video = URL(string: "https://youtube.example/v.mp4")!
        let asked = try og(["image": image, "video": ["url": .string(video.absoluteString)]]).ask(gate: gate)
        XCTAssertEqual(asked?.what, "Video")
        XCTAssertEqual(asked?.kind, .video)
        XCTAssertEqual(asked?.ask.url, video)
        XCTAssertEqual(try og(["image": ["url": "https://cdn.example/p.jpg", "alt": "A dog"]]).ask(gate: gate)?.what, "A dog")
        XCTAssertNil(try og(["image": image]).ask(gate: gate), "nothing waits when the image shows")
        XCTAssertNil(try og(["image": image, "video": ["url": "https://chat.example/v.mp4"]]).ask(gate: gate), "a player shows instead")
    }

    @MainActor
    func testTheViewersSitesAreReadAsHttpsOriginsKeptAndRestored() throws {
        XCTAssertEqual(MediaSettings.parseOrigins("cdn.example\nhttps://img.example/a/b.png, http://plain.example  cdn.example:443 ftp://x.example nonsense:/ \n"),
                       ["https://cdn.example", "https://img.example"])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = MediaSettings(directory: directory)
        XCTAssertEqual(settings.policy, .trusted)
        XCTAssertTrue(settings.add("https://cdn.example/a.png img.example"))
        XCTAssertFalse(settings.add("CDN.example"), "each site once")
        settings.trust("https://shazow.net")
        settings.trust("http://plain.example")
        XCTAssertEqual(settings.origins, ["https://cdn.example", "https://img.example", "https://shazow.net"])
        settings.remove("https://img.example")
        settings.update(policy: .any)
        settings.loadOnce(URL(string: "https://x.example/a.png")!)

        let again = MediaSettings(directory: directory)
        XCTAssertEqual(again.policy, .any)
        XCTAssertEqual(again.origins, ["https://cdn.example", "https://shazow.net"], "the sites stay listed under Any Site")
        XCTAssertEqual(again.loadedOnce, [], "Load lasts one launch")

        XCTAssertEqual(again.blocked, [])

        for (saved, policy) in [("all", MediaPolicy.any), ("server", .trusted), ("everything", .trusted)] {
            try Data(#"{"policy": "\#(saved)", "origins": ["https://kept.example", "http://x.example", 7]}"#.utf8)
                .write(to: directory.appending(path: "media-settings.json"))
            let old = MediaSettings(directory: directory)
            XCTAssertEqual(old.policy, policy)
            XCTAssertEqual(old.origins, ["https://kept.example"])
        }
    }

    @MainActor
    func testBlockingKeepsTheSiteOverTheTrustedOnesAndIsSaved() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = MediaSettings(directory: directory)
        settings.update(policy: .trusted, origins: ["https://cdn.example"])
        settings.block("https://cdn.example/a.png")
        settings.block("cdn.example")
        settings.block("ads.example")
        XCTAssertEqual(settings.blocked, ["https://cdn.example", "https://ads.example"])
        XCTAssertEqual(settings.origins, ["https://cdn.example"], "Trusted Sites still lists it: the gates leave it out")
        let serverURL = URL(string: "wss://chat.example/ws")!
        XCTAssertEqual(settings.gate(serverURL: serverURL, server: nil).decide(URL(string: "https://cdn.example/a.png")!), .hidden)
        settings.update(policy: .any)
        XCTAssertEqual(settings.blocked, ["https://cdn.example", "https://ads.example"])
        XCTAssertFalse(settings.addBlocked("ADS.example."), "each site once")
        XCTAssertEqual(MediaSettings(directory: directory).blocked, ["https://cdn.example", "https://ads.example"])
        settings.unblock("https://cdn.example")
        XCTAssertEqual(MediaSettings(directory: directory).blocked, ["https://ads.example"])
        XCTAssertEqual(MediaSettings(directory: directory).policy, .any)

        try Data(#"{"policy": "trusted", "origins": [], "blocked": ["https://kept.example", "ftp://x.example", 7]}"#.utf8)
            .write(to: directory.appending(path: "media-settings.json"))
        XCTAssertEqual(MediaSettings(directory: directory).blocked, ["https://kept.example"])
    }

    func testSitesToBlockAreReadByHostWhateverTheSchemePortOrTrailingDotWithoutWildcards() {
        XCTAssertEqual(MediaSettings.parseBlockedOrigins("http://plain.example:8080/a.png TRACKER.example. localhost https://cdn.example:443 *.wild.example ftp://x.example http:/slash.example plain.example com tracker: nonsense:/ .. q.example/p.gif?ref=https://site.example"),
                       ["https://plain.example", "https://tracker.example", "https://localhost", "https://cdn.example", "https://slash.example",
                        "https://q.example"])
    }

    @MainActor
    func testAnExportsGateKeepsToItsOwnSitesButNotToBlockedOnes() throws {
        let settings = MediaSettings()
        settings.update(policy: .any, origins: ["https://cdn.example"])
        settings.block("https://tracker.example")
        let archive = ServerSession.archiveURL
        let held = settings.gate(serverURL: archive, server: nil, heldToServer: true)
        XCTAssertEqual(held.decide(URL(string: "https://cdn.example/a.png")!), .ask(heldAsk("https://cdn.example/a.png")),
                       "neither Any Site nor the trusted sites")
        XCTAssertEqual(held.decide(URL(string: "https://tracker.example/t.gif")!), .hidden)
        XCTAssertEqual(held.decide(URL(string: "https://a.tracker.example/t.gif")!), .hidden, "and the hosts under it")
        settings.loadOnce(URL(string: "https://cdn.example/a.png")!)
        XCTAssertEqual(settings.gate(serverURL: archive, server: nil, heldToServer: true).decide(URL(string: "https://cdn.example/a.png")!),
                       .load(URL(string: "https://cdn.example/a.png")!))
        XCTAssertEqual(settings.policy, .any, "blocking there keeps the policy chosen")
        let reader = ServerSession.reading(try Archive(text: #"{"apron_archive":1}"#), withImages: false, mediaSettings: settings)
        XCTAssertEqual(reader.mediaGate.decide(URL(string: "https://elsewhere.example/a.png")!), .ask(heldAsk("https://elsewhere.example/a.png")))
        XCTAssertEqual(reader.mediaGate.decide(URL(string: "https://tracker.example/t.gif")!), .hidden)
    }

    private func heldAsk(_ url: String) -> MediaAsk {
        var ask = MediaAsk(URL(string: url)!)
        ask.held = true
        return ask
    }

    /// After apron-web's `media-settings.svelte.test.ts` (#209): Always Load on an export's page
    /// lets it load from the trusted sites too, never any site, and saves the policy chosen.
    @MainActor
    func testAlwaysLoadInAnExportLoadsItFromTheTrustedSitesTooUntilTheNextExportOpens() throws {
        let settings = MediaSettings()
        settings.update(policy: .any, origins: ["https://cdn.example"])
        let reader = ServerSession.reading(try Archive(text: #"{"apron_archive":1}"#), withImages: false, mediaSettings: settings)
        guard case .ask(let ask) = reader.mediaGate.decide(URL(string: "https://photos.example/a.png")!) else { return XCTFail("asked") }
        XCTAssertTrue(ask.held)
        settings.trust(ask.origin!, held: ask.held)
        XCTAssertEqual(reader.mediaGate.decide(URL(string: "https://photos.example/a.png")!), .load(URL(string: "https://photos.example/a.png")!))
        XCTAssertEqual(reader.mediaGate.decide(URL(string: "https://cdn.example/b.png")!), .load(URL(string: "https://cdn.example/b.png")!),
                       "every trusted site")
        XCTAssertEqual(reader.mediaGate.decide(URL(string: "https://elsewhere.example/c.png")!), .ask(MediaAsk(URL(string: "https://elsewhere.example/c.png")!)),
                       "not Any Site")
        XCTAssertEqual(settings.policy, .any, "the policy saved stays the one chosen")
        let next = ServerSession.reading(try Archive(text: #"{"apron_archive":1}"#), withImages: false, mediaSettings: settings)
        XCTAssertEqual(next.mediaGate.decide(URL(string: "https://cdn.example/b.png")!), .ask(heldAsk("https://cdn.example/b.png")),
                       "another export opens held")
    }

    func testTheMostSpecificPatternGivesAFilesLimits() throws {
        let info = server(["media": [
            "upload": ["image/*": ["max_bytes": 5_242_880, "max_side": 2048], "IMAGE/GIF": ["max_bytes": 1000], "audio/*": [:],
                       "bad": ["max_bytes": 1], "video/mp4": "nope", "text/plain": ["max_bytes": -3]],
            "emoji": ["*/*": ["max_bytes": 9], "image/png": ["max_bytes": 262_144]],
        ]], capabilities: ["ext:media"])
        let limits = try XCTUnwrap(MediaLimits(server: info))
        XCTAssertNil(limits.avatar)
        XCTAssertEqual(MediaLimits.verdict(for: "image/png", in: limits.emoji), .allowed(.init(maxBytes: 262_144)))
        XCTAssertEqual(MediaLimits.verdict(for: "image/gif", in: limits.emoji), .allowed(.init(maxBytes: 9)), "*/* when nothing nearer matches")
        XCTAssertEqual(MediaLimits.verdict(for: "image/gif", in: limits.upload), .allowed(.init(maxBytes: 1000)))
        XCTAssertEqual(MediaLimits.verdict(for: "image/jpeg", in: limits.upload), .allowed(.init(maxBytes: 5_242_880, maxSide: 2048)))
        XCTAssertEqual(MediaLimits.verdict(for: "audio/mp4; codecs=mp4a", in: limits.upload), .allowed(.init()))
        XCTAssertEqual(MediaLimits.verdict(for: "text/plain", in: limits.upload), .allowed(.init()), "a non-positive limit is ignored")
        XCTAssertEqual(MediaLimits.verdict(for: "video/mp4", in: limits.upload), .refused)
        XCTAssertEqual(MediaLimits.verdict(for: "video/mp4", in: limits.avatar), .unknown)
        XCTAssertNil(MediaLimits(server: server()), "nothing is known without ext:media")
    }
}

final class AttachmentPreparerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "ladle-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A noisy image, so JPEG cannot shrink it to nothing, with GPS and an orientation.
    private func photo(width: Int, height: Int, type: UTType, orientation: Int = 1) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 4000 {
            context.setFillColor(CGColor(red: .random(in: 0 ... 1, using: &generator), green: .random(in: 0 ... 1, using: &generator), blue: 0.5, alpha: 1))
            context.fill(CGRect(x: .random(in: 0 ..< width), y: .random(in: 0 ..< height), width: 40, height: 40))
        }
        let image = try XCTUnwrap(context.makeImage())
        let url = directory.appending(path: "IMG_0001." + (type.preferredFilenameExtension ?? "img"))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.37, kCGImagePropertyGPSLatitudeRef: "N"],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testAPhotoBecomesAJPEGWithinTheSideLimitWithoutItsLocation() throws {
        let source = try photo(width: 3000, height: 2000, type: .heic, orientation: 6)
        let attachment = try AttachmentPreparer.prepare(source, title: "IMG_0001.HEIC", limits: nil, into: directory)
        XCTAssertEqual(attachment.title, "IMG_0001.jpg")
        XCTAssertEqual(attachment.contentType, "image/jpeg")
        XCTAssertEqual([attachment.pixelWidth, attachment.pixelHeight], [1366, 2048], "rotated upright, long side 2048")
        let written = try properties(attachment.fileURL)
        XCTAssertNil(written[kCGImagePropertyGPSDictionary], "location dropped")
        XCTAssertEqual(written[kCGImagePropertyPixelHeight] as? Int, 2048)
        XCTAssertEqual(attachment.byteCount, try Data(contentsOf: attachment.fileURL).count)
    }

    func testThePhotoShrinksToTheServersStatedLimits() throws {
        let source = try photo(width: 1600, height: 1200, type: .jpeg)
        let limits: MediaLimits.Category = ["image/*": .init(maxBytes: 60_000, maxSide: 800)]
        let attachment = try AttachmentPreparer.prepare(source, title: "a.jpeg", limits: limits, into: directory)
        XCTAssertLessThanOrEqual(attachment.byteCount, 60_000)
        XCTAssertLessThanOrEqual(max(attachment.pixelWidth ?? 0, attachment.pixelHeight ?? 0), 800)
    }

    func testAnAvatarIsTheMiddleSquareAt512Pixels() throws {
        let source = try photo(width: 1200, height: 800, type: .heic)
        let avatar = try AttachmentPreparer.prepareAvatar(source, limits: nil, into: directory)
        XCTAssertEqual(avatar.contentType, "image/jpeg")
        XCTAssertEqual([avatar.pixelWidth, avatar.pixelHeight], [512, 512])
        XCTAssertLessThanOrEqual(avatar.byteCount, 262_144)
        let written = try properties(avatar.fileURL)
        XCTAssertEqual(written[kCGImagePropertyPixelWidth] as? Int, 512)
        XCTAssertNil(written[kCGImagePropertyGPSDictionary])
        let small = try AttachmentPreparer.prepareAvatar(source, limits: ["image/*": .init(maxSide: 128)], into: directory)
        XCTAssertEqual(small.pixelWidth, 128)
    }

    func testAPNGWithinTheLimitsGoesAsItIs() throws {
        let source = try photo(width: 300, height: 200, type: .png)
        let attachment = try AttachmentPreparer.prepare(source, title: "Screenshot.png", limits: nil, into: directory)
        XCTAssertEqual(attachment.contentType, "image/png")
        XCTAssertEqual(attachment.title, "Screenshot.png")
        XCTAssertEqual(try Data(contentsOf: attachment.fileURL), try Data(contentsOf: source))
        XCTAssertEqual([attachment.pixelWidth, attachment.pixelHeight], [300, 200])
    }

    func testAPhotoBecomesAPNGWithinTheLimitsWhereTheServerTakesOnlyPNG() throws {
        let source = try photo(width: 1600, height: 1200, type: .jpeg)
        let attachment = try AttachmentPreparer.prepare(source, title: "a.jpeg", limits: ["image/png": .init(maxBytes: 400_000)], into: directory)
        XCTAssertEqual(attachment.contentType, "image/png")
        XCTAssertEqual(attachment.title, "a.png")
        XCTAssertLessThanOrEqual(attachment.byteCount, 400_000)
        XCTAssertEqual(try properties(attachment.fileURL)[kCGImagePropertyPixelWidth] as? Int, attachment.pixelWidth)
    }

    func testAnAvatarFitsCloudflaresAvatarLimit() throws {
        let source = try photo(width: 3000, height: 2000, type: .heic)
        let avatars: MediaLimits.Category = ["image/png": .init(maxBytes: 262_144), "image/jpeg": .init(maxBytes: 262_144)]
        let avatar = try AttachmentPreparer.prepareAvatar(source, limits: avatars, into: directory)
        XCTAssertEqual(avatar.contentType, "image/jpeg")
        XCTAssertLessThanOrEqual(avatar.byteCount, 262_144)
        let png = try AttachmentPreparer.prepareAvatar(source, limits: ["image/png": .init(maxBytes: 262_144)], into: directory)
        XCTAssertEqual([png.contentType, png.title], ["image/png", "avatar.png"])
        XCTAssertLessThanOrEqual(png.byteCount, 262_144)
    }

    func testASoundOrVideoStillTooLargeAfterReencodingIsRefused() throws {
        let source = directory.appending(path: "talk.m4a")
        try Data(repeating: 1, count: 4096).write(to: source)
        XCTAssertThrowsError(try AttachmentPreparer.prepare(source, title: "talk.m4a", limits: ["audio/mp4": .init(maxBytes: 1024)], into: directory)) {
            XCTAssertEqual($0 as? AttachmentError, .refused("This server takes audio up to 1 KB."))
        }
    }

    func testOtherFilesGoAsTheyAreUnlessTheServersMediaRuleThemOut() throws {
        let source = directory.appending(path: "clip.mov")
        try Data(repeating: 7, count: 4096).write(to: source)
        let attachment = try AttachmentPreparer.prepare(source, title: "clip.mov", limits: nil, into: directory)
        XCTAssertEqual(attachment.contentType, "video/quicktime")
        XCTAssertEqual(attachment.byteCount, 4096)

        XCTAssertThrowsError(try AttachmentPreparer.prepare(source, title: "clip.mov", limits: ["video/*": .init(maxBytes: 1024)], into: directory)) {
            XCTAssertEqual($0 as? AttachmentError, .refused("This server takes videos up to 1 KB."))
        }
        XCTAssertThrowsError(try AttachmentPreparer.prepare(source, title: "clip.mov", limits: ["image/*": .init()], into: directory)) {
            XCTAssertEqual($0 as? AttachmentError, .refused("This server takes images only, not videos."))
        }
        let notes = directory.appending(path: "notes")
        try Data("hi".utf8).write(to: notes)
        XCTAssertEqual(try AttachmentPreparer.prepare(notes, title: "notes", limits: nil, into: directory).contentType, "application/octet-stream")
    }
}

/// What Ladle does with each kind of file under a server's stated media, Cloudflare's demo first.
final class UploadPlanTests: XCTestCase {
    /// `ext.media.upload` of server.apron.chat (apron-server-cloudflare SPEC §4).
    static let cloudflare: MediaLimits.Category = Dictionary(uniqueKeysWithValues: [
        "image/png", "image/jpeg", "image/gif", "image/webp", "audio/webm", "audio/ogg", "audio/mp4",
    ].map { ($0, MediaLimits.Limits(maxBytes: 5_242_880)) })
    let mb = 1_048_576

    func testOnCloudflarePhotosShrinkSoundsBecomeM4AAndVideosAndDocumentsAreRefused() {
        let cf = Self.cloudflare
        XCTAssertEqual(UploadPlan.decide(type: "image/heic", byteCount: 3 * mb, limits: cf),
                       .image(.init(type: "image/jpeg", maxBytes: 5_242_880, maxSide: 2048)))
        XCTAssertEqual(UploadPlan.decide(type: "image/gif", byteCount: mb, limits: cf), .asIs)
        XCTAssertEqual(UploadPlan.decide(type: "image/gif", byteCount: 6 * mb, limits: cf), .refused("This server takes images up to 5 MB."))
        XCTAssertEqual(UploadPlan.decide(type: "audio/mp4", byteCount: mb, limits: cf), .asIs)
        XCTAssertEqual(UploadPlan.decide(type: "audio/mp4", byteCount: 6 * mb, limits: cf), .audio(maxBytes: 5_242_880))
        XCTAssertEqual(UploadPlan.decide(type: "audio/mpeg", byteCount: mb, limits: cf), .audio(maxBytes: 5_242_880), "MP3 is not on the list")
        XCTAssertEqual(UploadPlan.decide(type: "video/quicktime", byteCount: mb, limits: cf),
                       .refused("This server takes images and audio only, not videos."))
        XCTAssertEqual(UploadPlan.decide(type: "application/pdf", byteCount: 1000, limits: cf),
                       .refused("This server takes images and audio only, not files of this type."))
    }

    func testAVideoIsCompressedToATypeTheServerTakes() {
        let limits: MediaLimits.Category = ["video/mp4": .init(maxBytes: 10 * mb)]
        XCTAssertEqual(UploadPlan.decide(type: "video/mp4", byteCount: 9 * mb, limits: limits), .asIs)
        XCTAssertEqual(UploadPlan.decide(type: "video/mp4", byteCount: 11 * mb, limits: limits), .video(type: "video/mp4", maxBytes: 10 * mb))
        XCTAssertEqual(UploadPlan.decide(type: "video/quicktime", byteCount: mb, limits: limits), .video(type: "video/mp4", maxBytes: 10 * mb))
        XCTAssertEqual(UploadPlan.decide(type: "video/mp4", byteCount: 11 * mb, limits: ["video/quicktime": .init()]),
                       .video(type: "video/quicktime", maxBytes: nil))
    }

    func testWithoutStatedMediaOnlyPhotosChange() {
        XCTAssertEqual(UploadPlan.decide(type: "image/jpeg", byteCount: 9 * mb, limits: nil),
                       .image(.init(type: "image/jpeg", maxBytes: 5 * mb, maxSide: 2048)))
        for type in ["image/gif", "video/quicktime", "audio/x-wav", "application/pdf"] {
            XCTAssertEqual(UploadPlan.decide(type: type, byteCount: 900 * mb, limits: nil), .asIs, type)
        }
    }

    func testPhotosBecomePNGWhereTheServerTakesNoJPEGAndAreRefusedWhereItTakesNeither() {
        XCTAssertEqual(UploadPlan.decide(type: "image/jpeg", byteCount: mb, limits: ["image/png": .init(maxBytes: mb, maxSide: 1024)]),
                       .image(.init(type: "image/png", maxBytes: mb, maxSide: 1024)))
        XCTAssertEqual(UploadPlan.decide(type: "image/jpeg", byteCount: mb, limits: ["image/webp": .init()]),
                       .refused("This server doesn't take image/jpeg files."))
        XCTAssertEqual(UploadPlan.decide(type: "audio/mpeg", byteCount: mb, limits: ["audio/ogg": .init()]),
                       .refused("This server doesn't take audio/mpeg files."), "iOS writes no Ogg")
    }

    func testAudioTakesTheBestBitRateThatFits() {
        XCTAssertEqual(AudioEncoding.fitting(maxBytes: nil, seconds: 7200)?.bitRate, 64_000)
        XCTAssertEqual(AudioEncoding.fitting(maxBytes: 5_242_880, seconds: 300)?.bitRate, 64_000)
        XCTAssertEqual(AudioEncoding.fitting(maxBytes: 5_242_880, seconds: 600)?.bitRate, 48_000)
        XCTAssertEqual(AudioEncoding.fitting(maxBytes: 5_242_880, seconds: 1800)?.bitRate, 16_000)
        XCTAssertNil(AudioEncoding.fitting(maxBytes: 5_242_880, seconds: 3600), "too long even at 16 kbit/s")
    }

    func testTheAttachMenuOffersWhatTheServerTakes() {
        let cf = UploadOffer(Self.cloudflare)
        XCTAssertEqual([cf.images, cf.videos, cf.audio, cf.otherFiles], [true, false, true, false])
        XCTAssertEqual(cf.summary, "This server takes images and audio only.")
        XCTAssertEqual(cf.contentTypes.first, .image)
        XCTAssertTrue(cf.contentTypes.contains(.audio), "any sound, since it can become audio/mp4")
        XCTAssertFalse(cf.contentTypes.contains { $0.conforms(to: .movie) })

        let open = UploadOffer(nil)
        XCTAssertEqual([open.images, open.videos, open.audio, open.otherFiles], [true, true, true, true])
        XCTAssertNil(open.summary)
        XCTAssertEqual(open.contentTypes, [.item])
        XCTAssertEqual(UploadOffer(["*/*": .init(maxBytes: 1)]).contentTypes, [.item])
        XCTAssertEqual(UploadOffer([:]).summary, "This server takes no files.")
    }
}

/// The write side of `send` and `setAvatar` (§4.8.3), against a fake connection and a fake PUT.
@MainActor
final class UploadSessionTests: XCTestCase {
    struct Write: Equatable {
        var url: String
        var title: String
        var contentType: String
    }

    /// Records each PUT; a title starting with `big` is refused with 413, and every write waits
    /// at half way until `release()`.
    final class FakeWrites: Sendable {
        let writes = Mutex<[Write]>([])
        let released = Mutex(false)

        func write(_ url: URL, _ attachment: Attachment, _ progress: @escaping @Sendable (Double) -> Void) async throws {
            writes.withLock { $0.append(Write(url: url.absoluteString, title: attachment.title, contentType: attachment.contentType)) }
            if attachment.title.hasPrefix("big") { throw EmbedWriteError.tooLarge }
            progress(0.5)
            while !released.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
            progress(1)
        }

        func release() { released.withLock { $0 = true } }
        var recorded: [Write] { writes.withLock { $0 } }
    }

    let writes = FakeWrites()
    var session: ServerSession!
    var socket: FakeTransport!

    override func setUp() async throws {
        let counter = Mutex(0)
        let socket = FakeTransport()
        self.socket = socket
        let writes = writes
        let environment = ServerSession.Environment(
            makeTransport: { _ in socket },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            jitter: { 1 },
            makeRequestID: { counter.withLock { $0 += 1; return "c\($0)" } },
            writeEmbed: { try await writes.write($0, $1, $2) }
        )
        session = ServerSession(record: ServerRecord(url: URL(string: "wss://chat.example/ws")!), tokens: InMemoryTokenStore(), environment: environment)
        session.start()
        await socket.deliver(["method": "server", "params": [
            "apron": 11, "auth": ["guest"], "capabilities": ["rooms", "command", "embed:upload"],
        ]])
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.guest(name: nil)) }
        await eventually("auth and room_list sent") { await socket.sentLog.count == 2 }
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": [["room_id": "general"]]]])
        _ = try await signIn.value
    }

    override func tearDown() async throws {
        await session.stop()
    }

    private func attachment(_ title: String, _ type: String = "image/jpeg") -> Attachment {
        Attachment(fileURL: URL(filePath: "/tmp/\(title)"), title: title, contentType: type, byteCount: 10)
    }

    private func sent(_ index: Int) async -> String {
        await eventually("frame \(index)") { await socket.sentLog.count > index }
        return await socket.sentLog[index]
    }

    func testAttachmentsGoAsUploadEmbedsAndAreWrittenToTheirURLsInOrder() async throws {
        try session.post("Before the fix:", in: "general", attachments: [attachment("before.jpg"), attachment("notes.pdf", "application/pdf")])
        let frame = await sent(2)
        XCTAssertEqual(frame, #"{"id":"q-c3","method":"message","params":{"body":{"embeds":[{"kind":"upload","title":"before.jpg"},{"kind":"upload","title":"notes.pdf"}],"format":"markdown","text":"Before the fix:"},"room_id":"general"}}"#)
        await socket.deliver(["id": "q-c3", "result": ["message_id": "500", "embeds": [
            ["embed_id": "e1", "kind": "upload", "write_url": "https://chat.example/write/t1"],
            ["embed_id": "e2", "kind": "upload", "write_url": "https://chat.example/write/t2"],
        ]]])
        await eventually("both writes half way") { session.uploadProgress == ["e1": 0.5, "e2": 0.5] }
        XCTAssertEqual(session.outbox.map(\.state), [.sent(LogID("500")!)], "the message is sent; the writes follow on their own")
        XCTAssertEqual(Set(writes.recorded.map(\.url)), ["https://chat.example/write/t1", "https://chat.example/write/t2"])
        XCTAssertEqual(writes.recorded.first { $0.url.hasSuffix("t1") }, Write(url: "https://chat.example/write/t1", title: "before.jpg", contentType: "image/jpeg"))
        XCTAssertEqual(writes.recorded.first { $0.url.hasSuffix("t2") }?.title, "notes.pdf")
        writes.release()
        await eventually("finished") { session.uploadProgress.isEmpty }
        XCTAssertEqual(session.outbox.map(\.state), [.sent(LogID("500")!)], "the sent message keeps its row until the room leaves the screen")
        session.show("general", false)
        XCTAssertTrue(session.outbox.isEmpty)
    }

    func testARefusedWriteComesBackAsNotSentAndRetriesAsItsOwnMessage() async throws {
        writes.release()
        try session.post("", in: "general", attachments: [attachment("big.mov", "video/quicktime")])
        _ = await sent(2)
        await socket.deliver(["id": "q-c3", "result": ["message_id": "500", "embeds": [
            ["embed_id": "e1", "kind": "upload", "write_url": "https://chat.example/write/t1"],
        ]]])
        await eventually("not sent") { session.outbox.count == 2 }
        XCTAssertEqual(session.outbox[0].state, .sent(LogID("500")!), "the message itself went")
        let item = session.outbox[1]
        XCTAssertEqual(item.state, .failed("The file is larger than this server accepts."))
        XCTAssertEqual(item.message?.attachments.map(\.title), ["big.mov"])
        XCTAssertEqual(item.message?.text, "")
        XCTAssertTrue(session.uploadProgress.isEmpty)

        try session.retry(item.id)
        let again = await sent(3)
        XCTAssertEqual(again, #"{"id":"q-c5","method":"message","params":{"body":{"embeds":[{"kind":"upload","title":"big.mov"}],"format":"markdown","text":""},"room_id":"general"}}"#)
    }

    func testAResultWithoutWriteURLsLeavesTheAttachmentNotSent() async throws {
        try session.post("hi", in: "general", attachments: [attachment("a.jpg")])
        _ = await sent(2)
        await socket.deliver(["id": "q-c3", "result": ["message_id": "500"]])
        await eventually("not sent") { session.outbox.last?.state == .failed("The server didn't accept the attachment.") }
        XCTAssertTrue(writes.recorded.isEmpty)
    }

    func testAvatarIsACommandWithOneUploadThenItsWrite() async throws {
        writes.release()
        XCTAssertTrue(session.canSetAvatar)
        let setting = Task { try await session.setAvatar(attachment("me.jpg")) }
        let frame = await sent(2)
        XCTAssertEqual(frame, #"{"id":"c3","method":"command","params":{"body":{"embeds":[{"kind":"upload","title":"me.jpg"}],"text":"/avatar"}}}"#)
        await socket.deliver(["id": "c3", "result": ["embeds": [["embed_id": "e9", "kind": "upload", "write_url": "https://chat.example/write/a"]]]])
        try await setting.value
        XCTAssertEqual(writes.recorded, [Write(url: "https://chat.example/write/a", title: "me.jpg", contentType: "image/jpeg")])
        XCTAssertTrue(session.uploadProgress.isEmpty)
    }

    func testAvatarURLsFollowTheMediaGate() async throws {
        await socket.deliver(["method": "user", "params": ["you": ["user_id": "ada", "avatar": "https://chat.example/files/e9/s"]]])
        await eventually("avatar") { session.avatarURL(of: "ada") != nil }
        await socket.deliver(["method": "user", "params": ["new": ["user_id": "bob", "avatar": "http://elsewhere.example/b.png"]]])
        await socket.deliver(["method": "user", "params": ["new": ["user_id": "cy", "avatar": "https://gravatar.example/c.png"]]])
        await eventually("cy kept") { session.users.user("cy") != nil }
        XCTAssertNil(session.avatarURL(of: "bob"))
        XCTAssertNil(session.avatarURL(of: "cy"), "not from a site nobody trusts")
        session.mediaSettings.trust("gravatar.example")
        XCTAssertEqual(session.avatarURL(of: "cy")?.absoluteString, "https://gravatar.example/c.png")
        session.mediaSettings.block("https://gravatar.example")
        XCTAssertNil(session.avatarURL(of: "cy"), "a block wins over the trust")
        session.mediaSettings.update(policy: .any, origins: [])
        XCTAssertNil(session.avatarURL(of: "cy"), "and over Any Site")
        session.mediaSettings.unblock("https://gravatar.example")
        XCTAssertEqual(session.avatarURL(of: "cy")?.absoluteString, "https://gravatar.example/c.png")
        XCTAssertNil(session.avatarURL(of: "bob"), "http from elsewhere never")
    }
}
