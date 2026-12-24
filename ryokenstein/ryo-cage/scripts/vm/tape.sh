# Inside the machine, as root: tape with a made-up list, a fake yt-dlp and a test video. The machine
# has no network, so nothing real can be asked for.
. /out/steps.sh
udev
mkdir -p /run/user /sandbox && chmod 700 /run/user
ln -s /out/tape /tape
mkdir -p /etc && cp -r /out/fonts /etc/fonts
export XDG_RUNTIME_DIR=/run/user WAYLAND_DISPLAY=ryo-0 TAPE_BIN=/out/bin/tape TAPE_LIB_PATH=/usr/lib64/pipewire-0.3/jack
/usr/bin/python3 /out/tape-world.py >/dev/ttyS0 2>&1
start tape --draw card -- /usr/bin/python3 /out/tape-world.py window
ask sleep 2
ask shot tape-1
ask click 1309 430
ask sleep 2
ask shot tape-2-plays
ask sleep 2
ask place 960 500
ask sleep 0.3
ask shot tape-3-later
ask drag 960 300 700 400
ask sleep 0.5
ask shot tape-4-dragged
finish
cat /sandbox/home/.local/state/tape/logs/* >/dev/ttyS0
