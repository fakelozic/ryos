#!/usr/bin/python3
"""RyOS for somebody else's computer: one file that VirtualBox opens on Windows, Linux or a Mac with Intel, and a letter.

  RYO_VM=FOLDER ../vm/machine.py install install.sh    puts RyOS on an empty disk, with nothing of ours in it
  make.py DISK FOLDER                                  DISK: the FOLDER/ryos.qcow2 that came of it, never started

FOLDER gets RyOS.ova, READ-ME-FIRST.txt and PROMPT.txt. The prompt is for the assistant that sets it up over there.
Optional: PC="what that computer is", for the prompt."""
import hashlib, io, os, subprocess, sys, tarfile, uuid

here = os.path.dirname(os.path.abspath(__file__))


def main(disk, folder):
    os.makedirs(folder, exist_ok=True)
    vmdk, ova = f"{folder}/RyOS-disk1.vmdk", f"{folder}/RyOS.ova"
    subprocess.run(["qemu-img", "convert", "-O", "vmdk", "-o", "subformat=streamOptimized", disk, vmdk], check=True)
    info = subprocess.run(["qemu-img", "info", "--output=json", disk], check=True, capture_output=True, text=True).stdout
    root = os.path.dirname(here)
    count = lambda at: int(subprocess.run(["git", "-C", at, "rev-list", "--count", "HEAD"], check=True, capture_output=True, text=True).stdout)
    # As os/pack.sh counts, which made what is on the disk.
    desktop = os.environ.get("RYOKENSTEIN", f"{root}/../../ryokenstein")
    version = f"{open(f'{root}/VERSION').read().strip()}.{count(root) + count(desktop)}"
    text = open(f"{here}/RyOS.ovf").read()
    for name, value in (("BYTES", os.path.getsize(vmdk)), ("CAPACITY", __import__("json").loads(info)["virtual-size"]), ("DISK", uuid.uuid4()), ("VERSION", version)):
        text = text.replace(f"@{name}@", str(value))
    ovf = text.encode()
    with open(vmdk, "rb") as f:
        sums = [("RyOS.ovf", hashlib.sha256(ovf).hexdigest()), ("RyOS-disk1.vmdk", hashlib.file_digest(f, "sha256").hexdigest())]
    # The description has to come first. No word about whose computer it was put together on.
    with tarfile.open(ova, "w", format=tarfile.USTAR_FORMAT) as t:
        def add(name, size, source):
            i = tarfile.TarInfo(name)
            i.size, i.mode = size, 0o644
            t.addfile(i, source)
        add("RyOS.ovf", len(ovf), io.BytesIO(ovf))
        with open(vmdk, "rb") as f:
            add("RyOS-disk1.vmdk", os.path.getsize(vmdk), f)
        mf = "".join(f"SHA256 ({n}) = {s}\n" for n, s in sums).encode()
        add("RyOS.mf", len(mf), io.BytesIO(mf))
    os.unlink(vmdk)
    with open(ova, "rb") as f:
        whole = hashlib.file_digest(f, "sha256").hexdigest()
    for name in ("READ-ME-FIRST.txt", "PROMPT.txt"):
        # Notepad reads both; the lines end as on Windows.
        words = open(f"{here}/{name}").read().replace("@SHA256@", whole).replace("@VERSION@", version)
        words = words.replace("@PC@", os.environ.get("PC", "Windows 10 or 11 on an Intel or AMD processor."))
        open(f"{folder}/{name}", "w", newline="\r\n").write(words)
    print(version, os.path.getsize(ova), whole)


if len(sys.argv) != 3:
    sys.exit(__doc__)
main(*sys.argv[1:])
