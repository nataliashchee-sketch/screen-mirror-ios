import Foundation

/// Finds DLNA / UPnP media renderers (Samsung, LG, Sony, Philips and other smart TVs).
/// Sends the SSDP search both to the multicast group (works only with Apple's
/// multicast entitlement) and directly to every address of the local subnet
/// (unicast, works without any entitlement).
final class SSDPDiscovery {
    var onDevice: ((TVDevice) -> Void)?
    private let queue = DispatchQueue(label: "ssdp")
    private var seen = Set<String>()

    static let searchMessage = [
        "M-SEARCH * HTTP/1.1",
        "HOST: 239.255.255.250:1900",
        "MAN: \"ssdp:discover\"",
        "MX: 2",
        "ST: urn:schemas-upnp-org:device:MediaRenderer:1",
        "", ""
    ].joined(separator: "\r\n")

    func search() {
        queue.async { [weak self] in
            self?.seen.removeAll()
            self?.runSearch()
        }
    }

    private func runSearch() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(1900).bigEndian
        addr.sin_addr.s_addr = inet_addr("239.255.255.250")
        let message = Array(SSDPDiscovery.searchMessage.utf8)
        for _ in 0..<2 {
            _ = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        // Unicast sweep of the local subnet.
        for host in NetworkInfo.subnetHosts() {
            var target = sockaddr_in()
            target.sin_family = sa_family_t(AF_INET)
            target.sin_port = in_port_t(1900).bigEndian
            target.sin_addr.s_addr = host
            _ = withUnsafePointer(to: &target) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        let deadline = Date().addingTimeInterval(5)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { continue }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            if let location = SSDPDiscovery.header("location", in: text), let url = URL(string: location), !seen.contains(location) {
                seen.insert(location)
                Task { await self.describe(url) }
            }
        }
    }

    static func header(_ name: String, in response: String) -> String? {
        for line in response.components(separatedBy: "\r\n") {
            guard let idx = line.firstIndex(of: ":") else { continue }
            if line[..<idx].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() {
                return line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Loads the device description XML and reports the TV if it can play media.
    func describe(_ url: URL) async {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let description = DLNADescription.parse(data, baseURL: url),
              let control = description.avTransportControlURL else { return }
        let device = TVDevice(
            id: "dlna-" + (description.udn ?? url.host ?? url.absoluteString),
            name: description.friendlyName ?? url.host ?? "TV",
            model: [description.manufacturer, description.modelName].compactMap { $0 }.joined(separator: " "),
            kind: .dlna,
            endpoint: nil,
            controlURL: control,
            renderingURL: description.renderingControlURL
        )
        onDevice?(device)
    }
}

/// The parts of a UPnP device description we need.
struct DLNADescription {
    var friendlyName: String?
    var manufacturer: String?
    var modelName: String?
    var udn: String?
    var avTransportControlURL: URL?
    var renderingControlURL: URL?

    static func parse(_ data: Data, baseURL: URL) -> DLNADescription? {
        let delegate = Parser(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.result
    }

    private final class Parser: NSObject, XMLParserDelegate {
        let baseURL: URL
        var result = DLNADescription()
        var text = ""
        var serviceType = ""
        var controlURL = ""
        var urlBase: URL?

        init(baseURL: URL) { self.baseURL = baseURL }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            text = ""
            if elementName == "service" { serviceType = ""; controlURL = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "friendlyName": if result.friendlyName == nil { result.friendlyName = value }
            case "manufacturer": if result.manufacturer == nil { result.manufacturer = value }
            case "modelName": if result.modelName == nil { result.modelName = value }
            case "UDN": if result.udn == nil { result.udn = value }
            case "URLBase": urlBase = URL(string: value)
            case "serviceType": serviceType = value
            case "controlURL": controlURL = value
            case "service":
                let base = urlBase ?? baseURL
                let url = URL(string: controlURL, relativeTo: base)?.absoluteURL
                if serviceType.contains("AVTransport") { result.avTransportControlURL = url }
                if serviceType.contains("RenderingControl") { result.renderingControlURL = url }
            default: break
            }
            text = ""
        }
    }
}
