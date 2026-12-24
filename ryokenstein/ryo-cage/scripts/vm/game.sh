# Inside the machine: Neverball, which holds the mouse while it is played. The game was unpacked into
# out/game/files/usr (Fedora's packages neverball, neverball-neverball, SDL2_ttf and physfs).
. /out/steps.sh
udev
mkdir -p /etc && cp -r /out/fonts /etc/fonts
mkdir -p /run/user /run/home && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home SDL_VIDEO_DRIVER=wayland SDL_VIDEODRIVER=wayland LD_LIBRARY_PATH=/out/game/lib64
start game --draw card -- /out/game/bin/neverball --data /out/game/share/neverball --level map-easy/easy.sol
ask sleep 3
ask shot game-1
ask click 960 540
ask sleep 1.5
ask click 960 540
ask sleep 0.5
# The board tilts as the hand moves, and the cursor is gone.
ask move 0 -4 40
ask sleep 0.6
ask shot game-2-tilts
ask move 0 6 60
ask sleep 0.6
ask shot game-3-tilts-back
ask keys esc
ask sleep 0.6
ask move 3 3 20
ask sleep 0.3
ask shot game-4-paused
finish
