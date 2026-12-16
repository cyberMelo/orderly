# Genera App/Resources/Assets.xcassets/AppIcon.appiconset (richiede Pillow).
# Uso: python3 scripts/make-app-icon.py App/Resources/Assets.xcassets/AppIcon.appiconset
import json, os, math
from PIL import Image, ImageDraw, ImageFilter
S=4; W=1024*S
def superellipse_mask(size, box, n=5.0):
    x0,y0,x1,y1=box; cx=(x0+x1)/2; cy=(y0+y1)/2; a=(x1-x0)/2; b=(y1-y0)/2
    pts=[]
    for i in range(2000):
        t=2*math.pi*i/2000; c=math.cos(t); s=math.sin(t)
        pts.append((cx+a*math.copysign(abs(c)**(2/n),c), cy+b*math.copysign(abs(s)**(2/n),s)))
    m=Image.new("L",(size,size),0); ImageDraw.Draw(m).polygon(pts,fill=255); return m
def lerp(a,b,t): return tuple(int(a[i]+(b[i]-a[i])*t) for i in range(len(a)))
box=(100*S,100*S,924*S,924*S)
mask=superellipse_mask(W,box)
# gradient background
grad=Image.new("RGBA",(W,W)); d=ImageDraw.Draw(grad)
top=(64,156,255); bot=(88,70,220)
for y in range(W):
    d.line([(0,y),(W,y)],fill=lerp(top,bot,y/W)+(255,))
icon=Image.new("RGBA",(W,W),(0,0,0,0))
# shadow
sh=Image.new("RGBA",(W,W),(0,0,0,0)); shm=mask.filter(ImageFilter.GaussianBlur(14*S))
sh.putalpha(shm.point(lambda v:int(v*0.35))); icon.alpha_composite(sh,(0,10*S))
body=Image.new("RGBA",(W,W),(0,0,0,0)); body.paste(grad,(0,0),mask); icon.alpha_composite(body)
# subtle top highlight
hl=Image.new("RGBA",(W,W),(255,255,255,0)); hd=ImageDraw.Draw(hl)
hd.ellipse((-W*0.2,-W*0.7,W*1.2,W*0.42),fill=(255,255,255,30)); hl=hl.filter(ImageFilter.GaussianBlur(60*S))
hlm=Image.new("L",(W,W),0); hlm.paste(hl.getchannel("A"),(0,0),mask); hl.putalpha(hlm); icon.alpha_composite(hl)
# stacked layers (isometric diamonds)
def diamond(cx,cy,w,h): return [(cx,cy-h),(cx+w,cy),(cx,cy+h),(cx-w,cy)]
cx=512*S; w=250*S; h=135*S
layers=[(640,(255,255,255,90)),(540,(255,255,255,150)),(440,(255,255,255,255))]
for cy,col in layers:
    cyS=cy*S
    s2=Image.new("RGBA",(W,W),(0,0,0,0)); ImageDraw.Draw(s2).polygon(diamond(cx,cyS+18*S,w,h),fill=(20,20,80,70))
    icon.alpha_composite(s2.filter(ImageFilter.GaussianBlur(12*S)))
    l=Image.new("RGBA",(W,W),(0,0,0,0)); ImageDraw.Draw(l).polygon(diamond(cx,cyS,w,h),fill=col)
    icon.alpha_composite(l)
# check mark on top layer
ck=Image.new("RGBA",(W,W),(0,0,0,0))
ImageDraw.Draw(ck).line([(445*S,440*S),(495*S,478*S),(585*S,398*S)],fill=(70,110,240,255),width=34*S,joint="curve")
icon.alpha_composite(ck)
big=icon.resize((1024,1024),Image.LANCZOS)
out=os.sys.argv[1]; os.makedirs(out,exist_ok=True)
images=[]
for pt in (16,32,128,256,512):
    for sc in (1,2):
        px=pt*sc; fn=f"icon_{pt}x{pt}{'@2x' if sc==2 else ''}.png"
        big.resize((px,px),Image.LANCZOS).save(os.path.join(out,fn))
        images.append({"idiom":"mac","size":f"{pt}x{pt}","scale":f"{sc}x","filename":fn})
json.dump({"images":images,"info":{"author":"xcode","version":1}},open(os.path.join(out,"Contents.json"),"w"),indent=2)

