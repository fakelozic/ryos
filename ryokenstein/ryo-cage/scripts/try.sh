#!/bin/sh
# ryo-cage on the real screen for a few minutes, started from a text screen (Ctrl+Alt+F3), with the panel.
# Firefox, tape, Folio and Ghostty open by themselves; everything else is in the launcher, a game too.
# Super+I or the launcher opens Settings. What it changes about sound, network, time or the name of this computer is real.
# Apps get their own HOME, runtime folder and session bus (one that starts nothing by itself), so they don't touch real data. The sound server is the
# real one, and so are the internet's settings, "Restart" and "Shut down".
# The game is Neverball, unpacked in out/game (not in git); without it there is no game.
# Usage: scripts/try.sh [SECONDS]        REHEARSE=1: into a picture in memory, not on the screen
cd "$(dirname "$0")/.." || exit 1
here=$PWD
out=$here/out/real
if [ "${1:-}" = app ]; then
  # Called by itself, inside. With a number of seconds to wait at the start: the big windows come first, so that the small ones lie on top.
  export HOME="$out/home" MOZ_CRASHREPORTER_DISABLE=1
  unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  game=$here/out/game/files/usr
  sleep "${3:-0}"
  case $2 in
    panel) export PATH="$out:$BIN:$PATH"; exec "$out/ryo-panel" ;;
    firefox) exec firefox --no-remote --profile "$out/profile" --width 1300 --height 860 "file://$here/scripts/try.html" ;;
    helium)
      # Its own empty profile, gone afterwards. No keyring. WebGPU needs NVIDIA's
      # Vulkan, whose files Helium's sandbox for its graphics part may not read: only that sandbox is
      # off. Those around the web pages stay on.
      exec helium --user-data-dir="$out/helium" --no-first-run --no-default-browser-check --password-store=basic \
        --disable-gpu-sandbox --window-size=1400,900 "file://$here/scripts/webgpu.html" ;;
    game)
      export LD_LIBRARY_PATH="$game/lib64" SDL_VIDEO_DRIVER=wayland SDL_VIDEODRIVER=wayland
      [ -z "${REHEARSE:-}" ] || export SDL_AUDIO_DRIVER=dummy SDL_AUDIODRIVER=dummy
      exec "$game/bin/neverball" --data "$game/share/neverball" --level map-easy/easy.sol ;;
    tape) exec /usr/bin/python3 "$here/scripts/try-tape.py" "$out" ;;
    ghostty) cd "$HOME" && exec ghostty --config-default-files=false --config-file="$here/scripts/ghostty/config" ;;
    *) exec "$BIN/$2" ;;
  esac
fi
# The launcher's apps and pictures: copies, and four that start as above.
share=$out/home/.local/share
rm -rf "$share/applications" "$share/icons"
mkdir -p "$share"
cp -rL "$HOME/.local/share/applications" "$HOME/.local/share/icons" "$share/"
entry() {
  [ -e "$2" ] || return 0
  sed "s|^Exec=.*|Exec=/bin/sh $here/scripts/try.sh app $1|; /^DBusActivatable/d; /^TryExec/d" "$2" >"$out/entry"
  mv "$out/entry" "$share/applications/${2##*/}"
}
entry firefox /usr/share/applications/org.mozilla.firefox.desktop
entry helium /usr/share/applications/helium.desktop
entry ghostty /usr/share/applications/com.mitchellh.ghostty.desktop
entry tape "$HOME/.local/share/applications/tape.desktop"
cp "$out/ryo-settings.desktop" "$share/applications/"
cp -r "$out/icons/hicolor" "$share/icons/"
entry game "$here/out/game/files/usr/share/applications/neverball.desktop"
[ -d out/game ] && cp -r out/game/files/usr/share/icons/hicolor "$share/icons/"
rm -rf "$out/run" "$out/profile" "$out/helium" "$out/log.txt"
mkdir -p "$out/home/Music" "$out/run" "$out/profile"
chmod 700 "$out/run"
cp scripts/firefox-user.js "$out/profile/user.js"
ln -sfn "$HOME/Music/lull" "$out/home/Music/lull"
# PulseAudio's client wants a real folder here, not a link to one.
mkdir -m 700 "$out/run/pulse"
# Out of sight it is also out of hearing: a rehearsal gets no sound server at all.
if [ -z "${REHEARSE:-}" ]; then
  for s in pipewire-0 pulse/native; do ln -s "$XDG_RUNTIME_DIR/$s" "$out/run/$s"; done
fi
export XDG_DATA_DIRS="$out/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
export BIN="$HOME/.local/bin" TAPE_BIN="$HOME/.local/bin/tape"
me=$here/scripts/try.sh
cat >"$out/bus.conf" <<END
<busconfig><type>session</type><listen>unix:dir=$out/run</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
END
printf '#!/bin/sh\nexec "%s" app panel\n' "$me" >"$out/panel.sh"
chmod +x "$out/panel.sh"
how=--screen
if [ -n "${REHEARSE:-}" ]; then
  how="--size 1920x1080 --hz 60"
  # The test machine's pretend card can't do this without a screen.
  [ -d /sys/module/virtio_gpu ] || how="--draw card $how"
else
  echo "Ctrl+Alt+Backspace ends it at once."
  sleep 2
fi
# shellcheck disable=SC2086
# Its own HOME for ryo-cage too: what is chosen in Settings lies there, and stays for the next try.
HOME="$out/home" XDG_RUNTIME_DIR="$out/run" dbus-run-session --config-file="$out/bus.conf" -- "$out/ryo-cage" $how --after "${1:-240}" --timing "$out/timing.csv" --picture "$out/picture.png" --parts "$out/parts/ryo-start" --panel "$out/panel.sh" \
  -- "$me" app firefox -- "$me" app tape 3 -- "$me" app folio 4 -- "$me" app ghostty 5 >"$out/log.txt" 2>&1
code=$?
date >>"$out/log.txt"
echo "ended: $code" >>"$out/log.txt"
# It doesn't notice that its screen is gone.
pkill -x neverball
rm -rf "$out/run" "$out/profile" "$out/helium"
cat "$out/log.txt"
echo
echo "Done. Ctrl+Alt+F2 brings your desktop back."
