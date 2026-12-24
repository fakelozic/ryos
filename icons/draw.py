#!/usr/bin/env python3
"""The app icons: one drawing per size, each main edge on a whole pixel of it, so they stay sharp in panels and menus.

    icons/draw.py            writes apps/NAME/packaging/icons/, and ../lull and ../tape when they are there
    icons/draw.py FOLDER     all of them into FOLDER/NAME/ instead, with RyOS's Settings

apps/NAME/packaging/NAME.svg is the big drawing (128), made by hand; this never writes it. The sizes here have fewer
things in them the smaller they get. README.md says which size is for what.
The outer box is 7/8 of the size: 1..15 of 16, 1..21 of 22, 2..30 of 32, 3..45 of 48. 24 is the 22 with a pixel around.
No clip paths, masks or filters: Qt, and so KDE, draws none of them."""
import os,re,sys
from math import sqrt
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(HERE); BESIDE=os.path.dirname(ROOT); LULL=BESIDE+'/lull/packaging/lull.svg'
C=.659 # the house corner (exponent 2^1.25) as one cubic
def n(v):
    s=f'{v:.3f}'.rstrip('0').rstrip('.'); return '0' if s in('-0','') else s
def rr(x,y,w,h,r,r2=None):
    """rounded box; r2: the lower corners"""
    b=r if r2 is None else r2; k,j=r*(1-C),b*(1-C); X,Y=x+w,y+h
    d=f'M{n(x+r)} {n(y)}H{n(X-r)}'+(f'C{n(X-k)} {n(y)} {n(X)} {n(y+k)} {n(X)} {n(y+r)}' if r else '')+f'V{n(Y-b)}'
    d+=(f'C{n(X)} {n(Y-j)} {n(X-j)} {n(Y)} {n(X-b)} {n(Y)}' if b else '')+f'H{n(x+b)}'+(f'C{n(x+j)} {n(Y)} {n(x)} {n(Y-j)} {n(x)} {n(Y-b)}' if b else '')
    return d+f'V{n(y+r)}'+(f'C{n(x)} {n(y+k)} {n(x+k)} {n(y)} {n(x+r)} {n(y)}' if r else '')+'Z'
class K:
    def __init__(s,size,title): s.z=size; s.t=title; s.defs=[]; s.b=[]; s.pad=0; s.i=0
    def g(s,y0,y1,*st,x0=0,x1=0):
        """gradient in the picture's own units: stops (place, colour); a pair at one place is a hard edge"""
        s.i+=1; i='abcdefghijklmnopqrstuvwxyz'[s.i-1]; o=''; L=y1-y0 or 1; last=-1
        for p,c in st:
            q=(p-y0)/L if x0==x1 else p
            if q<=last: q=last+.0015
            last=q; o+=f'<stop offset="{n(q)}" stop-color="{c}"/>'
        s.defs.append(f'<linearGradient id="{i}" gradientUnits="userSpaceOnUse" x1="{n(x0)}" y1="{n(y0)}" x2="{n(x1)}" y2="{n(y1)}">{o}</linearGradient>'); return f'url(#{i})'
    def edged(s,y0,y1,top,a,m,b,lip,px=1):
        """top line, body from a over m to b, lower lip: one shape, so its corners are smoothed once"""
        return s.g(y0,y1,(y0,top),(y0+px,top),(y0+px,a),((y0+y1)/2,m),(y1-px,b),(y1-px,lip),(y1,lip))
    def p(s,d,fill,op=1,extra=''): s.b.append(f'<path fill="{fill}"'+(f' opacity="{n(op)}"' if op<1 else '')+f'{extra} d="{d}"/>')
    def l(s,d,c,w,op=1,cap='round'): s.b.append(f'<path fill="none" stroke="{c}" stroke-width="{n(w)}"'+(f' stroke-linecap="{cap}" stroke-linejoin="round"' if cap!='butt' else '')+(f' opacity="{n(op)}"' if op<1 else '')+f' d="{d}"/>')
    def r(s,x,y,w,h,fill,rad=0,op=1):
        if rad: s.p(rr(x,y,w,h,rad),fill,op)
        else: s.p(f'M{n(x)} {n(y)}H{n(x+w)}V{n(y+h)}H{n(x)}Z',fill,op)
    def px(s,x,y,rows,fill):
        """dots: one letter one pixel, runs joined"""
        d=''
        for j,row in enumerate(rows):
            i=0
            while i<len(row):
                if row[i]=='#':
                    e=i
                    while e<len(row) and row[e]=='#': e+=1
                    d+=f'M{n(x+i)} {n(y+j)}h{e-i}v1h-{e-i}z'; i=e
                else: i+=1
        s.p(d,fill)
    def c(s,x,y,r,fill,op=1): s.b.append(f'<circle cx="{n(x)}" cy="{n(y)}" r="{n(r)}" fill="{fill}"'+(f' opacity="{n(op)}"' if op<1 else '')+'/>')
    def raw(s,t): s.b.append(t)
    def svg(s,pad=0):
        z=s.z+2*pad; body='\n  '.join(s.b); defs='\n    '.join(s.defs)
        vb=f'{-pad} {-pad} {z} {z}'
        return f'<svg xmlns="http://www.w3.org/2000/svg" width="{z}" height="{z}" viewBox="{vb}">\n  <title>{s.t}</title>\n  <defs>\n    {defs}\n  </defs>\n  {body}\n</svg>\n'
# ================================================================ 36, 40, 48, 64: the big drawings, main edges on whole pixels
def big(name,S):
    u=S/128; f=lambda v:round(v*u); o=lambda v:max(1,round(v*u)); k=K(S,TITLE[name]); k.u=u; globals()['_'+name](k,S,u,f,o); return k
TITLE=dict(buzz='Files',folio='Notes',tally='Calculator',glance='Pictures',watchtower='Watchtower',noon='Clock',scout='Search',lull='Lull',tape='Recorder')
TITLE['ryo-settings']='Settings'
def _buzz(k,S,u,f,o):
    a,b,y0,y1=f(8),S-f(8),f(16),f(112); s=o(9); r=13*u; m=f(52)
    k.p(f'M{a} {y1-n2(r)}V{n(y0+r)}Q{a} {y0} {n(a+r)} {y0}H{m-1}L{m+s-1} {y0+s}H{n(b-r)}Q{b} {y0+s} {b} {n(y0+s+r)}V{y1-n2(r)}Z',k.g(y0,y1,(y0,'#ffc05a'),(y0+1,'#ffc05a'),(y0+1,'#fb8a26'),((y0+y1)/2,'#e9691a'),(y1,'#c4500f')))
    p0=y0+s+o(6); k.r(f(17),p0,S-2*f(17),f(40),'#ffdca0',5*u); k.r(f(17),p0+1,S-2*f(17),f(40),'#fffcef',5*u)
    lo=f(47); hi=lo-o(9); lip=o(4); r=12*u
    x0,x1=f(56),f(56)+(lo-hi)*1.6
    k.p(f'M{a} {n(lo+r)}Q{a} {lo} {n(a+r)} {lo}H{n(x0)}C{n(x0+(x1-x0)*.45)} {lo} {n(x0+(x1-x0)*.55)} {hi} {n(x1)} {hi}H{n(b-r)}Q{b} {hi} {b} {n(hi+r)}V{n(y1-16*u)}Q{b} {y1} {n(b-16*u)} {y1}H{n(a+16*u)}Q{a} {y1} {a} {n(y1-16*u)}Z',
        k.g(hi,y1,(hi,'#fff6b8'),(lo+1,'#fff0a0'),(lo+1,'#ffe57a'),((lo+y1)/2,'#ffcd41'),(y1-lip,'#ff9f22'),(y1-lip,'#d2640f'),(y1,'#d2640f')))
    k.raw(f'<g transform="translate({n(65*u)} {n(81*u)}) rotate(-12) scale({n(u*1.06)})"><path d="M-1 -10C-22 -14 -25 -26 -17 -30C-8 -34 -2 -23 -1 -10M-1 -10C0 -25 7 -33 14 -28C22 -22 11 -12 -1 -10" fill="#fff"/><path d="M-26 .5L-18 -4V5Z" fill="#382430"/><rect x="-20" y="-12" width="41" height="25" rx="12.500" fill="#2c1d29"/><path d="M-10 -11.750Q-8 -12 -3 -12Q-8 0 -3 13Q-8 13 -10 12.750Q-15 0 -10 -11.750M2 -12H9Q4 0 9 13H2Q-3 0 2 -12" fill="#ffc22e"/><circle cx="14" cy="-2" r="2.500" fill="#fff9df"/></g>')
def n2(v): return round(v*2)/2
def _folio(k,S,u,f,o):
    a,b,y0,y1=f(14),S-f(14),f(7),f(120); lip=o(5); w=f(20)
    k.p(rr(a,y0,b-a,y1-y0,17*u),k.g(y0,y1,(y0,'#d2f7ac'),(y0+1,'#d2f7ac'),(y0+1,'#9cdc78'),((y0+y1)/2,'#4fae62'),(y1-lip,'#21805a'),(y1-lip,'#0f5743'),(y1,'#0f5743')))
    q=y1-lip; r=17*u; k.p(f'M{a+w} {y0}V{q}H{n(a+r)}Q{a} {q} {a} {n(q-r)}V{n(y0+r)}Q{a} {y0} {n(a+r)} {y0}Z',k.g(0,0,(0,'#125a43'),(1,'#258257'),x0=a,x1=a+w)); k.r(a+w,y0,1,q-y0,'#0f5743',0,.4)
    x,y,X,Y=a+w+o(8),y0+o(9),b-f(10),y1-lip-o(12); k.r(x,y,X-x,Y-y+o(2),'#c9ba94',6*u); k.r(x,y,X-x,Y-y,'#fffaf0',6*u)
    c={32:6,36:6,40:6,48:8,64:10}[S]; hx=x+o(7); hy=y+o(9)
    if S<48: k.px(hx,hy,{5:['.#.#.','#####','.#.#.','#####','.#.#.'],6:['.#..#.','######','.#..#.','.#..#.','######','.#..#.']}[c],'#ea6a20')
    else: # two pixels wide
        g_={48:(8,1,5,2,0),64:(10,2,6,2,0)}[S]; s_,p_,q_,t_,_=g_
        for v in(p_,q_): k.r(hx+v,hy,t_,s_,'#ea6a20'); k.r(hx,hy+v,s_,t_,'#ea6a20')
    lw=X-o(7)-hx; h=o(5); st=h+o(5.5); ly=hy+c+o(8); hh=h
    if S>=48: k.r(hx+c+2,hy+c//2-1,X-o(7)-hx-c-2,2,'#35443f',1)
    i=0
    while ly+h<=Y-o(8):
        last=ly+st+h>Y-o(8); k.r(hx,ly,round(lw*(1,.82,.92,.4)[3 if last else i%3]),h,'#8fa396',h/2 if h>1 else 0)
        if last: k.r(hx+round(lw*.4)+o(5),ly-o(3),o(8),h+2*o(3),'#ffa726',o(2)/2 if h>1 else 0)
        ly+=st;i+=1
    rw=o(12)+(o(12)%2 if S>=48 else 0); rx=b-o(15)-rw; rh=f(25); k.p(f'M{rx} {y0}H{rx+rw}V{y0+rh}L{n(rx+rw/2)} {n(y0+rh-rw/2)}L{rx} {y0+rh}Z',k.g(y0,y0+rh,(y0,'#ff8a52'),(y0+rh,'#ee4b36')))
def sign(k,c,x,y,w,h,t,ink):
    """+ - x / of whole dots in the middle of a key; its height follows the key's evenness"""
    if t==1:
        P={5:{'+':['..#..','..#..','#####','..#..','..#..'],'-':['.....','.....','#####','.....','.....'],'x':['#...#','.#.#.','..#..','.#.#.','#...#'],'/':['..#..','.....','#####','.....','..#..']},
           4:{'+':['.##.','####','####','.##.'],'-':['....','####','....','....'],'x':['#..#','.##.','.##.','#..#'],'/':['.##.','....','####','....','.##.']},
           3:{'+':['.#.','###','.#.'],'-':['...','###','...'],'x':['#.#','.#.','#.#'],'/':['.#.','...','###','...','.#.']}}
        e=(5 if w>=7 else 3) if w%2 else 4; r=P[e][c]
        if h<7 and e==5: r=P[3][c]; e=3
        if c=='x' and k.z==40: # this one is also shown larger: a line, not dots
            cx,cy=x+w/2,y+h/2; k.l(f'M{n(cx-2)} {n(cy-2)}L{n(cx+2)} {n(cy+2)}M{n(cx+2)} {n(cy-2)}L{n(cx-2)} {n(cy+2)}',ink,1.1); return
        k.px(x+(w-e)//2,y+(h-len(r))//2,r,ink)
    else:
        cx,cy=x+w/2,y+h/2
        if w%2: cx-=.5
        if h%2: cy-=.5
        if c in'+-/': k.r(cx-3,cy-1,6,2,ink,.5)
        if c=='+': k.r(cx-1,cy-3,2,6,ink,.5)
        if c=='/': k.c(cx,cy-3,1.05,ink); k.c(cx,cy+3,1.05,ink)
        if c=='x': k.l(f'M{n(cx-2)} {n(cy-2)}L{n(cx+2)} {n(cy+2)}M{n(cx+2)} {n(cy-2)}L{n(cx-2)} {n(cy+2)}',ink,1.9)
def _tally(k,S,u,f,o):
    G={32:(4,2,24,28,2,2,8,2,6,1,6,2),36:(4,2,28,32,3,3,8,1,7,1,8,2),40:(5,2,30,36,3,3,9,2,7,2,8,2),48:(6,3,36,43,3,3,11,2,9,2,10,2),64:(8,4,48,57,5,4,17,4,11,2,12,3)}
    # x y w h margin top screen gap key gap keyh lip
    x,y,w,h,m,t,sc,g,kw,kg,kh,lip=G[S]; X,Y=x+w,y+h
    k.p(rr(x,y,w,h,21*u),k.g(y,Y,(y,'#d5fff4'),(y+1,'#d5fff4'),(y+1,'#88f3e4'),((y+Y)/2,'#41cfc7'),(Y-lip,'#1a9fad'),(Y-lip,'#086579'),(Y,'#086579')))
    k.r(x+m,y+t,w-2*m,sc,'#0a2c3b',9*u); k.r(x+m+(S>=48),y+t+1+(S>=64),w-2*m-2*(S>=48),sc-1-(S>=48)-(S>=64),k.g(y+t,y+t+sc,(y+t,'#122a3d'),(y+t+sc,'#25495c')),8*u)
    dw,dh,st={32:(4,5,1),36:(4,5,1),40:(4,6,1),48:(5,8,1),64:(7,10,2)}[S]
    gx=o(5) if S<64 else 3; rx=X-m-o(8)-(1 if S>=48 else 0); ry=y+t+(sc-dh)//2+(1 if S==36 or S==64 else 0); D='#a6ffdf'
    if S>=48: k.r(rx-st,ry+dh-st,st,st,D); rx-=st+o(3)
    a=rx-dw; md=(dh-st)//2
    for r_ in((a,ry,dw,st),(rx-st,ry,st,md+st),(a,ry+md,dw,st),(a,ry+md,st,dh-md),(a,ry+dh-st,dw,st)): k.r(*r_,D)
    a=a-gx-dw
    for r_ in((a,ry,st,md+st),(a,ry+md,dw,st),(a+dw-st,ry,st,dh)): k.r(*r_,D)
    ky=y+t+sc+g; top=lambda a,b,l,o_:k.g(a,b,(a,'#ff9f58' if o_ else '#fffef6'),(b-l,'#ff663e' if o_ else '#e2f4f1'),(b-l,'#b84031' if o_ else '#8fbfc5'),(b,'#b84031' if o_ else '#8fbfc5'))
    kl=1 if S<64 else 2; I='#164354'
    for i in(0,1):
        for j in(0,1):
            x_,y_=x+m+i*(kw+kg),ky+j*(kh+kg); k.r(x_,y_,kw,kh,top(y_,y_+kh,kl,0),8.5*u)
            sign(k,'+x-/'[i*2+j],x_,y_,kw,kh-kl,2 if S>=64 else 1,I)
    x_=x+m+2*(kw+kg); w_=X-m-x_; h_=2*kh+kg; k.r(x_,ky,w_,h_,top(ky,ky+h_,lip-1 or 1,1),7*u)
    e=max(3,w_-2*o(6)); e-=(e-w_)%2; t_=o(4); y_=ky+(h_-lip+1)//2; k.r(x_+(w_-e)/2,y_-o(2)-t_+ (1 if t_==1 else 0),e,t_,'#fffdf2',t_/2 if t_>1 else 0); k.r(x_+(w_-e)/2,y_+o(2),e,t_,'#fffdf2',t_/2 if t_>1 else 0)
def frame(k,x,y,w,h,r,op=.2):
    k.p(rr(x,y,w,h,r)+rr(x+1,y+1,w-2,h-2,r-1),'#5a4680',1,' fill-rule="evenodd" fill-opacity="'+n(op)+'"')
def _glance(k,S,u,f,o,tilt=None):
    lip=o(3); w=f(96); W=f(94); x,y=f(9),f(19); 
    if tilt is None: tilt=S>=64
    k.raw(f'<g transform="rotate(8 {n(69*u)} {n(58*u)})">')
    k.p(rr(f(24),f(11),W,W,15*u),k.g(f(11),f(11)+W,(f(11),'#d6cfff'),(f(11)+1,'#d6cfff'),(f(11)+1,'#b9aeff'),(f(11)+W,'#5752c8'))); k.raw('</g>')
    if tilt: k.raw(f'<g transform="rotate(-7 {n(60*u)} {n(68*u)})">')
    k.p(rr(x,y,w,w+lip,14*u),k.g(y,y+w+lip,(y,'#ffffff'),(y+w,'#f4ecf3'),(y+w,'#a997bf'),(y+w+lip,'#a997bf'))); frame(k,x,y,w,w+lip,14*u)
    b=o(7); X,Y,ww,hh=x+b,y+b,w-2*b,w-2*b; s=lambda px,py:f'{n(X+px*ww)} {n(Y+py*hh)}'; r=8*u
    k.p(rr(X,Y,ww,hh,r),k.g(Y,Y+hh,(Y,'#a34bce'),(Y+hh*.34,'#fc648c'),(Y+hh*.67,'#ffad6b'),(Y+hh,'#ffe68c')))
    k.c(X+ww*.7,Y+hh*.32,16.5*u,'#fff3b8')
    base=f'V{n(Y+hh-r)}Q{n(X+ww)} {Y+hh} {n(X+ww-r)} {Y+hh}H{n(X+r)}Q{X} {Y+hh} {X} {n(Y+hh-r)}Z'
    k.p(f'M{s(0,.62)}L{s(.13,.48)}L{s(.31,.66)}L{s(.5,.56)}L{s(.58,.61)}L{s(.78,.44)}L{s(.85,.49)}L{s(1,.36)}'+base,'#b65bba')
    k.p(f'M{s(0,.78)}L{s(.35,.34)}Q{s(.37,.31)} {s(.4,.34)}L{s(.57,.57)}L{s(.64,.6)}L{s(1,.98)}'+base,k.g(Y+hh*.3,Y+hh,(Y+hh*.3,'#6253ce'),(Y+hh,'#302176')))
    k.p(f'M{s(.375,.325)}L{s(.57,.57)}L{s(.64,.6)}L{s(.87,.88)}L{s(.55,.67)}L{s(.42,.53)}Z','#c26fd8'); k.p(f'M{s(.2,.52)}L{s(.35,.34)}Q{s(.37,.31)} {s(.4,.34)}L{s(.55,.55)}L{s(.43,.49)}L{s(.4,.53)}L{s(.35,.44)}L{s(.28,.51)}Z','#fff1e0')
    k.p(f'M{s(0,.67)}L{s(.17,.73)}L{s(.35,.83)}L{s(.48,.86)}L{s(.69,.79)}L{s(.86,.67)}L{s(1,.63)}'+base,k.g(Y+hh*.6,Y+hh,(Y+hh*.6,'#5a43b8'),(Y+hh,'#211e61')))
    if tilt: k.raw('</g>')
def tl(k,S,u,f,*c):
    a=S//16 if S%16==0 else round(S/16); w=S-2*a; e=w*.25; k.p(rr(a,a,w,w,e),k.g(a,a+w,(a,c[0]),(a+w*.5,c[1]),(a+w*.9,c[2]))); return a,w,e
def rim(k,a,w,e,t=1,op=.18):
    """the fine border: whole pixels wide, a little lighter above"""
    k.p(rr(a,a,w,w,e)+rr(a+t,a+t,w-2*t,w-2*t,e-t),k.g(a,a+w,(a,'#ffffff')),1,' fill-rule="evenodd" fill-opacity="'+n(op)+'"')
NIGHT=('#14143a','#3239b8','#8a6cff')
def floor(a,w,e): b=a+w; return f'V{n(b-e)}C{b} {n(b-e*(1-C))} {n(b-e*(1-C))} {b} {n(b-e)} {b}H{n(a+e)}C{n(a+e*(1-C))} {b} {a} {n(b-e*(1-C))} {a} {n(b-e)}Z'
def sun(k,x,y,r): k.c(x,y,r,k.g(y-r,y+r,(y-r,'#fff3a4'),(y-r*.4,'#ffc258'),(y+r*.36,'#ff7a2c'),(y+r,'#f03a4e')))
def _noon(k,S,u,f,o):
    a,w,e=tl(k,S,u,f,*NIGHT); b=a+w; m=S/2; cy=f(59); r=f(42)
    sun(k,m,cy,r); I='#1a1236'; t=2 if S<64 else 4 if S>64 else 4
    k.r(m-.5*o(4) if o(4)%2==0 else m-1,cy-r+o(6),o(4)+o(4)%2,o(5),'#7a2415',0,.55); 
    h=o(4)+(o(4)%2); k.r(m-r+o(6),cy-h/2,o(5),h,'#7a2415',0,.55); k.r(m+r-o(6)-o(5),cy-h/2,o(5),h,'#7a2415',0,.55)
    L=f(26); M=f(20); c=t/2
    k.p(f'M{n(m-c)} {n(cy-L)}a{n(c)} {n(c)} 0 0 1 {t} 0V{n(cy-c)}H{n(m+M)}a{n(c)} {n(c)} 0 0 1 0 {t}H{n(m)}a{n(c)} {n(c)} 0 0 1 {n(-c)} {n(-c)}Z',I)
    y1,y2,y3=f(104),f(96),f(88); x1,x2=f(23),f(43); l=o(3.6)
    k.p(f'M{a} {y1}H{x1}V{y2}H{x2}V{y3}H{S-x2}V{y2}H{S-x1}V{y1}H{b}'+floor(a,w,e),k.g(y3,b,(y3,'#5f7dff'),(y3+(b-y3)*.5,'#2a41e6'),(b,'#161d75')))
    k.p(f'M{a} {y1}H{x1}V{y2}H{x2}V{y3}H{S-x2}V{y2}H{S-x1}V{y1}H{b}V{y1+l}H{S-x1-l}V{y2+l}H{S-x2-l}V{y3+l}H{x2+l}V{y2+l}H{x1+l}V{y1+l}H{a}Z','#e6f0ff'); rim(k,a,w,e)
def _scout(k,S,u,f,o):
    a,w,e=tl(k,S,u,f,*NIGHT); b=a+w; k.p(f'M{a} {n(100*u)}C{n(28*u)} {n(82*u)} {n(52*u)} {n(84*u)} {n(74*u)} {n(94*u)}S{n(108*u)} {n(104*u)} {b} {n(92*u)}'+floor(a,w,e),k.g(86*u,b,(86*u,'#5f7dff'),(86*u+(b-86*u)*.5,'#2a41e6'),(b,'#161d75')))
    c=f(56); t={32:2,36:2,40:3,48:3,64:4}[S]; r=f(33)-t/2; h=98*u; q=c+(r)*.7071+t*.3
    k.l(f'M{n(q)} {n(q)}L{n(h)} {n(h)}','#1a1236',18*u,.45); sun(k,c,c,r); k.raw(f'<circle cx="{c}" cy="{c}" r="{n(r)}" fill="none" stroke="#f4f6ff" stroke-width="{t}"/>'); k.l(f'M{n(q)} {n(q)}L{n(h)} {n(h)}','#f4f6ff',12.5*u)
    k.l(f'M{n(c-r*.56)} {n(c-r*.1)}A{n(r*.58)} {n(r*.58)} 0 0 1 {n(c-r*.14)} {n(c-r*.55)}','#fff',max(1.2,4.5*u),.85); rim(k,a,w,e)
def _watchtower(k,S,u,f,o):
    a,w,e=tl(k,S,u,f,'#16163f','#444ada','#ad74ff'); b=a+w; m=S//2; N='#101333'; cy=f(62); k.c(m,cy,45*u if S!=48 else 17,k.g(17*u,107*u,(17*u,'#fff49f'),(28*u,'#ffb349'),(68*u,'#ff6225'),(107*u,'#ec2856')))
    k.p(f'M{a} {n(69*u)}L{n(21*u)} {n(61*u)}L{n(46*u)} {n(82*u)}L{n(64*u)} {n(88*u)}L{n(85*u)} {n(78*u)}L{n(114*u)} {n(58*u)}L{b} {n(63*u)}'+floor(a,w,e),'#37349c')
    k.p(f'M{a} {n(74*u)}L{n(21*u)} {n(70*u)}L{n(61*u)} {n(96*u)}L{n(93*u)} {n(84*u)}L{b} {n(70*u)}'+floor(a,w,e),k.g(70*u,b,(70*u,'#617fff'),(95*u,'#2a41e6'),(b,'#161d75')))
    hw=o(3); x=f(32); y0,y1,y2,y3,y4=f(18),f(29),f(40),f(56),f(66); e_=o(4)
    k.r(m-hw,y0,2*hw,y1-y0+1,N); k.p(f'M{m-hw} {f(25)}H{m+hw}L{S-x} {y2}V{y2+e_}H{x}V{y2}Z',N)
    k.r(f(40),y2+e_,S-2*f(40),y3-y2-e_,N); k.p(f'M{x} {y3}H{S-x}V{y3+o(5)}L{S-x-o(7)} {y4}H{x+o(7)}L{x} {y3+o(5)}Z',N)
    lx=f(44); lw=o(7); by=f(104); k.p(f'M{lx} {y4}H{lx+lw}L{lx+lw-f(6)} {by}H{lx-f(6)}ZM{S-lx} {y4}H{S-lx-lw}L{S-lx-lw+f(6)} {by}H{S-lx+f(6)}Z',N)
    k.l(f'M{lx+lw-1} {y4}L{n(S-lx-1)} {n(94*u)}M{S-lx-lw+1} {y4}L{n(lx+1)} {n(94*u)}',N,4.5*u)
    wy=y2+e_; wh=y3-wy-(1 if S>=64 else 0); ins=f(40)+o(5); W_=S-2*ins; g=o(5); ww=(W_-2*g)//3; mid=W_-2*g-2*ww; Lg=k.g(wy,wy+wh,(wy,'#fffbe1'),(wy+wh,'#ffbc44'))
    k.r(ins,wy,ww,wh,Lg); k.r(ins+ww+g,wy,mid,wh,Lg); k.r(S-ins-ww,wy,ww,wh,Lg)
    P=[(a,f(87)),(f(21),f(97)),(f(37),f(91)),(f(53),f(105)),(f(71),f(93)),(f(88),f(85)),(f(104),f(75))]; l=o(4.5)
    top=f'M{a} {f(87)}H{f(21)}V{f(97)}H{f(37)}V{f(91)}H{f(53)}V{f(105)}H{f(71)}V{f(93)}H{f(88)}V{f(85)}H{f(104)}V{f(75)}H{b}'
    k.p(top+floor(a,w,e),N)
    # the line runs along the top of the dark, `l` thick
    h=[(a,f(21),f(87)),(f(21),f(37),f(97)),(f(37),f(53),f(91)),(f(53),f(71),f(105)),(f(71),f(88),f(93)),(f(88),f(104),f(85)),(f(104),b,f(75))]
    for i,(x0,x1,y) in enumerate(h):
        c='#729aff' if i<2 else '#e6f5ff'; lo=x0; hi=x1
        if i+1<len(h) and h[i+1][2]<y: pass
        k.r(x0,y,x1-x0,l,c)
        if i+1<len(h):
            y2_=h[i+1][2]; c='#729aff' if i<1 else '#e6f5ff'
            if y2_>y: k.r(x1-l,y,l,y2_-y+l,c)
            else: k.r(x1,y2_,l,y-y2_+l,c)
    k.c(f(104)+f(9),f(75)+l/2,max(1.5,4.5*u),'#ff943e')
    s=1 if S<64 else 1; c='#c2d7ff'; sx,sy,q=f(24),f(26),o(4); k.r(sx-q+1 if S<64 else sx-q,sy,2*q-1 if S<64 else 2*q,s if S<64 else 1,c) ; k.r(sx,sy-q+1 if S<64 else sy-q,s,2*q-1 if S<64 else 2*q,c); k.r(f(100),f(23),1 if S<64 else 2,1 if S<64 else 2,c); rim(k,a,w,e)
def _lull(k,S,u,f,o,small=False):
    t=open(LULL).read()
    if small: t=re.sub(r'<circle cx="(97|71|28)".*\n|<path d="M85 27.*\n','',t).replace('r="18.5"','r="20"') # no stars, a bigger moon
    k.defs.append(re.sub(r'\s*\n\s*','',re.search(r'<defs>(.*)</defs>',t,re.S)[1])); body=t.split('</defs>')[1].split('</svg>')[0].strip().split('\n')[1:]
    a=f(9) if S!=22 else 1; z=(S/2-a)/55; body=[re.sub(r' opacity="1"','',l) for l in body]; body[-1]=f'<circle cx="64" cy="64" r="{n(55-.5/z)}" stroke="#ddffff" stroke-opacity=".22" stroke-width="{n(1/z)}" fill="none"/>'
    k.raw(f'<g transform="translate({n(S/2-64*z)} {n(S/2-64*z)}) scale({z:.5f})">'+''.join(body)+'</g>')
def _tape(k,S,u,f,o):
    a,b,y0,y1=f(8),S-f(8),f(19),f(108); lip=o(4); k.p(rr(a,y0,b-a,y1-y0,18*u),k.g(y0,y1,(y0,'#f1ffc5'),(y0+1,'#f1ffc5'),(y0+1,'#d4f29e'),((y0+y1)/2,'#a8d571'),(y1-lip,'#83b25e'),(y1-lip,'#527643'),(y1,'#527643')))
    x,w=a+f(9),b-a-2*f(9); y=y0+o(10); h=f(54); D='#1b2326'; g=o(3)
    k.r(x,y,w,h,'#2a3330',11*u); k.r(x+g,y+g,w-2*g,h-2*g-(1 if S>=64 else 0),'#f6f3dc',8*u)
    t=o(4); q=y+g+1; k.r(x+g,q,w-2*g,t,'#f48447'); k.r(x+g,q+t,w-2*g,t,'#ed5341') if S>=64 else None; k.r(x+g,q+t*(2 if S>=64 else 1),w-2*g,t,'#f6bf4b')
    q+=t*(3 if S>=64 else 2); H=y+h-g-q-(1 if S<64 else 2); k.r(x+g,q,w-2*g,H,k.g(q,q+H,(q,'#39433d'),(q+H,'#151d21')),H/2)
    d=H-2*{32:1,36:2,40:2,48:2,64:3}[S]; cy=q+H/2; 
    for cx in(x+g+(H-d)/2+d/2+1,x+w-g-(H-d)/2-d/2-1):
        k.c(cx,cy,d/2,'#fdf7dc'); k.c(cx,cy,max(1,d*.24) if d%2 else max(1,round(d*.24)),'#242a2c')
    p_=11*u; k.p(f'M{n(S/2-p_*.6)} {n(cy-p_)}L{n(S/2+p_*.95)} {n(cy)}L{n(S/2-p_*.6)} {n(cy+p_)}Z','#daf797',1,f' stroke="#daf797" stroke-width="{n(2*u)}" stroke-linejoin="round"')
    F=y1-lip; t=y+h+o(5); k.p(f'M{f(31)} {F}L{f(38)} {n(t+2*u)}Q{n(39*u)} {t} {n(42*u)} {t}H{n(S-42*u)}Q{n(S-39*u)} {t} {S-f(38)} {n(t+2*u)}L{S-f(31)} {F}Z','#37423a'); hw=f(14); hh=o(4)
    k.r(S/2-hw,t+(F-t-hh+1)//2,2*hw,hh,'#141a1c',hh/2 if hh>1 else 0)
TILE='M29 5H99C107 5 111 5 115 7Q119 9 121 13C123 17 123 21 123 29V99C123 107 123 111 121 115Q119 119 115 121C111 123 107 123 99 123H29C21 123 17 123 13 121Q9 119 7 115C5 111 5 107 5 99V29C5 21 5 17 7 13Q9 9 13 7C17 5 21 5 29 5Z'
def settings(S,hill=True):
    """Two sliders, a sun and a moon, over the night the tile apps share"""
    k=K(S,'Settings')
    if S==128: a_,w,e=5,118,28; k.p(TILE,k.g(5,123,(5,NIGHT[0]),(64,NIGHT[1]),(111,NIGHT[2])))
    elif S<36:
        a_,w,e={16:(1,14,3.5),22:(1,20,5),32:(2,28,7)}[S]; k.p(rr(a_,a_,w,w,e),k.g(a_,a_+w,(a_,'#17174a'),(a_+w*.5,'#3239b8'),(a_+w,'#7a62f6')))
    else: a_,w,e=tl(k,S,1,None,*NIGHT)
    b=a_+w; u=S/128
    if hill and S>=32: k.p(f'M{a_} {n(101*u)}C{n(30*u)} {n(88*u)} {n(54*u)} {n(90*u)} {n(74*u)} {n(98*u)}S{n(108*u)} {n(106*u)} {b} {n(96*u)}'+(TILE[TILE.index('V99'):TILE.index('V29')]+'Z' if S==128 else floor(a_,w,e)),k.g(90*u,b,(90*u,'#5f7dff'),(90*u+(b-90*u)*.5,'#2a41e6'),(b,'#161d75')))
    # from, to, thickness, knob, the two rows (y, knob's x)
    A,B,t,d,(y1,x1),(y2,x2)={16:(3,13,1,5,(5.5,10.5),(10.5,5.5)),22:(4,18,2,6,(7,14),(15,8)),32:(6,26,2,8,(11,20),(21,12)),36:(7,29,2,10,(12,22),(23,14)),40:(8,32,2,10,(13,24),(26,15)),48:(9,39,4,12,(16,29),(31,18)),64:(13,51,4,16,(21,40),(41,25)),128:(26,102,8,32,(42,79),(82,49))}[S]
    lit=1 if S<64 else 2 if S==128 else 1
    for y,x,sun_ in((y1,x1,1),(y2,x2,0)):
        k.p(rr(A,y-t/2,B-A,t,t/2),'#0e0f33',.62 if S>=32 else .7); 
        if S>=36: k.r(x,y+t/2,B-t/2-x,lit,'#fff',0,.16)
        k.p(rr(A,y-t/2,x-A,t,t/2),'#f4f6ff')
        r=d/2
        if S>=32: k.c(x,y+max(1,2.6*u),r+(.5 if S>=48 else 0),'#0b0c2c',.38)
        k.c(x,y,r,k.g(y-r,y+r,(y-r,'#ffe08a'),(y-r*.3,'#ffb04a'),(y+r*.4,'#ff7a2c'),(y+r,'#f2453f')) if sun_ else k.g(y-r,y+r,(y-r,'#ffffff'),(y,'#f1f3ff'),(y+r,'#c3cbf6')))
        if S>=48: k.raw(f'<circle cx="{x}" cy="{y}" r="{n(r-lit/2)}" fill="none" stroke="{k.g(y-r,y+r,(y-r,"#fff6c8" if sun_ else "#ffffff"),(y+r*.2,"#ff9a40" if sun_ else "#e6eaff"),(y+r,"#d93a36" if sun_ else "#aab4ea"))}" stroke-width="{lit}"/>')
    if S==128: k.raw(f'<path fill="none" stroke="#fff" stroke-opacity=".22" stroke-width="1.5" d="{TILE}"/>')
    else: rim(k,a_,w,e,1,.18 if S>=32 else .12)
    return k
# ================================================================ 16, 22 and 32: dot by dot
# ---------------------------------------------------------------- Buzz
def folder(k,x,y,w,h,tab,step,flap,r,right):
    """back with its tab, a sheet, the front with a step up to the right"""
    X,Y=x+w,y+h
    k.p(f'M{x} {Y-r}V{y+r}Q{x} {y} {x+r} {y}H{x+tab-1}L{x+tab+step-1} {y+step}H{X-r}Q{X} {y+step} {X} {y+step+r}V{Y-r}Z',k.g(y,Y,(y,'#ffb24a'),(y+1,'#ffb24a'),(y+1,'#f0761c'),(Y,'#d85c10')))
def bee(k,x,y,w,h,stripes,wing,eye=None):
    for cx,cy,rx,ry,rot in wing: k.raw(f'<ellipse cx="{n(cx)}" cy="{n(cy)}" rx="{n(rx)}" ry="{n(ry)}" fill="#fff"'+(f' transform="rotate({rot} {n(cx)} {n(cy)})"' if rot else '')+'/>')
    k.r(x,y,w,h,'#2c1d29',h/2)
    for a,b in stripes: k.r(a,y,b,h,'#ffc22e')
    if eye: k.r(*eye,'#fff9df')
def buzz(s):
    k=K(s,'Files')
    if s==16:
        folder(k,1,2,14,11,6,2,5,2,0)
        k.r(2,5,12,2,'#fff6df')
        k.p(rr(1,6,14,8,1.5,2),k.edged(6,14,'#fff0a0','#ffdb5c','#ffc93f','#ffa726','#dc7415'))
        bee(k,4,9,8,4,[(6,1),(8,1)],[(7,7.5,1.3,1.8,-20),(9.6,7.5,1.3,1.8,20)])
    if s==22:
        folder(k,1,3,20,15,8,2,8,2.5,0)
        k.r(3,6,16,3,'#fff6df',1)
        k.p('M1 10.500Q1 9 2.500 9H10L12 8H19.500Q21 8 21 9.500V16.500Q21 19 18.500 19H3.500Q1 19 1 16.500Z',k.g(8,19,(8,'#fff0a0'),(9,'#fff0a0'),(9.01,'#ffdf64'),(13,'#ffcb42'),(18,'#ffa726'),(18,'#dc7415'),(19,'#dc7415')))
        bee(k,6,12,10,5,[(8,1),(10,1),(12,1)],[(9,10.2,1.5,2.4,-22),(12.4,10.2,1.5,2.4,22)],(14,13,1,1))
    if s==32:
        folder(k,2,4,28,22,11,3,11,3.5,0)
        k.r(4,9,24,5,'#ffe0a8',1.5); k.r(4,10,24,5,'#fffbec',1.5)
        k.p('M2 15Q2 12 5 12H14.500L17.500 10H27Q30 10 30 13V24Q30 28 26 28H6Q2 28 2 24Z',k.g(10,28,(10,'#fff3a8'),(11,'#fff3a8'),(12,'#ffe57a'),(19,'#ffcc42'),(27,'#ffa324'),(27,'#d86a12'),(28,'#d86a12')))
        bee(k,9,17,14,8,[(12,2),(16,2)],[(13.6,14.2,2.3,3.7,-24),(18.6,14.2,2.3,3.7,24)],(20,19,1,1))
    return k
# ---------------------------------------------------------------- Folio
G=('#c9f2a0','#8fd672','#4fae62','#268a5c','#0f5743')
def folio(s):
    k=K(s,'Notes')
    if s==16:
        k.p(rr(2,1,12,14,2),k.edged(1,15,*G)); k.p('M4 1V14H3.500Q2 14 2 12.500V2.500Q2 1 3.500 1Z','#176048')
        k.r(5,3,8,10,'#fffaf0',1); k.px(6,4,['.#.#.','#####','.#.#.','#####','.#.#.'],'#ea6a20')
        k.r(6,10,6,1,'#8fa396')
        k.p('M11 1H13V5L12 4L11 5Z','#f4553a')
    if s==22:
        k.p(rr(2,1,18,20,3),k.edged(1,21,*G)); k.p('M5 1V20H4.500Q2 20 2 17.500V3.500Q2 1 4.500 1Z','#176048')
        k.r(7,3,11,16,'#d5c8a6',1.5); k.r(7,3,11,15,'#fffaf0',1.5)
        k.px(8,5,['.#.#.','#####','.#.#.','#####','.#.#.'],'#ea6a20')
        k.r(8,12,9,1,'#8fa396'); k.r(8,14,7,1,'#8fa396'); k.r(8,16,3,1,'#8fa396'); k.r(12,15,2,2,'#ffa726')
        k.p('M14 1H17V7L15.500 5.500L14 7Z','#f4553a')
    if s==32:
        k.p(rr(4,2,24,28,4.5),k.edged(2,30,*G)); k.p('M8 2V29Q4 29 4 24.500V6.500Q4 2 8 2Z','#176048'); k.r(8,2,1,27,'#0f5743',0,.35)
        k.r(10,5,15,21,'#cdbf9c',2); k.r(10,5,15,20,'#fffaf0',2)
        k.px(12,7,['.#..#.','######','.#..#.','.#..#.','######','.#..#.'],'#ea6a20')
        k.r(12,15,11,1,'#8fa396'); k.r(12,17,9,1,'#8fa396'); k.r(12,19,10,1,'#8fa396'); k.r(12,22,4,1,'#8fa396'); k.r(17,21,2,3,'#ffa726')
        k.p('M20 2H24V10L22 8L20 10Z','#f4553a')
    return k
# ---------------------------------------------------------------- Tally
T=('#cbfff3','#7eeede','#41cfc7','#1ba3b0','#086579')
FOUR3,TWO3=['#.#','#.#','###','..#','..#'],['###','..#','###','#..','###']
def key(k,x,y,w,h,r,orange=False):
    k.p(rr(x,y,w,h,r),k.g(y,y+h,(y,'#ff9a55' if orange else '#fffef6'),(y+h-1,'#ff6a3e' if orange else '#e2f4f1'),(y+h-1,'#bd4431' if orange else '#93c3c8'),(y+h,'#bd4431' if orange else '#93c3c8')))
def tally(s):
    k=K(s,'Calculator')
    if s==16:
        k.p(rr(2,1,12,14,2.5),k.edged(1,15,*T)); k.r(3,2,10,4,'#10293b',1); k.r(8,3,4,2,'#a6ffdf')
        for x in(3,7):
            for y in(7,11): k.r(x,y,3,3,'#fffdf2',.6)
        k.r(11,7,2,7,'#ff7a45',.6)
    if s==22:
        k.p(rr(2,1,18,20,3.5),k.edged(1,21,*T)); k.r(4,3,14,7,'#10293b',1.5)
        k.px(9,4,FOUR3,'#a6ffdf'); k.px(13,4,TWO3,'#a6ffdf')
        for x in(4,9):
            for y in(11,15): key(k,x,y,4,4,1)
        key(k,14,11,4,8,1,True); k.r(15,13,2,1,'#fffdf2'); k.r(15,15,2,1,'#fffdf2')
    if s==32:
        k.p(rr(4,2,24,28,5.5),k.edged(2,30,*T)); k.r(6,4,20,9,'#0b2433',2); k.r(6,5,20,8,'#16344a',2)
        k.px(13,6,['#...#','#...#','#...#','#####','....#','....#'],'#a6ffdf'); k.px(19,6,['#####','....#','#####','#....','#....','#####'],'#a6ffdf')
        for x in(6,13):
            for y in(15,22): key(k,x,y,6,6,1.5)
        key(k,20,15,6,13,1.5,True); k.r(21,20,4,1,'#fffdf2'); k.r(21,22,4,1,'#fffdf2')
    return k
# ---------------------------------------------------------------- Glance
def glance(s):
    k=K(s,'Pictures')
    sky=lambda a,b:k.g(a,b,(a,'#a84dce'),(a+(b-a)*.38,'#fb628a'),(b,'#ffbf70'))
    if s==16:
        k.r(3,1,12,12,k.g(1,13,(1,'#a497fb'),(13,'#5a52c4')),2)
        k.r(1,3,12,12,k.g(3,15,(3,'#fffdf8'),(14,'#f6eff4'),(14,'#a899c0'),(15,'#a899c0')),2)
        frame(k,1,3,12,12,2); k.r(2,4,10,9,sky(4,13),1); k.r(7,5,3,3,'#fff3b0',1.4)
        k.p('M2 10L5 7L8 10L10 9L12 10V12Q12 13 11 13H3Q2 13 2 12Z','#4a37ab')
    if s==22:
        k.r(5,1,16,17,k.g(1,18,(1,'#c3b9ff'),(2,'#c3b9ff'),(2,'#9c8ff3'),(18,'#514abb')),3)
        k.r(1,3,18,18,k.g(3,21,(3,'#fffefa'),(20,'#f6eff4'),(20,'#a291bb'),(21,'#a291bb')),3)
        frame(k,1,3,18,18,3); k.r(3,5,14,13,sky(5,18),1.2); k.c(12.5,9,2.5,'#fff3b0')
        k.p('M3 14L7 9.500L12 14.500L13.500 13.500L17 15.500V17Q17 18 16 18H4Q3 18 3 17Z','#8d55c9'); k.p('M7 9.500L8.900 11.400L7.600 11L6.500 12L5.400 11.300Z','#fff1e6')
        k.p('M3 16L7.500 14.500L12 16L17 13.500V17Q17 18 16 18H4Q3 18 3 17Z','#35267e')
    if s==32:
        k.r(7,2,23,24,k.g(2,26,(2,'#cbc2ff'),(3,'#cbc2ff'),(3,'#a296f7'),(26,'#4f48b8')),4)
        k.r(2,5,25,25,k.g(5,30,(5,'#fffefa'),(29,'#f5edf3'),(29,'#9a88b4'),(30,'#9a88b4')),4)
        frame(k,2,5,25,25,4); k.r(4,7,21,20,sky(7,27),2); k.c(18,13,3.5,'#fff3b0')
        k.p('M4 21L10 13.500L17.500 21L19.500 19.500L25 23V25Q25 27 23 27H6Q4 27 4 25Z','#8a53c8'); k.p('M10 13.500L13.200 16.700L11 16L9.500 17.500L7.700 16.300Z','#fff1e6')
        k.p('M4 23L10 21L16 23L25 19V25Q25 27 23 27H6Q4 27 4 25Z','#35267e')
    return k
# ---------------------------------------------------------------- the three on a tile
def tile(k,x,w,r,top,a,m,b): r=w/4; k.p(rr(x,x,w,w,r),k.g(x,x+w,(x,a),(x+w/2,m),(x+w,b))); k.after=lambda:rim(k,x,w,r,1,.18 if k.z>=32 else .12)
SUN=lambda k,a,b:k.g(a,b,(a,'#ffe88f'),(a+(b-a)*.4,'#ffad47'),(b,'#f9552c'))
def watchtower(s):
    k=K(s,'Watchtower'); N='#101333'; W='#ffe9a8'; Lc='#dcefff'
    if s==16:
        tile(k,1,14,3,'#4a4a94','#1d1d55','#444ada','#7a5cf0'); k.c(8,8,5.5,SUN(k,2.5,13.5))
        k.p('M1 11H3V13H6V14H10V13H13V11H15V12Q15 15 12 15H4Q1 15 1 12Z',N)
        k.px(4,2,['...##...','.######.','########','.#....#.','.######.','########','.##..##.','.#....#.','.#....#.','##....##','#......#'],N); k.r(6,5,4,1,W)
        k.p('M1 10H3V12H6V13H10V12H13V10H15V11H14V13H11V14H5V13H2V11H1Z',Lc)
    if s==22:
        tile(k,1,20,5,'#4a4a94','#1d1d55','#444ada','#8a64f6'); k.c(11,11,8,SUN(k,3,19))
        k.p('M1 15H4V17H8V19H14V17H17V14H21V16Q21 21 16 21H6Q1 21 1 16Z',N)
        k.px(5,3,['.....##.....','.....##.....','...######...','.##########.','############','..#......#..','..#......#..','############','.##########.','..##....##..','..##....##..','..##....##..','..########..','..##....##..','.##......##.','.##......##.'],N)
        k.r(8,8,6,2,W)
        k.p('M1 14H5V16H9V18H13V16H16V13H21V14H17V17H14V19H8V17H4V15H1Z',Lc)
    if s==32:
        tile(k,2,28,7,'#4a4a94','#1a1a4c','#444ada','#8a64f6'); k.c(16,15,11,SUN(k,4,26))
        k.p('M2 21H6V24H11V27H19V24H24V21H30V23Q30 30 23 30H9Q2 30 2 23Z',N)
        k.px(8,4,['.......##.......','.......##.......','.....######.....','...##########...','.##############.','################','..##........##..','..##........##..','..##........##..','..############..','################','.##############.'],N)
        k.r(12,10,8,3,W); k.r(14,10,1,3,N); k.r(17,10,1,3,N)
        k.p('M11 16H13L12 27H9ZM19 16H21L23 27H20Z',N); k.l('M12 17L20 24M20 17L12 24',N,1.4)
        k.p('M2 20H7V23H12V26H18V23H23V20H30V21H24V24H19V27H11V24H6V21H2Z',Lc)
        k.r(5,7,1,3,'#c2d7ff'); k.r(4,8,3,1,'#c2d7ff'); k.r(26,6,1,1,'#fff')
    return k
def noon(s):
    k=K(s,'Clock'); I='#1a1236'
    if s==16: tile(k,1,14,3,'#4a4a94','#1c1c56','#363db8','#5a55e6'); k.c(8,8,5,SUN(k,3,13)); k.p('M7 4H9V7H11V9H7Z',I)
    if s==22: tile(k,1,20,5,'#4a4a94','#1a1a52','#363db8','#6a5af0'); k.c(11,11,8,SUN(k,3,19)); k.p('M10 6Q10 5 11 5Q12 5 12 6V10H15Q16 10 16 11Q16 12 15 12H11Q10 12 10 11Z',I)
    if s==32:
        tile(k,2,28,7,'#4a4a94','#17174a','#363db8','#7a62f6'); k.c(16,15,11,SUN(k,4,26)); k.p('M15 8Q15 7 16 7Q17 7 17 8V14H21Q22 14 22 15Q22 16 21 16H16Q15 16 15 15Z',I)
        k.p('M2 26H8V24H24V26H30Q29 30 23 30H9Q3 30 2 26Z','#2a41e6'); k.p('M2 25H7V23H25V25H30V26H24V24H8V26H2Z','#dfeaff')
    return k
def scout(s):
    k=K(s,'Search'); L='#f4f6ff'
    if s==16: tile(k,1,14,3,'#4a4a94','#1c1c56','#363db8','#5a55e6'); k.c(7,7,3,SUN(k,4,10)); k.raw(f'<circle cx="7" cy="7" r="3.25" fill="none" stroke="{L}" stroke-width="1.5"/>'); k.l('M10 10L12.200 12.200',L,2)
    if s==22: tile(k,1,20,5,'#4a4a94','#1a1a52','#363db8','#6a5af0'); k.c(10,10,5,SUN(k,5,15)); k.raw(f'<circle cx="10" cy="10" r="5" fill="none" stroke="{L}" stroke-width="2"/>'); k.l('M14.200 14.200L17 17',L,2.6)
    if s==32:
        tile(k,2,28,7,'#4a4a94','#17174a','#363db8','#7a62f6'); k.p('M2 25Q9 20 17 23T30 22V23Q30 30 23 30H9Q2 30 2 23Z',k.g(20,30,(20,'#4a68f8'),(30,'#1b2390')))
        k.l('M19.600 19.600L24 24','#141036',5,.45) ; k.c(14,14,7,SUN(k,7,21)); k.raw(f'<circle cx="14" cy="14" r="7" fill="none" stroke="{L}" stroke-width="2"/>'); k.l('M19.600 19.600L24 24',L,3.4); k.l('M10.500 13Q11 10.800 13 10.400','#fff',1.2,.85)
    return k
# ---------------------------------------------------------------- Lull
def lull(s):
    k=K(s,'Lull')
    m,r={16:(8,7),22:(11,10),32:(16,14)}[s]; sky=k.g(m-r,m+r,(m-r,'#1a1c50'),(m,'#474ba6'),(m+r,'#8f80ea'))
    k.c(m,m,r,sky)
    def wave(y0,y1,ctl,fill):
        a=m-sqrt(r*r-(y0-m)**2); b=m+sqrt(r*r-(y1-m)**2)
        k.p(f'M{n(a)} {n(y0)}C{ctl} {n(b)} {n(y1)}A{r} {r} 0 0 1 {n(a)} {n(y0)}Z',fill)
    if s==16:
        k.c(6,5.5,2.5,'#fff6d2'); wave(8.5,7,'5 7 9 11','#9b8cfb'); wave(10,8,'6 13 9 6.500','#7fe6ee'); wave(11.5,11,'6 14 9 10','#3f9fdf')
    if s==22:
        k.c(8,7,3,'#fff6d2'); k.r(15,5,1,1,'#fff'); wave(11.5,9,'6 8.500 12 14','#a79aff'); wave(13.5,11,'8 17 12 8','#6fe3ea'); wave(16,15.5,'9 19 12 13','#3a72e2')
    if s==32:
        k.c(12,11,4.5,'#fff6d2'); k.p('M22 6Q22 9 25 9Q22 9 22 12Q22 9 19 9Q22 9 22 6','#f2ffff'); k.r(17,5,1,1,'#b2cafe')
        wave(16.5,13,'10 12 18 20','#a79aff'); wave(19.5,15.5,'12 25 18 10','#6fe3ea'); wave(23,22,'13 27 18 18','#3a72e2')
    return k
# ---------------------------------------------------------------- Tape
P=('#e6f9b8','#c2e78c','#a8d571','#86b661','#527643')
def reel(k,x,y,d,h):
    k.r(x,y,d,d,'#fdf7dc',d/2.0 if d>3 else 1); k.r(x+(d-h)/2,y+(d-h)/2,h,h,'#1b2326',h/2 if h>2 else 0)
def tape(s):
    k=K(s,'Recorder'); D='#1b2326'
    if s==16:
        k.p(rr(1,3,14,11,2.5),k.edged(3,14,*P)); k.r(2,5,12,5,D,1.5)
        reel(k,3,6,3,1); reel(k,10,6,3,1); k.p('M7 6L9.500 7.500L7 9Z','#daf797'); k.p('M4 13L5 11.500H11L12 13Z','#3b4a3b')
    if s==22:
        k.p(rr(1,3,20,16,3.5),k.edged(3,19,*P)); k.r(3,5,16,9,'#f6f3dc',1.5)
        k.p('M3 6H19V7H3Z','#f0683f'); k.r(4,8,14,5,D,2.5)
        reel(k,5,9,3,1); reel(k,14,9,3,1); k.p('M10 9L12.500 10.500L10 12Z','#daf797'); k.p('M5 18L6.500 16H15.500L17 18Z','#3b4a3b')
    if s==32:
        k.p(rr(2,5,28,22,5),k.edged(5,27,*P)); k.r(4,8,24,13,D,3); k.r(5,9,22,11,'#f6f3dc',2); k.r(5,10,22,1,'#f0683f'); k.r(5,11,22,1,'#f6bf4b')
        k.r(5,12,22,8,D,4); reel(k,6,13,6,2); reel(k,20,13,6,2); k.p('M14.500 13.500L18.500 16L14.500 18.500Z','#daf797')
        k.p('M7 26L9 23H23L25 26Z','#3b4a3b')
    return k
APP=dict(buzz=buzz,folio=folio,tally=tally,glance=glance,watchtower=watchtower,noon=noon,scout=scout,lull=lull,tape=tape)
def done(k):
    if hasattr(k,'after'): k.after()
    return k
def fit(s):
    k=K(s,'Lull'); _lull(k,s,s/128,lambda v:round(v*s/128),None,True); return k
APP={a:(lambda f,a:lambda s:(fit(s) if a=='lull' and s in(22,32) else done(f(s))) if s<36 else big(a,s))(f,a) for a,f in APP.items()}; APP['ryo-settings']=settings
SIZES=(16,22,24,32,36,48,64)
def main(out=None):
    for a,f in APP.items():
        home=f'{out}/{a}' if out else f'{BESIDE}/{a}/packaging/icons' if a in('lull','tape') else f'{ROOT}/apps/{a}/packaging/icons'
        if not out and not os.path.isdir(os.path.dirname(home)) or a=='lull' and not os.path.exists(LULL): continue
        os.makedirs(home,exist_ok=True)
        for s in SIZES: open(f'{home}/{s}.svg','w').write(f(22).svg(1) if s==24 else f(s).svg())
        open(f'{home}/scalable.svg','w').write(f(40).svg())
        if a=='ryo-settings': open(f'{home}/128.svg','w').write(f(128).svg())
if __name__=='__main__': main(*sys.argv[1:2])
