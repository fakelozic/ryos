# Inside the machine, as root: Tally, lull and Folio with mouse, keys, menus and the clipboard.
. /out/steps.sh
udev
mkdir -p /etc && cp -r /out/fonts /etc/fonts
mkdir -p /run/user /run/home/Music && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home

SETTLE=5
start two -- tally -- lull
ask click 560 666
ask click 619 666
ask click 737 558
ask write 3
ask keys ret
ask sleep 0.5
ask shot two-1-sum
ask click 1076 338
ask sleep 0.4
ask shot two-2-menu
ask place 1076 420
ask sleep 0.3
ask shot two-3-hover
# The panel is a part of lull's window, so Tally gets this click.
ask click 560 720
ask sleep 0.4
ask shot two-4-closed
ask click 1083 632
ask sleep 0.4
ask shot two-5-sounds
ask keys esc
ask sleep 0.4
finish

echo "The answer:" >/run/home/note.txt
export QT_QPA_PLATFORM=wayland QT_WAYLAND_DISABLE_WINDOWDECORATION=1
start paste -- kwrite /run/home/note.txt -- tally
ask sleep 2
# Tally's answer into KWrite.
ask click 1139 418
ask click 400 500
ask keys ctrl+end
ask keys ctrl+v
ask write " typed"
ask sleep 0.4
ask shot paste-1
ask keys ctrl+s
# Its menus are real ones: beside each other, inside each other, and at the lower edge.
ask click 107 331
ask sleep 0.4
ask place 149 331
ask sleep 0.4
ask shot paste-2-edit
ask place 107 331
ask sleep 0.4
ask place 162 877
ask place 162 881
ask place 162 882
ask sleep 0.8
ask shot paste-3-inside
# Beside the menus: they close, and Tally must not get the click.
ask click 1100 720
ask sleep 0.4
ask shot paste-4-closed
ask click 400 700 right
ask sleep 0.4
ask shot paste-5-right
ask keys esc
ask sleep 0.3
finish
say "note: $(cat /run/home/note.txt)"
start gtk -- zenity --entry --text "Name" -- folio /run/home/note.txt
ask sleep 2
ask click 170 548
ask write "Ryo"
ask sleep 0.3
ask drag 170 430 400 900
ask sleep 0.4
ask shot gtk-1
ask keys ret
ask click 1000 600
ask keys i
ask write "Folio"
ask sleep 0.3
ask shot gtk-2
finish
