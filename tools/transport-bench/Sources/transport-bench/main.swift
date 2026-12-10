// transport-bench (macOS CLI)
//
//   transport-bench server [--port 0] [--out results.md]   TLS server, advertised over Bonjour
//   transport-bench client [--host H --port P]             client; finds the server via Bonjour by default
//   transport-bench loopback [--out results.md]            server + client in one process
//
// The server's self-signed certificate is generated once with /usr/bin/openssl into
// tools/transport-bench/.cert/ (git-ignored); the client pins its SHA-256 from the Bonjour TXT record.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var args = Array(CommandLine.arguments.dropFirst())
let mode = args.isEmpty ? "loopback" : args.removeFirst()
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let toolDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let outFile = option("--out")
var reports: [String] = []

func writeOut() {
    guard let outFile else { return }
    try? reports.joined(separator: "\n\n").appending("\n").write(toFile: outFile, atomically: true, encoding: .utf8)
    print("wrote \(outFile)")
}

func makeIdentity() throws -> URL {
    let dir = toolDir.appendingPathComponent(".cert")
    let p12 = dir.appendingPathComponent("server.p12")
    if FileManager.default.fileExists(atPath: p12.path) { return p12 }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func run(_ a: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = a
        p.currentDirectoryURL = dir
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "openssl", code: Int(p.terminationStatus)) }
    }
    try run(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", "key.pem"])
    try run(["req", "-new", "-x509", "-key", "key.pem", "-out", "cert.pem", "-days", "365", "-subj", "/CN=macland-bench"])
    try run(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "server.p12", "-passout", "pass:bench"])
    return p12
}

func startServer(port: UInt16) throws -> BenchServer {
    let server = try BenchServer(port: port, p12: try makeIdentity(), passphrase: "bench")
    server.onReport = { text in
        if text.hasPrefix("### ") { reports.append(text); writeOut() }
    }
    server.start()
    return server
}

switch mode {
case "server":
    let server = try startServer(port: UInt16(option("--port") ?? "0") ?? 0)
    _ = server
    print("waiting for clients (Ctrl-C to stop)")
    dispatchMain()

case "client":
    let client = BenchClient(device: Host.current().localizedName ?? "Mac")
    client.onFinish = { _ in exit(0) }
    client.run(host: option("--host"), port: option("--port").flatMap { UInt16($0) })
    dispatchMain()

case "loopback":
    let server = try startServer(port: 0)
    _ = server
    let client = BenchClient(device: "Mac loopback (\(Host.current().localizedName ?? "Mac"))")
    client.log = { print("client: \($0)") }
    client.onFinish = { text in
        if reports.isEmpty { reports.append(text); writeOut() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { client.run() }
    dispatchMain()

default:
    print("usage: transport-bench server|client|loopback [options]")
    exit(2)
}
