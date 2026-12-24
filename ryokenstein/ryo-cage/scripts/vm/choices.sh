# Inside the machine: what a person changes in Settings, on a real screen's way of working: another
# size, the scale, brightness, a try that ends by itself, and a file with a mistake.
. /out/steps.sh
udev
mkdir -p /run/user /run/home && chmod 700 /run/user
export XDG_RUNTIME_DIR=/run/user HOME=/run/home
settings=/run/settings.zon
# Written beside it and moved over it, as Settings does.
want() { echo "$1" >$settings.new; mv $settings.new $settings; ask sleep "${2:-1.2}"; }

for draw in processor card; do
  want '.{}' 0
  start $draw --draw $draw --settings $settings -- lull -- tally
  ask shot $draw-1-start
  want '.{ .mode = .light, .displays = .{.{ .name = "Virtual-1", .width = 1280, .height = 720, .scale = 100 }} }'
  ask shot $draw-2-small
  want '.{ .displays = .{.{ .name = "Virtual-1", .width = 1920, .height = 1080, .scale = 150, .brightness = 50 }} }'
  ask move 3 2 60
  ask shot $draw-3-scaled
  want '.{ .mode = .li'
  want '.{ .mouse = .{ .main = .right, .speed = 80, .natural = true }, .keyboard = .{ .layout = "de" }, .trial = .{ .name = "Virtual-1", .width = 1024, .height = 768 } }'
  ask shot $draw-4-trial
  ask sleep 17
  ask shot $draw-5-back
  finish
done

# A card that can make colours darker.
insmod /out/vkms.ko enable_cursor=1 enable_overlay=0
sleep 0.3
want '.{ .displays = .{.{ .name = "Virtual-2", .brightness = 40 }} }' 0
start vkms --card /dev/dri/card1 --settings $settings -- lull
want '.{ .displays = .{.{ .name = "Virtual-2", .width = 1280, .height = 720, .brightness = 70 }} }'
want '.{}'
finish
