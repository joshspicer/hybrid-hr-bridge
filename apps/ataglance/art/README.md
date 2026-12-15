# Art sources

Run from `apps/ataglance`. Swift scripts draw the face's images as PNGs; `hrtool icon` converts them to
the watch's RLE format. `layouts.py` writes the six layouts (face_0 … face_5, by number of status icons). Each design in
`layouts.VARIANTS` is built as its own watch app (`art/variants.sh`) from the same app.js, so a face
never carries another design's layouts; to add one, add a variant there and to `WatchFace.designs`.

```bash
swift art/icons.swift /tmp/out      # icAlarm.png, icFocus.png, … at 80×80
for f in /tmp/out/*.png; do hrtool icon "$f" build/files/icons/$(basename "$f" .png) --size 20; done
python3 art/layouts.py              # layouts of the default design + art/frames.json (frame sizes)
swift art/shapes.swift /tmp/out     # every frame in frames.json at 4×, then convert each at its size:
python3 -c 'import json,subprocess
for f in json.load(open("art/frames.json")): subprocess.run(["hrtool","icon","/tmp/out/%s.png"%f["name"],"build/files/icons/"+f["name"],"--size","%dx%d"%(f["w"],f["h"])],check=True)'
make bundle                         # every design (layouts.VARIANTS) as its own .wapp, copied into the iPhone app
```

Learned on the watch (fw VA0.0.3.0r.v21); `hrtool check` flags the first two:
- Layout node ids must stay small: a layout using id 39 or higher drew nothing at all. `layouts.py` numbers
  nodes 0, 1, 2…
- No regular expressions in app.js: the watch wouldn't start the face (it fell back to the default face).
- Text needs `"color": 3` (white); none is black, 2 is barely visible.
