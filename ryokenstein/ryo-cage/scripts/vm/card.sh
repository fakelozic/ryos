# Inside the machine: the way pictures take when a graphics card draws them. Its "card" is Mesa's,
# which draws with the processor, but the canvases, framebuffers and commits are the real thing.
. /out/steps.sh
udev
mkdir -p /run/user /run/home/Music && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home

start still --draw card -- tally -- lull
ask move 3 -2 100
ask shot card-still
finish
start plain --draw processor -- tally -- lull
ask move 3 -2 100
ask shot card-plain
finish
# Nobody asked for the card: drawing without it is faster here.
start itself -- lull
finish

start gears --draw card --timing /out/gears.csv -- es2gears_wayland -- spin
ask move 3 -2 100
ask shot card-gears
finish

insmod /out/vkms.ko enable_cursor=1 enable_overlay=0
sleep 0.3
start vkms --draw card --card /dev/dri/card1 --timing /out/vkms.csv -- spin
ask move 3 -2 200
ask sleep 2
finish
start vkms-drawn --draw card --drawn-cursor --card /dev/dri/card1 -- spin
ask move 3 -2 100
finish
