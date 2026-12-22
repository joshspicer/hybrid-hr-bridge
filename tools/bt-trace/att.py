"""Decode a .pklg: LE connections, L2CAP, ATT (with handle->UUID map from discovery) and SMP.

Usage: att.py trace.pklg [--all]   (default prints only links to the watch and connection events)
Sources: Bluetooth Core 5.4 Vol 4 Part E 7.7 (HCI events), Vol 3 Part F 3.4 (ATT PDUs),
Vol 3 Part H 3.3 (SMP), Apple ANCS spec (UUIDs below).
Keys, randoms and LTKs are never printed.
"""
import struct, sys, uuid, datetime
sys.path.insert(0, __file__.rsplit('/', 1)[0])
from pklg import records

def wall(t):  # PacketLogger stores local wall time as if UTC
    return datetime.datetime.utcfromtimestamp(t).strftime('%H:%M:%S.%f')[:-3]

NAMES = {
    '7905f431-b5ce-4e99-a40f-4b1e122d00d0': 'ANCS service',
    '9fbf120d-6301-42d9-8c58-25e699a21dbd': 'ANCS Notification Source',
    '69d1d8f3-45e1-49a8-9821-9bbdfdaad9d9': 'ANCS Control Point',
    '22eac6e9-24d6-4bb5-be44-b36ace7c7bfb': 'ANCS Data Source',
    '89d3502b-0f36-433a-8ef4-c502ad55f8dc': 'AMS service',
    '3ef1c7ae-7a4c-4a77-8e5e-4c04c2c8b2c6': '?',
    '3dda0001-957f-7d4a-34a6-74696673696d': 'Fossil service',
    '0x1800': 'GAP', '0x1801': 'GATT', '0x2a05': 'Service Changed', '0x2902': 'CCCD',
    '0x2800': 'Primary Service', '0x2801': 'Secondary Service', '0x2803': 'Characteristic',
    '0x2a00': 'Device Name', '0x2a01': 'Appearance', '0x180a': 'Device Information', '0x180f': 'Battery',
    '0x2a19': 'Battery Level', '0x2b29': 'Client Supported Features', '0x2b2a': 'Database Hash',
    '0x2b3a': 'Server Supported Features', '0x1805': 'Current Time', '0x2a2b': 'Current Time',
    '0x2a0f': 'Local Time Info', '0x2aa6': 'Central Address Resolution',
}
for i in range(1, 9):
    NAMES['3dda000%d-957f-7d4a-34a6-74696673696d' % i] = 'Fossil 000%d' % i

def u(b):
    if len(b) == 2: return '0x%04x' % struct.unpack('<H', b)[0]
    return str(uuid.UUID(bytes=b[::-1]))

def name(x): return NAMES.get(x, x)

ATT = {0x01: 'Error', 0x02: 'MTU Req', 0x03: 'MTU Rsp', 0x04: 'Find Info Req', 0x05: 'Find Info Rsp',
       0x06: 'Find By Type Value Req', 0x07: 'Find By Type Value Rsp', 0x08: 'Read By Type Req',
       0x09: 'Read By Type Rsp', 0x0A: 'Read Req', 0x0B: 'Read Rsp', 0x0C: 'Read Blob Req', 0x0D: 'Read Blob Rsp',
       0x10: 'Read By Group Type Req', 0x11: 'Read By Group Type Rsp', 0x12: 'Write Req', 0x13: 'Write Rsp',
       0x16: 'Prepare Write Req', 0x17: 'Prepare Write Rsp', 0x18: 'Execute Write Req', 0x19: 'Execute Write Rsp',
       0x1B: 'Notification', 0x1D: 'Indication', 0x1E: 'Confirmation', 0x52: 'Write Cmd', 0x20: 'Read Multiple Var Req',
       0x23: 'Multiple Handle Value Ntf'}
ERR = {1: 'Invalid Handle', 2: 'Read Not Permitted', 3: 'Write Not Permitted', 5: 'Insufficient Authentication',
       6: 'Request Not Supported', 0x0A: 'Attribute Not Found', 0x0E: 'Unlikely Error', 0x0F: 'Insufficient Encryption',
       0x0C: 'Insufficient Encryption Key Size', 0x08: 'Insufficient Authorization', 0x0D: 'Invalid Attribute Value Length'}
SMP = {1: 'Pairing Request', 2: 'Pairing Response', 3: 'Pairing Confirm', 4: 'Pairing Random', 5: 'Pairing Failed',
       6: 'Encryption Information (LTK)', 7: 'Central Identification', 8: 'Identity Information (IRK)',
       9: 'Identity Address Information', 0x0A: 'Signing Information', 0x0B: 'Security Request',
       0x0C: 'Pairing Public Key', 0x0D: 'Pairing DHKey Check'}
SECRET_SMP = {3, 4, 6, 7, 8, 0x0A, 0x0C, 0x0D}

def main(path, show_all):
    conns = {}           # handle -> peer address string
    peers_db = {}        # (handle, side) -> {attr handle: uuid name}; side 'phone' = phone is server
    by_addr = {}         # peer address -> its attribute names (iOS caches a bonded peer's GATT across links)
    pending = {}         # handle -> last request from each direction (for responses)
    frag = {}            # (handle, dir) -> bytes being reassembled
    watch_handles = set()
    for n, t, k, p in records(path):
        ts = wall(t)
        if k == 0x01 and len(p) >= 2:  # HCI event
            code, plen = p[0], p[1]
            if code == 0x3E:
                sub = p[2]
                if sub in (0x01, 0x0A, 0x29):
                    status, h, role, atype = p[3], struct.unpack_from('<H', p, 4)[0], p[6], p[7]
                    addr = ':'.join('%02X' % b for b in p[8:14][::-1])
                    conns[h] = addr
                    if status == 0:  # connection handles are reused: don't carry another device's names over
                        peers_db[(h, 'peer')] = by_addr.setdefault(addr, {})
                        peers_db[(h, 'phone')] = {}
                        frag.pop((h, '>'), None); frag.pop((h, '<'), None)
                    print(f'{n:6} {ts} LE Connection Complete status={status:#x} handle={h:#06x} role={"central" if role == 0 else "peripheral"} peer={addr} type={atype}')
                elif sub == 0x03 and show_all:
                    st, h, iv, lat, to = struct.unpack_from('<BHHHH', p, 3)
                    print(f'{n:6} {ts} LE Conn Update handle={h:#06x} interval={iv*1.25}ms latency={lat} timeout={to*10}ms')
            elif code == 0x05:
                st, h, reason = struct.unpack_from('<BHB', p, 2)
                print(f'{n:6} {ts} Disconnection Complete handle={h:#06x} reason={reason:#x} ({conns.get(h)})')
            elif code == 0x59:  # Encryption Change v2 (Core 5.3+): status, handle, enabled, key size
                st, h, on = struct.unpack_from('<BHB', p, 2)
                print(f'{n:6} {ts} Encryption Change v2 handle={h:#06x} status={st:#x} enabled={on}')
            elif code == 0x0C:
                st, h, ver, mfr, sub = struct.unpack_from('<BHBHH', p, 2)
                print(f'{n:6} {ts} Remote Version handle={h:#06x} LMP={ver} company={mfr:#06x} subversion={sub:#06x}')
            elif code == 0x08:
                st, h, on = struct.unpack_from('<BHB', p, 2)
                print(f'{n:6} {ts} Encryption Change handle={h:#06x} status={st:#x} enabled={on}')
            elif code == 0x30:
                st, h = struct.unpack_from('<BH', p, 2)
                print(f'{n:6} {ts} Encryption Key Refresh handle={h:#06x} status={st:#x}')
        elif k == 0x00 and len(p) >= 3:  # HCI command
            op = struct.unpack_from('<H', p)[0]
            if op in (0x2019,):  # LE Enable Encryption (LTK not printed)
                h = struct.unpack_from('<H', p, 3)[0]
                print(f'{n:6} {ts} LE Enable Encryption handle={h:#06x} (phone as central)')
            elif op == 0x201A:
                h = struct.unpack_from('<H', p, 3)[0]
                print(f'{n:6} {ts} LE LTK Request Reply handle={h:#06x} (phone as peripheral, key not shown)')
            elif op == 0x201B:
                h = struct.unpack_from('<H', p, 3)[0]
                print(f'{n:6} {ts} LE LTK Request NEGATIVE Reply handle={h:#06x} (phone has no key for this peer)')
            elif op == 0x0406:
                h, r = struct.unpack_from('<HB', p, 3)
                print(f'{n:6} {ts} Disconnect command handle={h:#06x} reason={r:#x}')
        elif k == 0x3E and False:
            pass
        elif k in (0x02, 0x03) and len(p) >= 4:
            hf, ln = struct.unpack_from('<HH', p)
            h, pb = hf & 0x0FFF, (hf >> 12) & 3
            d = '>' if k == 0x02 else '<'   # > phone sends, < phone receives
            body = p[4:4 + ln]
            key = (h, d)
            if pb in (0, 2):
                frag[key] = body
            else:
                frag[key] = frag.get(key, b'') + body
            buf = frag[key]
            if len(buf) < 4: continue
            l2len, cid = struct.unpack_from('<HH', buf)
            if len(buf) < 4 + l2len: continue
            pdu = buf[4:4 + l2len]
            frag[key] = b''
            line = decode(h, d, cid, pdu, peers_db)
            addr = conns.get(h, '?')
            if line and (show_all or h in WATCH):
                print(f'{n:6} {ts} [{h:#06x} {"phone->peer" if d == ">" else "peer->phone"}] {line}')
    print('connections seen:', {hex(h): a for h, a in conns.items()})
    for key, db in peers_db.items():
        if key[0] in WATCH or show_all:
            print('GATT handles', hex(key[0]), key[1], {hex(a): v for a, v in sorted(db.items())})

WATCH = set()

def decode(h, d, cid, pdu, peers_db):
    if cid == 0x0006:
        op = pdu[0]
        nm = SMP.get(op, hex(op))
        extra = '' if op in SECRET_SMP else ' ' + pdu[1:].hex()
        if op == 0x0B: extra = f' auth={pdu[1]:#04x}'
        if op in (1, 2):
            io, oob, auth, mk, ik, rk = pdu[1:7]
            extra = f' io={io} oob={oob} auth={auth:#04x}(bond={auth&3} mitm={auth>>2&1} sc={auth>>3&1}) maxkey={mk} initKeys={ik:#x} respKeys={rk:#x}'
        if op == 5: extra = f' reason={pdu[1]:#x}'
        return f'SMP {nm}{extra}'
    if cid == 0x0005:
        return f'L2CAP signalling code={pdu[0]:#x} {pdu[1:].hex()}'
    if cid != 0x0004:
        return f'L2CAP cid={cid:#06x} len={len(pdu)}'
    op = pdu[0]
    nm = ATT.get(op, hex(op))
    # Which side is the GATT server for this PDU: requests go client->server.
    server = None
    if op in (0x02, 0x04, 0x06, 0x08, 0x0A, 0x0C, 0x10, 0x12, 0x16, 0x18, 0x52, 0x20, 0x1E):
        server = 'peer' if d == '>' else 'phone'
    elif op in (0x01, 0x03, 0x05, 0x07, 0x09, 0x0B, 0x0D, 0x11, 0x13, 0x17, 0x19, 0x1B, 0x1D, 0x23):
        server = 'phone' if d == '>' else 'peer'
    db = peers_db.setdefault((h, server), {})
    def an(a): return f'{a:#06x}' + (f'({db[a]})' if a in db else '')
    body = pdu[1:]
    if op == 0x01:
        req, a, e = struct.unpack_from('<BHB', body)
        return f'ATT Error for {ATT.get(req, hex(req))} handle {an(a)}: {ERR.get(e, hex(e))}  [server={server}]'
    if op in (0x02, 0x03):
        return f'ATT {nm} mtu={struct.unpack_from("<H", body)[0]}'
    if op in (0x04, 0x08, 0x10):
        s, e = struct.unpack_from('<HH', body)
        return f'ATT {nm} {s:#06x}-{e:#06x}' + (f' type={name(u(body[4:]))}' if op != 0x04 else '') + f'  [server={server}]'
    if op == 0x11:
        ln = body[0]; out = []
        for i in range(1, len(body), ln):
            s, e = struct.unpack_from('<HH', body, i); uu = name(u(body[i + 4:i + ln]))
            db[s] = uu; out.append(f'{s:#06x}-{e:#06x} {uu}')
        return f'ATT {nm}: ' + '; '.join(out) + f'  [server={server}]'
    if op == 0x09:
        ln = body[0]; out = []
        for i in range(1, len(body), ln):
            a = struct.unpack_from('<H', body, i)[0]; v = body[i + 2:i + ln]
            if ln in (7, 21):  # characteristic declaration: props, value handle, uuid
                props, vh = v[0], struct.unpack_from('<H', v, 1)[0]; uu = name(u(v[3:]))
                db[vh] = uu; out.append(f'{vh:#06x} {uu} props={props:#04x}')
            else:
                out.append(f'{an(a)}={v.hex()}')
        return f'ATT {nm}: ' + '; '.join(out) + f'  [server={server}]'
    if op == 0x05:
        fmt = body[0]; ln = 4 if fmt == 1 else 18; out = []
        for i in range(1, len(body), ln):
            a = struct.unpack_from('<H', body, i)[0]; uu = name(u(body[i + 2:i + ln]))
            if a not in db or uu == 'CCCD': db[a] = uu if uu != 'CCCD' else f'CCCD of {db.get(a - 1, "?")}'
            out.append(f'{a:#06x} {uu}')
        return f'ATT {nm}: ' + '; '.join(out) + f'  [server={server}]'
    if op in (0x0A, 0x0C):
        a = struct.unpack_from('<H', body)[0]
        return f'ATT {nm} {an(a)}  [server={server}]'
    if op in (0x12, 0x52, 0x1B, 0x1D, 0x16):
        a = struct.unpack_from('<H', body)[0]; v = body[2:]
        desc = ''
        if db.get(a, '').startswith('CCCD') and len(v) == 2:
            val = struct.unpack('<H', v)[0]; desc = {0: ' (off)', 1: ' (NOTIFY on)', 2: ' (INDICATE on)'}.get(val, '')
        shown = v.hex() if len(v) <= 40 else v[:40].hex() + f'… ({len(v)} bytes)'
        return f'ATT {nm} {an(a)} = {shown}{desc}  [server={server}]'
    if op in (0x0B, 0x0D):
        return f'ATT {nm} {body[:40].hex()}  [server={server}]'
    return f'ATT {nm} {body[:40].hex()}  [server={server}]'

if __name__ == '__main__':
    show_all = '--all' in sys.argv
    for a in sys.argv[2:]:
        if a.startswith('0x'): WATCH.add(int(a, 16))
    main(sys.argv[1], show_all)
