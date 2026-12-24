#!/usr/bin/env python3
"""Every icon of a theme on one picture, to look at. `look.py THEME OUT.png [SIZE] [TIMES] [qt]`

SIZE pixels each (48), enlarged TIMES (1), on dark and on light, drawn by librsvg; with `qt` by Qt, which is what KDE uses."""
import os,sys
import cairo,numpy as np
from kinds import SET
DARK,LIGHT=(.090,.094,.114),(.953,.945,.933); PER=24
def rsvg(files,z):
    import gi; gi.require_version('Rsvg','2.0'); from gi.repository import Rsvg
    for p in files:
        s=cairo.ImageSurface(cairo.FORMAT_ARGB32,z,z); b=Rsvg.Rectangle(); b.x=b.y=0; b.width=b.height=z; Rsvg.Handle.new_from_file(p).render_document(cairo.Context(s),b); yield s
def qt(files,z):
    os.environ.setdefault('QT_QPA_PLATFORM','offscreen')
    from PyQt6.QtWidgets import QApplication; from PyQt6.QtGui import QIcon,QImage; from PyQt6.QtCore import QSize
    app=QApplication(['look'])
    for p in files:
        i=QIcon(p).pixmap(QSize(z,z)).toImage().convertToFormat(QImage.Format.Format_ARGB32_Premultiplied); b=i.constBits(); b.setsize(i.sizeInBytes())
        s=cairo.ImageSurface(cairo.FORMAT_ARGB32,z,z); np.ndarray((z,s.get_stride()),np.uint8,s.get_data())[:]=np.frombuffer(b,np.uint8).reshape(i.height(),-1)[:z,:s.get_stride()]; s.mark_dirty(); yield s
if __name__=='__main__':
    q=[a for a in sys.argv[1:] if a!='qt']; at,out=q[:2]; z=int(q[2]) if len(q)>2 else 48; k=int(q[3]) if len(q)>3 else 1
    files=[f'{at}/{c}/{z}/{n}.svg' for c,p in SET.items() for n,_,_ in p]; c=z+max(4,z//6); H=-(-len(files)//PER)*c
    o=cairo.ImageSurface(cairo.FORMAT_ARGB32,PER*c*k,2*H*k); cr=cairo.Context(o); cr.scale(k,k); drawn=list((qt if 'qt' in sys.argv else rsvg)(files,z))
    for t,bg in enumerate((DARK,LIGHT)):
        cr.set_source_rgb(*bg); cr.rectangle(0,t*H,PER*c,H); cr.fill()
        for i,s in enumerate(drawn): cr.set_source_surface(s,i%PER*c+(c-z)//2,t*H+i//PER*c+(c-z)//2); cr.get_source().set_filter(cairo.FILTER_NEAREST); cr.paint()
    o.write_to_png(out)
