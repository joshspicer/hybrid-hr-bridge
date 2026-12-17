"""Reader for Apple PacketLogger .pklg files.

Record: u32 LE length (of what follows), u32 LE seconds, u32 LE microseconds, u8 type, payload.
Types (from Wireshark's packetlogger dissector, epan/dissectors/packet-packetlogger.c):
  0x00 HCI command, 0x01 HCI event, 0x02 ACL sent, 0x03 ACL received,
  0x08 SCO sent, 0x09 SCO received, 0xF8-0xFF notes/config (text).
"""
import struct, sys, datetime

TYPES = {0x00: 'CMD', 0x01: 'EVT', 0x02: 'ACL>', 0x03: 'ACL<', 0x08: 'SCO>', 0x09: 'SCO<',
         0x0B: 'ISO>', 0x0C: 'ISO<', 0xF8: 'NOTE?', 0xF9: 'NOTE?', 0xFA: 'POWER', 0xFB: 'CFG',
         0xFC: 'NOTE', 0xFD: 'NOTE', 0xFE: 'NOTE', 0xFF: 'NOTE'}


def records(path):
    data = open(path, 'rb').read()
    i, n = 0, 0
    while i + 4 <= len(data):
        (length,) = struct.unpack_from('<I', data, i)
        if length < 9 or i + 4 + length > len(data):
            break
        secs, usecs = struct.unpack_from('<II', data, i + 4)
        kind = data[i + 12]
        payload = data[i + 13:i + 4 + length]
        yield n, secs + usecs / 1e6, kind, payload
        i += 4 + length
        n += 1


def stamp(t):
    return datetime.datetime.fromtimestamp(t).strftime('%H:%M:%S.%f')[:-3]


if __name__ == '__main__':
    from collections import Counter
    c = Counter()
    first = last = None
    for n, t, k, p in records(sys.argv[1]):
        c[TYPES.get(k, hex(k))] += 1
        first = first or t
        last = t
        if k >= 0xF8 and len(sys.argv) > 2:
            print(n, stamp(t), p.decode('utf-8', 'replace')[:160])
    print(dict(c), stamp(first), '->', stamp(last))
