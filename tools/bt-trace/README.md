# Bluetooth trace decoders

Python 3 readers for Apple PacketLogger `.pklg` captures (iPhone: install Apple's Bluetooth logging
profile, then PacketLogger ▸ File ▸ New iOS Trace with the phone plugged in). Findings made with them:
[docs/ANCS_TRACE_FINDINGS.md](../../docs/ANCS_TRACE_FINDINGS.md).

| Script | Does |
|---|---|
| `pklg.py trace.pklg [notes]` | Record counts by type and time range; with `notes`, prints PacketLogger's text notes |
| `att.py trace.pklg [--all] [0x0401 …]` | LE connections, encryption, remote version, L2CAP signalling, SMP and ATT, naming handles from the discovery it sees (ANCS, AMS, Fossil, CTS). `--all` for every link, else only the handles given |
| `fileput.py trace.pklg 0x0401 0c00` | Reassembles Fossil file puts (header on 0003, data on 0004) for one file handle, e.g. the notification filter 0x0C00, into `put-0c00-N.bin` |

Notes:
- Timestamps: PacketLogger stores local wall time as if it were UTC, so `att.py` prints it with `utcfromtimestamp`.
- Handle numbers (0x0401…) are per capture: find the watch by its traffic on the Fossil service or its address.
- Traces hold notification text and other personal data, and the device notes hold bonding keys. Keep
  `.pklg` files out of the repo. The decoders never print SMP keys or randoms.
- Encrypted Fossil requests (configuration 0x0800 and others) can't be read from a trace; plain file puts can.
