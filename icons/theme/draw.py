"""The parts every icon is made of: colours, the house corner, paths on whole pixels, and light from above.

An icon is drawn for each size, not shrunk: `K` turns the design's 64 units into that size's pixels, and `K.p` puts an
edge on a whole one. `K.fine` says how much detail fits.
"""
import math,re
from glyphs import G,bits,fit
from flat import flat

def _lin(c): return 12.92*c if c<=.0031308 else 1.055*c**(1/2.4)-.055
def _rgb(L,C,h):
    a=C*math.cos(math.radians(h)); b=C*math.sin(math.radians(h))
    l=(L+.3963377774*a+.2158037573*b)**3; m=(L-.1055613458*a-.0638541728*b)**3; s=(L-.0894841775*a-1.291485548*b)**3
    return (4.0767416621*l-3.3077115913*m+.2309699292*s, -1.2684380046*l+2.6097574011*m-.3413193965*s, -.0041960863*l-.7034186147*m+1.707614701*s)
def ok(L,C,h):
    """OKLCH as a hex colour, less colourful if the screen can't show it."""
    while True:
        r=_rgb(L,C,h)
        if all(-1e-4<=v<=1.0001 for v in r) or C<=0: break
        C-=.004
    return '#'+''.join('%02x'%round(255*min(1,max(0,_lin(max(0,v))))) for v in r)

class Ramp:
    """One material, from its lit edge to its shaded one. Deeper colours lean by `lean` degrees, as real ones do."""
    def __init__(s,h,lean,c=1.0,l=0.0):
        k=lambda L,C,t: ok(min(.985,L+l),C*c,h+lean*t)
        s.line=k(.900,.050,-.1); s.hi=k(.815,.085,0); s.mid=k(.745,.112,.45); s.lo=k(.655,.132,1)
        s.rim=k(.500,.125,1.2); s.back_hi=k(.600,.135,1); s.back=k(.515,.130,1.2); s.back_lo=k(.410,.105,1.4)
        s.ink=k(.360,.095,1.3); s.deep=k(.255,.065,1.4); s.solid=k(.600,.140,.9); s.pale=k(.950,.025,0)

# `glow` is the folders' own: the blue of the Glow look. The others are for kinds of files, and for folders one colours.
HUE=dict(glow=Ramp(277,3,1.0), honey=Ramp(80,-20,1.05,.03), coral=Ramp(50,-10,1.0), rose=Ramp(8,-8,.90), violet=Ramp(306,-8,.88), blue=Ramp(256,8,.95),
         teal=Ramp(200,10,.72), green=Ramp(156,6,.80), slate=Ramp(272,2,.16,-.02), red=Ramp(25,-3,1.08,-.03), ink=Ramp(280,4,.14,-.38), kraft=Ramp(70,-10,.52,-.04))

# The same drawings for the colour choice "Muted" (ryokenstein, `accent.zig`): a grey folder, and few colours, all of them dusty.
# The colours are the names' in there: olive, clay, moss, sea, rose and purple.
def quiet():
    """From here on everything is drawn in the quiet colours."""
    dim=lambda h,c,l=-.10: Ramp(h,0,c,l)
    HUE.update(glow=dim(200,.05), honey=dim(105,.44), coral=dim(48,.40), rose=dim(8,.30), violet=dim(305,.42), blue=dim(235,.20), teal=dim(192,.24), green=dim(135,.32),
               slate=dim(200,.04,-.14), red=dim(25,.52,-.12), ink=Ramp(200,0,.04,-.40), kraft=dim(65,.24,-.12))

def calm(svg):
    """The colours that no ramp gives, such as the picture on a screen: as bright as they were, and no more colourful than the rest."""
    def less(m):
        c=[int(m[1][i:i+2],16) for i in (0,2,4)]; wide=max(c)-min(c); most=52
        if wide<=most: return m[0]
        grey=.2126*c[0]+.7152*c[1]+.0722*c[2]; return '#'+''.join('%02x'%round(grey+(v-grey)*most/wide) for v in c)
    return re.sub(r'#([0-9a-fA-F]{6})\b',less,svg)

ROUND=.6592  # the handle of a cubic that follows |x|^n + |y|^n = 1 at n = 2^1.25, the house corner
def f(v):
    t='%.3f'%v; return t.rstrip('0').rstrip('.') if '.' in t else t
def rr(x,y,w,h,r,tl=None,tr=None,br=None,bl=None):
    """A rectangle with the house corner."""
    m=min(w,h)/2; R=[min(m,r if q is None else q) for q in (tl,tr,br,bl)]; k=1-ROUND
    a,b,c,d=R
    return (f'M{f(x+a)} {f(y)}H{f(x+w-b)}C{f(x+w-b*k)} {f(y)} {f(x+w)} {f(y+b*k)} {f(x+w)} {f(y+b)}V{f(y+h-c)}'
            f'C{f(x+w)} {f(y+h-c*k)} {f(x+w-c*k)} {f(y+h)} {f(x+w-c)} {f(y+h)}H{f(x+d)}C{f(x+d*k)} {f(y+h)} {f(x)} {f(y+h-d*k)} {f(x)} {f(y+h-d)}'
            f'V{f(y+a)}C{f(x)} {f(y+a*k)} {f(x+a*k)} {f(y)} {f(x+a)} {f(y)}Z')
def soft(pts,r):
    """A shape of straight sides with its corners rounded by `r`."""
    d=''; n=len(pts)
    for i,(x,y) in enumerate(pts):
        a,b=pts[i-1],pts[(i+1)%n]; q=[]
        for (u,v) in (a,b): l=math.hypot(u-x,v-y); t=min(r,l/2)/l; q.append((x+(u-x)*t,y+(v-y)*t))
        d+=f"{'L' if d else 'M'}{f(q[0][0])} {f(q[0][1])}Q{f(x)} {f(y)} {f(q[1][0])} {f(q[1][1])}"
    return d+'Z'
def circle(x,y,r): return f'M{f(x-r)} {f(y)}A{f(r)} {f(r)} 0 1 1 {f(x+r)} {f(y)}A{f(r)} {f(r)} 0 1 1 {f(x-r)} {f(y)}Z'

class K:
    """A sheet of `size` pixels for a design of 64 units."""
    def __init__(s,size): s.size=size; s.k=size/64; s.defs=[]; s.out=[]; s.n=0; s.fine=0 if size<20 else 1 if size<30 else 2 if size<44 else 3
    def u(s,v): return v*s.k
    def p(s,v): return float(math.floor(v*s.k+.5))              # on a whole pixel
    def w(s,v,least=1): return max(least,round(v*s.k))           # a width of whole pixels
    def line(s,v): return max(1.0,round(v*s.k*2)/2) if s.fine<3 else max(1,v*s.k)
    def grad(s,stops,x1=0,y1=0,x2=0,y2=1,user=False):
        s.n+=1; i='g%d'%s.n; st=''
        for q in stops:
            at,c=q[0],q[1]; o='' if len(q)<3 else f' stop-opacity="{f(q[2])}"'
            st+=f'<stop offset="{f(at)}" stop-color="{c}"{o}/>'
        un=' gradientUnits="userSpaceOnUse"' if user else ''
        s.defs.append(f'<linearGradient id="{i}" x1="{f(x1)}" y1="{f(y1)}" x2="{f(x2)}" y2="{f(y2)}"{un}>{st}</linearGradient>'); return f'url(#{i})'
    def glow(s,stops,cx=.5,cy=.5,r=.5):
        s.n+=1; i='g%d'%s.n
        s.defs.append(f'<radialGradient id="{i}" cx="{f(cx)}" cy="{f(cy)}" r="{f(r)}">'+''.join(f'<stop offset="{f(q[0])}" stop-color="{q[1]}" stop-opacity="{f(q[2] if len(q)>2 else 1)}"/>' for q in stops)+'</radialGradient>'); return f'url(#{i})'
    def clip(s,d):
        s.n+=1; i='c%d'%s.n; s.defs.append(f'<clipPath id="{i}"><path d="{d}"/></clipPath>'); return i
    def add(s,d,fill='none',op=None,stroke=None,sw=None,extra=''):
        a=f' fill="{fill}"'
        if op is not None and op<1: a+=f' opacity="{f(op)}"'
        if stroke: a+=f' stroke="{stroke}" stroke-width="{f(sw)}" stroke-linecap="round" stroke-linejoin="round"'
        s.out.append(f'<path d="{d}"{a}{extra}/>')
    def open(s,extra): s.out.append(f'<g {extra}>')
    def shut(s): s.out.append('</g>')
    def ground(s,d,much=1.0):
        """Where it stands: a soft shadow close under it."""
        if s.fine==0: return
        n=max(3,min(10,s.size//16))
        for dy,o in [(3.0*(i+1)/n,.34/n*(1.5-i/n)) for i in range(n)] if s.fine>=2 else ((1/s.k*.9,.18),):
            s.add(d,'#120c1c',o*much,extra=f' transform="translate(0 {f(dy*s.k)})"')
    def glyph(s,d,x,y,size,fill,op=None,under=None,rule=False):
        """A symbol of a 24 grid, `size` pixels wide at pixel (x, y). `under`: a lit lower edge, so it lies pressed in."""
        t=f' transform="translate({f(x)} {f(y)}) scale({f(size/24)})"'+(' fill-rule="evenodd"' if rule else '')
        if under and s.fine>=2: s.add(d,under,.6,extra=f' transform="translate({f(x)} {f(y+max(.5,.8*s.k))}) scale({f(size/24)})"'+(' fill-rule="evenodd"' if rule else ''))
        s.add(d,fill,op,extra=t)
    def sign(s,name,x,y,size,fill,op=None,under=None):
        """The symbol `name`, from its own pixels where it has them."""
        t=f' transform="translate({f(x)} {f(y)})"'; o=1 if op is None else op; b=bits(name,size)
        if b:
            s.add(b[0],fill,op,extra=t)
            if b[1]: s.add(b[1],fill,o*.5,extra=t)
            return
        parts=fit(name,size) if size<=44 else None
        if not parts: return s.glyph(G[name],x,y,size,fill,op,under,True)
        def put(dy,c,o):
            t=f' transform="translate({f(x)} {f(y+dy)})"'
            for q in parts:
                if q[0]=='f': s.add(q[1],c,o,extra=t+' fill-rule="evenodd"')
                else: s.add(q[1],'none',o,stroke=c,sw=q[2],extra=t)
        if under and s.fine>=2: put(max(.5,.8*s.k),under,.6)
        put(0,fill,op)
    def svg(s):
        z=s.size
        return flat(f'<svg xmlns="http://www.w3.org/2000/svg" width="{z}" height="{z}" viewBox="0 0 {z} {z}">'+('<defs>'+''.join(s.defs)+'</defs>' if s.defs else '')+''.join(s.out)+'</svg>\n')
def make(fn,size,**k):
    """The drawing `fn` at `size` pixels, as SVG."""
    s=K(size); fn(s,**k); return s.svg()
