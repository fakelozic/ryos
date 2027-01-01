# Ember, the icon theme of RyOS

Folders, files, devices, badges and the signs in dialogs: 190 drawings, one for each icon, shown at every size from 16 to
256. An icon doesn't change when it gets smaller. Links give them their other names, about 2,200 in all, among them
every file type in `/usr/share/mime`. Toolbar and panel symbols and the icons of other programs come from Papirus or
Breeze, whichever is there.

    icons/theme/install.sh --use     # draws it into ~/.local/share/icons/Ember and switches the desktop to it
    icons/theme/check.py THEME       # is it whole, and does it take no name that isn't its own
    icons/theme/look.py THEME a.png 22 4 qt    # every icon at 22, four times as large, as KDE draws it

`Ember-Muted` is the same with quiet colours: a grey folder, and olive, clay, moss, sea, rose and purple with little colour in
them. It belongs to the colour choice "Muted" in Settings, which switches to it and back. `build.py` makes it when the
folder has that name.

It needs python3 and python3-shapely; `check.py` and `look.py` also cairo, numpy and librsvg, and PyQt6 for `qt`. Run
`install.sh` again after an update of Papirus or Breeze, because the folder `others/` links to their symbols.

| File | What is in it |
|---|---|
| `draw.py` | colours, the house corner, gradients, whole pixels |
| `glyphs.py`, `signs.py` | the symbols on folders and pages, with hand-set pixels for 7 to 10 |
| `icons.py`, `things.py` | the drawings |
| `kinds.py` | which icon is which drawing in which colour, its other names, and the drawing for each file type |
| `flat.py` | cuts the shapes where a drawing asks for a clip |
| `build.py` | writes the theme |

Two things that are easy to get wrong:

- **KDE shortens names inside one theme before it asks the next.** Looking for `audio-volume-high` it tries
  `audio-volume`, `audio` and then `audio-x-generic`, so a theme with a picture for sound files turns the volume button
  into a record. `others/` holds links to the desktop's own symbol for each name Ember would answer wrongly that way.
- **Qt draws no clip paths**, and KDE draws with Qt. It also leaves a hair along sides that lie on one another when it
  enlarges a picture. `flat.py` takes care of both, so a drawing may use `K.clip` freely.
