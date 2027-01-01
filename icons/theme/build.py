#!/usr/bin/env python3
"""Makes the icon theme: one drawing of every icon, links for its other names, and links to the desktop's own
symbols where ours would be shown in their place. `build.py OUT [FOLDER]`: FOLDER is the icons folder it will lie in
once installed, if that is another one than OUT's. A theme whose name ends in "Muted" gets the quiet colours.

A desktop looks for `audio-volume-high` in the first theme, then there for `audio-volume`, for `audio` and for
`audio-x-generic`, and only then in the next theme. So a theme that has a picture for sound files must also know the
name of every other thing that begins with "audio", or the volume button becomes a record."""
import collections,configparser,glob,os,re,shutil,sys
import draw,kinds
from kinds import SET,kind,make
SIZE=64 # one drawing, whatever size it is shown at; its edges are on whole pixels here, and at 128 and 256
MIME='/usr/share/mime'; PARENTS=['Papirus-Dark','breeze-dark','breeze','Adwaita','hicolor']; WHERE=[os.path.expanduser('~/.local/share/icons'),'/usr/share/icons']
MEDIA={'text','application','image','audio','inode','video','message','model','multipart','x-content','x-epoc'}
def shorter(name):
    """The names KIconLoader tries in one theme, in turn (kiconloader.cpp, findMatchingIcon)."""
    gen=name.endswith('-x-generic'); n=name
    while n:
        yield n
        if gen: return
        i=n.rfind('-')
        if i>1:
            n=n[:i]
            if n.endswith('-x'): n=n[:-2]
        elif n in MEDIA: n+='-x-generic'; gen=True
        else: return
def theme(name):
    """[(folder, size, scale, context, names)] of an installed theme."""
    out=[]
    for w in WHERE:
        ini=f'{w}/{name}/index.theme'
        if not os.path.exists(ini): continue
        c=configparser.RawConfigParser(strict=False); c.read(ini); t=c['Icon Theme']; seen=set()
        for d in (t.get('Directories','')+','+t.get('ScaledDirectories','')).split(','):
            d=d.strip(); p=f'{w}/{name}/{d}'
            if d and d not in seen and d in c and os.path.isdir(p):
                seen.add(d); out.append((p,int(c[d].get('Size',16)),int(c[d].get('Scale',1)),c[d].get('Context',''),{q.rsplit('.',1)[0]:q for q in os.listdir(p) if q.endswith(('.svg','.png'))},c[d].get('Type','Threshold')))
        break
    return out
def types():
    g={}; ic={}
    for l in open(f'{MIME}/generic-icons'): a,b=l.strip().split(':'); g[a]=b
    if os.path.exists(f'{MIME}/icons'):
        for l in open(f'{MIME}/icons'): a,b=l.strip().split(':'); ic[a]=b
    for t in (l.strip() for l in open(f'{MIME}/types')): yield t,ic.get(t,t.replace('/','-')),g.get(t,t.split('/')[0]+'-x-generic')
def ranges(Z):
    # between two sizes the larger drawing is used, a little smaller
    for i,z in enumerate(Z): yield z,(1 if i==0 else Z[i-1]+1),(z if i<len(Z)-1 else 1024)
MARK='Comment=RyOS: the Glow look'
C=dict(places='Places',mimetypes='MimeTypes',devices='Devices',emblems='Emblems',status='Status')
def plan(themes):
    """{context: [(name, drawing, {other names})]}, and which names of others need a link."""
    names={n:ctx for ctx,p in SET.items() for n,_,_ in p}; more=collections.defaultdict(set); known=collections.defaultdict(set)
    for th in themes.values():
        for _,_,_,ctx,ns,_ in th:
            for q in ns: known[q].add(ctx)
    # A program's name is its own, whatever else it may mean: Tape is no cassette.
    program={os.path.basename(f).rsplit('.',1)[0] for w in WHERE+['/var/lib/flatpak/exports/share/icons'] for f in glob.glob(f'{w}/hicolor/*/apps/*')}|{q for q,c in known.items() if c<={'Applications','Categories'}}
    for ctx,p in SET.items():
        for n,_,a in p:
            for q in a.split():
                if q not in names and q not in program: names[q]=ctx; more[n].add(q)
    own={n for ctx in SET for n,_,_ in SET[ctx]}; al={q:n for n,s in more.items() for q in s}
    for t,n,g in types():
        for q in {n,g}:
            if q not in names and q not in program:
                k=kind(q if q==n else g,g,own); k=al.get(k,k); names[q]='mimetypes'; more[k].add(q)
    # names of file types that other themes know and this list of types doesn't
    for q,ctx in known.items():
        if q not in names and ctx=={'MimeTypes'} and not re.search(r'-symbolic|-rtl',q):
            g=q.split('-')[0]+'-x-generic'; k=kind(q,g if g in names else 'application-x-generic',own); names[q]='mimetypes'; more[al.get(k,k)].add(q)
    keep={}
    for q,ctx in known.items():
        if q in names: continue
        hit=next((s for s in shorter(q) if s in names),None)
        if hit and not (ctx<={'Places','MimeTypes'} and not re.search(r'-symbolic|-rtl',q)): keep[q]=hit
    return more,keep,names
def link(target,d):
    """What a link in the folder `d` says to get to `target`. Beside each other in one icons folder it is the way from
    here to there: an app in a sandbox sees that folder as /run/host/share/icons, where a full address leads nowhere, and
    GTK ends a program whose icons can't be opened."""
    a,b=os.path.dirname(os.path.dirname(os.path.dirname(d))),target
    return os.path.relpath(b,d) if b.startswith(a+'/') else b
def main(out,at=None):
    out=os.path.abspath(out); name=os.path.basename(out)
    if name.endswith('Muted'): draw.quiet(); kinds.quiet()
    end=out; at=f'{at or os.path.dirname(out)}/{name}'; out+='.new'
    for d in (end,out):  # only ever one of its own goes
        if os.path.lexists(d) and not (os.path.isfile(f'{d}/index.theme') and MARK in open(f'{d}/index.theme').read()) and (d==end or os.listdir(d)): sys.exit(f'{d} is not a theme made here; nothing done')
    if os.path.exists(out): shutil.rmtree(out)
    os.makedirs(out); open(f'{out}/index.theme','w').write(MARK)
    themes={p:theme(p) for p in PARENTS}; more,keep,names=plan(themes); dirs=[]; files=links=0
    for ctx,part in SET.items():
        d=f'{ctx}/{SIZE}'; os.makedirs(f'{out}/{d}'); dirs.append((d,C[ctx],SIZE,1,1024,'Scalable'))
        for n,(fn,a),_ in part:
            svg=make(fn,SIZE,**a); open(f'{out}/{d}/{n}.svg','w').write(draw.calm(svg) if name.endswith('Muted') else svg); files+=1
            for q in sorted(more[n]): os.symlink(f'{n}.svg',f'{out}/{d}/{q}.svg'); links+=1
    got=collections.defaultdict(dict)
    for q in keep:
        for p in PARENTS:
            here=[(d,z,s,ty) for d,z,s,_,ns,ty in themes[p] if q in ns and s==1]
            if here:
                for d,z,s,ty in here: got[z if ty!='Scalable' or z<=64 else 64].setdefault(q,f'{d}/{[ns for dd,_,_,_,ns,_ in themes[p] if dd==d][0][q]}')
                break
    Z=sorted(z for z in got if z<=256)
    for z,lo,hi in ranges(Z):
        d=f'others/{z}'; os.makedirs(f'{out}/{d}'); dirs.append((d,'Actions',z,lo,hi,'Scalable'))
        for q,f_ in got[z].items(): os.symlink(link(f_,f'{at}/{d}'),f'{out}/{d}/{os.path.basename(f_)}')
    t=f'[Icon Theme]\nName={name}\n{MARK}\nInherits={",".join(PARENTS[:2]+PARENTS[-1:])}\nExample=folder\nFollowsColorScheme=true\nDirectories='+','.join(d[0] for d in dirs)+'\n'
    for k,v in dict(Desktop=48,Toolbar=22,MainToolbar=22,Small=16,Panel=48,Dialog=48).items(): t+=f'{k}Default={v}\n{k}Sizes=16,22,24,32,48,64,128,256\n'
    for d,ctx,z,lo,hi,ty in dirs: t+=f'\n[{d}]\nContext={ctx}\nSize={z}\nMinSize={lo}\nMaxSize={hi}\nType={ty}\n'
    open(f'{out}/index.theme','w').write(t)
    if os.path.exists(end): os.rename(end,out+'.old')     # so there is a whole theme there at every moment but one
    os.rename(out,end); shutil.rmtree(out+'.old',ignore_errors=True)
    print(sum(len(p) for p in SET.values()),'icons,',files,'drawings,',links,'links to them;',len(names),'names;',len(keep),'names left to the desktop,',sum(map(len,got.values())),'links')
if __name__=='__main__': main(*sys.argv[1:3])
