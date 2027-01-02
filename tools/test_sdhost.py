#!/usr/bin/env python3
"""Modelo de registos SDHOST/EMMC2 no Unicorn (frente E, v0.12).

Compila sd.S isolado p/ Pi3/Pi4/Pi5 e corre sd_init/read/write/
flush contra um modelo Python dos registos (sem QEMU/hardware):
- Pi3: SDHOST 0x3F202000, GPIO48-53 ALT0, SDCDIV 623->8,
  Arasan 0x3F300000 e GPIO34-39 intocados, CSD v2 convertido,
  leitura/escrita multi-bloco (CMD17/24 bloco a bloco).
- Pi4: EMMC2 0xFE340000 (corpo de sempre), Arasan do Wi-Fi
  0xFE300000 intocado.
- Pi5: erro honesto sem tocar em MMIO.
Nao prova tempos eletricos/FIFO real: isso e QEMU + hardware.
Requer clang, ld.lld, unicorn.
Desenvolvido por tiagoclc.
"""
import os, struct, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAILS=[]
def check(cond,msg):
    print(("OK  " if cond else "FALHA ")+msg)
    if not cond: FAILS.append(msg)

BOARDS={3:(0x3F300000,0x3F200000,0x3F000000),
        4:(0xFE340000,0xFE200000,0xFE000000),
        5:(0x107C0FF000,0x1F000D0000,0x107C000000)}
CSD_SECTORS=131072  # 64 MiB
# CSD v2: estrutura 01 em [127:126], C_SIZE=[69:48]
CSD=(1<<126)|(((CSD_SECTORS//1024)-1)<<48)|(0x0E<<112)
RCA=0x1234
OCR=0xC0FF8000  # ready + CCS (SDHC)

def build(board,tmp):
    emmc,gpio,peri=BOARDS[board]
    wrap=os.path.join(tmp,f"wrap{board}.S")
    with open(wrap,"w") as f:
        f.write(f"""
.equ PIOS_BOARD_ASM, {board}
.equ EMMC_BASE, {emmc:#x}
.equ GPIO_BASE, {gpio:#x}
.equ PERIPHERAL_BASE, {peri:#x}
.include "sd.S"
.section .text,"ax",@progbits
.globl _start
_start: ret
print_string: ret
print_dec: ret
print_hex: ret
putc: ret
.section .bss,"aw",@nobits
.align 3
sd_card_sectors: .quad 0
sd_csd: .space 16
test_buf: .space 8192
""")
    obj=os.path.join(tmp,f"sd{board}.o"); elf=os.path.join(tmp,f"sd{board}.elf")
    subprocess.run(["clang","--target=aarch64-none-elf","-I",ROOT,"-c",wrap,"-o",obj],check=True)
    ld=os.path.join(tmp,"link.ld")
    with open(ld,"w") as f:
        f.write("SECTIONS { . = 0x80000; .text : { *(.text) } .rodata : { *(.rodata) } .data : { *(.data) } .bss : { __bss_start = .; *(.bss) __bss_end = .; } }\n")
    subprocess.run(["ld.lld","-T",ld,obj,"-o",elf],check=True)
    out=subprocess.run(["nm",elf],check=True,capture_output=True,text=True).stdout
    syms={}
    for line in out.splitlines():
        p=line.split()
        if len(p)==3:
            try: syms[p[2]]=int(p[0],16)
            except ValueError: pass
    # imagem binaria p/ mapear em RAM
    binp=os.path.join(tmp,f"sd{board}.bin")
    subprocess.run(["ld.lld","--oformat=binary","-T",ld,obj,"-o",binp],check=True)
    return open(binp,"rb").read(),syms

class Machine:
    def __init__(self,board,code,syms):
        from unicorn import Uc,UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN,UC_HOOK_MEM_WRITE,UC_HOOK_MEM_READ,UC_HOOK_MEM_INVALID,UC_HOOK_CODE
        from unicorn.arm64_const import UC_ARM64_REG_SP,UC_ARM64_REG_X30,UC_ARM64_REG_PC,UC_ARM64_REG_X0
        self.board=board; self.syms=syms
        self.uc=Uc(UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(0x80000,0x100000)
        self.uc.mem_write(0x80000,code)
        self.uc.reg_write(UC_ARM64_REG_SP,0x80000+0xF0000)
        self.writes=[]; self.invalid=[]; self.guard=False
        self.disk=bytearray(1024*512)
        for i in range(1024):
            self.disk[i*512:(i+1)*512]=bytes([(i*7+j)&0xFF for j in range(512)])
        self.fifo=[]; self.fifo_idx=0; self.fifo_lba=None; self.data_reads=0; self.write_words=[]
        self.pending={}; self.edm_keep=0; self.intr=0
        self.last_cmd=None; self.app_cmd=False
        # MMIO pages
        if board==3:
            for a in (0x3F200000,0x3F202000,0x3F300000): self.uc.mem_map(a,0x1000)
        elif board==4:
            for a in (0xFE200000,0xFE300000,0xFE340000): self.uc.mem_map(a,0x1000)
        self.uc.hook_add(UC_HOOK_MEM_WRITE,self.on_write)
        self.uc.hook_add(UC_HOOK_MEM_READ,self.on_read)
        self.uc.hook_add(UC_HOOK_MEM_INVALID,self.on_invalid)
        if "delay_ms" in syms:
            self.uc.hook_add(UC_HOOK_CODE,self.on_delay,begin=syms["delay_ms"],end=syms["delay_ms"])
    def on_delay(self,uc,addr,size,_):
        from unicorn.arm64_const import UC_ARM64_REG_PC,UC_ARM64_REG_X30
        uc.reg_write(UC_ARM64_REG_PC,uc.reg_read(UC_ARM64_REG_X30))
    def on_invalid(self,uc,access,addr,size,value,_):
        self.invalid.append((access,addr)); return False
    def poke(self,addr,val):
        # Hooks do Unicorn disparam ANTES do acesso: um poke no
        # endereco escrito e sobrescrito pela escrita original.
        # Guardar pendente e aplicar na leitura seguinte.
        self.pending[addr]=val&0xFFFFFFFF
        self.guard=True
        try: self.uc.mem_write(addr,struct.pack("<I",val&0xFFFFFFFF))
        finally: self.guard=False
    def peek(self,addr):
        return struct.unpack("<I",self.uc.mem_read(addr,4))[0]
    def call(self,name,x0=0,x1=0,x2=0):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,UC_ARM64_REG_X1,UC_ARM64_REG_X2,UC_ARM64_REG_X30)
        for r,v in ((UC_ARM64_REG_X0,x0),(UC_ARM64_REG_X1,x1),(UC_ARM64_REG_X2,x2)):
            self.uc.reg_write(r,v&0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30,0x8F0000)
        self.uc.emu_start(self.syms[name],0x8F0000,count=50000000)
        return self.uc.reg_read(UC_ARM64_REG_X0)&0xFFFFFFFF
    def word(self,name):
        return struct.unpack("<I",self.uc.mem_read(self.syms[name],4))[0]
    def qword(self,name):
        return struct.unpack("<Q",self.uc.mem_read(self.syms[name],8))[0]
    # ---- modelo Pi3 SDHOST ----
    def sdhost_edm(self):
        base=0x3F202000
        level=min(16,max(0,len(self.fifo)-self.fifo_idx))
        edm=self.edm_keep | (level<<4) | 1  # FSM DATA
        self.poke(base+0x34,edm)
    def sdhost_cmd(self,val):
        base=0x3F202000; cmd=val&0x3F; arg=self.peek(base+4)
        self.last_cmd=cmd
        resp=[0,0,0,0]
        if cmd==8: resp[0]=0x1AA
        elif cmd==55: resp[0]=0x120; self.app_cmd=True
        elif cmd==41 and self.app_cmd: resp[0]=OCR; self.app_cmd=False
        elif cmd in (2,9):
            resp=[(CSD>>(32*i))&0xFFFFFFFF for i in range(4)]
        elif cmd==3: resp[0]=RCA<<16
        elif cmd==13: resp[0]=(1<<8)|(4<<9)
        elif cmd==17:
            self.fifo=[struct.unpack_from("<I",self.disk,arg*512+4*i)[0] for i in range(128)]
            self.fifo_idx=0
        elif cmd==24:
            self.fifo=[]; self.fifo_idx=0
            self.fifo_lba=arg; self.write_words=[]
        for i,r in enumerate(resp): self.poke(base+0x10+4*i,r)
        self.poke(base,val & ~0x8000)  # NEW limpa, sem FAIL
        self.sdhost_edm()
    # ---- modelo Pi4 EMMC2 ----
    def emmc_cmd(self,val):
        base=0xFE340000; cmd=(val>>24)&0x3F; arg=self.peek(base+8)
        self.last_cmd=cmd; resp=[0,0,0,0]
        if cmd==8: resp[0]=0x1AA
        elif cmd==55: resp[0]=0x120; self.app_cmd=True
        elif cmd==41 and self.app_cmd: resp[0]=OCR; self.app_cmd=False
        elif cmd in (2,9):
            # formato Arasan: resp0=CSD[39:8] etc.
            resp=[(CSD>>8)&0xFFFFFFFF,(CSD>>40)&0xFFFFFFFF,(CSD>>72)&0xFFFFFFFF,(CSD>>104)&0xFFFFFF]
        elif cmd==3: resp[0]=RCA<<16
        elif cmd==13: resp[0]=(1<<8)|(4<<9)
        elif cmd==17:
            self.fifo=[struct.unpack_from("<I",self.disk,arg*512+4*i)[0] for i in range(128)]
            self.fifo_idx=0; self.data_reads=0
        elif cmd==24:
            self.fifo_lba=arg; self.write_words=[]; self.data_reads=0
        for i,r in enumerate(resp): self.poke(base+0x10+4*i,r)
        self.intr=1  # CMD_DONE
        if cmd==17: self.intr|=0x20  # READ_RDY
        if cmd==24: self.intr|=0x10  # WRITE_RDY
        self.poke(base+0x30,self.intr)
    def on_write(self,uc,access,addr,size,value,_):
        if self.guard: return
        self.writes.append((addr,value&0xFFFFFFFF))
        if self.board==3:
            base=0x3F202000
            if addr==base+0x20: self.poke(addr,0)  # SDHSTS: escrever limpa
            elif addr==base and (value&0x8000): self.sdhost_cmd(value)
            elif addr==base+0x40:  # SDDATA escrita
                self.write_words.append(value&0xFFFFFFFF)
                if len(self.write_words)==128 and self.fifo_lba is not None:
                    for i,w in enumerate(self.write_words):
                        struct.pack_into("<I",self.disk,self.fifo_lba*512+4*i,w)
                self.sdhost_edm()
            elif addr==base+0x34:
                self.edm_keep=value & ~0x1FF
                self.sdhost_edm()
        elif self.board==4:
            base=0xFE340000
            if addr==base+0x2C:  # CONTROL1: reset limpa, CLK_STABLE
                self.poke(addr,(value & ~(1<<24)) | 2)
            elif addr==base+0x0C:
                self.emmc_cmd(value)
            elif addr==base+0x30:
                # guest limpa INTERRUPT; repor READ/WRITE_RDY se dados pendentes
                if self.last_cmd==17 and self.fifo_idx<128: self.intr=0x20
                elif self.last_cmd==24 and len(self.write_words)<128: self.intr=0x10
                else: self.intr=0
                self.poke(addr,self.intr)
            elif addr==base+0x20:  # DATA escrita
                self.write_words.append(value&0xFFFFFFFF)
                if len(self.write_words)==128 and self.fifo_lba is not None:
                    for i,w in enumerate(self.write_words):
                        struct.pack_into("<I",self.disk,self.fifo_lba*512+4*i,w)
                    self.intr=2; self.poke(base+0x30,2)  # TRANSFER_DONE
    def on_read(self,uc,access,addr,size,value,_):
        if self.guard: return
        # hook antes da leitura: o poke aqui e o valor lido
        if self.board==3 and addr==0x3F202000+0x40 and self.fifo_idx<len(self.fifo):
            self.poke(addr,self.fifo[self.fifo_idx]); self.fifo_idx+=1; return
        if self.board==3 and addr==0x3F202000+0x34:
            self.sdhost_edm(); return
        if self.board==4 and addr==0xFE340000+0x20 and self.fifo_idx<len(self.fifo):
            self.poke(addr,self.fifo[self.fifo_idx]); self.fifo_idx+=1
            if self.fifo_idx>=128:
                self.intr=2; self.poke(0xFE340000+0x30,2)
            return
        if addr in self.pending:
            self.guard=True
            try: self.uc.mem_write(addr,struct.pack("<I",self.pending[addr]))
            finally: self.guard=False

def main():
    with tempfile.TemporaryDirectory() as tmp:
        # ---------- Pi3 ----------
        code,syms=build(3,tmp); m=Machine(3,code,syms)
        check("sdhost_read_blocks" in syms and "emmc_send_cmd" not in syms,
              "Pi3: backend SDHOST, corpo EMMC nem compila")
        r=m.call("sd_init"); check(r==0,f"Pi3 sd_init=0 ({r})")
        check(m.word("sd_ready")==1,"Pi3 sd_ready=1")
        check(m.qword("sd_card_sectors")==CSD_SECTORS,
              f"Pi3 CSD->setores {m.qword('sd_card_sectors')} (esperado {CSD_SECTORS})")
        buf=syms["test_buf"]
        r=m.call("sd_read_blocks",10,3,buf); check(r==0,f"Pi3 read 3 blocos=0 ({r})")
        got=bytes(m.uc.mem_read(buf,1536))
        check(got==bytes(m.disk[10*512:13*512]),"Pi3 read 3 blocos dados certos")
        pat=bytes([(0xA5^i)&0xFF for i in range(1024)])
        m.uc.mem_write(buf,pat)
        r=m.call("sd_write_blocks",20,2,buf); check(r==0,f"Pi3 write 2 blocos=0 ({r})")
        check(bytes(m.disk[20*512:22*512])==pat,"Pi3 write 2 blocos dados no disco modelo")
        r=m.call("sd_flush"); check(r==0,f"Pi3 sd_flush=0 ({r})")
        check(not any(0x3F300000<=a<0x3F301000 for a,_ in m.writes),
              "Pi3: zero escritas no Arasan 0x3F300000 (Wi-Fi livre)")
        check(not any(a==0x3F200000+0x0C for a,_ in m.writes),
              "Pi3: GPFSEL3 (GPIO30-39, inclui Wi-Fi 34-39) intocado")
        g4=[v for a,v in m.writes if a==0x3F200000+0x10][-1]
        g5=[v for a,v in m.writes if a==0x3F200000+0x14][-1]
        check((g4>>24)&0x3F==0b100100,f"Pi3 GPIO48/49 ALT0 (GPFSEL4={g4:#x})")
        check(g5&0xFFF==0x924,f"Pi3 GPIO50-53 ALT0 (GPFSEL5={g5:#x})")
        cdiv=[v for a,v in m.writes if a==0x3F202000+0x0C]
        check(cdiv==[0,623,8],f"Pi3 SDCDIV {cdiv} (reset,400kHz,25MHz)")
        hcfg=[v for a,v in m.writes if a==0x3F202000+0x38][-1]
        check(hcfg==0xE,f"Pi3 SDHCFG final {hcfg:#x} (SLOW|WIDE_EXT|WIDE_INT, sem IRQ)")
        # relogio do Arasan p/ wifi_probe continua disponivel
        m.writes.clear()
        # CONTROL1 modelo: CLK_STABLE nao modelado no Arasan Pi3;
        # sd_set_clock_div espera CLK_STABLE: por o bit a mao
        m.poke(0x3F300000+0x2C,2)
        r=m.call("sd_set_clock_div",64)
        check(any(a==0x3F300000+0x2C for a,_ in m.writes),
              "Pi3 sd_set_clock_div continua a programar o Arasan (wifi_probe)")
        # ---------- Pi4 ----------
        code,syms=build(4,tmp); m=Machine(4,code,syms)
        check("emmc_send_cmd" in syms and "sdhost_read_blocks" not in syms,
              "Pi4: backend EMMC2, sem SDHOST")
        r=m.call("sd_init"); check(r==0,f"Pi4 sd_init=0 ({r})")
        check(m.qword("sd_card_sectors")==CSD_SECTORS,"Pi4 CSD->setores certo")
        buf=syms["test_buf"]
        r=m.call("sd_read_blocks",5,1,buf); check(r==0,f"Pi4 read 1 bloco=0 ({r})")
        check(bytes(m.uc.mem_read(buf,512))==bytes(m.disk[5*512:6*512]),
              "Pi4 read dados certos")
        check(not any(0xFE300000<=a<0xFE301000 for a,_ in m.writes),
              "Pi4: zero escritas no Arasan do Wi-Fi 0xFE300000")
        check(any(0xFE340000<=a<0xFE341000 for a,_ in m.writes),
              "Pi4: escritas no EMMC2 0xFE340000")
        # ---------- Pi5 ----------
        code,syms=build(5,tmp); m=Machine(5,code,syms)
        check(m.call("sd_init")==2,"Pi5 sd_init=2 (sem driver)")
        check(m.call("sd_read_blocks",0,1,syms["test_buf"])==3,"Pi5 read=3")
        check(m.call("sd_write_blocks",0,1,syms["test_buf"])==4,"Pi5 write=4")
        check(m.call("sd_set_clock_div",1)==1,"Pi5 sd_set_clock_div=1")
        check(m.call("sd_flush")==0,"Pi5 sd_flush=0 (nada inicializado)")
        check(m.word("sd_ready")==0,"Pi5 sd_ready=0")
        mmio=[w for w in m.writes if w[0]>=0x10000000]
        check(not m.invalid and not mmio,
              f"Pi5: zero acessos MMIO (invalid={m.invalid} mmio={mmio})")
    print(f"\n{'TODOS OK' if not FAILS else str(len(FAILS))+' FALHAS'}")
    return 1 if FAILS else 0
if __name__=="__main__":
    sys.exit(main())
