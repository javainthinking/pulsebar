import Foundation

struct IPSnapshot: Codable, Equatable, Identifiable {
    var id: Date { time }
    let time: Date
    let ip: String
    let countryCode: String
    var city: String?
    var region: String?
    var isp: String?

    var flag: String { Flag.emoji(countryCode) }
    var countryName: String { Flag.countryName(countryCode) }

    /// "日本 · 东京" style location line.
    var place: String {
        var parts = [countryName]
        if let city, !city.isEmpty { parts.append(city) } else if let region, !region.isEmpty { parts.append(region) }
        return parts.joined(separator: " · ")
    }
}

enum Flag {
    static func emoji(_ code: String) -> String {
        let cc = code.uppercased()
        guard cc.count == 2, cc.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }),
              !["XX", "T1", "ZZ"].contains(cc) else { return "🏳️" }
        return String(String.UnicodeScalarView(cc.unicodeScalars.compactMap { Unicode.Scalar(127397 + $0.value) }))
    }

    static func countryName(_ code: String) -> String {
        let cc = code.uppercased()
        if cc == "T1" { return "Tor 网络" }
        return Locale(identifier: "zh_CN").localizedString(forRegionCode: cc) ?? cc
    }
}

enum IPService {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 10
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.httpAdditionalHeaders = ["User-Agent": "PulseBar/1.0"]
        return URLSession(configuration: c)
    }()

    struct Failure: Error {}

    /// Current exit IP + country. Cheap enough to poll every few seconds.
    /// Both endpoints are IPv4-only, so a dual-stack network doesn't flip between
    /// an IPv4 and an IPv6 address and look like a change.
    static func current() async throws -> (ip: String, countryCode: String) {
        if let r = try? await cloudflareTrace() { return r }
        let d = try await ipSB(path: "geoip")
        guard let ip = d.ip, let cc = d.country_code else { throw Failure() }
        return (ip, cc)
    }

    /// City / ISP for an IP. Only called when the IP changes.
    static func details(for ip: String) async -> (city: String?, region: String?, isp: String?) {
        if let w = try? await ipWho(ip), w.success == true {
            return (w.city, w.region, w.connection?.isp ?? w.connection?.org)
        }
        if let s = try? await ipSB(path: "geoip/\(ip)") {
            return (s.city, s.region, s.isp ?? s.organization)
        }
        return (nil, nil, nil)
    }

    private static func get(_ url: String) async throws -> Data {
        let (data, resp) = try await session.data(from: URL(string: url)!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure() }
        return data
    }

    private static func cloudflareTrace() async throws -> (ip: String, countryCode: String) {
        let text = String(decoding: try await get("https://1.1.1.1/cdn-cgi/trace"), as: UTF8.self)
        var kv: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(separator: "=", maxSplits: 1)
            if p.count == 2 { kv[String(p[0])] = String(p[1]) }
        }
        guard let ip = kv["ip"], let loc = kv["loc"] else { throw Failure() }
        return (ip, loc)
    }

    private struct SB: Decodable {
        let ip: String?, country_code: String?, city: String?, region: String?, isp: String?, organization: String?
    }

    private static func ipSB(path: String) async throws -> SB {
        try JSONDecoder().decode(SB.self, from: try await get("https://api-ipv4.ip.sb/\(path)"))
    }

    private struct Who: Decodable {
        struct Conn: Decodable { let isp: String?, org: String? }
        let success: Bool?, city: String?, region: String?, connection: Conn?
    }

    private static func ipWho(_ ip: String) async throws -> Who {
        try JSONDecoder().decode(Who.self, from: try await get("https://ipwho.is/\(ip)"))
    }
}
