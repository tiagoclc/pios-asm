#!/usr/bin/env python3
"""Gera font_prop.inc: DejaVu Sans proporcional com anti-aliasing.
Tamanhos: 12 e 15 (Regular), 21 (Bold, titulos). Carateres
32..126 + 160..255 (Latin-1). Alfa quantizado a 4 bits,
2 pixels por byte. Fonte livre: ver licences/DejaVu-LICENSE.txt.
Uso: python3 tools/make_font.py [caminho DejaVuSans.ttf] [Bold]"""
import sys, math
from PIL import Image, ImageDraw, ImageFont
reg = sys.argv[1] if len(sys.argv)>1 else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
bold = sys.argv[2] if len(sys.argv)>2 else "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
chars = list(range(32,127)) + list(range(160,256))
out = ["// font_prop.inc - GERADO por tools/make_font.py a partir de",
       "// DejaVu Sans (licenca livre, licences/DejaVu-LICENSE.txt).",
       "// Proporcional com AA, alfa 4 bits (2 px/byte). Indices:",
       "// 0..94 = ASCII 32..126, 95..190 = Latin-1 160..255.",
       ".section .rodata,\"a\",@progbits"]
for idx,(path,size) in enumerate([(reg,12),(reg,15),(bold,21)]):
    font = ImageFont.truetype(path,size)
    asc,desc = font.getmetrics(); h = asc+desc
    adv=[]; offs=[]; bmp=bytearray()
    for c in chars:
        ch = chr(c)
        w = max(1, math.ceil(font.getlength(ch)))
        img = Image.new("L",(w,h),0)
        ImageDraw.Draw(img).text((0,0),ch,font=font,fill=255)
        px = img.load(); offs.append(len(bmp)//1)
        nib=[]
        for y in range(h):
            for x in range(w):
                nib.append(px[x,y]>>4)
        if len(nib)%2: nib.append(0)
        for i in range(0,len(nib),2):
            bmp.append((nib[i]<<4)|nib[i+1])
        adv.append(w)
    out.append(f".align 2\nfont_p{idx}_h: .word {h}")
    out.append(f"font_p{idx}_adv: .byte " + ",".join(map(str,adv)))
    out.append(".align 2\nfont_p%d_off: .word "%idx + ",".join(map(str,offs)))
    out.append(f"font_p{idx}_bmp:")
    for i in range(0,len(bmp),24):
        out.append("    .byte " + ",".join(str(b) for b in bmp[i:i+24]))
    print(f"tamanho {idx}: {size}px altura {h} bitmap {len(bmp)} bytes")
open("font_prop.inc","w").write("\n".join(out)+"\n")
print("font_prop.inc escrito")
