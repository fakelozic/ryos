#!/usr/bin/python3
"""Runs ryo-cage in a virtual machine with a screen nobody sees.

Usage: scripts/vm/vm.py direct|card|choices|firefox|game|apps|tape|login|sleep (scripts/vm/faults.sh runs one more)

The machine borrows this computer's kernel and /usr, read-only, and has no network. Its script
(run.sh) prints "ASK word..." on the serial line where the host has to do something: take a
picture of the monitor, move the mouse, press keys. Everything lands in out/vm/KIND. All kinds can run at the same time.
"""
import json, lzma, os, platform, re, shutil, socket, subprocess, sys, time

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(os.path.dirname(here))
kind = sys.argv[1]
part = os.environ.get("PART", "")
out = os.path.join(root, "out/vm", kind + ("-" + part if part else ""))
kernel = platform.release()
memory = "4G" if kind in ("firefox", "login") else "2G"
modules = f"/lib/modules/{kernel}/kernel"


def sh(*a, **k):
    subprocess.run(a, check=True, **k)


share = os.path.join(out, "share")
shutil.rmtree(share, ignore_errors=True)
# A picture from the last run must not pass for one of this run.
for f in os.listdir(out) if os.path.isdir(out) else []:
    if f.endswith(".png"):
        os.remove(os.path.join(out, f))
os.makedirs(os.path.join(share, "bin"))
pack = os.path.join(out, "pack")
shutil.rmtree(pack, ignore_errors=True)
os.makedirs(os.path.join(pack, "m"))
sh("zig", "build-exe", "-O", "small", "-target", "x86_64-linux-musl", f"-femit-bin={pack}/init", f"{here}/init.zig")
wanted = ["drivers/virtio/virtio_dma_buf", "drivers/gpu/drm/virtio/virtio-gpu", "fs/fuse/fuse", "fs/fuse/virtiofs", "drivers/virtio/virtio_input"]
for i, name in enumerate(wanted):
    with lzma.open(f"{modules}/{name}.ko.xz") as f, open(f"{pack}/m/{i}.ko", "wb") as t:
        t.write(f.read())
with lzma.open(f"{modules}/drivers/gpu/drm/vkms/vkms.ko.xz") as f, open(f"{share}/vkms.ko", "wb") as t:
    t.write(f.read())
sh("sh", "-c", f"cd {pack} && find . | cpio --quiet -o -H newc > {out}/initrd")
for f in ("run.sh", "etc.sh", "steps.sh"):
    shutil.copy(f"{here}/{f}", share)
if kind == "login":
    shutil.copy(f"{here}/login.sh", f"{share}/run.sh")
    # ONLY_TRY=1: only the last part, scripts/try-as-root.sh.
    if os.environ.get("ONLY_TRY"):
        open(f"{share}/only-try", "w").close()
    # What the person types on the real computer, tried here first.
    for folder in ("ryo/scripts", "ryo/out/real", "home/.local/bin"):
        os.makedirs(f"{share}/{folder}")
    for f in ("try.sh", "try-as-root.sh", "try-tape.py", "try.html", "webgpu.html", "firefox-user.js"):
        shutil.copy(f"{root}/scripts/{f}", f"{share}/ryo/scripts")
    if os.path.isdir(f"{root}/out/game"):
        os.makedirs(f"{share}/ryo/out/game/files")
        sh("cp", "-al", f"{root}/out/game/files/usr", f"{share}/ryo/out/game/files")
    shutil.copytree(os.path.expanduser("~/developer/zig/tape/tests"), f"{share}/ryo/out/real/tape/tests")
    shutil.copy(os.path.expanduser("~/.cache/tape-tests/media/clip.mkv"), f"{share}/ryo/out/real/tape")
    shutil.copytree(f"{root}/scripts/ghostty", f"{share}/ryo/scripts/ghostty")
    for app in ("tally", "lull", "tape", "buzz", "folio", "noon"):
        shutil.copy(os.path.expanduser(f"~/.local/bin/{app}"), f"{share}/home/.local/bin")
    shutil.copy(f"{root}/zig-out/bin/ryo-cage", f"{share}/ryo/out/real")
if kind in ("card", "choices", "apps", "tape", "firefox", "game", "login", "sleep"):
    shutil.copy(f"{here}/{kind}.sh", f"{share}/run.sh")
    shutil.copytree("/etc/fonts", f"{share}/fonts", symlinks=True)
if kind == "firefox":
    shutil.copy(f"{here}/game.html", share)
    shutil.copy(f"{root}/scripts/firefox-user.js", f"{share}/user.js")
if kind == "game":
    sh("cp", "-al", f"{root}/out/game/files/usr", f"{share}/game")
if kind == "tape":
    # Its fakes. The clip is made by its scripts/make-test-clip.sh.
    shutil.copytree(os.path.expanduser("~/developer/zig/tape/tests"), f"{share}/tape/tests")
    shutil.copy(os.path.expanduser("~/.cache/tape-tests/media/clip.mkv"), f"{share}/tape")
    shutil.copy(f"{here}/tape-world.py", share)
if kind == "faults":
    shutil.copy(f"{here}/faults-run.sh", f"{share}/run.sh")
    shutil.copytree(f"{root}/out/faults/bin", f"{share}/bin", dirs_exist_ok=True)
shutil.copy(os.environ.get("RYO_CAGE", f"{root}/zig-out/bin/ryo-cage"), f"{share}/bin")
for app in ("tally",) if kind == "sleep" else ("tally", "lull", "noon", "folio", "tape"):
    shutil.copy(os.path.expanduser(f"~/.local/bin/{app}"), f"{share}/bin")
shutil.copy(f"{root}/zig-out/bin/spin", f"{share}/bin")

helpers = []
fs = []
systemd = kind in ("login", "sleep")
if kind == "sleep":
    open(f"{share}/answers-on-the-line", "w").close()
    # PART=clock: nobody is there, for two minutes. PART=plain: the machine without us.
    if part:
        open(f"{share}/{part}", "w").close()
    sh(f"{here}/disk.sh", share, f"{out}/disk")
    fs = ["-drive", f"file={out}/disk,format=raw,if=virtio,cache=unsafe"]
for tag, folder, more in () if kind == "sleep" else (("usr", "/usr", ["--readonly"]), ("out", share, [])):
    sock = f"{out}/{tag}.sock"
    if os.path.exists(sock):
        os.unlink(sock)
    helpers.append(subprocess.Popen(["/usr/libexec/virtiofsd", f"--socket-path={sock}", f"--shared-dir={folder}", "--sandbox=none", "--log-level=error", *more]))
    while not os.path.exists(sock):
        time.sleep(0.02)
    fs += ["-chardev", f"socket,id={tag},path={sock}", "-device", f"vhost-user-fs-pci,chardev={tag},tag={tag}"]
control = f"{out}/qmp.sock"
serial = f"{out}/serial.txt"
for f in (control, serial):
    if os.path.exists(f):
        os.unlink(f)
line = ("console=tty0" if systemd else "console=ttyS0") + " quiet loglevel=4 selinux=0 audit=0 panic=1 " + ("ryo.systemd systemd.unit=ryo.target systemd.show_status=0 systemd.firstboot=no" if systemd else "")
qemu = subprocess.Popen(["qemu-system-x86_64", "-machine", "q35,accel=kvm,vmport=off,memory-backend=mem", "-cpu", "host", "-smp", "4", "-m", memory,
    "-object", f"memory-backend-memfd,id=mem,size={memory},share=on", "-kernel", f"/lib/modules/{kernel}/vmlinuz", "-initrd", f"{out}/initrd", "-append", line,
    "-display", "none", "-audiodev", "none,id=silent", "-vga", "none", *(["-device", "virtio-tablet-pci"] if kind in ("apps", "tape", "firefox", "game") else []), "-device", "virtio-gpu-pci,xres=1920,yres=1080", "-nic", "none", "-no-reboot",
    "-serial", f"file:{serial}", *(["-serial", f"unix:{out}/answers.sock,server=on,wait=off", "-global", "ICH9-LPC.disable_s3=0"] if kind == "sleep" else []), "-qmp", f"unix:{control},server=on,wait=off", *fs])
while not os.path.exists(control):
    time.sleep(0.02)
s = socket.socket(socket.AF_UNIX)
s.connect(control)
wires = s.makefile("rw")
if kind == "sleep":
    answers = socket.socket(socket.AF_UNIX)
    answers.connect(f"{out}/answers.sock")


began = time.time()


def qmp(command, **arguments):
    wires.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
    wires.flush()
    while True:
        answer = json.loads(wires.readline())
        if "return" in answer:
            return answer["return"]
        if "error" in answer:
            print("qmp:", answer["error"]["desc"])
            return None
        if answer.get("event") in ("SUSPEND", "WAKEUP"):
            print("host:", answer["event"], round(time.time() - began, 1))


wires.readline()
qmp("qmp_capabilities")


def keys(combo):
    names = combo.split("+")
    for down in (True, False):
        for k in names if down else names[::-1]:
            qmp("input-send-event", events=[{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}])
        time.sleep(0.03)


def move(x, y, steps=1, pause=0.004):
    for _ in range(int(steps)):
        qmp("input-send-event", events=[{"type": "rel", "data": {"axis": a, "value": int(v)}} for a, v in (("x", x), ("y", y))])
        time.sleep(float(pause))


def place(x, y):
    """Puts the mouse at a pixel of the 1920x1080 screen."""
    qmp("input-send-event", events=[{"type": "abs", "data": {"axis": a, "value": (int(v) * 2 + 1) * 32768 // (2 * size)}} for a, v, size in (("x", x, 1920), ("y", y, 1080))])
    time.sleep(0.03)


def button(which, down):
    qmp("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": which}}])
    time.sleep(0.03)


def click(x, y, which="left"):
    place(x, y)
    button(which, True)
    button(which, False)


def double(x, y):
    click(x, y)
    click(x, y)


def drag(x0, y0, x1, y1):
    place(x0, y0)
    button("left", True)
    for i in range(1, 21):
        place(int(x0) + (int(x1) - int(x0)) * i // 20, int(y0) + (int(y1) - int(y0)) * i // 20)
    button("left", False)


def wheel(notches):
    n = int(notches)
    for _ in range(abs(n)):
        button("wheel-down" if n > 0 else "wheel-up", True)
        button("wheel-down" if n > 0 else "wheel-up", False)


def write(*words):
    names = {" ": "spc", "*": "shift+8", "+": "shift+equal", "=": "equal", ".": "dot", ",": "comma", "-": "minus", "/": "slash", "(": "shift+9", ")": "shift+0"}
    for letter in " ".join(words):
        keys(names.get(letter) or ("shift+" + letter.lower() if letter.isupper() else letter))


def shot(name):
    qmp("screendump", filename=f"{out}/{name}.png", format="png")


def until_asleep(seconds):
    """Waits until the whole machine sleeps."""
    end = time.time() + float(seconds)
    while time.time() < end:
        if qmp("query-status")["status"] == "suspended":
            return print("host: the machine sleeps")
        time.sleep(0.1)
    print("host: the machine does NOT sleep")


def wake(after=0):
    time.sleep(float(after))
    qmp("system_wakeup")
    time.sleep(1)
    print("host: woken,", qmp("query-status")["status"])


def slept_and_woken(seconds, after, *name):
    until_asleep(seconds)
    wake(after)


does = {"power": lambda: qmp("system_powerdown"), "asleep": until_asleep, "nap": slept_and_woken, "shot": shot, "keys": keys, "move": move, "place": place, "click": click, "double": double, "drag": drag, "wheel": wheel, "write": write, "sleep": lambda t: time.sleep(float(t))}
limit = time.time() + float(os.environ.get("VM_LIMIT", {"login": "150", "sleep": "160", "choices": "90"}.get(kind, "45")))
at = 0
try:
    while qemu.poll() is None and time.time() < limit:
        time.sleep(0.02)
        if not os.path.exists(serial):
            continue
        with open(serial, errors="replace", newline="") as f:
            f.seek(at)
            text = f.read()
        whole = text[: text.rfind("\n") + 1]
        at += len(whole.encode(errors="replace"))
        for l in whole.replace("\r", "").splitlines():
            m = re.match(r"ASK (\d+) (\S+) ?(.*)", l)
            if not m:
                if "virtio-fs" not in l:
                    print(l)
                continue
            does[m[2]](*m[3].split())
            if kind == "sleep":
                answers.sendall(f"done-{m[1]}\n".encode())
            else:
                open(f"{share}/done-{m[1]}", "w").close()
    if qemu.poll() is None:
        print("vm: out of time")
        shot("timeout")
finally:
    if qemu.poll() is None:
        qemu.kill()
    qemu.wait()
    for h in helpers:
        h.terminate()
        h.wait()
