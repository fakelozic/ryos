# The smallest /etc that systemd, D-Bus and the login service need.
mkdir -p /etc/systemd/system /etc/pam.d
printf 'root:x:0:0::/run/home:/usr/bin/bash\ndbus:x:81:81::/:/usr/sbin/nologin\npolkitd:x:114:114::/:/usr/sbin/nologin\ntester:x:1000:1000::/home/tester:/usr/bin/bash\n' >/etc/passwd
printf 'root:x:0:\ndbus:x:81:\npolkitd:x:114:\ntester:x:1000:\ntty:x:5:\ninput:x:104:\nvideo:x:39:\nrender:x:105:\nutmp:x:22:\nkvm:x:36:\ndisk:x:6:\nkmem:x:9:\nlp:x:7:\ndialout:x:18:\ncdrom:x:11:\naudio:x:63:\ntape:x:33:\nfloppy:x:19:\nsgx:x:106:\nsystemd-journal:x:190:\nadm:x:4:\nwheel:x:10:\nclock:x:103:\n' >/etc/group
printf 'root:!:1::::::\ndbus:!:1::::::\npolkitd:!:1::::::\ntester:!:1::::::\n' >/etc/shadow
printf 'passwd: files\ngroup: files\nshadow: files\n' >/etc/nsswitch.conf
echo 0123456789abcdef0123456789abcdef >/etc/machine-id
mkdir -p /etc/systemd/user
ln -s /usr/lib/systemd/system/dbus-broker.service /etc/systemd/system/dbus.service
ln -s /usr/lib/systemd/user/dbus-broker.service /etc/systemd/user/dbus.service
for f in login systemd-user other; do
  printf 'auth required pam_permit.so\naccount required pam_permit.so\nsession required pam_systemd.so\n' >/etc/pam.d/$f
done
mkdir -p /home/tester && chown 1000:1000 /home/tester
cat >/etc/systemd/system/ryo.target <<'U'
[Unit]
Requires=sysinit.target dbus.socket systemd-logind.service ryo-test.service
After=sysinit.target dbus.socket systemd-logind.service
AllowIsolate=yes
U
cat >/etc/systemd/system/ryo-test.service <<'U'
[Unit]
After=systemd-logind.service systemd-udev-settle.service
Wants=systemd-udev-settle.service
[Service]
Type=oneshot
TimeoutStartSec=infinity
Environment=PATH=/out/bin:/usr/bin:/usr/sbin
ExecStart=/usr/bin/bash /out/run.sh
ExecStopPost=/usr/bin/systemctl poweroff --force
U
# A person who logged in on text screen %i and typed a command.
cat >/etc/systemd/system/person@.service <<'U'
[Unit]
After=systemd-logind.service
[Service]
User=tester
PAMName=login
TTYPath=/dev/tty%i
StandardInput=tty
StandardOutput=tty
StandardError=tty
TTYReset=yes
TTYVHangup=yes
UtmpIdentifier=tty%i
Environment=PATH=/out/bin:/usr/bin:/usr/sbin
ExecStart=/usr/bin/bash /out/person-%i.sh
U
