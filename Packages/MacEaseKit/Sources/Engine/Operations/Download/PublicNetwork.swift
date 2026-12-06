import Darwin
import Foundation

/// Download traffic reaches only public addresses.
enum PublicNetwork {
    static let refusal = "MacEase refused a non-public network address"

    /// Same table as the Python guard.
    static func isPublic(_ text: String) -> Bool {
        let literal = String(text.prefix { $0 != "%" })
        if let address = bytes(of: literal, family: AF_INET) { return isPublicIPv4(address) }
        guard let address = bytes(of: literal, family: AF_INET6) else { return false }
        if contains(Ranges.ipv4Mapped, address) || contains(Ranges.nat64, address) {
            return isPublicIPv4(Array(address.suffix(4)))
        }
        return !Ranges.ipv6Denied.contains { contains($0, address) }
            || Ranges.ipv6Exceptions.contains { contains($0, address) }
    }

    /// Literal addresses only; names resolve later.
    static func isLiteralNonPublic(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        let literal = String(name.prefix { $0 != "%" })
        let isLiteral = bytes(of: literal, family: AF_INET) != nil || bytes(of: literal, family: AF_INET6) != nil
        return isLiteral && !isPublic(name)
    }

    /// Every resolved address must be public.
    static func resolvesPublicly(_ host: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let addresses = resolve(host)
                continuation.resume(returning: !addresses.isEmpty && addresses.allSatisfy(isPublic))
            }
        }
    }

    /// Guards sockets and FFmpeg inputs first.
    static let launcher =
        pythonGuard + "\n" + MediaInputPolicy.pythonHook + """

            sys.argv = sys.argv[1:]
            runpy.run_module(sys.argv[0], run_name='__main__', alter_sys=True)
            """

    static func pythonArguments(module: String) -> [String] {
        ["-I", "-B", "-c", launcher, module]
    }

    static let pythonGuard = """
        import errno, ipaddress, runpy, socket, sys
        _DENIED = \(networks(Ranges.ipv4DeniedText + Ranges.ipv6DeniedText))
        _ALLOWED = \(networks(Ranges.ipv4ExceptionText + Ranges.ipv6ExceptionText))
        _NAT64 = ipaddress.ip_network('64:ff9b::/96')
        def _macease_public(host):
            try:
                address = ipaddress.ip_address(str(host).partition('%')[0])
            except ValueError:
                return False
            if address.version == 6:
                if address.ipv4_mapped is not None:
                    address = address.ipv4_mapped
                elif address in _NAT64:
                    address = ipaddress.IPv4Address(int(address) & 0xFFFFFFFF)
            return not any(address in block for block in _DENIED) or any(address in block for block in _ALLOWED)
        def _macease_checked(sock, address):
            family = sock.family
            if family not in (socket.AF_INET, socket.AF_INET6) or not _macease_public(address[0]):
                raise OSError(errno.EACCES, '\(refusal)')
        def _macease_guard(method):
            def guarded(self, address, *rest):
                _macease_checked(self, address)
                return method(self, address, *rest)
            return guarded
        def _macease_guard_send(method):
            def guarded(self, data, *rest):
                _macease_checked(self, rest[-1])
                return method(self, data, *rest)
            return guarded
        socket.socket.connect = _macease_guard(socket.socket.connect)
        socket.socket.connect_ex = _macease_guard(socket.socket.connect_ex)
        socket.socket.sendto = _macease_guard_send(socket.socket.sendto)
        """

    fileprivate struct Block {
        let bytes: [UInt8]
        let prefix: Int

        init?(_ cidr: String) {
            let parts = cidr.split(separator: "/")
            guard parts.count == 2, let prefix = Int(parts[1]),
                let bytes = PublicNetwork.bytes(
                    of: String(parts[0]), family: parts[0].contains(":") ? AF_INET6 : AF_INET),
                prefix >= 0, prefix <= bytes.count * 8
            else { return nil }
            self.bytes = bytes
            self.prefix = prefix
        }
    }

    /// IANA special-purpose registries, 2026-12.
    enum Ranges {
        static let ipv4DeniedText = [
            "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
            "192.0.0.0/24", "192.0.0.170/31", "192.0.2.0/24", "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24",
            "203.0.113.0/24", "224.0.0.0/4", "240.0.0.0/4", "255.255.255.255/32",
        ]
        static let ipv4ExceptionText = ["192.0.0.9/32", "192.0.0.10/32"]
        static let ipv6DeniedText = [
            "::/96", "::1/128", "64:ff9b:1::/48", "100::/64", "100:0:0:1::/64", "2001::/23", "2001:db8::/32",
            "2002::/16", "3fff::/20", "5f00::/16", "fc00::/7", "fe80::/10", "fec0::/10", "ff00::/8",
        ]
        static let ipv6ExceptionText = [
            "2001:1::1/128", "2001:1::2/128", "2001:1::3/128", "2001:3::/32", "2001:4:112::/48", "2001:20::/28",
            "2001:30::/28",
        ]
        fileprivate static let ipv4Denied = ipv4DeniedText.compactMap(Block.init)
        fileprivate static let ipv4Exceptions = ipv4ExceptionText.compactMap(Block.init)
        fileprivate static let ipv6Denied = ipv6DeniedText.compactMap(Block.init)
        fileprivate static let ipv6Exceptions = ipv6ExceptionText.compactMap(Block.init)
        fileprivate static let ipv4Mapped = Block("::ffff:0:0/96")
        fileprivate static let nat64 = Block("64:ff9b::/96")
    }

    private static func networks(_ blocks: [String]) -> String {
        "[" + blocks.map { "ipaddress.ip_network('" + $0 + "')" }.joined(separator: ", ") + "]"
    }

    private static func isPublicIPv4(_ address: [UInt8]) -> Bool {
        !Ranges.ipv4Denied.contains { contains($0, address) }
            || Ranges.ipv4Exceptions.contains { contains($0, address) }
    }

    private static func contains(_ block: Block?, _ address: [UInt8]) -> Bool {
        guard let block, block.bytes.count == address.count else { return false }
        let whole = block.prefix / 8
        guard block.bytes.prefix(whole) == address.prefix(whole) else { return false }
        let remainder = block.prefix % 8
        guard remainder > 0 else { return true }
        let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - remainder))
        return block.bytes[whole] & mask == address[whole] & mask
    }

    private static func bytes(of text: String, family: Int32) -> [UInt8]? {
        var storage = [UInt8](repeating: 0, count: family == AF_INET ? 4 : 16)
        guard inet_pton(family, text, &storage) == 1 else { return nil }
        return storage
    }

    private static func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var addresses: [String] = []
        var cursor = list
        while let entry = cursor {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let socketAddress = entry.pointee.ai_addr,
                getnameinfo(
                    socketAddress, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
            {
                addresses.append(String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            } else {
                return []
            }
            cursor = entry.pointee.ai_next
        }
        return addresses
    }
}
