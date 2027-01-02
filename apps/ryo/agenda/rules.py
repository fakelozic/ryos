#!/usr/bin/env python3
"""Writes rules.txt: random rules and the days another program (python-dateutil) finds for them. repeat.zig is tested against it."""
import random, datetime as dt
from dateutil.rrule import rrulestr
random.seed(20270102)
D = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU']
some = lambda xs, n: random.sample(xs, random.randint(1, n))
print('# Made by rules.py: rule | first day | the days after it. Another program (python-dateutil) counted them.')
made = 0
while made < 300:
    often = random.choice(['DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'])
    r = [f'FREQ={often}']
    if random.random() < .5: r.append(f'INTERVAL={random.randint(1, 5)}')
    if random.random() < .3: r.append('BYMONTH=' + ','.join(map(str, sorted(some(range(1, 13), 4)))))
    if often != 'WEEKLY' and random.random() < .3: r.append('BYMONTHDAY=' + ','.join(map(str, some([1, 2, 13, 15, 28, 29, 30, 31, -1, -2, -30], 3))))
    if random.random() < .5:
        nth = [''] if often in ('DAILY', 'WEEKLY') or any('MONTHDAY' in x for x in r) else ['', '1', '2', '4', '5', '-1', '-2']
        # Either all with a number or none: dateutil takes "1TU,FR" for both at once, and finds nothing.
        nth = random.choice([[''], nth[1:] or nth])
        r.append('BYDAY=' + ','.join(random.choice(nth) + d for d in some(D, 4)))
        if often in ('MONTHLY', 'YEARLY') and random.random() < .4: r.append('BYSETPOS=' + ','.join(map(str, some([1, 2, 3, -1, -2], 2))))
    if often == 'WEEKLY' and random.random() < .4: r.append(f'WKST={random.choice(D)}')
    start = dt.datetime(2027, 1, 1) + dt.timedelta(days=random.randint(0, 800))
    rule = ';'.join(r)
    got = []
    for d in rrulestr(rule, dtstart=start):
        if d.year > 2190: break
        # The first day counts for us whatever the rule says of it; dateutil leaves it out when it doesn't fit.
        if d != start: got.append(d.strftime('%Y%m%d'))
        if len(got) == 8: break
    print(rule, start.strftime('%Y%m%d'), ' '.join(got), sep='|')
    made += 1
