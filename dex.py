#!/usr/bin/env python3
"""Small DEX reader: finds methods in Android .dex files and lists the steps inside them.

  python3 dex.py l PATTERN FILE...   names of methods that use a matching text string
  python3 dex.py s PATTERN FILE...   the same methods, with their steps
  python3 dex.py m PATTERN FILE...   steps of methods whose own name matches

PATTERN is a regular expression. See "dex.py tutorial.md".
"""
import sys,struct,re
U=struct.unpack_from
# instruction sizes in 16-bit units
SZ=[1]*256
def r(a,b,n):
    for i in range(a,b+1): SZ[i]=n
for a,b,n in [(0x02,0x02,2),(0x03,0x03,3),(0x05,0x05,2),(0x06,0x06,3),(0x08,0x08,2),(0x09,0x09,3),(0x13,0x13,2),(0x14,0x14,3),(0x15,0x16,2),(0x17,0x17,3),(0x18,0x18,5),(0x19,0x1a,2),(0x1b,0x1b,3),(0x1c,0x1c,2),(0x1f,0x20,2),(0x22,0x23,2),(0x24,0x26,3),(0x29,0x29,2),(0x2a,0x2c,3),(0x2d,0x3d,2),(0x44,0x6d,2),(0x6e,0x72,3),(0x74,0x78,3),(0x90,0xaf,2),(0xd0,0xe2,2),(0xfa,0xfb,4),(0xfc,0xfd,3),(0xfe,0xff,2)]: r(a,b,n)
def uleb(d,p):
    v=s=0
    while 1:
        b=d[p]; p+=1; v|=(b&127)<<s; s+=7
        if b<128: return v,p
class Dex:
    def __init__(s,f):
        d=s.d=open(f,'rb').read(); s.f=f
        s.ns,s.so,s.nt,s.to,s.np,s.po,s.nf,s.fo,s.nm,s.mo,s.nc,s.co=U('<12I',d,0x38)
    def st(s,i):
        p=U('<I',s.d,s.so+4*i)[0]; _,p=uleb(s.d,p); return s.d[p:s.d.index(0,p)].decode('utf8','replace')
    def ty(s,i): return s.st(U('<I',s.d,s.to+4*i)[0])
    def me(s,i): c,p,n=U('<HHI',s.d,s.mo+8*i); return s.ty(c)+'->'+s.st(n)
    def fi(s,i): c,t,n=U('<HHI',s.d,s.fo+8*i); return s.ty(c)+'.'+s.st(n)
    def methods(s):
        for c in range(s.nc):
            o=U('<I',s.d,s.co+32*c+24)[0]
            if not o: continue
            p=o; h=[]
            for _ in range(4): v,p=uleb(s.d,p); h.append(v)
            for _ in range(h[0]+h[1]): _,p=uleb(s.d,p); _,p=uleb(s.d,p)
            for n in h[2:]:
                m=0
                for _ in range(n):
                    a,p=uleb(s.d,p); m+=a; _,p=uleb(s.d,p); co,p=uleb(s.d,p)
                    if co: yield m,co
    def ins(s,co):
        n=U('<I',s.d,co+12)[0]; b=co+16; i=0
        while i<n:
            w=U('<H',s.d,b+2*i)[0]; op=w&255
            if op==0 and w>>8:
                k=w>>8; q=U('<H',s.d,b+2*i+2)[0]
                if k==1: i+=q*2+4
                elif k==2: i+=q*4+2
                else: ew=q; cnt=U('<I',s.d,b+2*i+4)[0]; i+=(cnt*ew+1)//2+4
                continue
            yield i,op,w>>8,b+2*i; i+=SZ[op]
    def dump(s,co):
        d=s.d
        for i,op,a,p in s.ins(co):
            if op==0x1a: print(f'  {i:4} v{a} = "{s.st(U("<H",d,p+2)[0])}"')
            elif op==0x1b: print(f'  {i:4} v{a} = "{s.st(U("<I",d,p+2)[0])}"')
            elif 0x6e<=op<=0x78 and op!=0x73:
                x=U('<H',d,p+4)[0]; c=(a>>4); regs=[x&15,x>>4&15,x>>8&15,x>>12,a&15][:c] if op<=0x72 else f'{x}..+{a}'
                print(f'  {i:4} call {s.me(U("<H",d,p+2)[0])} {regs}')
            elif 0x52<=op<=0x5f: print(f'  {i:4} {"iget" if op<0x59 else "iput"} v{a&15} {s.fi(U("<H",d,p+2)[0])}')
            elif 0x60<=op<=0x6d: print(f'  {i:4} {"sget" if op<0x67 else "sput"} v{a} {s.fi(U("<H",d,p+2)[0])}')
            elif op in(0xa,0xb,0xc): print(f'  {i:4} v{a} = result')
            elif op in(0x12,): print(f'  {i:4} v{a&15} = {a>>4}')
            elif op==0x13: print(f'  {i:4} v{a} = {U("<h",d,p+2)[0]}')
            elif 0x32<=op<=0x3d or 0x28<=op<=0x2a: print(f'  {i:4} branch')
if __name__=='__main__':
    if len(sys.argv)<4 or sys.argv[1] not in ('l','s','m'): sys.exit(__doc__)
    pat=re.compile(sys.argv[2]); mode=sys.argv[1]
    for f in sys.argv[3:]:
        x=Dex(f)
        want={i for i in range(x.ns) if pat.search(x.st(i))} if mode!='m' else None
        for m,co in x.methods():
            if mode=='m': hit=pat.search(x.me(m))
            else: hit=any((op==0x1a and U('<H',x.d,p+2)[0] in want) or (op==0x1b and U('<I',x.d,p+2)[0] in want) for _,op,_,p in x.ins(co))
            if hit:
                print('##',f.split('/')[-1],x.me(m))
                if mode!='l': x.dump(co)
