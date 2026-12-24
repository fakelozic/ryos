"""tape for scripts/try.sh: its tests' made-up world (out/real/tape), in a home of its own. Its yt-dlp
and curl are fakes, so nothing goes to YouTube. Usage: try-tape.py FOLDER"""
import json, os, pathlib, shutil, sys, time

real = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(real / "tape/tests/window"))
sys.dont_write_bytecode = True
import world

world.HOME = real / "home"
world.ROOT = real / "world"
world.LINKS = world.HOME / ".config/tape/links.jsonc"
world.STATE = world.HOME / ".local/state/tape/state.json"
world.VIDEOS = world.HOME / "Videos/tape"
world.THUMBS = world.ROOT / "thumbs"
env = {k: v.replace("/tape/tests/", f"{real}/tape/tests/") for k, v in world.env().items()}
world.env = lambda: env
world.setup(ids=(world.SONG, world.FILM, world.TALK))
world.tape("list")
for vid, name in ((world.SONG, "Paper Boats"), (world.FILM, "Big Buck Bunny")):
    dest = world.VIDEOS / "Test" / f"{name} [{vid}].mkv"
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(real / "tape/clip.mkv", dest)
    st = world.state()
    for v in st["videos"]:
        if v["id"] == vid:
            v.update(file=str(dest), downloaded=int(time.time()), size=dest.stat().st_size, duration=30, position=0.0)
    world.STATE.write_text(json.dumps(st))
os.execve(world.TAPE, [world.TAPE, "window"], env)
