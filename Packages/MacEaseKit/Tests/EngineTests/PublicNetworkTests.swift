import Darwin
import Foundation
import ImageIO
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct PublicNetworkTests {
    @Test(arguments: [
        ("8.8.8.8", true), ("2606:4700:4700::1111", true), ("::ffff:8.8.8.8", true), ("64:ff9b::808:808", true),
        ("192.0.0.9", true), ("2001:20::1", true), ("127.0.0.1", false), ("10.1.2.3", false),
        ("100.64.0.1", false), ("169.254.169.254", false), ("172.31.255.255", false), ("192.168.1.1", false),
        ("224.0.0.251", false), ("0.0.0.0", false), ("::1", false), ("::", false), ("::7f00:1", false),
        ("::ffff:127.0.0.1", false), ("64:ff9b::a00:1", false), ("fe80::1%en0", false), ("fd00::1", false),
        ("fec0::1", false), ("ff02::1", false), ("2002:7f00:1::", false), ("2001:db8::1", false),
        ("example.com", false), ("", false),
    ])
    func classifiesAddresses(address: String, isPublic: Bool) {
        #expect(PublicNetwork.isPublic(address) == isPublic)
    }

    /// IANA special-purpose registries, read 2026-12-07.
    private static let registryExamples: [(address: String, isPublic: Bool)] = [
        ("0.1.2.3", false), ("10.20.30.40", false), ("100.64.0.1", false), ("100.127.255.254", false),
        ("127.0.0.1", false), ("169.254.1.1", false), ("172.16.0.1", false), ("172.31.255.254", false),
        ("192.0.0.1", false), ("192.0.0.8", false), ("192.0.0.170", false), ("192.0.0.171", false),
        ("192.0.2.1", false), ("192.168.0.1", false), ("198.18.0.1", false), ("198.19.255.254", false),
        ("198.51.100.1", false), ("203.0.113.1", false), ("224.0.0.1", false), ("240.0.0.1", false),
        ("255.255.255.255", false), ("192.0.0.9", true), ("192.0.0.10", true), ("192.31.196.1", true),
        ("192.52.193.1", true), ("192.175.48.1", true), ("100.63.255.255", true), ("100.128.0.0", true),
        ("172.32.0.1", true), ("198.20.0.1", true), ("8.8.8.8", true),
        ("::", false), ("::1", false), ("::ffff:10.0.0.1", false), ("64:ff9b:1::1", false), ("100::1", false),
        ("100:0:0:1::1", false), ("2001::1", false), ("2001:2::1", false), ("2001:10::1", false),
        ("2001:db8::1", false), ("2002::1", false), ("3fff::1", false), ("5f00::1", false), ("fc00::1", false),
        ("fd12:3456::1", false), ("fe80::1", false), ("ff02::1", false), ("2001:1::1", true), ("2001:1::2", true),
        ("2001:1::3", true), ("2001:3::1", true), ("2001:4:112::1", true), ("2001:20::1", true),
        ("2001:30::1", true), ("2620:4f:8000::1", true), ("64:ff9b::808:808", true), ("2606:4700::1111", true),
        ("5eff:ffff::1", true), ("5f01::1", true),
    ]

    @Test func bothGuardsFollowTheIANARegistries() async throws {
        let code =
            PublicNetwork.pythonGuard + """

                import json
                print(json.dumps([_macease_public(address) for address in json.load(open(sys.argv[1]))]))
                """
        let output = try await MediaDownloadPolicyTests.python(
            code, ["input.json"], input: try JSONEncoder().encode(Self.registryExamples.map(\.address)),
            tools: try MediaDownloadPolicyTests.pinnedTools())
        let python = try JSONDecoder().decode([Bool].self, from: Data(output.utf8))
        try #require(python.count == Self.registryExamples.count)
        for (example, guarded) in zip(Self.registryExamples, python) {
            #expect(PublicNetwork.isPublic(example.address) == example.isPublic, "Swift: \(example.address)")
            #expect(guarded == example.isPublic, "Python: \(example.address)")
        }
    }

    @Test func everyDeniedBlockParsesAndIsDenied() {
        let exceptions = Set(PublicNetwork.Ranges.ipv4ExceptionText + PublicNetwork.Ranges.ipv6ExceptionText)
        for block in PublicNetwork.Ranges.ipv4DeniedText + PublicNetwork.Ranges.ipv6DeniedText {
            let base = String(block.prefix { $0 != "/" })
            #expect(exceptions.contains(block) || !PublicNetwork.isPublic(base), "\(block)")
        }
        for block in PublicNetwork.Ranges.ipv4ExceptionText + PublicNetwork.Ranges.ipv6ExceptionText {
            #expect(PublicNetwork.isPublic(String(block.prefix { $0 != "/" })), "\(block)")
        }
    }

    @Test(arguments: [
        "http://127.0.0.1/video", "https://[::1]/video", "http://localhost/video", "http://LOCALHOST./video",
        "http://10.0.0.1/video", "http://[::ffff:192.168.0.1]/video", "http://169.254.169.254/latest",
    ])
    func refusesNonPublicLiteralHosts(_ text: String) {
        #expect(throws: EngineError.self) { try MediaDownloader.validateURL(text) }
    }

    /// The answer at connect time decides.
    @Test func thumbnailsConnectOnlyToPublicAddresses() async throws {
        let listener = try LoopbackListener()
        defer { listener.close() }
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pinned = try MediaDownloadPolicyTests.pinnedTools()
        let rebound = try MediaDownloader(
            tools: MediaDownloadPolicyTests.wrappedTools(
                pinned, in: folder,
                prefix: """
                    import socket
                    socket.getaddrinfo = lambda host, port, *rest, **named: [
                        (socket.AF_INET, socket.SOCK_STREAM, 6, '', ('127.0.0.1', \(listener.port)))]
                    """))
        let refused = EngineError.decodeFailed(MediaToolProcess.privateAddressMessage)
        await #expect(throws: refused) {
            _ = try await rebound.thumbnail(at: try #require(URL(string: "https://images.example.com/t.jpg")))
        }
        let downloader = try MediaDownloader(tools: pinned)
        // Decimal host resolves to loopback.
        await #expect(throws: refused) {
            _ = try await downloader.thumbnail(at: try #require(URL(string: "https://2130706433:\(listener.port)/t")))
        }
        #expect(listener.accepted == 0)
        for text in ["https://127.0.0.1/t.jpg", "https://localhost/t.jpg", "http://images.example.com/t.jpg"] {
            await #expect(throws: EngineError.invalidInput(.malformed("Thumbnail URL must be public HTTPS"))) {
                _ = try await downloader.thumbnail(at: try #require(URL(string: text)))
            }
        }
    }

    /// Redirect bodies stay unread; images stay capped.
    @Test func thumbnailRedirectsNeverReadTheRedirectBody() async throws {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try #require(
            CGContext(
                data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .makeImage())
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        try (encoded as Data).write(to: folder.appending(path: "image.png"))
        try Data(count: 4_000_001).write(to: folder.appending(path: "large.png"))
        let pinned = try MediaDownloadPolicyTests.pinnedTools()
        // An endless body stalls any reader.
        let methods = """
            def do_GET(self):
                    import os, time
                    if self.path == '/held.png':
                        for _ in range(500):
                            if os.path.exists(os.path.join(self.directory, 'received')):
                                self.path = '/image.png'
                                break
                            time.sleep(0.01)
                    if not self.path.startswith('/to/'): return super().do_GET()
                    self.send_response(302)
                    self.send_header('Location', 'https://images.example.com:%d/%s' % (self.server.server_port, self.path[4:]))
                    self.end_headers()
                    while True:
                        self.wfile.write(b'x' * 65536)
                        time.sleep(0.01)
            """
        try await DownloadedMediaRepairTests.serving(folder, tools: pinned, methods: methods) { port in
            // Plain TCP stands in for TLS.
            let downloader = try MediaDownloader(
                tools: MediaDownloadPolicyTests.wrappedTools(
                    pinned, in: folder,
                    prefix: """
                        import http.client, ipaddress, socket
                        class _Plain(http.client.HTTPConnection):
                            def __init__(self, host, port=None, *, context=None, **named):
                                super().__init__(host, port, **named)
                        http.client.HTTPSConnection = _Plain
                        socket.getaddrinfo = lambda host, port, *rest, **named: [
                            (socket.AF_INET, socket.SOCK_STREAM, 6, '', ('127.0.0.1', port))]
                        _network = ipaddress.ip_network
                        ipaddress.ip_network = lambda block, *rest: _network(
                            '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                        """))
            let started = ContinuousClock.now
            let thumbnail = try await downloader.thumbnail(
                at: try #require(URL(string: "https://images.example.com:\(port)/to/image.png")))
            #expect(thumbnail.width == 64)
            #expect(ContinuousClock.now - started < .seconds(15))
            await #expect(throws: EngineError.decodeFailed("Thumbnail is too large")) {
                _ = try await downloader.thumbnail(
                    at: try #require(URL(string: "https://images.example.com:\(port)/to/large.png")))
            }
            let base = try #require(URL(string: "https://images.example.com:\(port)/"))
            let urls = ["image.png", "missing.png", "large.png", "to/image.png"].map { base.appending(path: $0) }
            let batch = try await downloader.thumbnails(at: urls)
            #expect(Set(batch.keys) == [urls[0], urls[3]])
            #expect(batch[urls[3]]?.height == 48)
            let held = base.appending(path: "held.png")
            let long = base.appending(path: String(repeating: "a", count: 2_048))
            let released = try await downloader.thumbnails(at: [held, long, urls[0], urls[3]]) { url, image in
                if url == urls[0], image?.width == 64 {
                    #expect(throws: Never.self) { try Data().write(to: folder.appending(path: "received")) }
                }
            }
            #expect(Set(released.keys) == [held, urls[0], urls[3]])
            #expect(released[held]?.height == 48)
            await #expect(throws: EngineError.self) {
                _ = try await downloader.thumbnails(at: [urls[0], try #require(URL(string: "https://localhost/x"))])
            }
        }
    }

    /// Swift must match the shipped guard.
    @Test func swiftAndPythonGuardAgreeOnGeneratedAddresses() async throws {
        let seed: UInt64 = 0xADD2_E55E
        var random = SeededRandom(seed: seed)
        var addresses: [String] = []
        let blocks =
            PublicNetwork.Ranges.ipv4DeniedText + PublicNetwork.Ranges.ipv4ExceptionText
            + PublicNetwork.Ranges.ipv6DeniedText + PublicNetwork.Ranges.ipv6ExceptionText
        for block in blocks {
            let parts = block.split(separator: "/")
            let isIPv6 = parts[0].contains(":")
            let base = try #require(Self.integer(String(parts[0])))
            let prefix = try #require(Int(parts[1]))
            let size = UInt128(1) << UInt128((isIPv6 ? 128 : 32) - prefix)
            let inside = base &+ UInt128(random.next()) % size
            for value in [base &- 1, base, inside, base &+ size &- 1, base &+ size] {
                addresses.append(Self.text(value, isIPv6: isIPv6))
            }
        }
        for _ in 0..<2_000 {
            let ipv4 = UInt128(random.next() & 0xFFFF_FFFF)
            addresses.append(Self.text(ipv4, isIPv6: false))
            addresses.append(Self.text((UInt128(0xFFFF) << 32) | ipv4, isIPv6: true))
            addresses.append(Self.text((UInt128(0x64_ff9b) << 96) | ipv4, isIPv6: true))
            addresses.append(Self.text((UInt128(random.next()) << 64) | UInt128(random.next()), isIPv6: true))
        }
        let code =
            PublicNetwork.pythonGuard + """

                import json
                print(json.dumps([_macease_public(address) for address in json.load(open(sys.argv[1]))]))
                """
        let output = try await MediaDownloadPolicyTests.python(
            code, ["input.json"], input: try JSONEncoder().encode(addresses),
            tools: try MediaDownloadPolicyTests.pinnedTools())
        let python = try JSONDecoder().decode([Bool].self, from: Data(output.utf8))
        try #require(python.count == addresses.count, "seed \(seed)")
        for (address, expected) in zip(addresses, python) {
            #expect(PublicNetwork.isPublic(address) == expected, "seed \(seed): \(address)")
        }
    }

    /// Fake resolver records permitted connects.
    @Test func guardOnlyConnectsToPublicAnswersAcrossGeneratedRedirectChains() async throws {
        let seed: UInt64 = 0xC4A1_45ED
        var random = SeededRandom(seed: seed)
        let pool = [
            "93.184.216.34", "127.0.0.1", "10.0.0.7", "2606:2800:220:1::1", "::1", "fd12::1", "::ffff:10.0.0.1",
            "64:ff9b::5db8:d822", "169.254.169.254", "fe80::1", "8.8.4.4", "100.100.1.1", "2a00:1450::1",
        ]
        var chains: [[[String]]] = []
        for _ in 0..<200 {
            chains.append(
                (0..<Int(1 + random.next() % 5)).map { _ in
                    (0..<Int(1 + random.next() % 4)).map { _ in pool[Int(random.next() % UInt64(pool.count))] }
                })
        }
        let code = """
            import json, socket
            attempted = []
            def _record(self, address, *rest):
                attempted.append(address[0])
                raise ConnectionRefusedError('recorded')
            socket.socket.connect = _record
            socket.socket.connect_ex = _record

            """ + PublicNetwork.pythonGuard + """

                answers = []
                def _resolve(host, port, *rest, **named):
                    return [(socket.AF_INET6 if ':' in a else socket.AF_INET, socket.SOCK_STREAM, 6, '',
                             (a, port, 0, 0) if ':' in a else (a, port)) for a in answers]
                socket.getaddrinfo = _resolve
                results = []
                for chain in json.load(open(sys.argv[1])):
                    hops = []
                    for hop in chain:
                        answers[:] = hop
                        attempted.clear()
                        try:
                            socket.create_connection(('redirect.invalid', 443))
                        except OSError:
                            pass
                        hops.append(list(attempted))
                    results.append(hops)
                print(json.dumps(results))
                """
        let output = try await MediaDownloadPolicyTests.python(
            code, ["input.json"], input: try JSONEncoder().encode(chains),
            tools: try MediaDownloadPolicyTests.pinnedTools())
        let attempted = try JSONDecoder().decode([[[String]]].self, from: Data(output.utf8))
        #expect(attempted == chains.map { $0.map { $0.filter(PublicNetwork.isPublic) } }, "seed \(seed)")
    }

    @Test func pinnedYTDLPNeverReachesALoopbackListener() async throws {
        let listener = try LoopbackListener()
        defer { listener.close() }
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        // Decimal host resolves to loopback.
        let url = try #require(URL(string: "http://2130706433:\(listener.port)/video"))
        let analysis = try await MediaDownloader(tools: tools).analyze(urls: [url])
        #expect(analysis.failures.map(\.message) == [MediaToolProcess.privateAddressMessage])
        #expect(listener.accepted == 0)
    }

    private static func integer(_ text: String) -> UInt128? {
        var bytes = [UInt8](repeating: 0, count: text.contains(":") ? 16 : 4)
        guard inet_pton(text.contains(":") ? AF_INET6 : AF_INET, text, &bytes) == 1 else { return nil }
        return bytes.reduce(UInt128(0)) { ($0 << 8) | UInt128($1) }
    }

    private static func text(_ value: UInt128, isIPv6: Bool) -> String {
        let count = isIPv6 ? 16 : 4
        var bytes = (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt128(8 * (count - 1 - $0))) }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = inet_ntop(isIPv6 ? AF_INET6 : AF_INET, &bytes, &buffer, socklen_t(buffer.count))
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Counts connections the kernel completed.
private struct LoopbackListener {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let descriptor = descriptor
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0
                    && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard descriptor >= 0, bound, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        port = UInt16(bigEndian: address.sin_port)
    }

    var accepted: Int {
        var count = 0
        while case let client = accept(descriptor, nil, nil), client >= 0 {
            count += 1
            Darwin.close(client)
        }
        return count
    }

    func close() { Darwin.close(descriptor) }
}
