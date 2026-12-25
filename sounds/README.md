# The sounds of RyOS

Four sounds, as a [sound theme](https://specifications.freedesktop.org/sound-theme-spec/latest/) like KDE's Ocean, so any
program that asks for one of them by its name finds it.

| File | When | Who plays it |
|---|---|---|
| `audio-volume-change` | once, when a change of the volume is over | the desktop |
| `message-new-instant` | a new message | the desktop |
| `desktop-login` | once after the computer was started | the desktop |
| `alarm-clock-elapsed` | an alarm, round and round, a little louder each moment | [Noon](../apps/noon/README.md) |

Everything else is silent. All are stereo, 48 000 frames a second, 16 bits. How loud they are belongs to the recording:
whoever plays one doesn't make it louder.

    sounds/install.sh      # puts them into ~/.local/share/sounds (no sudo)
