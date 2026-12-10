#!/usr/bin/env python3
"""Compile the protocol schemas and check the golden fixtures still decode (D96).

Usage:
  python tools/proto-check/check.py            # check
  python tools/proto-check/check.py --write    # (re)write fixtures for the current version
Needs: pip install grpcio-tools
"""
import json, pathlib, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
PROTO = ROOT / "proto"
GOLDEN = ROOT / "fixtures" / "golden"
CURRENT = "v1.0"


def compile_protos(out: pathlib.Path) -> None:
    files = sorted(str(p.relative_to(PROTO)) for p in PROTO.glob("macland/v1/*.proto"))
    subprocess.run([sys.executable, "-m", "grpc_tools.protoc", f"-I{PROTO}", f"--python_out={out}", *files],
                   check=True)
    sys.path.insert(0, str(out))


def examples():
    from macland.v1 import node_pb2 as n, window_pb2 as w, lanes_pb2 as l, action_pb2 as a, session_pb2 as s
    button = n.Node(id=412, kind=n.KIND_BUTTON, flags=0, actions=n.NODE_ACTION_PRESS, label="Send",
                    x=12, y=8, w=64, h=24, child_count=0, style=3)
    return {
        "node_button": (n.Node, button),
        "patch_toggle": (l.PatchLane, l.PatchLane(patch=w.Patch(
            window_id=12345, base_rev=7, rev=8,
            ops=[w.Op(update=n.Node(id=412, flags=n.NODE_FLAG_CHECKED))]))),
        "action_press": (l.ActionLane, l.ActionLane(action=a.Action(
            seq=55, window_id=12345, node=412, rev=7, type=a.ACTION_TYPE_PRESS))),
        "control_hello": (l.ControlLane, l.ControlLane(hello=s.Hello(
            protocol=s.ProtocolVersion(major=1, minor=0), app_version="0.0.0", device_id="test-device",
            capabilities=[s.CAPABILITY_STYLES, s.CAPABILITY_PIXEL_PATCHES], pixels_per_degree=10.0,
            locale="en"))),
        "snapshot_small": (l.SnapshotLane, l.SnapshotLane(snapshot=w.Snapshot(window_id=12345, rev=1, nodes=[
            n.Node(id=1, kind=n.KIND_WINDOW, label="Notes", w=600, h=500, child_count=2),
            button,
            n.Node(id=413, kind=n.KIND_TEXT, text="Hello there", x=12, y=40, w=200, h=18),
        ]))),
    }


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        compile_protos(pathlib.Path(tmp))
        ex = examples()
        if "--write" in sys.argv:
            d = GOLDEN / CURRENT
            d.mkdir(parents=True, exist_ok=True)
            manifest = {}
            for name, (cls, msg) in ex.items():
                data = msg.SerializeToString()
                (d / f"{name}.bin").write_bytes(data)
                manifest[name] = {"type": cls.DESCRIPTOR.full_name, "bytes": len(data)}
            (d / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
            print(f"wrote {len(ex)} fixtures to {d}")
            return 0

        from google.protobuf import symbol_database
        db = symbol_database.Default()
        failures = 0
        for version_dir in sorted(p for p in GOLDEN.iterdir() if p.is_dir()):
            manifest = json.loads((version_dir / "manifest.json").read_text())
            for name, info in manifest.items():
                data = (version_dir / f"{name}.bin").read_bytes()
                msg = db.GetSymbol(info["type"])()
                msg.ParseFromString(data)
                if msg.SerializeToString() != data:
                    print(f"FAIL {version_dir.name}/{name}: re-encode differs")
                    failures += 1
                else:
                    print(f"ok   {version_dir.name}/{name} ({len(data)} B)")
        return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
