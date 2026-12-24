# App icons

Every app has one big drawing, `apps/NAME/packaging/NAME.svg` (128), and in `packaging/icons/` one drawing for each
small size. A big drawing shrunk to 22 pixels puts almost no edge on a whole pixel, and that is what makes an icon look
blurry in a panel. So each size is drawn on its own pixels, with fewer things in it the smaller it gets.

| File | Goes to `hicolor/` | Shown |
|---|---|---|
| `icons/16.svg`, `22`, `24`, `32`, `36`, `48`, `64` | `16x16/apps` … `64x64/apps` | menus, panels, title bars, launchers |
| `icons/scalable.svg` | `scalable/apps` | every other size; drawn for 40, RyOS's dock |
| `NAME.svg` | `96x96`, `128x128`, `256x256` | big, and in the app's own About |

    icons/draw.py        # writes the small sizes of all apps, also into ../lull and ../tape
    icons/install.sh     # puts the icons of these apps into ~/.local/share/icons (no sudo)

After a change, look at every size enlarged, on dark and on light, and drawn by both Qt and librsvg: KDE uses the
one, our apps the other. KDE shows the 22 drawing at 24 too, because it takes the first folder within 2 pixels.
