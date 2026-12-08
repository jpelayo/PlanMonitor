import Darwin
import Foundation

/// An IPv4 network in CIDR form (`192.168.0.0/16`). Addresses are host-order `UInt32`.
nonisolated struct ServiceNetwork: Sendable, Hashable {
    let base: UInt32
    let prefix: Int

    init?(cidr: String) {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = Self.parse(String(parts[0])),
              let prefix = Int(parts[1]), (0...32).contains(prefix) else { return nil }
        self.prefix = prefix
        self.base = address & Self.mask(prefix)
    }

    func contains(_ address: UInt32) -> Bool {
        address & Self.mask(prefix) == base
    }

    static func mask(_ prefix: Int) -> UInt32 {
        prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)
    }

    /// Dotted quad to host order; `nil` for anything else.
    static func parse(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), let octet = UInt8(part) else { return nil }
            value = value << 8 | UInt32(octet)
        }
        return value
    }

    static let loopback = ServiceNetwork(cidr: "127.0.0.0/8")!
}

/// What the Service may listen on (user request 2026-12-08): **networks, not this Mac's addresses**,
/// so a new DHCP lease or Wi-Fi never strands the setting. "This Mac only" binds 127.0.0.1; every
/// network choice binds 0.0.0.0 and the listener admits only peers inside that network (and this Mac's
/// own loopback). IPv4 only.
nonisolated enum ServiceAddresses {
    /// Stored id of "this Mac only" — the default, and what any unreadable stored value becomes.
    static let loopback = "127.0.0.1"
    static let lan = "192.168.0.0/16"
    static let private172 = "172.16.0.0/12"
    static let private10 = "10.0.0.0/8"
    static let tailscale = "100.64.0.0/10"
    static let any = "0.0.0.0/0"

    nonisolated enum Kind: Sendable, Equatable {
        case loopback
        case lan
        case privateNetwork
        /// 100.64.0.0/10: Tailscale's range, and also carrier-grade NAT space.
        case tailscaleOrCGNAT
        case all
    }

    nonisolated struct Choice: Sendable, Equatable, Hashable {
        var id: String
        var kind: Kind
    }

    /// The fixed list Settings offers, in this order.
    static let choices: [Choice] = [
        Choice(id: loopback, kind: .loopback),
        Choice(id: lan, kind: .lan),
        Choice(id: private172, kind: .privateNetwork),
        Choice(id: private10, kind: .privateNetwork),
        Choice(id: tailscale, kind: .tailscaleOrCGNAT),
        Choice(id: any, kind: .all),
    ]

    static func kind(of id: String) -> Kind? {
        choices.first { $0.id == id }?.kind
    }

    /// A stored value as a choice id. Earlier builds stored a concrete address: `0.0.0.0` becomes all,
    /// an address becomes the narrowest network holding it, anything else becomes this Mac only.
    static func normalized(_ stored: String) -> String {
        if kind(of: stored) != nil { return stored }
        if stored == "0.0.0.0" { return any }
        guard let address = ServiceNetwork.parse(stored) else { return loopback }
        return choices
            .filter { $0.kind != .loopback && $0.kind != .all }
            .first { ServiceNetwork(cidr: $0.id)?.contains(address) == true }?.id ?? loopback
    }

    /// The address the listener binds.
    static func bindHost(for id: String) -> String {
        id == loopback ? loopback : "0.0.0.0"
    }

    /// The peers a listener admits; `nil` when the bind itself restricts them (loopback).
    static func admitted(for id: String) -> ServiceNetwork? {
        id == loopback ? nil : ServiceNetwork(cidr: id)
    }

    /// The admission rule: this Mac's loopback always, otherwise the chosen network.
    static func admits(_ peer: UInt32, in network: ServiceNetwork?) -> Bool {
        guard let network else { return true }
        return ServiceNetwork.loopback.contains(peer) || network.contains(peer)
    }

    // MARK: This Mac's addresses (only for the URLs shown and the Tailscale hint)

    nonisolated struct Interface: Sendable, Equatable {
        var name: String
        var address: String
        var isUp: Bool
        var isIPv4: Bool
    }

    /// The URLs' hosts: this Mac's up IPv4 addresses inside the network (all of them, after 127.0.0.1,
    /// for "all"); 127.0.0.1 when the Mac has none there right now — it is admitted too.
    static func clientHosts(for id: String, among interfaces: [Interface]) -> [String] {
        guard id != loopback, let network = ServiceNetwork(cidr: id) else { return [loopback] }
        var hosts: [String] = network.prefix == 0 ? [loopback] : []
        for interface in interfaces where interface.isUp && interface.isIPv4 {
            guard let address = ServiceNetwork.parse(interface.address),
                  !ServiceNetwork.loopback.contains(address), network.contains(address),
                  !hosts.contains(interface.address) else { continue }
            hosts.append(interface.address)
        }
        return hosts.isEmpty ? [loopback] : hosts
    }

    /// True when this Mac has a 100.64/10 address on a `utun` interface — very likely Tailscale.
    static func hasTailscaleAddress(_ interfaces: [Interface]) -> Bool {
        let network = ServiceNetwork(cidr: tailscale)!
        return interfaces.contains { interface in
            interface.isUp && interface.name.hasPrefix("utun")
                && ServiceNetwork.parse(interface.address).map(network.contains) == true
        }
    }

    /// The live list, read from `getifaddrs`.
    static func interfaces() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [Interface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let socketAddress = entry.ifa_addr, socketAddress.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                socketAddress, socklen_t(socketAddress.pointee.sa_len),
                &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let address = host.withUnsafeBufferPointer { buffer in
                String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            result.append(Interface(
                name: String(cString: entry.ifa_name),
                address: address,
                isUp: (entry.ifa_flags & UInt32(IFF_UP)) != 0,
                isIPv4: true
            ))
        }
        return result
    }
}
