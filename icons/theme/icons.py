from draw import *
from glyphs import G,BITS

SKIES=[(('#4b46d8','#a05be0','#ff8a7d'),'#4a34b4','#241a63','#fff0b8'),(('#2b7de9','#7cc4ff','#e9f6ff'),'#3f9a6b','#1f5f4a','#ffffff'),(('#0f2f5f','#2e7fa8','#ffd9a0'),'#1f5a78','#0d2b45','#fff2cf'),
       (('#ff7a59','#ffb36b','#ffe7b0'),'#b2495a','#5c2747','#fffbe6'),(('#1b1f4a','#4b3f97','#b07ad6'),'#2c2764','#141337','#f4ecff'),(('#6cc7c0','#c6efe0','#fff7df'),'#5c9f7d','#2d6353','#ffffff'),
       (('#f59ab5','#ffd0c2','#fff1dc'),'#c26a86','#7a3a5e','#ffffff'),(('#8fa3b8','#cfd9e2','#f3f5f6'),'#6c7f8e','#3a4a57','#ffffff')]
def scene(s,x,y,w,h,n,r=0):
    """Photo `n`: a sky, a sun and two hills, none like another."""
    sky,far,near,sun=SKIES[n%len(SKIES)]; box=rr(x,y,w,h,r) if r else f'M{f(x)} {f(y)}h{f(w)}v{f(h)}h{f(-w)}Z'; v=lambda a,m: ((n*a)%m)/m; X=lambda t:x+w*t; Y=lambda t:y+h*t
    s.add(box,s.grad([(0,sky[0]),(.55,sky[1]),(1,sky[2])],0,0,.12,1)); cl=s.clip(box); s.open(f'clip-path="url(#{cl})"')
    sx,sy,R=.2+.6*v(37,17),.22+.2*v(23,11),min(w,h)*(.07+.05*v(13,7)); s.add(circle(X(sx),Y(sy),R*1.8),sun,.22); s.add(circle(X(sx),Y(sy),R),sun,.95)
    a,b,c=.62+.1*v(19,9),.38+.16*v(31,13),.25+.5*v(41,19)
    s.add(f'M{f(X(-.05))} {f(Y(a+.12))}C{f(X(c*.4))} {f(Y(a))} {f(X(c*.7))} {f(Y(b))} {f(X(c))} {f(Y(b))}C{f(X(c+.14))} {f(Y(b))} {f(X(c+.3))} {f(Y(a))} {f(X(1.05))} {f(Y(a-.06))}V{f(Y(1.1))}H{f(X(-.05))}Z',far)
    a=.78+.06*v(29,8); s.add(f'M{f(X(-.05))} {f(Y(a))}C{f(X(.25))} {f(Y(a-.14))} {f(X(.45))} {f(Y(a+.12))} {f(X(.65))} {f(Y(a))}S{f(X(.92))} {f(Y(a-.12))} {f(X(1.05))} {f(Y(a-.02))}V{f(Y(1.1))}H{f(X(-.05))}Z',near); s.shut()

# ── the folder ──
def folder(s,ramp='glow',glyph=None,paper=True,peek=None,open_=False):
    c=HUE[ramp]; p=s.p; F=s.fine
    x0,x1=p(3.5),s.size-p(3.5); top,bot=p(8),p(56); lip=p(14); r=s.u(7) if F else 2
    tab=p(29) if F else p(28); cut=s.u(5) if F else 1
    # back, with its tab
    k=1-ROUND
    back=(f'M{f(x0)} {f(top+r)}C{f(x0)} {f(top+r*k)} {f(x0+r*k)} {f(top)} {f(x0+r)} {f(top)}H{f(tab-cut)}C{f(tab-cut*.3)} {f(top)} {f(tab)} {f(top+(lip-top)*.35)} {f(tab+cut*.55)} {f(top+(lip-top)*.68)}'
          f'C{f(tab+cut)} {f(lip)} {f(tab+cut*1.25)} {f(lip)} {f(tab+cut*2)} {f(lip)}H{f(x1-r)}C{f(x1-r*k)} {f(lip)} {f(x1)} {f(lip+r*k)} {f(x1)} {f(lip+r)}V{f(bot-r)}C{f(x1)} {f(bot-r*k)} {f(x1-r*k)} {f(bot)} {f(x1-r)} {f(bot)}H{f(x0+r)}C{f(x0+r*k)} {f(bot)} {f(x0)} {f(bot-r*k)} {f(x0)} {f(bot-r)}Z')
    s.ground(rr(x0,p(20),x1-x0,bot-p(20),r))
    s.add(back,s.grad([(0,c.back_hi),(.5,c.back),(1,c.back_lo)],.2,0,.5,.8))
    if F>=2:  # light along the tab's top
        e=max(1,s.u(.9)); cl=s.clip(back)
        s.add(back,stroke=c.mid,sw=2*e,op=.5,extra=f' clip-path="url(#{cl})"')
        s.add(rr(x0-9,p(28),x1-x0+18,s.size,0),c.back,.9,extra=f' clip-path="url(#{cl})"')
    if peek and F>=2:  # the newest pictures in it, standing up
        for i,(n,px,ang,py) in enumerate(((peek[0],13,-7,11),(peek[1 % len(peek)],33,6,10),(peek[2 % len(peek)],22,-1,7))):
            pw,ph=s.u(20),s.u(26); a,b=s.u(px),s.u(py); s.open(f'transform="rotate({ang} {f(a+pw/2)} {f(b+ph)})"')
            s.add(rr(a-s.u(.6),b+s.u(.8),pw+s.u(1.2),ph,s.u(3)),'#120c1c',.22); s.add(rr(a,b,pw,ph,s.u(2.6)),'#ffffff'); scene(s,a+s.u(1.3),b+s.u(1.3),pw-s.u(2.6),ph,n,s.u(1.6)); s.shut()
    elif paper and F>=1:
        a=p(8.5); y=p(18) if not open_ else p(11); s.add(rr(a,y,s.size-2*a,p(46)-y,s.u(3.5)),s.grad([(0,'#ffffff'),(1,c.pale)]))
    elif paper and open_: s.add(rr(x0+1,p(20),x1-x0-2,p(34)-p(20),0),'#f3f4fc')
    # front, whose upper edge is the wave
    lo,hi=((p(23.5),p(18.5)) if not open_ else (p(33),p(29))) if F else ((p(24),p(24)) if not open_ else (p(32),p(32))); lo=max(lo,hi+(1 if F else 0)); rim=max(1,p(2))
    def front(x,w,lo,hi,b,r):
        a,z=x,x+w; mid=x+w*.5; d=w*.115
        if lo==hi: return rr(a,lo,w,b-lo,r,tl=1,tr=1)
        return (f'M{f(a)} {f(lo+r)}C{f(a)} {f(lo+r*k)} {f(a+r*k)} {f(lo)} {f(a+r)} {f(lo)}H{f(mid-d)}C{f(mid-d*.25)} {f(lo)} {f(mid+d*.25)} {f(hi)} {f(mid+d)} {f(hi)}'
                f'H{f(z-r)}C{f(z-r*k)} {f(hi)} {f(z)} {f(hi+r*k)} {f(z)} {f(hi+r)}V{f(b-r)}C{f(z)} {f(b-r*k)} {f(z-r*k)} {f(b)} {f(z-r)} {f(b)}H{f(a+r)}C{f(a+r*k)} {f(b)} {f(a)} {f(b-r*k)} {f(a)} {f(b-r)}Z')
    fx,fw=(x0-(1 if F>=2 else 0)*max(0,round(s.u(.6))),x1-x0+2*(1 if F>=2 else 0)*max(0,round(s.u(.6))))
    if F>=2: s.add(front(fx,fw,lo-s.u(1),hi-s.u(1),bot,r),c.back_lo,.35)
    s.add(front(fx,fw,lo,hi,bot,r),c.rim)
    body=front(fx,fw,lo,hi,bot-rim,r)
    s.add(body,s.grad([(0,c.hi),(.48,c.mid),(1,c.lo)],.3,0,.55,1))
    if F>=1:
        cl=s.clip(body); e=max(1,s.u(1.1))
        s.open(f'clip-path="url(#{cl})"')
        lit=front(fx,fw,lo,hi,bot+s.size,r); low=front(fx,fw,lo+e,hi+e,bot+s.size,r)
        s.add(lit+low,c.line,.70 if F>=2 else .6,extra=' fill-rule="evenodd"')
        if F>=3: s.add(f'M{f(fx)} {f(p(36))}Q{f(s.u(22))} {f(p(30))} {f(s.u(40))} {f(p(40))}T{f(fx+fw)} {f(p(36))}V{f(s.size)}H{f(fx)}Z',c.lo,.16)
        s.shut()
    if glyph and F>=0:
        z={0:8,1:8 if s.size<23 else 10,2:12 if s.size<36 else 14}.get(F) or 2*round(s.u(22)/2); gx=round((s.size-z)/2); gy=round((lo+bot-rim)/2-z/2+ (0 if F==0 else -.6 if s.size in (23,24) else s.u(1)))
        ink=(s.grad([(0,c.deep),(1,c.ink)]) if F>=2 else c.deep) if ramp!='ink' else '#ece9ff'
        s.sign(glyph,gx,gy,z,ink,.9 if ramp!='ink' else 1,under=c.line if ramp!='ink' else None)

# ── the page ──
def page(s,ramp=None,glyph=None,body='lines',dark=False,glyph_size=None,label=None):
    """A sheet with a turned corner. Its kind is the colour of the wave at its foot, and the symbol on that."""
    p=s.p; F=s.fine
    w={0:12,1:p(46),2:p(46)}.get(F,p(46)); w-=(s.size-w)%2; x=(s.size-w)/2; y=p(4) if F else 1; b=p(61) if F else 15; hh=b-y
    r=s.u(5) if F else 1.5; t=p(15) if F else 4; rim=max(1,p(1.4)) if F else 0
    k=1-ROUND
    def sheet(y,b): return (f'M{f(x+r)} {f(y)}H{f(x+w-t)}L{f(x+w)} {f(y+t)}V{f(b-r)}C{f(x+w)} {f(b-r*k)} {f(x+w-r*k)} {f(b)} {f(x+w-r)} {f(b)}H{f(x+r)}C{f(x+r*k)} {f(b)} {f(x)} {f(b-r*k)} {f(x)} {f(b-r)}V{f(y+r)}C{f(x)} {f(y+r*k)} {f(x+r*k)} {f(y)} {f(x+r)} {f(y)}Z')
    whole=sheet(y,b); top=sheet(y,b-rim); c=HUE[ramp] if ramp else None; ink=HUE['ink']
    paper=[(0,'#ffffff'),(.6,'#f6f6fb'),(1,'#e6e7f1')] if not dark else [(0,'#4a4660'),(.5,'#322f45'),(1,'#232032')]
    s.ground(whole); s.add(whole,(c.rim if c else '#b9bccb') if F else ('#c9ccd8' if not dark else '#191724'))
    if c: q=p(46) if F else 12; paper_=f'M{f(x+r)} {f(y)}H{f(x+w-t)}L{f(x+w)} {f(y+t)}V{f(q)}H{f(x)}V{f(y+r)}C{f(x)} {f(y+r*k)} {f(x+r*k)} {f(y)} {f(x+r)} {f(y)}Z'
    else: paper_=top
    s.add(paper_,s.grad(paper,.2,0,.4,1))
    cl=s.clip(top); s.open(f'clip-path="url(#{cl})"')
    if F>=2: s.add(paper_,stroke='#ffffff' if not dark else '#8d86ad',sw=2*max(1,s.u(.8)),op=.9 if not dark else .55)
    if not dark: s.add(paper_ if c else whole,stroke='#6d7291',sw=2*(max(1,s.u(.55)) if F else .5),op=.34 if F else .8)
    if c:
        # the wave: the same line as on the folder's front
        hi,lo=(p(36),p(40.5)) if F else (10,10); m=x+w*.5; d=w*.14; e=max(1,s.u(1.1))
        def wave(o): return f'M{f(x-1)} {f(lo+o)}H{f(m-d)}C{f(m-d*.25)} {f(lo+o)} {f(m+d*.25)} {f(hi+o)} {f(m+d)} {f(hi+o)}H{f(x+w+1)}V{f(b+2)}H{f(x-1)}Z'
        if F>=2: s.add(wave(-s.u(1.2)),c.back_lo if not dark else '#000',.14)
        s.add(wave(0),s.grad([(0,c.mid if not dark else c.mid),(1,c.lo)],.3,0,.6,1) if ramp=='honey' else s.grad([(0,c.solid),(1,c.back)],.3,0,.6,1))
        if F>=1: s.add(wave(0)+wave(e),c.hi,.55,extra=' fill-rule="evenodd"')
    foot=(p(33) if F else 9) if c else b-p(8)
    if body=='lines' and F>=0:
        col='#b7bbcc' if not dark else '#77718f'; n=0; a=x+p(8) if F else x+2; lh=max(1,p(2.6)) if F else 1; gap=p(7) if F else 2; yy=y+(p(11) if F else 3)
        lens=[.40,.62,.70,.52,.68,.60,.44]
        while yy+lh<=foot and n<7:
            wd=round((w-2*(a-x))*min(1,lens[n]/.70)); wd=min(wd, x+w-t-a-1 if yy<y+t+1 else wd)
            s.add(rr(a,yy,wd,lh,lh/2 if F else 0),col); yy+=gap; n+=1
    if body=='code' and F>=1:
        a=x+p(7); lh=max(1,p(2.8)); gap=p(6.6); yy=y+p(10); rows=[(0,.30,'#ff8fa3'),(.12,.42,'#ffd166'),(.12,.55,'#7ee0c0'),(.24,.34,'#9db4ff'),(0,.22,'#ff8fa3')]; W=w-2*(a-x)
        for q,l,col in rows:
            if yy+lh>foot: break
            if not (yy<y+t+1 and a+W*(q+l)>x+w-t-1): s.add(rr(round(a+W*q),yy,round(W*l),lh,lh/2),col)
            yy+=gap
    if body=='code' and F==0:
        for a,yy,l,col in ((x+2,4,3,'#ff8fa3'),(x+3,6,5,'#ffd166'),(x+3,8,4,'#7ee0c0')): s.add(rr(a,yy,l,1,0),col)
    if body=='grid' and F>=1:
        a=x+p(7); W=w-2*(a-x); yy=y+t+max(1,p(2)); rh=p(5); lw=max(1,round(s.u(1)))
        n=max(2,int((foot+s.u(2)-yy-lw)//rh))
        for i in range(n+1): s.add(rr(a,yy+i*rh,W,lw,0),'#b7bbcc')
        for j in range(4): s.add(rr(round(a+j*(W-lw)/3),yy,lw,n*rh+lw,0),'#b7bbcc')
    if body=='zip':
        zw=max(2,p(7)); zw+=(s.size-zw)%2; zx=(s.size-zw)/2; end=b-p(9) if F else 11; n=0; yy=y; st=max(1,p(3.2)) if F else 1
        if F>=1: s.add(rr(zx-max(1,p(2)),y,zw+2*max(1,p(2)),end-y+max(1,p(2)),s.u(2.5),tl=0,tr=0),'#d8dbe7')
        while yy+st<=end-(p(11) if F else 3):
            s.add(rr(zx+(0 if n%2 else zw/2),yy,zw/2,st,0),'#7d8299'); yy+=st; n+=1
        ph=end-yy; s.add(rr(zx,yy,zw,ph,s.u(2.4) if F>=1 else 0),s.grad([(0,'#8a90a8'),(1,'#565b73')]))
        if F>=2: hw=max(1,p(2.4)); hw+=(s.size-hw)%2; s.add(rr((s.size-hw)/2,yy+ph*.45,hw,ph*.36,hw/2),'#e6e8f1')
    if body=='grid' and F==0:
        s.add('M4 6h8v1h-8ZM4 8h8v1h-8Z','#b7bbcc'); s.add('M6 4h1v5h-1Z','#b7bbcc')
    s.shut()
    # the turned corner
    q=t; fold=f'M{f(x+w-q)} {f(y)}V{f(y+q-s.u(4) if F else y+q-1)}' + (f'C{f(x+w-q)} {f(y+q-s.u(1.2))} {f(x+w-q+s.u(1.2))} {f(y+q)} {f(x+w-q+s.u(4))} {f(y+q)}' if F else f'L{f(x+w-q+1)} {f(y+q)}')+f'H{f(x+w)}Z'
    if F>=2: s.add(fold,'#2a2340',.16,extra=f' transform="translate({f(-s.u(.9))} {f(s.u(1.5))})"')
    s.add(fold,s.grad([(0,'#f3f4fa'),(1,'#c3c7d6')] if not dark else [(0,'#8a83a8'),(1,'#5b5575')],.1,.9,.8,.2))
    if glyph and c:
        z=glyph_size or ({0:0,1:(8 if s.size<=26 else 10) if s.size>=22 else 0,2:10 if s.size<36 else 12}.get(F) if F<3 else 2*round(s.u(16)/2))
        if (glyph,7) in BITS and F==1 and z: z=7 if s.size<24 else 8 if s.size<30 else z
        if z: s.sign(glyph,round((s.size-z)/2),round(((p(38)+b-rim)/2)-z/2+s.u(.6)),z,'#ffffff' if ramp!='honey' else c.deep)

# ── things that aren't pages ──
def tile(s,x,y,w,h,r,stops,rim,line=None,rim_w=1.6,g=(.2,0,.5,1)):
    """A solid thing: its shaded lower edge, its face, and light along the top."""
    F=s.fine; e=max(1,s.p(rim_w)) if F else 1
    s.ground(rr(x,y,w,h,r)); s.add(rr(x,y,w,h,r),rim); face=rr(x,y,w,h-e,r); s.add(face,s.grad(stops,*g)); cl=s.clip(face)
    if line and F>=1:
        q=max(1,s.u(1)); s.add(rr(x,y,w,h*2,r)+rr(x,y+q,w,h*2,r),line,.9,extra=f' fill-rule="evenodd" clip-path="url(#{cl})"')
    return cl

def image(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(10) if F else 2; h=(p(56) if F else 14)-y; m=max(1,p(3.6)); r=s.u(6) if F else 1.5
    tile(s,x,y,w,h,r,[(0,'#ffffff'),(1,'#e8e8f2')],'#b4b6c8')
    if F: s.add(rr(x,y,w,h,r),stroke='#6d7291',sw=1,op=.16) if False else None
    a,b,c,d=x+m,y+m,w-2*m,h-2*m-(max(1,p(1.4)) if F else 0); inner=rr(a,b,c,d,s.u(3.4) if F else 0); cl=s.clip(inner); X=lambda v:a+c*v; Y=lambda v:b+d*v
    s.add(inner,s.grad([(0,'#2b3478'),(.42,'#5564c4'),(.72,'#c08fa8'),(1,'#f0a878')],0,0,.08,1)); s.open(f'clip-path="url(#{cl})"')
    if F>=2: s.add(circle(X(.70),Y(.40),c*.15),'#ffe3bd',.16)
    s.add(circle(X(.70),Y(.40),c*(.085 if F else .1)),'#fff1dc')
    s.add(f'M{f(X(-.05))} {f(Y(.78))}C{f(X(.08))} {f(Y(.62))} {f(X(.18))} {f(Y(.38))} {f(X(.27))} {f(Y(.38))}C{f(X(.36))} {f(Y(.38))} {f(X(.52))} {f(Y(.80))} {f(X(.62))} {f(Y(.86))}V{f(Y(1.1))}H{f(X(-.05))}Z',s.grad([(0,'#4a559f'),(1,'#333c7a')]))
    s.add(f'M{f(X(-.05))} {f(Y(.90))}C{f(X(.22))} {f(Y(.74))} {f(X(.40))} {f(Y(.96))} {f(X(.60))} {f(Y(.80))}C{f(X(.74))} {f(Y(.68))} {f(X(.86))} {f(Y(.62))} {f(X(1.05))} {f(Y(.74))}V{f(Y(1.1))}H{f(X(-.05))}Z',s.grad([(0,'#272e5e'),(1,'#191d3e')]))
    s.shut()
    if F>=2: s.add(inner,stroke='#1b1440',sw=max(1,s.u(.8)),op=.18)

def film(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(10) if F else 2; h=(p(55) if F else 14)-y; r=s.u(6) if F else 1.5
    tile(s,x,y,w,h,r,[(0,'#4a4560'),(1,'#24212f')],'#15131c','#8a83a6')
    rim=max(1,p(1.6)); hh=max(1,p(3.6)); hw=max(1,p(4.4)); n=6 if F>=2 else 4 if F else 3; band=p(8.4) if F else 2; left=x+p(4) if F else x+1; room=w-2*(left-x)
    for i in range(n):
        q=round(left+(room-hw)*i/(n-1))
        for yy in (y+round((band-hh)/2),y+h-rim-band+round((band-hh)/2)): s.add(rr(q,yy,hw,hh,s.u(1.1) if F>=2 else 0),'#d9d5ea',.92)
    a=rr(x,y+band,w,h-rim-2*band,0); s.add(a,s.grad([(0,'#3a49b8'),(.6,'#5a5fc0'),(1,'#d98a6a')],0,0,.7,1))
    cy=y+band+(h-rim-2*band)/2; cx=s.size/2; R=s.u(9.5) if F>=2 else s.u(9)
    if F>=2:
        cl=s.clip(a); s.add(f'M{f(x)} {f(y+band+s.u(9))}Q{f(s.u(24))} {f(y+band+s.u(2))} {f(s.u(40))} {f(y+band+s.u(11))}T{f(x+w)} {f(y+band+s.u(7))}V{f(y+band)}H{f(x)}Z','#ffffff',.10)
        s.add(circle(cx,cy+s.u(1),R),'#10142e',.28); s.add(circle(cx,cy,R),'#ffffff',.96)
        t=s.u(4.6); s.add(f'M{f(cx-t*.62)} {f(cy-t*.98)}Q{f(cx-t*.62)} {f(cy-t*1.25)} {f(cx-t*.35)} {f(cy-t*1.08)}L{f(cx+t*1.08)} {f(cy-t*.2)}Q{f(cx+t*1.35)} {f(cy)} {f(cx+t*1.08)} {f(cy+t*.2)}L{f(cx-t*.35)} {f(cy+t*1.08)}Q{f(cx-t*.62)} {f(cy+t*1.25)} {f(cx-t*.62)} {f(cy+t*.98)}Z','#333c86')
    else:
        t=2 if F==0 else 3; q=round(cx)-(1 if F==0 else 1); s.add(f'M{q} {f(cy-t)}L{f(q+t*1.3)} {f(cy)}L{q} {f(cy+t)}Z','#ffffff')

def record(s,**k):
    p=s.p; F=s.fine; c=HUE['rose']; y=p(10) if F else 2; z=(p(54) if F else 14)-y; x=p(3) if F else 1; R=z/2-max(1,s.u(2.2)); cx=s.size-R-(s.u(2.5) if F else .5); cy=y+z/2-(s.u(.6) if F else 0)
    s.ground(circle(cx,cy,R)); s.add(circle(cx,cy,R),s.grad([(0,'#4d4863'),(.5,'#262333'),(1,'#3b374d')],0,0,1,1))
    if F>=2:
        for q in (.86,.72,.58): s.add(circle(cx,cy,R*q),stroke='#8983a5',sw=max(.6,s.u(.5)),op=.45)
        s.add(f'M{f(cx)} {f(cy)}L{f(cx+R*.62)} {f(cy-R*.78)}A{f(R)} {f(R)} 0 0 1 {f(cx+R*.88)} {f(cy-R*.47)}Z','#ffffff',.13); s.add(f'M{f(cx)} {f(cy)}L{f(cx+R*.93)} {f(cy+R*.36)}A{f(R)} {f(R)} 0 0 1 {f(cx+R*.74)} {f(cy+R*.67)}Z','#ffffff',.09)
    s.add(circle(cx,cy,R-.5),stroke='#a39cc0',sw=1,op=.55)
    s.add(circle(cx,cy,R*.34),'#e8935e')
    cl=tile(s,x,y,z,z,s.u(5) if F else 1.5,[(0,c.mid),(.5,c.solid),(1,c.back)],c.back_lo,c.hi)
    if F>=2: s.add(f'M{f(x)} {f(y+z*.62)}H{f(x+z*.34)}C{f(x+z*.46)} {f(y+z*.62)} {f(x+z*.52)} {f(y+z*.48)} {f(x+z*.64)} {f(y+z*.48)}H{f(x+z)}V{f(y+z)}H{f(x)}Z',c.back_lo,.28,extra=f' clip-path="url(#{cl})"')
    g={0:10,1:10,2:16}.get(F) or 2*round(s.u(25)/2); s.sign('note',round(x+(z-g)/2),round(y+(z-g)/2-(s.u(.8) if F else 0)),g,'#ffffff')

def box(s,ramp='slate',**k):
    """Something to install: a parcel, its strap in the maker's colour."""
    p=s.p; F=s.fine; c=HUE['kraft']; t=HUE[ramp]; x=p(5) if F else 1; w=s.size-2*x; top=p(10) if F else 2; lid=p(14) if F else 4; b=p(57) if F else 15; i=max(1,p(2)) if F else 1; r=s.u(4) if F else 1
    tile(s,x+i,top+lid-2,w-2*i,b-top-lid+2,r,[(0,c.lo),(.2,c.mid),(1,c.lo)],c.rim)
    if F>=1: s.add(rr(x+i,top+lid,w-2*i,max(1,s.u(2)),0),c.back_lo,.30)
    sw=(p(9) if F else 2); sw+=(s.size-sw)%2; sx=(s.size-sw)/2
    s.add(rr(sx,top+lid,sw,b-top-lid-(max(1,p(1.6)) if F else 1),0),s.grad([(0,t.back),(.25,t.solid),(1,t.back)]))
    tile(s,x,top,w,lid,r,[(0,c.hi),(1,c.mid)],c.rim,c.line,1.4); s.add(rr(sx,top,sw,lid-(max(1,p(1.4)) if F else 1),0),s.grad([(0,t.lo),(1,t.solid)]))
    if F>=2: s.add(rr(x+i+p(5),b-p(11),p(9),max(1,p(2)),0),c.back_lo,.45); s.add(rr(x+i+p(5),b-p(7),p(6),max(1,p(2)),0),c.back_lo,.45)

def disc(s,**k):
    F=s.fine; c=s.size/2; R=s.u(28) if F else 7; cy=c-(s.u(1) if F else 0); s.ground(circle(c,cy,R)); s.add(circle(c,cy+max(.8,s.u(1.2)),R),'#8f93a8'); s.add(circle(c,cy,R),s.grad([(0,'#f4f5fa'),(.3,'#ccd2e6'),(.5,'#e3deea'),(.68,'#ece4da'),(1,'#b3b8cc')],0,0,1,1))
    if F>=1:
        for a,o in((-62,.75),(-28,.45),(118,.6),(150,.35)):
            q=math.radians(a); e=math.radians(a+17); s.add(f'M{f(c)} {f(cy)}L{f(c+R*math.cos(q))} {f(cy+R*math.sin(q))}A{f(R)} {f(R)} 0 0 1 {f(c+R*math.cos(e))} {f(cy+R*math.sin(e))}Z','#ffffff',o)
    s.add(circle(c,cy,R-max(.5,s.u(.5))),stroke='#5d6280',sw=max(1,s.u(1)),op=.30); s.add(circle(c,cy,R*.36),'#e9ebf5'); s.add(circle(c,cy,R*.36),stroke='#6d7291',sw=max(.8,s.u(.9)),op=.45)
    s.add(circle(c,cy,R*.15),'#3a3650')

def server(s,**k):
    p=s.p; F=s.fine; x=p(5) if F else 1; w=s.size-2*x; h=p(22) if F else 6; gap=p(3) if F else 1; y=round((s.size-2*h-gap)/2)
    for n in(0,1):
        t=y+n*(h+gap); cl=tile(s,x,t,w,h,s.u(5) if F else 1.5,[(0,'#dfe2ec'),(1,'#b0b5c8')],'#5a5f76','#ffffff',1.6); cy=t+(h-(max(1,p(1.6)) if F else 1))/2
        if F==0: s.add(rr(x+2,cy-.5,5,1,0),'#5a5f76',.8); s.add(rr(x+w-4,cy-.5,2,1,0),'#4cc389' if n==0 else '#e8935e'); continue
        for i in range(4 if F>=2 else 3): s.add(rr(x+p(7)+i*max(2,p(5)),cy-max(2,p(8))/2,max(1,p(2.2)),max(2,p(8)),s.u(1)),'#5a5f76',.75)
        s.add(circle(x+w-p(9),cy,max(1,s.u(2.4))),'#4cc389' if n==0 else '#e8935e')

def app(s,ramp='slate',glyph='prompt',**k):
    p=s.p; F=s.fine; x=p(5) if F else 1; z=s.size-2*x; dark=ramp=='ink'; c=HUE[ramp]
    st=[(0,'#4a4660'),(1,'#211e2d')] if dark else [(0,c.mid),(.5,c.solid),(1,c.back)]
    cl=tile(s,x,x-(1 if F>=2 else 0),z,z,s.u(13) if F else 3,st,'#14121b' if dark else c.back_lo,'#928bb0' if dark else c.hi)
    if F>=2: s.add(f'M{f(x)} {f(p(36))}H{f(s.u(24))}C{f(s.u(31))} {f(p(36))} {f(s.u(33))} {f(p(28))} {f(s.u(40))} {f(p(28))}H{f(x+z)}V{f(s.size)}H{f(x)}Z','#000000' if dark else c.back_lo,.16,extra=f' clip-path="url(#{cl})"')
    g={0:10,1:14,2:18}.get(F) or 2*round(s.u(30)/2); s.sign(glyph,round((s.size-g)/2),round((s.size-g)/2-(s.u(1) if F else 0)),g,k.get('ink','#ffffff'))

def book(s,ramp='teal',**k):
    p=s.p; F=s.fine; c=HUE[ramp]; x=p(9) if F else 2; w=s.size-2*x; y=p(5) if F else 1; h=(p(59) if F else 15)-y; r=s.u(5) if F else 1.5; foot=p(8) if F else 2
    s.ground(rr(x,y,w,h,r)); s.add(rr(x,y,w,h,r),c.back_lo); s.add(rr(x+max(1,p(2)),y+h-foot,w-max(1,p(2)),foot-max(1,p(2)),s.u(2)),s.grad([(0,'#cfd2de'),(1,'#ffffff')]))
    cl=tile(s,x,y,w,h-foot+max(1,p(1)),r,[(0,c.mid),(.5,c.lo),(1,c.back)],c.back_lo,c.hi)
    s.add(rr(x,y,max(1,p(6)),h-foot,r,tr=0,br=0),c.back_lo,.42)
    if F>=1: rx=x+w-p(15); s.add(f'M{f(rx)} {f(y)}H{f(rx+p(8))}V{f(y+p(20))}L{f(rx+p(4))} {f(y+p(16))}L{f(rx)} {f(y+p(20))}Z',s.grad([(0,'#eaa06c'),(1,'#d87a48')]))
    if F>=2: s.add(rr(x+p(12),y+p(30),p(24),max(1,p(3)),s.u(1.5)),'#ffffff',.9); s.add(rr(x+p(12),y+p(36),p(16),max(1,p(3)),s.u(1.5)),'#ffffff',.6)

# ── places and devices ──
def trash(s,full=False,**k):
    p=s.p; F=s.fine; x=p(12) if F else 3; w=s.size-2*x; top=p(17) if F else 4; b=p(60) if F else 15; i=s.u(4) if F else 1; r=s.u(5) if F else 1; kq=1-ROUND
    bin_=lambda d:f'M{f(x)} {f(top)}H{f(x+w)}L{f(x+w-i)} {f(b-r-d)}C{f(x+w-i-.1*r)} {f(b-r*kq-d)} {f(x+w-i-r*kq)} {f(b-d)} {f(x+w-i-r)} {f(b-d)}H{f(x+i+r)}C{f(x+i+r*kq)} {f(b-d)} {f(x+i+.1*r)} {f(b-r*kq-d)} {f(x+i)} {f(b-r-d)}Z'
    s.ground(bin_(0))
    if full:
        for q,up,ang,col in ((.30,7.5,-9,'#e3e5ee'),(.66,10,7,'#ffffff')) if F else ((.30,1.2,0,'#cfd2df'),(.68,2.2,0,'#ffffff')):
            sw=w*(.46 if F else .42); sx=x+w*q-sw/2; sy=top-(s.u(up) if F else up)
            if F==0: sx,sy,sw=round(sx),round(sy),round(sw)
            s.open(f'transform="rotate({ang} {f(sx+sw/2)} {f(top)})"'); s.add(rr(sx,sy,sw,s.u(20) if F else 4,s.u(1.8) if F else 0),col); F and s.add(rr(sx,sy,sw,s.u(20),s.u(1.8)),stroke='#6d7291',sw=max(.7,s.u(.8)),op=.45)
            if F>=2: s.add(rr(sx+sw*.18,sy+s.u(3.4),sw*.55,max(1,s.u(1.5)),0),'#a9aec2')
            s.shut()
    s.add(bin_(0),'#6f7489'); s.add(bin_(max(1,s.u(1.5)) if F else 0),s.grad([(0,'#a9aec1'),(.2,'#d5d8e4'),(.55,'#b4b9ca'),(1,'#868ba1')],0,0,1,0))
    n=4 if F>=2 else 3 if F else 2; rw=max(1,p(3.2)) if F else 1; a=top+(p(9) if F else 3); z=b-(p(8) if F else 3)
    for t in range(n):
        q=round(x+w*(t+1)/(n+1)-rw/2); s.add(rr(q,a,rw,z-a,rw/2 if F else 0),'#6b7088',.62)
        if F>=2: s.add(rr(q+rw,a+s.u(1),max(.7,s.u(.9)),z-a-s.u(2),0),'#ffffff',.6)
    if not full or F:
        lx=x-(p(3.5) if F else 1); lh=max(2,p(7)) if F else 2; ly=top-(p(5) if F else 1)
        if full: s.add(rr(lx,ly+lh-max(1,p(3)),w+2*(x-lx),max(1,p(4)),s.u(2)),s.grad([(0,'#f4f5fb'),(1,'#9ea4bb')]))
        else:
            hw=p(14) if F else 4; hw+=(s.size-hw)%2; hh=max(1,p(4.5)) if F else 1
            s.add(rr((s.size-hw)/2,ly-hh,hw,hh+2,s.u(3)),'#8b90a8')
            if F>=2: s.add(rr((s.size-hw)/2+p(3),ly-hh+max(1,p(2)),hw-2*p(3),hh,0),'#5c6078')
            s.add(rr(lx,ly,w+2*(x-lx),lh,s.u(3)),'#6f7489'); s.add(rr(lx,ly,w+2*(x-lx),lh-max(0,s.p(1.2)),s.u(3)),s.grad([(0,'#eceef5'),(.5,'#cdd1de'),(1,'#a3a8bb')]))

def drive(s,light='#5fe08a',glyph=None,plate=True,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(13) if F else 3; b=p(53) if F else 13; foot=p(12) if F else 3; r=s.u(7) if F else 1.5
    s.ground(rr(x,y,w,b-y,r)); s.add(rr(x,y,w,b-y,r),'#4c5066'); s.add(rr(x,y,w,b-y-max(1,p(1.6)),r),s.grad([(0,'#767b94'),(1,'#5f637b')]))
    top=rr(x,y,w,b-y-foot,r); cl=s.clip(top); s.add(top,s.grad([(0,'#f6f7fc'),(.5,'#d6d9e7'),(1,'#b4b9cd')],.2,0,.5,1))
    if F>=1: q=max(1,s.u(1)); s.add(rr(x,y,w,99,r)+rr(x,y+q,w,99,r),'#ffffff',.95,extra=f' fill-rule="evenodd" clip-path="url(#{cl})"')
    if F>=2 and plate:
        s.add(f'M{f(x)} {f(p(35))}H{f(s.u(24))}C{f(s.u(31))} {f(p(35))} {f(s.u(33))} {f(p(26))} {f(s.u(40))} {f(p(26))}H{f(x+w)}V{f(b-foot)}H{f(x)}Z','#8f95b0',.28,extra=f' clip-path="url(#{cl})"')
    cy=b-(foot+max(1,p(1.6)))/2 if F else b-1.5
    if F==0: s.add(rr(x+w-3,b-2,2,1,0),light)
    else:
        s.add(circle(x+w-p(8),cy,s.u(6)),light,.22) if F>=2 else None; s.add(circle(x+w-p(8),cy,max(1,s.u(2.6))),light)
        for i in range(3): s.add(rr(x+p(7)+i*p(5.5),cy-max(1,p(3))/2,max(1,p(2.6)),max(1,p(3)),s.u(1.2)),'#2e3142',.75)
    if glyph and F>=1: g={1:9,2:13}.get(F) or round(s.u(20)); s.glyph(G[glyph],round((s.size-g)/2),round(y+(b-foot-y-g)/2),g,'#5d6280',under='#ffffff',rule=True)

def stick(s,ramp='slate',**k):
    p=s.p; F=s.fine; c=HUE[ramp]; w=p(28) if F else 8; w+=(s.size-w)%2; x=(s.size-w)/2; pw=p(20) if F else 6; pw+=(s.size-pw)%2; px=(s.size-pw)/2; y=p(3) if F else 1; m=p(20) if F else 5; b=p(61) if F else 15
    s.ground(rr(x,m,w,b-m,s.u(7))); s.add(rr(px,y,pw,m-y+2,s.u(2.5) if F else .5),s.grad([(0,'#aab0c6'),(.3,'#f4f5fb'),(1,'#9298b0')],0,0,1,0))
    if F>=1:
        h=max(1,p(5)); q=max(1,p(4)); s.add(rr(px+max(1,p(3.5)),y+p(6),q,h,0),'#4c5066'); s.add(rr(px+pw-max(1,p(3.5))-q,y+p(6),q,h,0),'#4c5066')
    cl=tile(s,x,m,w,b-m,s.u(7) if F else 2,[(0,c.mid),(.5,c.solid),(1,c.back)],c.back_lo,c.hi)
    if F>=2: s.add(f'M{f(x)} {f(p(44))}H{f(s.u(28))}C{f(s.u(31))} {f(p(44))} {f(s.u(33))} {f(p(38))} {f(s.u(36))} {f(p(38))}H{f(x+w)}V{f(b)}H{f(x)}Z',c.back_lo,.30,extra=f' clip-path="url(#{cl})"')
    s.add(circle(s.size/2,m+(p(9) if F else 2.5),max(.8,s.u(2.4))),'#ffffff',.95)

def phone(s,**k):
    p=s.p; F=s.fine; w=p(32) if F else 8; w+=(s.size-w)%2; x=(s.size-w)/2; y=p(3) if F else 1; b=p(61) if F else 15
    tile(s,x,y,w,b-y,s.u(8) if F else 2,[(0,'#5a566f'),(1,'#2a2738')],'#17151f','#a39cc0'); m=max(1,p(2.6)); d=rr(x+m,y+m,w-2*m,b-y-2*m-(max(1,p(1.4)) if F else 0),s.u(5.6) if F else 1); s.add(d,s.grad([(0,'#2f3b8f'),(.6,'#5867c8'),(1,'#e0906c')],0,0,.3,1))
    if F>=2: cl=s.clip(d); s.add(f'M{f(x)} {f(p(44))}Q{f(s.u(28))} {f(p(36))} {f(s.u(36))} {f(p(45))}T{f(x+w)} {f(p(40))}V{f(b)}H{f(x)}Z','#191d3e',.5,extra=f' clip-path="url(#{cl})"')
    if F>=1: q=p(8); q+=(s.size-q)%2; s.add(rr((s.size-q)/2,y+m+max(1,p(2)),q,max(1,p(2.4)),s.u(1.2)),'#17151f')

def screen(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(7) if F else 2; b=p(47) if F else 12; cx=s.size/2
    nw=p(12) if F else 4; nw+=(s.size-nw)%2; fw=p(28) if F else 8; fw+=(s.size-fw)%2; s.add(rr(cx-nw/2,b-1,nw,(p(57) if F else 14)-b,0),'#8b90a8'); s.ground(rr(cx-fw/2,p(55),fw,p(4),2)) if F else None; s.add(rr(cx-fw/2,p(55) if F else 13,fw,max(1,p(4)) if F else 1,s.u(2)),s.grad([(0,'#eef0f8'),(1,'#a3a9c0')]))
    tile(s,x,y,w,b-y,s.u(6) if F else 1.5,[(0,'#5a566f'),(1,'#2a2738')],'#17151f','#a39cc0'); m=max(1,p(2.8)); d=rr(x+m,y+m,w-2*m,b-y-2*m-(max(1,p(1.4)) if F else 0),s.u(3.4) if F else 0); s.add(d,s.grad([(0,'#2f3b8f'),(.6,'#5867c8'),(1,'#e0906c')],0,0,.3,1)); cl=s.clip(d)
    if F>=1: s.add(f'M{f(x)} {f(p(37))}Q{f(s.u(20))} {f(p(27))} {f(s.u(34))} {f(p(36))}T{f(x+w)} {f(p(31))}V{f(b)}H{f(x)}Z','#191d3e',.5,extra=f' clip-path="url(#{cl})"')

# ── the whole set: name in the theme, how it is drawn, and other names for it ──
P=lambda **k:(page,k); D=lambda **k:(folder,k)
SET=dict(places=[
 ('folder',D(),'inode-directory'),('folder-documents',D(glyph='lines'),'folder-document folder-text'),('folder-download',D(glyph='down'),'folder-downloads'),('folder-pictures',D(glyph='picture'),'folder-image folder-images folder-photo'),
 ('folder-music',D(glyph='note'),'folder-sound folder-audio'),('folder-videos',D(glyph='play'),'folder-video'),('folder-development',D(glyph='code'),'folder-script folder-code folder-projects'),('user-desktop',D(glyph='desk'),'folder-desktop desktop'),
 ('folder-publicshare',D(glyph='share'),'folder-public'),('folder-templates',D(glyph='grid'),'folder-template'),('folder-games',D(glyph='game'),'folder-game'),('folder-favorites',D(glyph='star'),'folder-bookmark folder-bookmarks folder-important'),
 ('folder-recent',D(glyph='clock'),'folder-temp'),('folder-archive',D(glyph='box'),'folder-tar folder-backup'),('folder-remote',D(glyph='globe'),'folder-network folder-html network-workgroup'),('folder-locked',D(glyph='key'),'folder-private'),('user-home',D(glyph='home'),'folder-home'),
 ('folder-yellow',D(ramp='honey'),''),('folder-orange',D(ramp='coral'),''),('folder-red',D(ramp='red'),''),('folder-magenta',D(ramp='rose'),'folder-pink'),('folder-violet',D(ramp='violet'),'folder-purple'),('folder-blue',D(ramp='blue'),''),('folder-cyan',D(ramp='teal'),'folder-teal'),('folder-green',D(ramp='green'),''),('folder-grey',D(ramp='slate'),''),('folder-black',D(ramp='ink'),''),('folder-brown',D(ramp='kraft'),''),
 ('user-trash',(trash,{}),'trash-empty edittrash'),('user-trash-full',(trash,dict(full=True)),'trash-full')],
 mimetypes=[('text-plain',P(),'text-x-generic text-x-readme'),('text-markdown',P(ramp='slate',glyph='lines'),'text-x-markdown'),('application-pdf',P(ramp='red',glyph='lines'),'application-postscript'),
 ('x-office-document',P(ramp='blue',glyph='lines'),'application-vnd.oasis.opendocument.text application-vnd.openxmlformats-officedocument.wordprocessingml.document application-msword application-rtf'),
 ('x-office-spreadsheet',P(ramp='green',glyph='grid',body='grid'),'application-vnd.oasis.opendocument.spreadsheet application-vnd.openxmlformats-officedocument.spreadsheetml.sheet application-vnd.ms-excel text-csv'),
 ('x-office-presentation',P(ramp='coral',glyph='chart'),'application-vnd.oasis.opendocument.presentation application-vnd.openxmlformats-officedocument.presentationml.presentation application-vnd.ms-powerpoint'),
 ('text-html',P(ramp='rose',glyph='globe'),'application-xhtml+xml'),('font-x-generic',P(ramp='violet',glyph='aa',body=None),'font-ttf font-otf font-woff font-woff2 application-x-font-ttf'),('application-pgp-keys',P(ramp='teal',glyph='key'),'application-x-x509-ca-cert application-pkcs8 application-pgp-encrypted application-pgp-signature'),
 ('application-x-sqlite3',P(ramp='glow',glyph='db'),'application-vnd.sqlite3 application-sql text-x-sql'),('package-x-generic',P(body='zip'),'application-zip application-x-tar application-x-compressed-tar application-x-xz-compressed-tar application-x-bzip-compressed-tar application-x-7z-compressed application-x-rar application-gzip application-x-xz application-zstd application-x-zstd-compressed-tar application-vnd.rar'),('unknown',P(body=None),'application-octet-stream application-x-zerosize'),
 ('text-x-script',P(ramp='green',glyph='prompt',dark=True,body='code'),'application-x-shellscript text-x-shellscript'),('text-x-source',P(ramp='honey',glyph='code',dark=True,body='code'),'text-x-zig text-rust text-x-csrc text-x-chdr text-x-c++src text-x-go text-x-java text-x-kotlin'),
 ('text-x-python',P(ramp='blue',glyph='code',dark=True,body='code'),'text-x-python3'),('application-javascript',P(ramp='coral',glyph='code',dark=True,body='code'),'text-javascript application-typescript'),('application-json',P(ramp='violet',glyph='brace',dark=True,body='code'),'application-yaml application-toml text-x-tex application-x-yaml text-xml application-xml'),
 ('image-x-generic',(image,{}),'image-png image-jpeg image-webp image-gif image-svg+xml image-avif image-bmp image-tiff'),('video-x-generic',(film,{}),'video-mp4 video-webm video-x-matroska video-quicktime'),('audio-x-generic',(record,{}),'audio-mpeg audio-flac audio-ogg audio-x-wav audio-mp4 audio-x-vorbis+ogg audio-x-opus+ogg'),
 ('application-epub+zip',(book,{}),'application-x-mobipocket-ebook'),('application-x-cd-image',(disc,{}),'application-x-iso application-x-raw-disk-image media-optical'),('application-x-rpm',(box,dict(ramp='red')),'rpm'),('application-x-deb',(box,dict(ramp='rose')),'application-vnd.debian.binary-package deb'),('application-vnd.flatpak',(box,dict(ramp='glow')),'application-vnd.flatpak.ref application-vnd.appimage application-x-iso9660-appimage application-vnd.android.package-archive'),
 ('application-x-executable',(app,dict(ramp='ink')),'application-x-sharedlib application-x-pie-executable')],
 devices=[('drive-harddisk',(drive,{}),'drive-harddisk-root drive-harddisk-solidstate'),('drive-removable-media',(stick,{}),'drive-removable-media-usb drive-harddisk-usb'),('computer',(screen,{}),'video-display'),('phone',(phone,{}),'smartphone'),('network-server',(server,{}),'')])
