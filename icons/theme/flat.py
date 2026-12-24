"""Cuts the shapes themselves where a drawing asks for a clip: KDE draws with QtSvg, which passes over clip paths, and
so do other small SVG readers. What comes out has paths, strokes and gradients, and nothing else.
"""
import re,math,xml.etree.ElementTree as X
from shapely.geometry import Polygon,LineString,MultiLineString
from shapely.ops import unary_union,polygonize
from shapely.affinity import affine_transform
NS='{http://www.w3.org/2000/svg}'
NUM=re.compile(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?'); TOK=re.compile(r'([MmLlHhVvCcSsQqTtAaZz])|('+NUM.pattern+')')

def lines(d,tol):
    """The path as lists of points; a list that closes ends where it began."""
    # a flag of an arc may stand against the next number, so arcs are read number by number
    toks=[]; i=0; cmd=None; nth=0
    while i<len(d):
        c=d[i]
        if c in ' ,\t\n': i+=1; continue
        if c.isalpha() : cmd=c; nth=0; toks.append(c); i+=1; continue
        if cmd in 'Aa' and nth%7 in (3,4): toks.append(float(c)); i+=1
        else: m=NUM.match(d,i); toks.append(float(m.group())); i=m.end()
        nth+=1
    out=[]; cur=None; x=y=sx=sy=0.0; cx=cy=qx=qy=None; k=0; n=len(toks); c=None
    def bez(ps):
        nonlocal x,y
        far=max(math.dist(ps[j],((ps[0][0]*(len(ps)-1-j)+ps[-1][0]*j)/(len(ps)-1),(ps[0][1]*(len(ps)-1-j)+ps[-1][1]*j)/(len(ps)-1))) for j in range(1,len(ps)-1))
        m=max(1,min(64,math.ceil(math.sqrt(far/tol))))
        for j in range(1,m+1):
            t=j/m; q=ps
            while len(q)>1: q=[(a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t) for a,b in zip(q,q[1:])]
            cur.append(q[0])
        x,y=ps[-1]
    while k<n:
        if isinstance(toks[k],str): c=toks[k]; k+=1
        elif c in 'Mm': c='L' if c=='M' else 'l'
        rel=c.islower(); C=c.upper(); ox,oy=(x,y) if rel else (0,0)
        if C=='Z':
            if cur and cur[-1]!=(sx,sy): cur.append((sx,sy))
            if cur: out.append(cur)
            cur=None; x,y=sx,sy; cx=qx=None; continue
        def take(m):
            nonlocal k
            v=toks[k:k+m]; k+=m; return v
        if C=='M':
            if cur and len(cur)>1: out.append(cur)
            a,b=take(2); x,y=a+ox,b+oy; sx,sy=x,y; cur=[(x,y)]; cx=qx=None; continue
        if cur is None: cur=[(x,y)]
        if C=='L': a,b=take(2); x,y=a+ox,b+oy; cur.append((x,y)); cx=qx=None
        elif C=='H': a,=take(1); x=a+ox; cur.append((x,y)); cx=qx=None
        elif C=='V': a,=take(1); y=a+oy; cur.append((x,y)); cx=qx=None
        elif C in 'CS':
            if C=='C': a=take(6); p1=(a[0]+ox,a[1]+oy); a=a[2:]
            else: a=take(4); p1=(2*x-cx,2*y-cy) if cx is not None else (x,y)
            p2=(a[0]+ox,a[1]+oy); bez([(x,y),p1,p2,(a[2]+ox,a[3]+oy)]); cx,cy=p2; qx=None
        elif C in 'QT':
            if C=='Q': a=take(4); p1=(a[0]+ox,a[1]+oy); a=a[2:]
            else: a=take(2); p1=(2*x-qx,2*y-qy) if qx is not None else (x,y)
            bez([(x,y),p1,(a[0]+ox,a[1]+oy)]); qx,qy=p1; cx=None
        elif C=='A':
            rx,ry,phi,big,sweep,ex,ey=take(7); ex+=ox; ey+=oy; cx=qx=None
            if not rx or not ry: x,y=ex,ey; cur.append((x,y)); continue
            rx,ry=abs(rx),abs(ry); co,si=math.cos(math.radians(phi)),math.sin(math.radians(phi)); dx,dy=(x-ex)/2,(y-ey)/2; u,v=co*dx+si*dy,-si*dx+co*dy
            g=(u/rx)**2+(v/ry)**2
            if g>1: rx*=math.sqrt(g); ry*=math.sqrt(g)
            if (x,y)==(ex,ey): continue
            q=max(0,(rx*ry)**2-(rx*v)**2-(ry*u)**2)/((rx*v)**2+(ry*u)**2); q=math.sqrt(q)*(-1 if big==sweep else 1); a0,b0=q*rx*v/ry,-q*ry*u/rx
            mx,my=co*a0-si*b0+(x+ex)/2,si*a0+co*b0+(y+ey)/2; t0=math.atan2((v-b0)/ry,(u-a0)/rx); t1=math.atan2((-v-b0)/ry,(-u-a0)/rx); dt=t1-t0
            if sweep and dt<0: dt+=2*math.pi
            if not sweep and dt>0: dt-=2*math.pi
            m=max(2,min(96,math.ceil(abs(dt)/(2*math.acos(max(-1,1-min(1,tol/max(rx,ry))))))))
            for j in range(1,m): t=t0+dt*j/m; cur.append((co*rx*math.cos(t)-si*ry*math.sin(t)+mx,si*rx*math.cos(t)+co*ry*math.sin(t)+my))
            x,y=ex,ey; cur.append((x,y))
    if cur and len(cur)>1: out.append(cur)
    return out

def winding(ring,px,py):
    w=0
    for (ax,ay),(bx,by) in zip(ring,ring[1:]):
        if (ay<=py)!=(by<=py):
            if (bx-ax)*(py-ay)/(by-ay)+ax>px: w+=1 if by>ay else -1
    return w
def area(d,rule,tol):
    """What a fill covers, by the winding of its lines."""
    rings=[r if r[0]==r[-1] else r+[r[0]] for r in lines(d,tol)]; rings=[r for r in rings if len(r)>3]
    if not rings: return Polygon()
    if len(rings)==1:
        p=Polygon(rings[0])
        if p.is_valid: return p
    keep=[]
    for face in polygonize(unary_union(MultiLineString(rings))):
        q=face.representative_point(); w=[winding(r,q.x,q.y) for r in rings]
        if (sum(abs(v)%2 for v in w)%2 if rule=='evenodd' else sum(w)!=0): keep.append(face)
    return unary_union(keep) if keep else Polygon()
def f(v):
    t='%.3f'%v; t=t.rstrip('0').rstrip('.') if '.' in t else t; return '0' if t=='-0' else t
def path(g):
    d=''
    for p in getattr(g,'geoms',[g]):
        if p.geom_type!='Polygon' or p.area<1e-4: continue
        for r in [p.exterior,*p.interiors]: d+='M'+'L'.join(f'{f(x)} {f(y)}' for x,y in list(r.coords)[:-1])+'Z'
    return d
def matrix(t):
    m=(1,0,0,1,0,0)
    for name,args in re.findall(r'(\w+)\(([^)]*)\)',t or ''):
        v=[float(q) for q in NUM.findall(args)]
        if name=='translate': q=(1,0,0,1,v[0],v[1] if len(v)>1 else 0)
        elif name=='scale': q=(v[0],0,0,v[-1],0,0)
        elif name=='rotate':
            c,s=math.cos(math.radians(v[0])),math.sin(math.radians(v[0])); ax,ay=(v[1],v[2]) if len(v)>1 else (0,0); q=(c,s,-s,c,ax-c*ax+s*ay,ay-s*ax-c*ay)
        elif name=='matrix': q=tuple(v)
        else: raise ValueError(t)
        a,b,c,d,e,g=m; A,B,C,D,E,G=q; m=(a*A+c*B,b*A+d*B,a*C+c*D,b*C+d*D,a*E+c*G+e,b*E+d*G+g)
    return m
def undo(g,m):
    a,b,c,d,e,h=m; q=a*d-b*c; return affine_transform(g,[d/q,-c/q,-b/q,a/q,(c*h-d*e)/q,(b*e-a*h)/q])

def flat(svg):
    if '<clipPath' not in svg: return svg
    root=X.fromstring(svg); clips={}; grads={}; defs=root.find(NS+'defs')
    for e in list(defs):
        if e.tag==NS+'clipPath': clips[e.get('id')]=e[0].get('d'); defs.remove(e)
        else: grads[e.get('id')]=e
    made={}
    def paint(ref,box):
        """The same gradient, held to the box of the whole shape rather than what is left of it."""
        m=re.match(r'url\(#(\w+)\)',ref or '')
        if not m: return ref
        g=grads[m.group(1)]
        if g.get('gradientUnits')=='userSpaceOnUse': return ref
        key=(m.group(1),box)
        if key not in made:
            x0,y0,x1,y1=box; n=X.fromstring(X.tostring(g)); i=f'{m.group(1)}u{len(made)}'; n.set('id',i); n.set('gradientUnits','userSpaceOnUse')
            if g.tag==NS+'linearGradient' and (g.get('x1')==g.get('x2') or g.get('y1')==g.get('y2')):   # straight: no need of a matrix
                for a,o,w in (('x1',x0,x1-x0),('x2',x0,x1-x0),('y1',y0,y1-y0),('y2',y0,y1-y0)): n.set(a,f(o+w*float(g.get(a))))
            else: n.set('gradientTransform',f'matrix({f(x1-x0)} 0 0 {f(y1-y0)} {f(x0)} {f(y0)})')
            defs.append(n); made[key]=i
        return f'url(#{made[key]})'
    def walk(e,clip,scale):
        """`clip`: (area, its path if it is one path still) in the coordinates of e's parent."""
        out=[]
        for c in list(e):
            if c.tag==NS+'defs': continue
            m=matrix(c.get('transform')); k=scale*math.sqrt(abs(m[0]*m[3]-m[1]*m[2])); tol=.012/k
            here=clip and ((undo(clip[0],m),None) if c.get('transform') else clip)
            r=re.match(r'url\(#(\w+)\)',c.get('clip-path') or '')
            if r: q=clips[r.group(1)]; g=area(q,'nonzero',tol); here=(g,q) if not here else (here[0].intersection(g),None)
            c.attrib.pop('clip-path',None); c.attrib.pop('mask',None)
            if c.tag==NS+'g':
                walk(c,here,k)
                if not len(c): e.remove(c)
                elif not c.attrib:
                    at=list(e).index(c); e.remove(c)
                    for j,q in enumerate(list(c)): e.insert(at+j,q)
                continue
            if not here: continue
            d=c.get('d'); fill=c.get('fill'); st=c.get('stroke'); assert fill=='none' or not st,'fill and stroke in one'
            if st: g=unary_union([LineString(l).buffer(float(c.get('stroke-width'))/2,quad_segs=12) for l in lines(d,tol)]); whole=unary_union([LineString(l) for l in lines(d,tol)])
            else: g=whole=area(d,c.get('fill-rule'),tol)
            if g.is_empty: e.remove(c); continue
            # All of it shows: left as it is, unless it is what two shapes leave of each other. Their sides lie on one
            # another there, and Qt draws a hair along them when it enlarges the picture.
            if here[0].buffer(tol*2).contains(g) and (st or d.upper().count('M')<2): continue
            left=g.intersection(here[0]); ink=paint(st or fill,tuple(round(v,3) for v in whole.bounds)); q=here[1] if here[1] and g.buffer(tol*2).contains(here[0]) else path(left.simplify(tol/2))
            if not q: e.remove(c); continue
            for a in ('stroke','stroke-width','stroke-linecap','stroke-linejoin','fill-rule'): c.attrib.pop(a,None)
            c.set('d',q); c.set('fill',ink)
            if 'M' in q[1:]: c.set('fill-rule','evenodd')
    walk(root,None,1.0)
    X.register_namespace('','http://www.w3.org/2000/svg'); s=X.tostring(root,encoding='unicode')
    used=set(re.findall(r'url\(#(\w+)\)',s)); 
    for g in list(defs):
        if g.get('id') not in used: defs.remove(g)
    if not len(defs): root.remove(defs)
    return X.tostring(root,encoding='unicode').replace(' />','/>')+'\n'
