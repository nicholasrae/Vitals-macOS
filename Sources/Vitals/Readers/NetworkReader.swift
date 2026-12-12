import Darwin
import Foundation
import SystemConfiguration

struct NetworkSample {
    var downRate: Double = 0   // bytes per second
    var upRate: Double = 0
    var sessionDown: UInt64 = 0   // since Vitals launched
    var sessionUp: UInt64 = 0
    var interface: String?
    var address: String?
}

final class NetworkReader {
    private var rates = TransferRates<UInt16>()
    private let store = SCDynamicStoreCreate(nil, AppIdentity.name as CFString, nil, nil)

    func read() -> NetworkSample {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else {
            return NetworkSample(sessionDown: rates.session.input, sessionUp: rates.session.output)
        }
        defer { freeifaddrs(list) }

        var counters: [UInt16: ByteCounters] = [:]
        var ipv4: [String: String] = [:]
        var ipv6: [String: String] = [:]
        var cursor = list
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_LOOPBACK == 0, flags & IFF_UP != 0,
                  let address = entry.pointee.ifa_addr else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            // Physical interfaces only, so VPN tunnels and bridges aren't counted twice.
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }

            switch Int32(address.pointee.sa_family) {
            case AF_LINK:
                let index = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self).pointee.sdl_index
                counters[index] = Self.byteCounters(index)
            case AF_INET where ipv4[name] == nil:
                ipv4[name] = Self.host(address)
            case AF_INET6 where ipv6[name] == nil:
                // Skip link-local (fe80::) addresses, which every interface has.
                if let host = Self.host(address), !host.lowercased().hasPrefix("fe80") {
                    ipv6[name] = host
                }
            default:
                break
            }
        }

        let rate = rates.update(counters, at: ProcessInfo.processInfo.systemUptime)
        var sample = NetworkSample(downRate: rate.input, upRate: rate.output,
                                   sessionDown: rates.session.input, sessionUp: rates.session.output)
        // Prefer the interface the system routes through, so with Wi-Fi and Ethernet
        // both up the popover names the one actually in use. IPv6-only networks still
        // show an address.
        let primary = primaryInterface()
        let candidates = [primary].compactMap { $0 } + ipv4.keys.sorted() + ipv6.keys.sorted()
        if let name = candidates.first(where: { ipv4[$0] != nil || ipv6[$0] != nil }) {
            sample.interface = name
            sample.address = ipv4[name] ?? ipv6[name]
        }

        return sample
    }

    /// getifaddrs exposes only the low 32 bits. At 10 Gbit/s those can wrap
    /// several times in one refresh interval. Read the full 64-bit counters.
    private static func byteCounters(_ index: UInt16) -> ByteCounters? {
        var path = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&path, u_int(path.count), &data, &size, nil, 0) == 0,
              size == MemoryLayout<ifmibdata>.size else { return nil }
        return (data.ifmd_data.ifi_ibytes, data.ifmd_data.ifi_obytes)
    }

    /// The interface of the default route, from the system's network state.
    private func primaryInterface() -> String? {
        guard let store else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let state = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let name = state["PrimaryInterface"] as? String {
                return name
            }
        }
        return nil
    }

    private static func host(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len),
                          &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        // Scoped IPv6 addresses end in "%en0"; the interface is shown separately.
        return String(cString: host).components(separatedBy: "%").first
    }
}
