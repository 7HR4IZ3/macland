import MLHostCore
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var model: HostModel
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let p = model.pairing { pairing(p) }
            Divider()
            devices
            Divider()
            permissions
            Divider()
            HStack {
                if let s = model.status, !s.excluded.isEmpty {
                    Text("\(s.excluded.count) apps never streamed").font(.caption).foregroundStyle(.secondary)
                        .help(s.excluded.joined(separator: "\n"))
                }
                Spacer()
                Button("Quit") { model.quit() }.keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("MACLand Host").font(.headline)
                Spacer()
                Circle().fill(dotColor).frame(width: 8, height: 8)
            }
            Text(model.headline).font(.subheadline).foregroundStyle(.secondary)
            if let s = model.status, s.windows > 0, !s.paused {
                Text(s.apps.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Button(model.status?.paused == true ? "Resume streaming" : "Pause streaming") { model.togglePause() }
                    .disabled(model.host == nil)
                Button("Pair a headset…") { model.pair() }.disabled(model.host == nil)
            }
        }
    }

    private var dotColor: Color {
        guard let s = model.status, model.problem == nil else { return .orange }
        if s.paused { return .yellow }
        return s.streaming ? .red : (s.connected.isEmpty ? .secondary : .green)
    }

    private func pairing(_ p: (link: String, qr: NSImage, until: Date)) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: p.qr).interpolation(.none).resizable().frame(width: 180, height: 180)
                .padding(8).background(.white, in: RoundedRectangle(cornerRadius: 8))
            let left = max(0, Int(p.until.timeIntervalSince(model.now)))
            Text("Scan with MACLand on your phone · \(left / 60):\(String(format: "%02d", left % 60))")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                copy("Copy link", p.link)
                copy("Copy simulator command", "./gradlew :desktop-sim:run --args=\"--pair '\(p.link)'\"")
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity)
    }

    /// Puts `text` on the clipboard, for pairing the desktop simulator or a phone without scanning.
    private func copy(_ title: String, _ text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = title
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == title { copied = nil } }
        } label: {
            Text(copied == title ? "Copied" : title).foregroundStyle(.tint)
        }
        .buttonStyle(.plain)
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Headsets").font(.caption).foregroundStyle(.secondary)
            if let s = model.status, !s.devices.isEmpty {
                ForEach(s.devices, id: \.id) { d in
                    HStack {
                        Circle().fill(s.connected.contains(d.id) ? Color.green : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                        Text(d.name.isEmpty ? String(d.id.prefix(12)) : d.name).lineLimit(1)
                        Spacer()
                        Button { model.remove(d.id) } label: { Text("Remove").foregroundStyle(.tint) }.buttonStyle(.plain).font(.caption)
                    }
                }
            } else {
                Text("None paired yet").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Permissions").font(.caption).foregroundStyle(.secondary)
            permission("Accessibility", ok: model.accessibility, pane: "Privacy_Accessibility")
            permission("Screen Recording", ok: model.status?.pixelsAllowed ?? false, pane: "Privacy_ScreenCapture")
        }
    }

    private func permission(_ name: String, ok: Bool, pane: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(name)
            Spacer()
            if !ok { Button { model.openSettings(pane) } label: { Text("Open Settings").foregroundStyle(.tint) }.buttonStyle(.plain).font(.caption) }
        }
    }
}
