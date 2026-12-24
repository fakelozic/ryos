#!/usr/bin/env python3
"""Is the theme whole? `check.py THEME`

Draws every file with librsvg, follows every link, and asks as KDE does for every name that an installed theme, program or
file type has: ours must answer for its own things and leave the rest to the desktop. Needs cairo, numpy and librsvg."""
import collections,glob,json,os,re,sys
import cairo,gi,numpy as np
gi.require_version('Rsvg','2.0'); from gi.repository import Rsvg
from build import PARENTS,WHERE,shorter,theme,types
at=sys.argv[1]; bad=[]; n=l=0; ours={}
for r,_,fs in os.walk(at):
    for q in fs:
        p=f'{r}/{q}'; name,end=os.path.splitext(q); other='/others/' in r+'/'
        if end not in('.svg','.png'): continue
        ours[name]='desktop' if other else ours.get(name,'ours')
        if os.path.islink(p):
            l+=1
            if not os.path.exists(p): bad.append(('leads nowhere',p))
            continue
        n+=1; z=int(os.path.basename(r)); text=open(p).read()
        if re.search('clip|<mask|<filter|<image|<text',text): bad.append(('Qt passes over it',p))
        s=cairo.ImageSurface(cairo.FORMAT_ARGB32,z,z)
        try:
            h=Rsvg.Handle.new_from_file(p); b=Rsvg.Rectangle(); b.x=b.y=0; b.width=b.height=z; h.render_document(cairo.Context(s),b)
        except Exception as e: bad.append((str(e),p)); continue
        a=np.ndarray((z,z,4),np.uint8,s.get_data())[...,3]; edge=max(a[0].max(),a[-1].max(),a[:,0].max(),a[:,-1].max())
        if (a>128).mean()<.12: bad.append(('nearly empty',p))
        if z>=22 and edge>150 and '/emblems/' not in p: bad.append(('runs over the edge',p))
print(n,'drawings,',l,'links')
known=collections.defaultdict(set); plain=0
for p in PARENTS:
    for _,_,_,ctx,ns,_ in theme(p):
        for q in ns: known[q].add(ctx)
for q,ctx in known.items():
    hit=None if q in ours else next((s for s in shorter(q) if s in ours),None)
    if hit and ctx<={'Places','MimeTypes'} and not re.search('symbolic|rtl',q): plain+=1   # a red folder of theirs is a plain one of ours
    elif hit: bad.append(('answered by '+hit,q))
print(len(known),'names in other themes,',plain,'of them folders that are plain ones here')
T=[(t,m) for t,m,_ in types()]; bad+=[('a file type without a picture',t) for t,m in T if m not in ours and not next((s for s in shorter(m) if s in ours),None) and not glob.glob(f'/usr/share/icons/hicolor/*/apps/{m}.*')]; print(len(T),'file types')
named=set(); home=os.path.expanduser('~/.local/share')
for g in ('/usr/share/applications/**/*.desktop',home+'/applications/**/*.desktop','/var/lib/flatpak/exports/share/applications/*.desktop','/usr/share/plasma/**/*.desktop','/usr/share/kio/**/*.desktop'):
    for f in glob.glob(g,recursive=True):
        if os.path.isfile(f): named|={m for m in re.findall(r'^Icon=(.+?)\s*$',open(f,errors='replace').read(),re.M) if '/' not in m}
for f in glob.glob('/usr/share/plasma/**/metadata.json',recursive=True):
    try: i=json.load(open(f)).get('KPlugin',{}).get('Icon')
    except Exception: continue
    if i and '/' not in i: named.add(i)
have={os.path.basename(f).rsplit('.',1)[0] for w in WHERE+['/var/lib/flatpak/exports/share/icons'] for f in glob.glob(f'{w}/hicolor/*/*/*') if not os.path.isdir(f)}|{os.path.basename(f).rsplit('.',1)[0] for f in glob.glob('/usr/share/pixmaps/*')}
apps={os.path.basename(f).rsplit('.',1)[0] for w in WHERE+['/var/lib/flatpak/exports/share/icons'] for f in glob.glob(f'{w}/hicolor/*/apps/*')}
bad+=[('a program\'s own, taken by ours',q) for q in sorted(apps) if ours.get(q)=='ours']+[('a program\'s own, taken by ours',q) for q,c in known.items() if ours.get(q)=='ours' and c<={'Applications','Categories'}]
for q in sorted(named|have):
    hit=None if q in ours else next((s for s in shorter(q) if s in ours),None)
    if hit and (q in known or q in have): bad.append(('a program\'s own, answered by '+hit,q))
    elif q in named and q not in ours and not any(s in known or s in have for s in shorter(q)): bad.append(('in no theme here at all',q))
print(len(named|have),'icons of programs'); print(len(bad),'wrong'); print(*bad[:40],sep='\n'); sys.exit(bool(bad))
