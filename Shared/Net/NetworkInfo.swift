import Foundation

public enum NetworkInfo {
    /// The phone's IPv4 address on Wi-Fi (en0), for example "192.168.1.23".
    public static func wifiIPv4Address() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var candidates: [String: String] = [:]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: interface.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                candidates[name] = String(cString: host)
            }
        }
        address = candidates["en0"] ?? candidates.first(where: { $0.key.hasPrefix("en") })?.value
        return address
    }

    /// All host addresses (network byte order) of the Wi-Fi subnet, at most 1022.
    public static func subnetHosts() -> [in_addr_t] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard String(cString: interface.ifa_name) == "en0",
                  let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = interface.ifa_netmask else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            var netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if netmask < 0xFFFF_FC00 { netmask = 0xFFFF_FF00 } // keep the sweep small: use /24 around the phone
            return hosts(ip: ip, netmask: netmask).map { $0.bigEndian }
        }
        return []
    }

    /// Host addresses (host byte order) in the network of `ip`, without network, broadcast and `ip` itself.
    public static func hosts(ip: UInt32, netmask: UInt32) -> [UInt32] {
        let network = ip & netmask
        let broadcast = network | ~netmask
        guard broadcast > network + 1 else { return [] }
        return ((network + 1)..<broadcast).filter { $0 != ip }
    }
}
