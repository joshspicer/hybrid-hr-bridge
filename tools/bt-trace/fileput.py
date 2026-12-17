"""Reassemble Fossil file puts (FilePutRequest: header on 0003, data on 0004) from a .pklg, for one link.
Usage: fileput.py trace.pklg 0x0401 <file handle hex, e.g. 0c00>  -> writes put-<handle>-<n>.bin"""
import sys, struct
sys.path.insert(0, __file__.rsplit('/', 1)[0])
from pklg import records
path, link, want = sys.argv[1], int(sys.argv[2], 16), sys.argv[3].lower()
frag = {}; cur = None; buf = b''; count = 0
for n, t, k, p in records(path):
    if k != 0x02 or len(p) < 4: continue
    hf, ln = struct.unpack_from('<HH', p); h, pb = hf & 0xFFF, (hf >> 12) & 3
    if h != link: continue
    body = p[4:4 + ln]
    frag[h] = body if pb in (0, 2) else frag.get(h, b'') + body
    b = frag[h]
    if len(b) < 4: continue
    l2, cid = struct.unpack_from('<HH', b)
    if len(b) < 4 + l2 or cid != 4: continue
    pdu = b[4:4 + l2]; frag[h] = b''
    op, ah = pdu[0], struct.unpack_from('<H', pdu, 1)[0] if len(pdu) >= 3 else 0
    v = pdu[3:]
    if op == 0x12 and ah == 0x0045 and v[:1] == b'\x03':
        cur = '%02x%02x' % (v[2], v[1]); buf = b''
    elif op == 0x52 and ah == 0x0048 and cur:
        buf += v[1:]   # first byte: packet sequence
    elif op == 0x12 and ah == 0x0045 and v[:1] == b'\x04' and cur:
        if cur == want:
            out = f'put-{cur}-{count}.bin'; open(out, 'wb').write(buf); print(out, len(buf)); count += 1
        cur = None
