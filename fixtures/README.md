# fixtures

Shared test data for both sides (D82, D96, D97).

| Folder | What |
| --- | --- |
| `golden/<version>/` | Encoded protocol messages from each released protocol version, plus `manifest.json` (message type per file). CI checks that the current schemas still decode and re-encode them byte for byte. **Never edit an existing version's files**; add a new folder for a new version. |
| `frames/v1.txt` | Frame and compressed-snapshot test vectors shared by the Kotlin and Swift framing tests. |
| `ax/` | Scrubbed accessibility dumps from `tools/ax-explorer`, replayed by the mock host. **Check dumps for personal content** (file names, messages, email subjects) before committing; raw dumps live in the git-ignored `ax-dumps/`. |

```sh
pip install grpcio-tools
python tools/proto-check/check.py            # compile schemas + check golden fixtures
python tools/proto-check/check.py --write    # write fixtures for the current version (new versions only)
```
