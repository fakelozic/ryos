# App icons

Every app has ONE drawing, `apps/NAME/packaging/NAME.svg` (128). It goes to `hicolor/scalable/apps` and is shown at every
size: in the dock, in the menu, in a title bar. There were simpler drawings for the small sizes once. They were a little
sharper there, but an icon that changes when it grows, or that looks different in two places, is taken for two.

    icons/install.sh     # puts the icons of these apps into ~/.local/share/icons (no sudo)

So a drawing has to work small: after a change, look at it at 16, 22, 32, 48 and 128, on dark and on light, and drawn by
both Qt and librsvg: KDE uses the one, our apps the other. No clip paths, masks or filters: Qt draws none of them.
