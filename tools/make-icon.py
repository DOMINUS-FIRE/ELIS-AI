#!/usr/bin/env python3
"""Original ELIS orb icon, no microphone or stop glyph."""
import math, struct, zlib
from pathlib import Path
N=1024
def clamp(v): return max(0,min(255,round(v)))
def exp(v): return math.exp(-v)
rows=[]
for iy in range(N):
    y=(iy+0.5-N/2)/(N/2)
    row=bytearray([0])
    for ix in range(N):
        x=(ix+0.5-N/2)/(N/2)
        r=math.hypot(x,y); a=math.atan2(y,x)
        ambient=exp(r*r*3)
        R,G,B=6+10*ambient,10+19*ambient,23+36*ambient
        # Faint external oscillating rings and glow, carefully within the icon boundaries.
        for j in range(3):
            radius=.64+.085*j+.014*math.sin(5*a+j*.9)+.009*math.sin(9*a-j)
            k=exp(((r-radius)/.006)**2)*(.62-j*.13)
            glow=exp(((r-radius)/.028)**2)*.07
            R+=k*30+glow*30;G+=k*128+glow*110;B+=k*190+glow*180
        if r<.60:
            nx=x/.60;ny=y/.60
            rim=exp(((r-.585)/.013)**2)
            light=exp(((nx+.40)**2+(ny+.37)**2)*2.8)
            purple=exp(((nx-.49)**2+(ny-.48)**2)*3.2)
            shine=exp(((nx+.30)**2+(ny+.56)**2)*24)
            core=max(0,1-(r/.60)**2)
            R=10+24*core+28*light+92*purple+160*shine+rim*68
            G=22+25*core+139*light+28*purple+150*shine+rim*115
            B=50+38*core+152*light+134*purple+132*shine+rim*130
            for j in range(4):
                t=-.50+.32*j;c=math.cos(t);s=math.sin(t)
                u=(nx*c-ny*s);v=(nx*s+ny*c)
                ell=math.sqrt((u/(.98-j*.07))**2+(v/(.29+j*.075))**2)
                k=exp(((ell-1)/.011)**2)*.23
                R+=k*80;G+=k*160;B+=k*185
        row.extend((clamp(R),clamp(G),clamp(B)))
    rows.append(bytes(row))
def chunk(name,data): return struct.pack('>I',len(data))+name+data+struct.pack('>I',zlib.crc32(name+data)&0xffffffff)
out=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>2I5B',N,N,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(b''.join(rows),9))+chunk(b'IEND',b'')
path=Path(__file__).resolve().parents[1]/'ELIS/Assets.xcassets/AppIcon.appiconset/ELIS.png'
path.write_bytes(out)
