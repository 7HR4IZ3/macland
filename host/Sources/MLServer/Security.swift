// Pairing and device authentication (D35, D79, docs/cross-cutting.md):
//   - the host has one self-signed TLS certificate, made once; clients pin its SHA-256 fingerprint,
//     which they get from the pairing QR;
//   - pairing: the QR also carries a one-time secret (16 random bytes, ~2 minutes); the first
//     connection sends it with the device's public key (P-256), and the host stores the key;
//   - afterwards every Hello is signed with the device key over DeviceAuth.message (host fingerprint,
//     device ID, time), checked against the stored key, within ±5 minutes, and never accepted twice.
// Files live in ~/Library/Application Support/MACLand (0600): host.p12 + host.pass, devices.json.

import CryptoKit
import Foundation
import MLProtocol
import Security

public enum SecurityError: Error, CustomStringConvertible {
    case openssl(String), importFailed(OSStatus), noIdentity
    public var description: String {
        switch self {
        case .openssl(let s): return "openssl failed: \(s)"
        case .importFailed(let s): return "certificate import failed (\(s))"
        case .noIdentity: return "no identity in host.p12"
        }
    }
}

public enum SupportFiles {
    public static var directory: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MACLand", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return d
    }()

    static func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The host's TLS certificate and key (D35).
public final class HostIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificate: SecCertificate
    /// SHA-256 of the certificate's DER: what clients pin.
    public let fingerprint: Data

    /// Loads the identity from `directory`, making it on first use (EC P-256, 10 years, via /usr/bin/openssl).
    public static func loadOrCreate(in directory: URL = SupportFiles.directory, name: String) throws -> HostIdentity {
        let p12 = directory.appendingPathComponent("host.p12"), pass = directory.appendingPathComponent("host.pass")
        if !FileManager.default.fileExists(atPath: p12.path) || !FileManager.default.fileExists(atPath: pass.path) {
            try create(p12: p12, pass: pass, name: name)
        }
        let passphrase = try String(contentsOf: pass, encoding: .utf8)
        return try HostIdentity(p12: try Data(contentsOf: p12), passphrase: passphrase)
    }

    public init(p12: Data, passphrase: String) throws {
        var items: CFArray?
        // Keep the key in memory: imported into the login keychain, every rebuilt (re-signed) binary gets a
        // keychain access prompt, and an unanswered prompt stalls each TLS handshake. macOS 14 has no in-memory
        // import; the signed app (D84) will hold the key in its own keychain item instead.
        var options: [String: Any] = [kSecImportExportPassphrase as String: passphrase]
        if #available(macOS 15, *) { options[kSecImportToMemoryOnly as String] = true }
        let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else { throw SecurityError.importFailed(status) }
        guard let first = (items as? [[String: Any]])?.first, let ref = first[kSecImportItemIdentity as String] else { throw SecurityError.noIdentity }
        identity = ref as! SecIdentity
        var cert: SecCertificate?
        SecIdentityCopyCertificate(identity, &cert)
        guard let cert else { throw SecurityError.noIdentity }
        certificate = cert
        fingerprint = Data(SHA256.hash(data: SecCertificateCopyData(cert) as Data))
    }

    private static func create(p12: URL, pass: URL, name: String) throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("macland-cert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let passphrase = Data((0..<24).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        func run(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            p.arguments = args
            p.currentDirectoryURL = work
            let err = Pipe(); p.standardError = err; p.standardOutput = Pipe()
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw SecurityError.openssl(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            }
        }
        let cn = "MACLand host " + name.filter { $0.isLetter || $0.isNumber || $0 == " " }.prefix(40)
        try run(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", "key.pem"])
        try run(["req", "-new", "-x509", "-key", "key.pem", "-out", "cert.pem", "-days", "3650", "-subj", "/CN=\(cn)"])
        try run(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "host.p12", "-passout", "pass:\(passphrase)"])
        try SupportFiles.writePrivate(try Data(contentsOf: work.appendingPathComponent("host.p12")), to: p12)
        try SupportFiles.writePrivate(Data(passphrase.utf8), to: pass)
    }
}

/// What a device signs to prove it holds its key (D79). Must match shared-core `DeviceAuth`.
public enum DeviceAuth {
    public static let maxClockSkewMs: UInt64 = 5 * 60 * 1000

    /// "macland-auth-v1" 0x00 | host fingerprint (32) | device ID (UTF-8) 0x00 | time (Unix ms, u64 big-endian)
    public static func message(fingerprint: Data, deviceID: String, timeMs: UInt64) -> Data {
        var d = Data("macland-auth-v1".utf8); d.append(0)
        d.append(fingerprint)
        d.append(Data(deviceID.utf8)); d.append(0)
        withUnsafeBytes(of: timeMs.bigEndian) { d.append(contentsOf: $0) }
        return d
    }
}

/// A paired device (D79).
public struct PairedDevice: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var publicKey: Data          // P-256 X9.63
    public var pairedAt: Date
    public var lastSeen: Date?
}

/// The paired-devices list, the pairing window, and the checks on each Hello. Not thread-safe: used on
/// the server's queue (and by the CLI before the server starts).
public final class Authenticator {
    public let fingerprint: Data
    private let file: URL?
    public private(set) var devices: [String: PairedDevice] = [:]
    private var pairing: (secret: Data, expires: Date)?
    /// Signatures seen within the clock window: a Hello is never accepted twice.
    private var recent: [Data: Date] = [:]

    public init(fingerprint: Data, file: URL? = SupportFiles.directory.appendingPathComponent("devices.json")) {
        self.fingerprint = fingerprint
        self.file = file
        if let file, let data = try? Data(contentsOf: file) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // as save() writes them
            if let list = try? dec.decode([PairedDevice].self, from: data) {
                devices = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            } else {
                // Unreadable: keep the file for a look, and start with no devices rather than overwrite it.
                try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable"))
            }
        }
    }

    /// Opens a pairing window: a fresh one-time secret, valid for `seconds`.
    public func openPairing(seconds: TimeInterval = 120) -> Data {
        let secret = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        pairing = (secret, Date().addingTimeInterval(seconds))
        return secret
    }

    public var pairingOpen: Bool { pairing.map { $0.expires > Date() } ?? false }

    @discardableResult public func revoke(_ id: String) -> Bool {
        guard devices.removeValue(forKey: id) != nil else { return false }
        save(); return true
    }

    /// Checks a Hello (D79). On PAIRED the device is stored and the pairing window closes.
    public func check(_ h: MLHello, now: Date = Date()) -> MLAuthResult {
        if h.hasPair {
            guard let p = pairing, p.expires > now, Self.constantTimeEqual(h.pair.secret, p.secret) else { return .badSecret }
            guard !h.deviceID.isEmpty, (try? P256.Signing.PublicKey(x963Representation: h.pair.publicKey)) != nil else { return .badSecret }
            pairing = nil   // one use
            devices[h.deviceID] = PairedDevice(id: h.deviceID, name: String(h.pair.deviceName.prefix(64)), publicKey: h.pair.publicKey,
                                               pairedAt: now, lastSeen: now)
            save()
            return .paired
        }
        guard let device = devices[h.deviceID] else { return .unpaired }
        let nowMs = UInt64(now.timeIntervalSince1970 * 1000)
        let skew = nowMs > h.authTimeMs ? nowMs - h.authTimeMs : h.authTimeMs - nowMs
        guard skew <= DeviceAuth.maxClockSkewMs else { return .badSignature }
        recent = recent.filter { now.timeIntervalSince($0.value) < Double(DeviceAuth.maxClockSkewMs) / 1000 * 2 }
        guard recent[h.authSignature] == nil,
              let key = try? P256.Signing.PublicKey(x963Representation: device.publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: h.authSignature),
              key.isValidSignature(sig, for: DeviceAuth.message(fingerprint: fingerprint, deviceID: h.deviceID, timeMs: h.authTimeMs))
        else { return .badSignature }
        recent[h.authSignature] = now
        devices[h.deviceID]?.lastSeen = now
        save()
        return .ok
    }

    private func save() {
        guard let file else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(devices.values.sorted { $0.pairedAt < $1.pairedAt }) { try? SupportFiles.writePrivate(data, to: file) }
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

/// The pairing QR's contents (D79): macland://pair?v=1&n=<host name>&h=<addresses>&p=<port>&f=<fingerprint>&s=<secret>
/// (fingerprint and secret in base64url).
public enum PairingLink {
    public static func make(hostName: String, addresses: [String], port: UInt16, fingerprint: Data, secret: Data) -> String {
        var c = URLComponents()
        c.scheme = "macland"; c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "v", value: "1"), URLQueryItem(name: "n", value: hostName),
            URLQueryItem(name: "h", value: addresses.joined(separator: ",")), URLQueryItem(name: "p", value: "\(port)"),
            URLQueryItem(name: "f", value: base64url(fingerprint)), URLQueryItem(name: "s", value: base64url(secret)),
        ]
        return c.string ?? ""
    }

    public static func parse(_ link: String) -> (name: String, addresses: [String], port: UInt16, fingerprint: Data, secret: Data)? {
        guard let c = URLComponents(string: link), c.scheme == "macland", c.host == "pair" else { return nil }
        func q(_ k: String) -> String? { c.queryItems?.first { $0.name == k }?.value }
        guard q("v") == "1", let p = q("p").flatMap(UInt16.init), let f = q("f").flatMap(unbase64url), let s = q("s").flatMap(unbase64url),
              f.count == 32, s.count == 16 else { return nil }
        return (q("n") ?? "", (q("h") ?? "").split(separator: ",").map(String.init), p, f, s)
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func unbase64url(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    /// This Mac's IPv4 addresses on active interfaces (Wi-Fi and Ethernet first), for the QR.
    public static func localAddresses() -> [String] {
        var out: [(String, String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(p.pointee.ifa_flags)
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            out.append((String(cString: p.pointee.ifa_name), String(cString: host)))
        }
        return out.sorted { ($0.0.hasPrefix("en") ? 0 : 1, $0.0) < ($1.0.hasPrefix("en") ? 0 : 1, $1.0) }.map(\.1)
    }
}
