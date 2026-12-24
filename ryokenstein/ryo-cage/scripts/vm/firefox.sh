# Inside the machine: Firefox with a page that wants the mouse, keys and a copy, like a game does.
. /out/steps.sh
udev
mkdir -p /etc && cp -r /out/fonts /etc/fonts
mkdir -p /run/user /run/home && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home MOZ_CRASHREPORTER_DISABLE=1
mkdir -p /run/profile
cp /out/user.js /run/profile
start firefox --draw card -- firefox --no-remote --profile /run/profile file:///out/game.html
ask sleep 9
ask shot firefox-1
# The page asks for the mouse at a click; then it counts how far the hand goes.
ask click 700 600
ask sleep 0.5
ask move 5 -3 40
ask sleep 0.4
ask shot firefox-2-held
ask keys esc
ask sleep 0.5
ask move 5 -3 10
ask sleep 0.3
ask shot firefox-3-free
ask click 600 177
ask write "Hello Ryo"
ask keys ctrl+a
ask keys ctrl+c
ask keys right
ask keys ctrl+v
ask sleep 0.4
ask shot firefox-4-typed
ask click 700 600 right
ask sleep 0.6
ask shot firefox-5-menu
ask keys esc
ask sleep 0.4
# A double click on the title fills the screen, and another one brings it back.
ask double 1100 72
for i in 1 2 3 4 5 6 7 8; do ask shot firefox-6-grows-$i; done
ask sleep 0.8
ask shot firefox-7-large
ask double 1100 20
ask sleep 0.8
ask shot firefox-8-back
finish
