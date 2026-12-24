# Inside the machine, as root and without the login service: the picture, the cursor both ways, the
# timing, and the key that quits.
. /out/steps.sh
udev
mkdir -p /run/user /run/home/Music && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home

start still -- tally -- lull
ask shot still-1
ask move 3 -2 100
ask shot still-2
finish

# The mouse goes as far as the hand, slowly or fast: right by 300 and back.
start mouse -- tally
ask move 3 0 100 0.01
ask shot mouse-slow
ask move -60 0 5 0.002
ask move 60 0 5 0.002
ask shot mouse-fast
finish

start busy --timing /out/busy.csv -- spin -- lull
ask move 3 -2 300
ask shot busy-1
ask move -4 1 300
ask shot busy-2
ask sleep 2
finish

# A card with a cursor layer and a steady beat.
insmod /out/vkms.ko enable_cursor=1 enable_overlay=0
sleep 0.3
start vkms-busy --card /dev/dri/card1 --timing /out/vkms.csv -- spin
ask move 3 -2 200
ask sleep 3
finish
