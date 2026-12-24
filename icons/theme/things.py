"""The things that aren't folders or pages: what one plugs in, badges, and the signs of a dialog."""
from icons import *
import signs
DK=[(0,'#5a566f'),(1,'#2a2738')]; DR,DL='#17151f','#a39cc0'
LT=[(0,'#f6f7fc'),(.5,'#d6d9e7'),(1,'#b4b9cd')]; LR,LL='#6f7489','#ffffff'
GLASS=[(0,'#2f3b8f'),(.6,'#5867c8'),(1,'#e0906c')]
def col(c): return [(0,c.mid),(.5,c.solid),(1,c.back)]
def mid(s,w):
    """A width of whole pixels that can lie in the middle, and where it starts."""
    w=max(1,s.p(w)); w+=(s.size-w)%2; return w,(s.size-w)/2
def display(s,x,y,w,h,r):
    d=rr(x,y,w,h,r); s.add(d,s.grad(GLASS,0,0,.3,1))
    if s.fine>=1:
        cl=s.clip(d); s.add(f'M{f(x)} {f(y+h*.72)}Q{f(x+w*.28)} {f(y+h*.48)} {f(x+w*.55)} {f(y+h*.72)}T{f(x+w)} {f(y+h*.58)}V{f(y+h)}H{f(x)}Z','#191d3e',.5,extra=f' clip-path="url(#{cl})"')
    return d
def led(s,x,y,c,r=2.4):
    if s.fine==0: s.add(rr(round(x)-1,round(y)-.0,2,1,0),c); return
    if s.fine>=2: s.add(circle(x,y,s.u(r*2.1)),c,.22)
    s.add(circle(x,y,max(1,s.u(r))),c)

def headphones(s,mic=False,**k):
    p=s.p; F=s.fine; c=HUE['glow']; bw=max(2,s.w(6)); cw=max(3,p(14)); x=p(4) if F else 1; up=p(33) if F else round(s.size*.5); dn=(p(52) if mic else p(59)) if F else s.size-(3 if mic else 2)
    xa=x+cw/2+(.5 if (cw+bw)%2 else 0)-(bw/2 if F==0 else 0)+(bw/2 if F==0 else 0); xb=s.size-xa; R=(xb-xa)/2; top=(p(5) if F else 1)+bw/2; yt=top+R
    band=f'M{f(xa)} {f(up+2)}V{f(yt)}A{f(R)} {f(R)} 0 0 1 {f(xb)} {f(yt)}V{f(up+2)}'
    s.add(band,stroke='#2a2738',sw=bw); s.add(band,stroke=s.grad([(0,'#a39cc0'),(.5,'#6b6684'),(1,'#3b374d')]),sw=max(1,bw-2*max(.5,s.u(.9))))
    if mic:
        q=max(1,p(3)); y=s.size-(p(5) if F else 2); a=x+cw*.5; d=f'M{f(a)} {f(dn-1)}V{f(y-s.u(4))}Q{f(a)} {f(y)} {f(a+s.u(4))} {f(y)}H{f(s.size*.45)}'
        s.add(d,stroke='#4a4660',sw=q); w=max(2,p(11)); h=max(2,p(7)); s.add(rr(round(s.size*.42),y-h/2,w,h,h/2),s.grad([(0,'#8a83a6'),(1,'#4a4660')]))
    for a,inner in((x,1),(s.size-x-cw,0)):
        tile(s,a,up,cw,dn-up,s.u(6) if F else 1.5,col(c),c.back_lo,c.hi)
        if F>=1:
            q=max(1,p(4)); s.add(rr(a+cw-q if inner else a,up+max(1,p(2)),q,dn-up-2*max(1,p(2))-1,s.u(2)),'#2a2738',.85)
def speaker(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,38 if F else 40); y=p(3) if F else 1; b=p(61) if F else s.size-1; c=s.size/2; h=b-y
    tile(s,x,y,w,h,s.u(7) if F else 1.5,DK,DR,DL)
    for cy,R in((y+h*.25,w*.15),(y+h*.66,w*.34)):
        cy=round(cy*2)/2 if F<2 else cy; s.add(circle(c,cy,R),'#17151f'); s.add(circle(c,cy,R*.84),s.grad([(0,'#6b6684'),(1,'#a7a1c4')])); s.add(circle(c,cy,R*.5),s.grad([(0,'#2a2738'),(1,'#4a4660')]))
        if F>=2: s.add(circle(c,cy-R*.12,R*.26),'#8a83a6',.7)
def mic(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,20 if F else 22); y=p(3) if F else 1; b=p(37) if F else round(s.size*.58); q=max(1,s.w(4)); c=s.size/2; r=w/2+max(1,p(5))+q/2; yy=p(28) if F else round(s.size*.42)
    base=(p(61) if F else s.size-1); bh=max(1,p(4)); fw,fx=mid(s,28); s.add(f'M{f(c-r)} {f(yy)}A{f(r)} {f(r)} 0 0 0 {f(c+r)} {f(yy)}',stroke=s.grad([(0,'#b4b9cd'),(1,'#7d8299')]),sw=q)
    sw,sx=mid(s,4); s.add(rr(sx,yy+r-q/2,sw,base-bh-(yy+r-q/2)+1,0),'#7d8299'); s.ground(rr(fx,base-bh,fw,bh,bh/2)); s.add(rr(fx,base-bh,fw,bh,bh/2 if F else 0),s.grad([(0,'#eceef5'),(1,'#9298b0')]))
    d=rr(x,y,w,b-y,w/2); s.add(d,'#4c5066'); s.add(rr(x,y,w,b-y-max(1,p(1.4)),w/2),s.grad([(0,'#aab0c6'),(.3,'#f4f5fb'),(1,'#9298b0')],0,0,1,0)); cl=s.clip(d); lh=max(1,round(s.u(1.6))); gap=max(2,p(5)); t=y+max(2,p(6))
    while t<y+(b-y)*.62: s.add(rr(x,t,w,lh,0),'#5a5f76',.6,extra=f' clip-path="url(#{cl})"'); t+=gap
    if F>=1: s.add(rr(x,round(y+(b-y)*.68),w,max(1,p(3)),0),HUE['coral'].solid,extra=f' clip-path="url(#{cl})"')
def pcb(s,x,y,w,h,r=3): c=HUE['green']; return tile(s,x,y,w,h,s.u(r) if s.fine else .5,[(0,c.solid),(1,c.back)],c.back_lo,c.mid)
def chipbox(s,x,y,w,h): s.add(rr(x,y,w,h,s.u(1.6) if s.fine else 0),s.grad([(0,'#4a4660'),(1,'#221f2d')])); s.fine>=2 and s.add(rr(x+max(1,s.u(2)),y+max(1,s.u(2)),max(1,s.u(2)),max(1,s.u(2)),s.u(1)),'#a39cc0',.8)
def card(s,**k):
    p=s.p; F=s.fine; bx=p(3) if F else 1; bw=max(1,p(5)); x=bx+bw; y=p(14) if F else 4; b=p(45) if F else 11; w=s.size-x-(p(3) if F else 1)
    fx=x+p(10); fw=p(36); s.add(rr(fx,b-1,fw,max(2,p(8)),0),'#c99a4a'); q=max(1,p(2))
    if F>=1:
        t=fx+q
        while t<fx+fw-q: s.add(rr(t,b,q,max(1,p(6)),0),'#7a5a28',.75); t+=2*q
    pcb(s,x,y,w,b-y); chipbox(s,x+p(12),y+p(7),max(3,p(15)),max(3,p(15)))
    if F>=1:
        for i in range(3): s.add(rr(x+p(33)+i*max(2,p(6)),y+p(8),max(1,p(3)),max(2,p(12)),s.u(1)),['#e8dcc0','#c3c7d6','#e8dcc0'][i])
    s.add(rr(bx,p(7) if F else 2,bw,(p(59) if F else 14)-(p(7) if F else 2),s.u(1.5) if F else 0),s.grad([(0,'#f4f5fb'),(1,'#8f95ad')],0,0,1,.3))
def chip(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,44 if F else 40); q=max(1,p(3)); n=5 if F>=2 else 4 if F else 3; ln=max(1,p(6)); gap=(w-2*max(1,p(4))-q)/(n-1)
    for i in range(n):
        t=round(x+max(1,p(4))+i*gap)
        for d in(rr(t,x-ln,q,w+2*ln,0),rr(x-ln,t,w+2*ln,q,0)): s.add(d,'#c99a4a')
    pcb(s,x,x,w,w,4); m=max(1,p(7)); tile(s,x+m,x+m,w-2*m,w-2*m,s.u(3) if F else 0,LT,LR,LL,1)
    if F>=1:
        g={1:8,2:10}.get(F) or 2*round(s.u(17)/2); s.sign('chip' if False else 'bolt',round((s.size-g)/2),round((s.size-g)/2),g,'#5d6280')
def ram(s,**k):
    p=s.p; F=s.fine; x=p(2) if F else 0; w=s.size-2*x; y=p(17) if F else 4; b=p(41) if F else 10; q=max(1,p(2.2)); s.add(rr(x+q,b-1,w-2*q,max(2,p(8)),0),'#c99a4a'); t=x+2*q
    while F>=1 and t<x+w-2*q: s.add(rr(t,b,q,max(1,p(7)),0),'#7a5a28',.75); t+=2*q
    nw,nx=mid(s,5); pcb(s,x,y,w,b-y,2); s.add(rr(nx-p(6),b+max(1,p(1)),nw,max(2,p(8)),0),HUE['green'].back_lo) if F>=2 else None
    n=4 if F else 3; cw=max(2,p(10)); g=(w-2*max(1,p(4))-cw)/(n-1)
    for i in range(n): chipbox(s,round(x+max(1,p(4))+i*g),y+max(1,p(5)),cw,b-y-2*max(1,p(5)))
def keyboard(s,**k):
    p=s.p; F=s.fine; x=p(2) if F else 0; w=s.size-2*x; y=p(15) if F else 4; b=p(50) if F else 12; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,LT,LR,LL)
    kw=max(1,p(5)) if F else 1; g=max(1,p(2.4)); m=max(1,p(5)) if F else 2; n=int((w-2*m+g)//(kw+g)); a=round((s.size-(n*(kw+g)-g))/2); rim=max(1,p(1.6)) if F else 1; H=b-y-rim; rows=4 if F>=2 else 3; kh=max(1,int((H-2*max(1,p(4))-(rows-1)*g)//rows)); t=y+round((H-(rows*(kh+g)-g))/2); K_='#5a5f76'
    for r in range(rows):
        if r==rows-1: q=max(1,n//5); s.add(rr(a,t,q*(kw+g)-g,kh,s.u(1) if F>=2 else 0),K_,.85); s.add(rr(a+q*(kw+g),t,(n-2*q)*(kw+g)-g,kh,s.u(1) if F>=2 else 0),K_,.85); s.add(rr(a+(n-q)*(kw+g),t,q*(kw+g)-g,kh,s.u(1) if F>=2 else 0),K_,.85)
        else:
            for i in range(n): s.add(rr(a+i*(kw+g),t,kw,kh,s.u(1) if F>=2 else 0),K_ if not(r==0 and i==0) else HUE['coral'].solid,.85 if r or i else 1)
        t+=kh+g
def mouse(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,36 if F else 40); y=p(4) if F else 1; b=p(61) if F else s.size-1; h=b-y; cl=tile(s,x,y,w,h,w*.5,LT,LR,LL); q=max(1,round(s.u(1.4))); q+=(s.size-q)%2 if F<2 else 0; ln=y+round(h*.42)
    s.add(rr((s.size-q)/2,y,q,ln-y,0),'#7d8299',.6,extra=f' clip-path="url(#{cl})"'); s.add(rr(x,ln,w,max(1,round(s.u(1.4))),0),'#7d8299',.6,extra=f' clip-path="url(#{cl})"')
    ww,wx=mid(s,7 if F else 8); s.add(rr(wx,y+round(h*.13),ww,max(2,round(h*.2)),ww/2 if F else 0),s.grad([(0,'#4a4660'),(.5,'#8a83a6'),(1,'#2a2738')]))
def touchpad(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(11) if F else 3; b=p(54) if F else 13; cl=tile(s,x,y,w,b-y,s.u(7) if F else 1.5,LT,LR,LL); t=b-p(14); q=max(1,round(s.u(1.4)))
    s.add(rr(x,t,w,q,0),'#7d8299',.6,extra=f' clip-path="url(#{cl})"'); m,mx=mid(s,1.4); s.add(rr(mx,t,m,b-t-max(1,p(1.6)),0),'#7d8299',.6)
    if F>=1: s.add(circle(s.size*.62,(y+t)/2,s.u(8)),HUE['glow'].mid,.3); s.add(circle(s.size*.62,(y+t)/2,s.u(4.4)),HUE['glow'].solid,.9)
def pad(s,**k):
    """A drawing tablet with its pen."""
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(13) if F else 3; b=p(55) if F else 14; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,DK,DR,DL); m=max(1,p(5)); sx=x+m+(p(6) if F else 0)
    s.add(rr(sx,y+m,x+w-m-sx,b-y-2*m-1,s.u(2) if F else 0),'#7f78a2',.55)
    if F>=1:
        for i in range(3): s.add(rr(x+max(1,p(3.4)),y+m+max(1,p(3))+i*max(3,p(9)),max(1,p(3.4)),max(1,p(5)),s.u(1.2)),'#c3bddb',.85)
    u=s.u; a=lambda X,Y:f'{f(u(X))} {f(u(Y))}'
    s.add(f'M{a(27,46)}L{a(28.5,38)}L{a(54,5.5)}Q{a(56,3.5)} {a(58.5,5.5)}T{a(59.5,10)}L{a(34.5,42.5)}Z',s.grad([(0,'#fbfbfe'),(1,'#aab0c6')],0,0,1,.4),stroke='#17151f',sw=max(.6,u(1)) if F else .5); s.add(f'M{a(27,46)}L{a(28.5,38)}L{a(34.5,42.5)}Z',HUE['coral'].solid)
def gamepad(s,**k):
    F=s.fine; z=s.size; t=z/24*(1.13 if z>=40 or F==0 else 1.04); ox=(z-24*t)/2; oy=z*.5-12.1*t; X=lambda v:ox+v*t; Y=lambda v:oy+v*t
    d='M7.5 5.6h9c3.800 0 5.700 3.500 5.700 8.900 0 2.900-1.100 4.300-2.900 4.300-2 0-2.900-3-4.500-3H9.200c-1.600 0-2.500 3-4.500 3C2.900 18.800 1.800 17.400 1.800 14.500 1.800 9.100 3.700 5.600 7.500 5.600Z'; T=lambda dy:f' transform="translate({f(ox)} {f(oy+dy)}) scale({f(t)})"'
    if F: s.add(d,'#120c1c',.20,extra=T(max(1,s.u(2.6))))
    s.add(d,LR,extra=T(max(.7,s.u(1.4)) if F else .6)); s.add(d,s.grad(LT),extra=T(0))
    if F>=2: s.add(d,stroke='#ffffff',sw=.5,op=.5,extra=T(.2))
    q=max(1,round(1.9*t)); n=3*q; cx=round(X(8.0)-n/2); cy=round(Y(10.6)-n/2); s.add(rr(cx+q,cy,q,n,0)+rr(cx,cy+q,q,q,0)+rr(cx+2*q,cy+q,q,q,0),'#4c5066')
    e=max(1.0,1.05*t)
    for (a,b),c in zip(((16,8.6),(18,10.6),(16,12.6),(14,10.6)) if F else ((15.2,9.4),(17.8,11.6)),('honey','red','green','blue') if F else ('red','blue')): s.add(circle(X(a),Y(b),min(e,1.0*t)) if F else rr(round(X(a))-1,round(Y(b))-1,2,2,0),HUE[c].solid)
def remote(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,24 if F else 28); y=p(3) if F else 1; b=p(61) if F else s.size-1; c=s.size/2; tile(s,x,y,w,b-y,s.u(7) if F else 1.5,DK,DR,DL); s.add(circle(c-(w*.22 if F else 0),y+p(8 if F else 10),max(1,s.u(2.6))),HUE['red'].mid)
    R=w*.30; cy=y+(b-y)*.37; s.add(circle(c,cy,R),'#8a83a6',.9); s.add(circle(c,cy,R*.45),'#2a2738'); q=max(1,p(3.4)); n=3 if F else 2; g=max(1,p(3)); tw=n*(q+g)-g; tw_=round(c-tw/2); t=round(y+(b-y)*.6)
    while t+q<b-max(2,p(5)):
        for i in range(n): s.add(rr(tw_+i*(q+g),t,q,q,s.u(1) if F>=2 else 0),'#c3bddb',.85)
        t+=q+g
def printer(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(20) if F else 5; b=p(48) if F else 12; pw,px=mid(s,36 if F else 38); top=p(4) if F else 1
    s.ground(rr(x,y,w,b-y,s.u(6))); s.add(rr(px,top,pw,y-top+3,s.u(2) if F else 0),s.grad([(0,'#ffffff'),(1,'#dfe2ec')]),stroke='#6d7291' if F else None,sw=.6); tile(s,x,y,w,b-y,s.u(6) if F else 1.5,LT,LR,LL); sl=p(35) if F else 9; m=max(1,p(5)); s.add(rr(px-m,sl,pw+2*m,max(1,p(5)),s.u(2) if F else 0),'#3a3650')
    e=p(61) if F else s.size-1; s.add(rr(px,sl+max(1,p(2)),pw,e-sl-max(1,p(2)),s.u(1.6) if F else 0),'#b9bccb'); s.add(rr(px,sl+max(1,p(2)),pw,e-sl-max(1,p(2))-max(1,p(1)),s.u(1.6) if F else 0),s.grad([(0,'#e6e7f1'),(.4,'#ffffff')])); t=sl+max(3,p(8)); lh=max(1,p(2.4)); n=0
    while t+lh<=e-max(2,p(3)): s.add(rr(px+max(1,p(5)),t,round((pw-2*max(1,p(5)))*(1,.7,.85)[n%3]),lh,lh/2 if F else 0),'#a9aec2'); t+=max(2,p(5.6)); n+=1
    F and led(s,x+w-p(7),y+p(7),'#5fe08a',2)
def scanner(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(36) if F else 9; b=p(55) if F else 14; u=s.u; ly=p(28) if F else 7; tp=p(8) if F else 2
    s.add(f'M{f(x+u(1))} {f(ly+u(7))}L{f(x+u(6))} {f(tp+u(2))}Q{f(x+u(6.6))} {f(tp)} {f(x+u(9))} {f(tp)}H{f(x+w-u(9))}Q{f(x+w-u(6.6))} {f(tp)} {f(x+w-u(6))} {f(tp+u(2))}L{f(x+w-u(1))} {f(ly+u(7))}Z',s.grad(DK),stroke=DR,sw=max(.6,u(1)))
    s.add(rr(x+max(1,p(2)),ly+max(1,p(4)),w-2*max(1,p(2)),y-ly,0),'#17151f'); s.add(rr(x+max(1,p(4)),y-max(1,p(3)),w-2*max(1,p(4)),max(1,p(2.4)),0),'#7ee8d4'); F>=2 and s.add(rr(x+p(3),y-p(7),w-2*p(3),p(7),0),'#7ee8d4',.28); tile(s,x,y,w,b-y,s.u(5) if F else 1,LT,LR,LL); led(s,x+w-p(8),y+(b-y)*.45,'#5fe08a',2)
def lens(s,cx,cy,R):
    s.add(circle(cx,cy,R),'#17151f'); s.add(circle(cx,cy,R-max(.6,s.u(.8))),s.grad([(0,'#eceef5'),(1,'#8f95ad')])); s.add(circle(cx,cy,R*.76),'#17151f'); s.add(circle(cx,cy,R*.62),s.grad([(0,'#5867c8'),(.6,'#2f3b8f'),(1,'#7a4a86')])); s.add(circle(cx-R*.2,cy-R*.24,max(.6,R*.17)),'#ffffff',.85)
def camera(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(16) if F else 4; b=p(54) if F else 13; hw,hx=mid(s,24); s.add(rr(hx,p(8) if F else 2,hw,p(14) if F else 4,s.u(4) if F else 1),s.grad([(0,'#7a7592'),(1,'#4a4660')])); cl=tile(s,x,y,w,b-y,s.u(7) if F else 1.5,DK,DR,DL)
    if F>=1: s.add(rr(x,y+p(9),w,b-y-p(9)-p(8),0),HUE['glow'].back,.85,extra=f' clip-path="url(#{cl})"'); s.add(rr(x+w-p(12),y+max(1,p(3)),max(2,p(7)),max(1,p(4)),s.u(1.4)),'#fff1dc')
    lens(s,s.size/2,(y+b)/2+(s.u(.5) if F else 0),s.u(15) if F else 3.6)
def camcorder(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; y=p(18) if F else 4; b=p(51) if F else 13; w=(p(43) if F else 11)-x; e=s.size-x; cy=(y+b)/2; h=b-y
    s.add(f'M{f(x+w-1)} {f(cy-h*.14)}L{f(e-s.u(2))} {f(y+h*.10)}Q{f(e)} {f(y+h*.06)} {f(e)} {f(y+h*.18)}V{f(b-h*.18)}Q{f(e)} {f(b-h*.06)} {f(e-s.u(2))} {f(b-h*.10)}L{f(x+w-1)} {f(cy+h*.14)}Z',s.grad([(0,'#8a83a6'),(1,'#3b374d')]),stroke=DR,sw=max(.6,s.u(1)))
    F and s.add(rr(x+p(8),p(10),p(22),p(10),s.u(4)),s.grad([(0,'#7a7592'),(1,'#4a4660')])); tile(s,x,y,w,h,s.u(7) if F else 1.5,DK,DR,DL); lens(s,x+w*.46,cy,h*.31); led(s,x+w-max(2,p(6)),y+max(1,p(6)),HUE['red'].mid,2)
def webcam(s,**k):
    p=s.p; F=s.fine; c=s.size/2; R=s.u(22) if F else s.size*.36; cy=(p(4) if F else 1)+R; fw,fx=mid(s,32); base=(p(61) if F else s.size-1); q,qx=mid(s,8); s.add(rr(qx,cy+R-2,q,base-(cy+R)+1,0),'#4a4660'); s.ground(rr(fx,base-max(1,p(5)),fw,max(1,p(5)),2)); s.add(rr(fx,base-max(1,p(5)),fw,max(1,p(5)),s.u(2.5) if F else 0),s.grad(DK)); s.add(circle(c,cy+max(.5,s.u(1.2)),R),DR); s.add(circle(c,cy,R),s.grad(DK)); F>=2 and s.add(circle(c,cy,R-s.u(.6)),stroke=DL,sw=s.u(1),op=.5); lens(s,c,cy,R*.66); led(s,c,cy-R*.82,'#5fe08a',1.3) if F>=2 else None
def tv(s,**k):
    p=s.p; F=s.fine; x=p(2) if F else 0; w=s.size-2*x; y=p(10) if F else 3; b=p(50) if F else 12; q=max(1,p(4))
    for a in(x+p(12),s.size-x-p(12)-q): s.add(rr(a,b-1,q,max(2,p(6))+1,s.u(1)),'#8b90a8')
    tile(s,x,y,w,b-y,s.u(4) if F else 1,DK,DR,DL); m=max(1,p(2.2)); dh=b-y-2*m-(max(1,p(1.4)) if F else 0); display(s,x+m,y+m,w-2*m,dh,s.u(2) if F else 0); c=s.size/2; cy=y+m+dh/2; t=max(2,s.u(6)); s.add(f'M{f(c-t*.7)} {f(cy-t)}L{f(c+t)} {f(cy)}L{f(c-t*.7)} {f(cy+t)}Z','#ffffff',.95)
def laptop(s,**k):
    p=s.p; F=s.fine; x=p(8) if F else 2; w=s.size-2*x; y=p(11) if F else 3; b=p(48) if F else 12; tile(s,x,y,w,b-y,s.u(5) if F else 1,DK,DR,DL); m=max(1,p(2.6)); display(s,x+m,y+m,w-2*m,b-y-2*m,s.u(2.4) if F else 0); bx=max(1,p(1)) if F else 0; h=max(2,p(7)); d=rr(bx,b-1,s.size-2*bx,h,s.u(3.4) if F else 1,tl=s.u(1),tr=s.u(1)); s.ground(d); s.add(d,LR); s.add(rr(bx,b-1,s.size-2*bx,h-max(1,p(1.4)),s.u(3) if F else .5,tl=s.u(1),tr=s.u(1)),s.grad([(0,'#eceef5'),(1,'#b4b9cd')])); nw,nx=mid(s,14); F and s.add(rr(nx,b-1,nw,max(1,p(2.4)),s.u(1.2),tl=0,tr=0),'#8f95ad')
def tablet(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,46 if F else 48); y=p(3) if F else 1; b=p(61) if F else s.size-1; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,DK,DR,DL); m=max(1,p(3.4)); display(s,x+m,y+m,w-2*m,b-y-2*m-(max(1,p(1.4)) if F else 0),s.u(3) if F else 0)
def player(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,34 if F else 36); y=p(3) if F else 1; b=p(61) if F else s.size-1; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,LT,LR,LL); m=max(1,p(4)); display(s,x+m,y+m,w-2*m,round((b-y)*.36),s.u(2) if F else 0); c=s.size/2; cy=y+(b-y)*.71; R=w*.32; s.add(circle(c,cy,R),s.grad([(0,'#5a566f'),(1,'#2a2738')])); s.add(circle(c,cy,R*.38),'#eceef5')
def odrive(s,**k):
    F=s.fine; c=s.size/2; R=s.u(24) if F else s.size*.4; cy=(s.u(3) if F else 1)+R; s.add(circle(c,cy,R),s.grad([(0,'#f4f5fa'),(.3,'#ccd2e6'),(.5,'#e3deea'),(.68,'#ece4da'),(1,'#b3b8cc')],0,0,1,1))
    for a,o in((-115,.8),(-70,.5)) if F else ():
        q=math.radians(a); e=math.radians(a+20); s.add(f'M{f(c)} {f(cy)}L{f(c+R*math.cos(q))} {f(cy+R*math.sin(q))}A{f(R)} {f(R)} 0 0 1 {f(c+R*math.cos(e))} {f(cy+R*math.sin(e))}Z','#ffffff',o)
    s.add(circle(c,cy,R-max(.5,s.u(.5))),stroke='#5d6280',sw=max(1,s.u(1)),op=.35); s.add(circle(c,cy,R*.3),'#e9ebf5'); s.add(circle(c,cy,R*.3),stroke='#6d7291',sw=max(.8,s.u(.9)),op=.45); s.add(circle(c,cy,R*.12),'#3a3650')
    p=s.p; x=p(3) if F else 1; w=s.size-2*x; y=p(34) if F else 9; b=p(56) if F else 14; tile(s,x,y,w,b-y,s.u(5) if F else 1,LT,LR,LL); m=p(6) if F else 2; s.add(rr(x+m,y+max(1,p(6)),w-2*m,max(1,p(3)),s.u(1.4) if F else 0),'#3a3650'); F and led(s,x+w-p(8),y+p(15),'#5fe08a',2)
def cd(s,ramp='rose',**k):
    """A disc with a coloured label, for what is on it."""
    disc(s); F=s.fine; c=s.size/2; R=s.u(28) if F else 7; cy=c-(s.u(1) if F else 0); h=HUE[ramp]; d=circle(c,cy,R*.72)+circle(c,cy,R*.34); s.add(d,s.grad(col(h)),extra=' fill-rule="evenodd"'); F>=2 and s.add(circle(c,cy,R*.72),stroke=h.back_lo,sw=max(.6,s.u(.7)),op=.5)
def sd(s,sim=False,**k):
    p=s.p; F=s.fine; w,x=mid(s,44 if F else 46); y=p(4) if F else 1; b=p(60) if F else s.size-1; q=p(13) if F else 3; r=s.u(5) if F else 1; e=max(1,p(1.5)) if F else 1
    def shape(b): kq=1-ROUND; return f'M{f(x+r)} {f(y)}H{f(x+w-q)}L{f(x+w)} {f(y+q)}V{f(b-r)}C{f(x+w)} {f(b-r*kq)} {f(x+w-r*kq)} {f(b)} {f(x+w-r)} {f(b)}H{f(x+r)}C{f(x+r*kq)} {f(b)} {f(x)} {f(b-r*kq)} {f(x)} {f(b-r)}V{f(y+r)}C{f(x)} {f(y+r*kq)} {f(x+r*kq)} {f(y)} {f(x+r)} {f(y)}Z'
    s.ground(shape(b)); s.add(shape(b),DR if not sim else LR); s.add(shape(b-e),s.grad(DK if not sim else LT))
    if sim:
        gw,gx=mid(s,26); gy=round((y+b)/2-p(8)); gh=max(3,p(22)); s.add(rr(gx,gy,gw,gh,s.u(4) if F else 0),s.grad([(0,'#f0d08a'),(1,'#c99a4a')])); L='#8a6a30'; l=max(1,round(s.u(1.2)))
        if F: s.add(rr(gx,gy+round(gh/3),gw,l,0)+rr(gx,gy+round(2*gh/3),gw,l,0),L,.7); s.add(rr(round(s.size/2-l/2),gy,l,gh,0),L,.7)
        return
    n=4 if F else 3; cw=max(1,p(4)); g=max(1,p(3)); a=x+max(1,p(5))
    for i in range(n): s.add(rr(a+i*(cw+g),y+max(1,p(4)),cw,max(2,p(11)),s.u(1) if F>=2 else 0),'#dcb468')
    c=HUE['glow']; ly=y+(p(22) if F else 6); m=max(1,p(5)); s.add(rr(x+m,ly,w-2*m,b-e-m-ly,s.u(2.6) if F else 0),s.grad(col(c)))
    if F>=2: s.add(rr(x+m+p(4),ly+p(5),p(18),max(1,p(3)),s.u(1.5)),'#ffffff',.9); s.add(rr(x+m+p(4),ly+p(11),p(11),max(1,p(3)),s.u(1.5)),'#ffffff',.6)
def floppy(s,**k):
    p=s.p; F=s.fine; x=p(5) if F else 1; w=s.size-2*x; c=HUE['glow']; tile(s,x,x,w,w,s.u(5) if F else 1,[(0,c.solid),(1,c.back_lo)],c.deep,c.hi); aw,ax=mid(s,30); ah=max(3,p(18)); s.add(rr(ax,x,aw,ah,s.u(2) if F else 0,tl=0,tr=0),s.grad([(0,'#f4f5fb'),(1,'#a3a9c0')])); s.add(rr(ax+aw-max(2,p(11)),x+max(1,p(3)),max(1,p(6)),max(1,ah-2*max(1,p(3))),0),'#3a3650'); m=max(1,p(8)); ly=x+(p(27) if F else 7); e=x+w-(max(1,p(1.6)) if F else 1); s.add(rr(x+m,ly,w-2*m,e-ly,s.u(2) if F else 0,bl=0,br=0),'#f6f6fb'); t=ly+max(1,p(6)); lh=max(1,p(2.4))
    while F and t+lh<e-p(3): s.add(rr(x+m+p(5),t,w-2*m-2*p(5),lh,lh/2),'#b7bbcc'); t+=max(2,p(6.4))
def router(s,ramp=None,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(37) if F else 9; b=p(57) if F else 14; q=max(1,p(4))
    for a in(x+p(8),s.size-x-p(8)-q): s.add(rr(a,p(9) if F else 2,q,y-(p(9) if F else 2)+2,q/2 if F else 0),s.grad([(0,'#7a7592'),(1,'#3b374d')]))
    c=s.size/2; h=HUE['glow'].solid
    for R in(6,12.5) if F else (7,): s.add(f'M{f(c-s.u(R)*.8)} {f(s.u(27)-s.u(R)*.55)}A{f(s.u(R))} {f(s.u(R))} 0 0 1 {f(c+s.u(R)*.8)} {f(s.u(27)-s.u(R)*.55)}',stroke=h,sw=max(1,s.u(3)))
    s.add(circle(c,s.u(27),max(1,s.u(2.6))),h); tile(s,x,y,w,b-y,s.u(6) if F else 1.5,LT,LR,LL)
    for i,c_ in enumerate(('#4cc389','#4cc389','#e8935e')): led(s,x+p(9)+i*max(2,p(8)),y+(b-y)*.45,c_,2.2)
def cassette(s,**k):
    p=s.p; F=s.fine; x=p(3) if F else 1; w=s.size-2*x; y=p(12) if F else 3; b=p(53) if F else 13; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,DK,DR,DL); m=max(1,p(5)); s.add(rr(x+m,y+m,w-2*m,round((b-y)*.55),s.u(3) if F else 0),s.grad(col(HUE['coral']))); cy=y+m+round((b-y)*.55)*.58; R=max(1.5,s.u(6))
    for a in(.32,.68): s.add(circle(x+w*a,cy,R),'#f6f6fb'); s.add(circle(x+w*a,cy,R*.45),'#2a2738')
    if F: s.add(f'M{f(x+w*.26)} {f(b-max(1,p(1.6)))}L{f(x+w*.31)} {f(b-p(9))}H{f(x+w*.69)}L{f(x+w*.74)} {f(b-max(1,p(1.6)))}Z','#17151f',.7)
def ups(s,**k):
    p=s.p; F=s.fine; w,x=mid(s,42 if F else 44); y=p(3) if F else 1; b=p(61) if F else s.size-1; tile(s,x,y,w,b-y,s.u(6) if F else 1.5,DK,DR,DL); g={0:8,1:10,2:14}.get(F) or 2*round(s.u(26)/2); s.sign('bolt',round((s.size-g)/2),round(y+(b-y)*.44-g/2),g,HUE['honey'].hi); F and led(s,s.size/2,b-p(9),'#5fe08a',2.2)

# ── badges, laid over other icons, and the signs of a dialog ──
def badge(s,ramp,glyph,ring=True,**k):
    F=s.fine; z=s.size; c=HUE[ramp]; m=z/2; R=m-(0 if ring else (s.u(4) if z>=20 else 1)); e=max(1,round(z/16)) if ring else 0
    if ring: s.add(circle(m,m,R),'#ffffff')
    else: s.ground(circle(m,m,R)); s.add(circle(m,m,R),c.back_lo)
    b=0 if ring else max(1,s.u(1.6)); s.add(circle(m,m-b/2,R-e-b/2),s.grad([(0,c.mid if ramp!='honey' else c.hi),(.55,c.solid if ramp!='honey' else c.mid),(1,c.back if ramp!='honey' else c.lo)],.2,0,.6,1))
    if not ring and F>=2: s.add(circle(m,m-b/2,R-e-b/2-s.u(.5)),stroke=c.hi,sw=max(.7,s.u(1)),op=.6)
    g=8 if z in(16,18,20) else 2*round(z*.27) if not ring or z<40 else 2*round(z*.26); g+=(z-g)%2 if g not in(8,10) else 0
    if z<14: g=max(4,round(z*.6))
    s.sign(glyph,round((z-g)/2*2)/2,round((z-g)/2-b/2),g,'#ffffff' if ramp!='honey' else c.deep)
def emblem(s,ramp='glow',glyph='star',**k): badge(s,ramp,glyph)
def notice(s,ramp='blue',glyph='info',**k): badge(s,ramp,glyph,False)
def solid(s,shape,ramp,glyph,at=.5,much=.42,**k):
    """A badge in the shape of a sign: a triangle, a shield."""
    F=s.fine; z=s.size; c=HUE[ramp]; m=s.u(3) if F else .5; t=(z-2*m)/24; d=G[shape].split('ZM')[0].rstrip('Z')+'Z'; T=lambda dy:f' transform="translate({f(m)} {f(m+dy)}) scale({f(t)})"'
    if F>=1: s.add(d,'#120c1c',.18,extra=T(max(1,s.u(2.6))))
    e=max(.7,s.u(1.5)); s.add(d,c.back_lo if ramp!='honey' else c.back,extra=T(e/2)+f' stroke="{c.back_lo if ramp!="honey" else c.back}" stroke-width="{f(1.2)}" stroke-linejoin="round"'); s.add(d,s.grad([(0,c.hi),(.55,c.mid),(1,c.lo)] if ramp=='honey' else [(0,c.mid),(.55,c.solid),(1,c.back)],.2,0,.6,1),extra=T(-e/2)+f' stroke="{c.mid}" stroke-width=".6" stroke-linejoin="round"')
    g=8 if z<24 else 10 if z<30 else 2*round(z*much/2); s.sign(glyph,round((z-g)/2),round(z*at-g/2),g,'#ffffff' if ramp!='honey' else c.deep)
