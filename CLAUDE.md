# CLAUDE.md

Guidance for Claude Code in this repository. **Read [AGENTS.md](AGENTS.md) first**: it has the architecture, the rules (primary sources only, 400-line files, build and test before done) and the common tasks.

## Quick reference

```bash
# Protocol package: fast, runs on macOS, includes end-to-end tests against the simulated watch
cd FossilKit && swift test

# App build + tests (unit + Demo Mode UI test)
cd hybridHRBridge
xcodebuild test -project hybridHRBridge.xcodeproj -scheme hybridHRBridge \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# Custom-app CLI
cd FossilKit && swift run hrtool help
```

- **Demo Mode** (`-demoMode YES`, or *Try Demo Mode* on first launch) runs the whole app against `FossilSimulator`, so most work needs no hardware.
- **Dev server**: *Settings ▸ Developer ▸ Dev Server* in the app, or `-devServerToken <t>`. Then `hrtool install/json/status --phone http://<ip>:8080 --token <t>` or `curl -H "Authorization: Bearer <t>" …/logs`. This is the way to drive and observe the app on a real iPhone from the Mac.
- **Logs**: always on. `hrtool logs -f --packets` streams every decoded packet live, `hrtool diag` downloads a bundle, and `hrtool decode` reads it. See [docs/LOGGING.md](docs/LOGGING.md).
- **Real hardware**: follow [docs/E2E_TESTING.md](docs/E2E_TESTING.md). Raw activity files are saved to Documents/activity-raw for offline repro.

## Protocol pitfalls (all verified against Gadgetbridge)

- `VerifyPrivateKey` runs before each encrypted request (fresh randoms → fresh IV). `WatchSession.performEncrypted` does this; don't bypass it.
- Encrypted get: packet *n* uses IV + summand·n. The summand isn't fixed, so `FileEncryptedGetRequest` searches 0x1E–0x2F and falls back to a CRC-verified search.
- Encrypted put: every packet uses the same base IV.
- `.wapp` files are uploaded **raw** to 0x15FE: they already are a file container, so don't wrap them again.
- Configuration (0x0800) writes are encrypted; file versions come from DEVICE_INFO (0x0B00).
- Firmware ≥ 2.22 asks for on-watch confirmation after auth (`ConfirmOnDevice`, 30 s).
- iOS can't read other apps' notifications. The watch gets them via ANCS when the user enables *Share System Notifications*.
