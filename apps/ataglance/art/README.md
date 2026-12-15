# Art sources

Run from `apps/ataglance`.

```bash
make art      # frame images, layouts, and every design as its own watch app (art/build.sh)
make bundle   # make art, then copy the designs into the iPhone app (WatchApps/)
```

- `layouts.py`: the layouts (face_0 … face_5, by number of status icons) for each design in `VARIANTS`,
  and `frames.json`, the frame images they use. Each design is its own watch app built from the same
  app.js, so a face never carries another design's layouts. To add a design, add it to `VARIANTS` and
  to `WatchFace.designs` in the iPhone app.
- `shapes.swift`: draws the frames at 4×; `hrtool icon` converts them to the watch's format.
- `icons.swift`: the status icons, which rarely change, so they're converted by hand:

```bash
swift art/icons.swift /tmp/out
for f in /tmp/out/*.png; do hrtool icon "$f" build/files/icons/$(basename "$f" .png) --size 20; done
```

Learned on the watch (fw VA0.0.3.0r.v21); `hrtool check` flags the first two:
- Layout node ids must stay small: a layout using id 39 or higher drew nothing at all.
- No regular expressions in app.js: the watch wouldn't start the face (it fell back to the default face).
- Text needs `"color": 3` (white); none is black, 2 is barely visible.
- The watch keeps an image by its name across reinstalls, so frames are named by kind and size
  (`pill72x24`). If a frame changes look but not size, give it a new kind name.
