#!/usr/bin/python3
"""Compares src/zone.zig with Python's zoneinfo, over every zone: tools/zones.py PROBE"""
import datetime as dt
import random
import subprocess
import sys
import zoneinfo

utc = dt.timezone.utc
epoch = dt.datetime(1970, 1, 1, tzinfo=utc)
naive = dt.datetime(1970, 1, 1)
random.seed(4)
asks, want = [], []
names = sorted(n for n in zoneinfo.available_timezones() if n != "localtime")
for n in names:
    z = zoneinfo.ZoneInfo(n)
    ts = [random.randrange(-2_000_000_000, 7_000_000_000) for _ in range(120)]
    # Close to each change of some years.
    for year in (1975, 1999, 2026, 2027, 2036, 2045, 2080):
        t = int((dt.datetime(year, 1, 1, tzinfo=utc) - epoch).total_seconds())
        last = None
        for day in range(367):
            at = t + day * 86400
            off = (epoch + dt.timedelta(seconds=at)).astimezone(z).utcoffset()
            if last is not None and off != last:
                lo, hi = at - 86400, at
                while hi - lo > 1:
                    mid = (lo + hi) // 2
                    if (epoch + dt.timedelta(seconds=mid)).astimezone(z).utcoffset() == last:
                        lo = mid
                    else:
                        hi = mid
                s = int(last.total_seconds())
                ts += [hi - 1, hi, hi + 1] + [hi + s + k for k in (-3601, -1800, -1, 0, 1, 1800, 3599, 3601)]
            last = off
    for t in ts:
        off = int((epoch + dt.timedelta(seconds=t)).astimezone(z).utcoffset().total_seconds())
        there = (naive + dt.timedelta(seconds=t)).replace(tzinfo=z)
        first = int((there.astimezone(utc) - epoch).total_seconds())
        back = (epoch + dt.timedelta(seconds=first)).astimezone(z).replace(tzinfo=None)
        skipped = back != naive + dt.timedelta(seconds=t)
        asks.append(f"{n} {t}")
        want.append(f"{off} {first} {int(skipped)}")
got = subprocess.run([sys.argv[1]], input="\n".join(asks) + "\n", capture_output=True, text=True, check=True).stdout.split("\n")
bad = [(a, w, g) for a, w, g in zip(asks, want, got) if w != g]
print(len(names), "zones,", len(asks), "times,", len(bad), "different")
for b in bad[:20]:
    print(b)
sys.exit(1 if bad else 0)
