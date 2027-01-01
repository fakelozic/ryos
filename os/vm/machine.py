#!/usr/bin/python3
"""RyOS on Arch, in a virtual machine nobody sees or hears, except with "window". Everything lands in out, or where RYO_VM says.
In its window it has this computer's sound, and all keys go to it while the mouse is over it: Super and Alt+Tab too.

  machine.py install [SCRIPT] an empty disk, Arch's own installation system (out/arch.iso), os/install.sh
                              SCRIPT: what is done in it instead of vm/install.sh
                              WITH="PC=real NVIDIA=yes" puts on it what a real PC gets
                              ONTO=/dev/disk/by-id/... a drive of this computer instead: EVERYTHING ON IT IS LOST,
                              except with vm/update.sh as the SCRIPT: that only updates the RyOS that is there
  machine.py start [gl]       start what was installed; gl: with the graphics card
                              PROCESSOR=host,-avx2 hides what an older one lacks
  machine.py window           the same in a window, with the graphics card, to use it by hand
  machine.py stick FILE [gl]  start a stick (FILE is what os/live/write.sh wrote on) in a computer without a disk; "do" works
  machine.py off              shut down, or pull the plug when it does not
  machine.py sh 'COMMAND'     run something in it as root      (as the person: machine.py me 'COMMAND')
  machine.py put FILE PLACE   copy a file into it
  machine.py do STEP ...      hands: click:X,Y  right:X,Y  move:X,Y  drag:X,Y,X,Y  key:super+a  type:words
                              wheel:N  wait:SECONDS  shot:NAME  state  wake  power (its button)  reset
"""
import http.server, json, os, shutil, socket, subprocess, sys, threading, time, zlib

here = os.path.dirname(os.path.abspath(__file__))
out = os.environ.get("RYO_VM", f"{here}/out")
www = f"{out}/www"
disk, cache, vars_, control, serial, key = (f"{out}/{n}" for n in ("ryos.qcow2", "packages.qcow2", "vars.qcow2", "qmp.sock", "serial.txt", "key"))
# A drive of this computer, or a file that stands for one: it is there already, and is written as it is.
onto = os.environ.get("ONTO")
if onto:
    disk = onto
drive = f"file={disk},discard=unmap," + ("format=raw,cache=none" if onto and not onto.endswith(".qcow2") else "cache=unsafe")
wide, high = 1920, 1080
# One of its own for each machine: two at once, and none is taken for the other.
port = str(2222 + zlib.crc32(os.path.realpath(out).encode()) % 700)
ssh = ["-i", key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=3"]


def sh(*a, **k):
    return subprocess.run(a, check=True, **k)


def qemu(*more, gl=False, wait=False, window=False, stick=None):
    # A second one would take the first one's wires away.
    if subprocess.run(["pgrep", "-f", f"file={stick or disk}"], capture_output=True).returncode == 0:
        sys.exit("it runs already")
    for f in (control, serial):
        if os.path.exists(f):
            os.unlink(f)
    ovmf = "/usr/share/edk2/ovmf"
    usb = os.environ.get("USB") and not stick
    a = ["qemu-system-x86_64", "-machine", "q35,accel=kvm", "-cpu", os.environ.get("PROCESSOR", "host"), "-smp", "4", "-m", os.environ.get("MEMORY", "3G"),
         "-drive", f"if=pflash,format=qcow2,readonly=on,file={ovmf}/OVMF_CODE_4M.qcow2", "-drive", f"if=pflash,format=qcow2,file={vars_}",
         *(["-device", "qemu-xhci", "-drive", f"file={stick},if=none,id=stick,format=raw,cache=unsafe", "-device", "usb-storage,drive=stick,removable=on"] if stick
           else ["-drive", f"{drive},if=none,id=disk", "-device", "virtio-blk-pci,drive=disk,bootindex=1"] if usb
           else ["-drive", f"{drive},if=virtio"]),
         # Only what the person watches may be heard. The microphone stays out of it.
         "-audiodev", "pipewire,id=sound,out.name=RyOS,in.voices=0" if window else "none,id=sound", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
         "-nic", f"user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:{port}-:22", "-device", "virtio-tablet-pci", "-device", "virtio-rng-pci",
         "-serial", f"file:{serial}", "-qmp", f"unix:{control},server=on,wait=off", "-global", "ICH9-LPC.disable_s3=0", "-vga", "none",
         *(["-display", "gtk,gl=on,show-menubar=off,zoom-to-fit=on,grab-on-hover=on", "-name", "RyOS", "-device", f"virtio-vga-gl,xres={wide},yres={high}"] if window
           else ["-display", "egl-headless,rendernode=" + os.environ.get("CARD", "/dev/dri/renderD128"), "-device", f"virtio-vga-gl,xres={wide},yres={high}"] if gl
           else ["-display", "none", "-device", f"virtio-vga,xres={wide},yres={high}"]),
         # USB=1: a port to plug things into while it runs. The firmware has to be told of the disk then: it stands elsewhere.
         *(["-device", "qemu-xhci"] if usb else []), *more]
    p = subprocess.Popen(a, stdin=subprocess.DEVNULL, stdout=open(f"{out}/qemu.txt", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    return p.wait() if wait else p


def install(script):
    shutil.rmtree(www, ignore_errors=True)
    os.makedirs(www)
    sh(f"{os.path.dirname(here)}/pack.sh", f"{out}/ryo")
    sh("tar", "-C", out, "--owner=0", "--group=0", "-cf", f"{www}/ryo.tar", "ryo")
    if not os.path.exists(key):
        sh("ssh-keygen", "-qt", "ed25519", "-N", "", "-C", "test machine", "-f", key)
    shutil.copy(f"{key}.pub", f"{www}/key.pub")
    shutil.copy(f"{os.path.dirname(here)}/install.sh", f"{www}/os-install.sh")
    shutil.copy(script, f"{www}/install.sh")
    with open(f"{www}/zone", "w") as f:
        f.write(os.path.realpath("/etc/localtime").split("/zoneinfo/", 1)[-1])
    with open(f"{www}/with", "w") as f:
        f.write("export " + os.environ.get("WITH", "PC") + "\n")
    handler = lambda *a: http.server.SimpleHTTPRequestHandler(*a, directory=www)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 8765), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    iso = os.path.realpath(f"{out}/arch.iso")
    boot = f"{out}/boot"
    os.makedirs(boot, exist_ok=True)
    for f in ("vmlinuz-linux", "initramfs-linux.img"):
        if not os.path.exists(f"{boot}/{f}"):
            sh("xorriso", "-osirrox", "on", "-indev", iso, "-extract", f"/arch/boot/x86_64/{f}", f"{boot}/{f}", stderr=subprocess.DEVNULL)
    shutil.copy("/usr/share/edk2/ovmf/OVMF_VARS_4M.qcow2", vars_)
    if not onto:
        if os.path.exists(disk):
            os.unlink(disk)
        sh("qemu-img", "create", "-qf", "qcow2", disk, "40G")
    if not os.path.exists(cache):
        sh("qemu-img", "create", "-qf", "qcow2", cache, "20G")
    label = subprocess.run(["blkid", "-s", "LABEL", "-o", "value", iso], capture_output=True, text=True).stdout.strip()
    began = time.time()
    qemu("-drive", f"file={cache},if=virtio,cache=unsafe,discard=unmap", "-drive", f"file={iso},media=cdrom,readonly=on",
         "-kernel", f"{boot}/vmlinuz-linux", "-initrd", f"{boot}/initramfs-linux.img", "-no-reboot", "-append",
         f"archisobasedir=arch archisolabel={label} script=http://10.0.2.2:8765/install.sh console=ttyS0 console=tty0", wait=True)
    text = open(serial, errors="replace").read()
    print(f"{time.time() - began:.0f} s,", "installed" if "RYOS: INSTALLED" in text else "FAILED, see " + serial)
    sys.exit("RYOS: INSTALLED" not in text)


class Hands:
    def __init__(self):
        s = socket.socket(socket.AF_UNIX)
        s.connect(control)
        self.wires = s.makefile("rw")
        self.wires.readline()
        self.qmp("qmp_capabilities")

    def qmp(self, command, **arguments):
        self.wires.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
        self.wires.flush()
        while True:
            answer = json.loads(self.wires.readline())
            if "return" in answer:
                return answer["return"]
            if "error" in answer:
                sys.exit("qmp: " + answer["error"]["desc"])

    def send(self, *events):
        self.qmp("input-send-event", events=list(events))

    def key(self, combo):
        names = [{"super": "meta_l"}.get(k, k) for k in combo.split("+")]
        for down in (True, False):
            for k in names if down else names[::-1]:
                self.send({"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}})
            time.sleep(0.03)

    def move(self, x, y):
        self.send(*({"type": "abs", "data": {"axis": a, "value": (int(v) * 2 + 1) * 32768 // (2 * size)}} for a, v, size in (("x", x, wide), ("y", y, high))))
        time.sleep(0.03)

    def button(self, which, down):
        self.send({"type": "btn", "data": {"down": down, "button": which}})
        time.sleep(0.03)

    def click(self, x, y, which="left"):
        self.move(x, y)
        self.button(which, True)
        self.button(which, False)

    def right(self, x, y):
        self.click(x, y, "right")

    def drag(self, a, b, c, d):
        a, b, c, d = map(int, (a, b, c, d))
        self.move(a, b)
        self.button("left", True)
        for i in range(1, 21):
            self.move(a + (c - a) * i // 20, b + (d - b) * i // 20)
        self.button("left", False)

    def wheel(self, n):
        for _ in range(abs(int(n))):
            self.button("wheel-down" if int(n) > 0 else "wheel-up", True)
            self.button("wheel-down" if int(n) > 0 else "wheel-up", False)

    def type(self, words):
        names = {" ": "spc", ".": "dot", ",": "comma", "-": "minus", "/": "slash", "=": "equal", "+": "shift+equal", "*": "shift+8", ":": "shift+semicolon",
                 "_": "shift+minus", "|": "shift+backslash", "&": "shift+7", ";": "semicolon", ">": "shift+dot", "'": "apostrophe", '"': "shift+apostrophe", "$": "shift+4", "~": "shift+grave_accent", "\n": "ret"}
        for c in words:
            self.key(names.get(c) or ("shift+" + c.lower() if c.isupper() else c))

    def shot(self, name):
        self.qmp("screendump", filename=f"{out}/{name}.png", format="png")


def main():
    what, more = sys.argv[1], sys.argv[2:]
    if what == "install":
        install(more[0] if more else f"{here}/install.sh")
    elif what == "stick":
        shutil.copy("/usr/share/edk2/ovmf/OVMF_VARS_4M.qcow2", vars_)
        qemu(gl="gl" in more, stick=os.path.realpath(more[0]))
    elif what in ("start", "window"):
        began = time.time()
        p = qemu(gl="gl" in more, window=what == "window")
        while subprocess.run(["ssh", *ssh, "-p", port, "root@127.0.0.1", "true"], capture_output=True).returncode:
            if p.poll() is not None:
                sys.exit(open(f"{out}/qemu.txt").read())
            if time.time() - began > 90:
                sys.exit("no answer after 90 s")
            time.sleep(0.5)
        print(f"answers after {time.time() - began:.0f} s")
    elif what == "off":
        # Not its power button: that means sleep in RyOS.
        subprocess.run(["ssh", *ssh, "-p", port, "root@127.0.0.1", "poweroff"], stdin=subprocess.DEVNULL, timeout=10)
        for _ in range(150):
            time.sleep(0.2)
            if subprocess.run(["pgrep", "-f", f"file={disk}"], capture_output=True).returncode:
                return print("off")
        Hands().qmp("quit")
        print("it did not shut down in 30 s: plug pulled")
    elif what in ("sh", "me"):
        command = " ".join(more)
        if what == "me":
            command = "runuser -u ryo -- env XDG_RUNTIME_DIR=/run/user/1000 HOME=/home/ryo WAYLAND_DISPLAY=ryo-0 DISPLAY=:0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus XDG_CURRENT_DESKTOP=Ryokenstein sh -c " + __import__("shlex").quote("cd; " + command)
        sys.exit(subprocess.run(["ssh", *ssh, "-p", port, "root@127.0.0.1", command], stdin=subprocess.DEVNULL, timeout=50).returncode)
    elif what == "put":
        sh("scp", *ssh, "-P", port, more[0], f"root@127.0.0.1:{more[1]}")
    elif what == "do":
        h = Hands()
        for step in more:
            name, _, rest = step.partition(":")
            if name == "wait":
                time.sleep(float(rest))
            elif name == "wake":
                h.qmp("system_wakeup")
            elif name == "power":
                h.qmp("system_powerdown")
            elif name == "reset":
                h.qmp("system_reset")
            elif name == "state":
                print(h.qmp("query-status")["status"])
            elif name in ("type", "key", "shot"):
                getattr(h, name)(rest)
            else:
                getattr(h, name)(*rest.split(","))
    else:
        sys.exit(__doc__)


main()
