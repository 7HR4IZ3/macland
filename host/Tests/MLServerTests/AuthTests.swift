import CryptoKit
import MLProtocol
import XCTest
@testable import MLServer

// Pairing and device authentication (D79), without a network.
final class AuthTests: XCTestCase {
    let fingerprint = Data(repeating: 7, count: 32)

    func paired() -> (Authenticator, P256.Signing.PrivateKey) {
        let a = Authenticator(fingerprint: fingerprint, file: nil)
        let secret = a.openPairing()
        let key = P256.Signing.PrivateKey()
        var h = MLHello(); h.deviceID = "phone-1"
        h.pair.secret = secret; h.pair.publicKey = key.publicKey.x963Representation; h.pair.deviceName = "Phone"
        XCTAssertEqual(a.check(h), .paired)
        return (a, key)
    }

    func signed(_ key: P256.Signing.PrivateKey, device: String = "phone-1", at t: Date = Date(), fingerprint fp: Data? = nil) -> MLHello {
        var h = MLHello(); h.deviceID = device
        h.authTimeMs = UInt64(t.timeIntervalSince1970 * 1000)
        h.authSignature = try! key.signature(for: DeviceAuth.message(fingerprint: fp ?? fingerprint, deviceID: device, timeMs: h.authTimeMs)).derRepresentation
        return h
    }

    func testPairingThenSignedHellos() {
        let (a, key) = paired()
        XCTAssertFalse(a.pairingOpen)                                  // one use
        let h = signed(key)
        XCTAssertEqual(a.check(h), .ok)
        XCTAssertEqual(a.check(h), .badSignature)                      // the same Hello twice: replay
        XCTAssertEqual(a.check(signed(key, at: Date().addingTimeInterval(-600))), .badSignature)   // clock
        XCTAssertEqual(a.check(signed(P256.Signing.PrivateKey())), .badSignature)                 // another key
        XCTAssertEqual(a.check(signed(key, fingerprint: Data(repeating: 9, count: 32))), .badSignature)   // signed for another host
        XCTAssertEqual(a.check(signed(key, device: "phone-2")), .unpaired)
        XCTAssertTrue(a.revoke("phone-1"))
        XCTAssertEqual(a.check(signed(key)), .unpaired)
    }

    func testPairingSecretMustMatchAndBeFresh() {
        let a = Authenticator(fingerprint: fingerprint, file: nil)
        let key = P256.Signing.PrivateKey()
        var h = MLHello(); h.deviceID = "x"; h.pair.publicKey = key.publicKey.x963Representation
        h.pair.secret = Data(repeating: 1, count: 16)
        XCTAssertEqual(a.check(h), .badSecret)                         // no window open
        let secret = a.openPairing(seconds: 120)
        XCTAssertEqual(a.check(h), .badSecret)                         // wrong secret
        h.pair.secret = secret
        XCTAssertEqual(a.check(h, now: Date().addingTimeInterval(200)), .badSecret)   // expired
        h.pair.publicKey = Data([4, 1, 2])
        XCTAssertEqual(a.check(h), .badSecret)                         // not a P-256 key
    }

    func testPairingLinkRoundTrip() throws {
        let secret = Data((0..<16).map { UInt8($0 * 13) })
        let link = PairingLink.make(hostName: "Studio Mac", addresses: ["192.168.1.5", "10.0.0.2"], port: 7420, fingerprint: fingerprint, secret: secret)
        let p = try XCTUnwrap(PairingLink.parse(link))
        XCTAssertEqual(p.name, "Studio Mac"); XCTAssertEqual(p.addresses, ["192.168.1.5", "10.0.0.2"]); XCTAssertEqual(p.port, 7420)
        XCTAssertEqual(p.fingerprint, fingerprint); XCTAssertEqual(p.secret, secret)
        XCTAssertNil(PairingLink.parse("https://example.com/pair?v=1"))
    }

    /// Shared vectors: client/shared-core PairingTest checks the same bytes, so both sides agree.
    func testSharedVectors() throws {
        let fp = Data(0..<32)
        let msg = DeviceAuth.message(fingerprint: fp, deviceID: "sim-1", timeMs: 0x0102030405060708)
        XCTAssertEqual(msg.map { String(format: "%02x", $0) }.joined(),
            "6d61636c616e642d617574682d763100000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f73696d2d31000102030405060708")
        let link = PairingLink.make(hostName: "Studio Mac", addresses: ["192.168.1.5", "10.0.0.2"], port: 7421, fingerprint: fp, secret: Data(100..<116))
        XCTAssertEqual(link, "macland://pair?v=1&n=Studio%20Mac&h=192.168.1.5,10.0.0.2&p=7421&f=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&s=ZGVmZ2hpamtsbW5vcHFycw")
    }

    /// Paired devices survive a restart (the file was written with ISO-8601 dates and read without them).
    func testDevicesSurviveReload() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macland-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let a = Authenticator(fingerprint: fingerprint, file: file)
        let key = P256.Signing.PrivateKey()
        var h = MLHello(); h.deviceID = "phone-1"
        h.pair.secret = a.openPairing(); h.pair.publicKey = key.publicKey.x963Representation; h.pair.deviceName = "Phone"
        XCTAssertEqual(a.check(h), .paired)
        let b = Authenticator(fingerprint: fingerprint, file: file)
        XCTAssertEqual(b.devices["phone-1"]?.name, "Phone")
        XCTAssertEqual(b.devices["phone-1"]?.publicKey, key.publicKey.x963Representation)
    }
}
