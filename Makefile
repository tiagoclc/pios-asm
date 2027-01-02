# PiOS-ASM - compilar com clang/lld (100% assembly AArch64)
# Desenvolvido por tiagoclc.
#
#   make          -> kernel8.img       Raspberry Pi 3 (BCM2837)
#   make pi4      -> kernel8-2711.img  Raspberry Pi 4 (BCM2711)
#   make pi5      -> kernel_2712.img   Raspberry Pi 5 (BCM2712)
#   make placas   -> as tres imagens do mesmo codigo-fonte
#   make clean
#
# O firmware escolhe a imagem pelo config.txt (seccoes
# [pi3]/[pi4]/[pi5]); as tres podem coexistir no mesmo cartao.
# So o Pi 3 esta provado (QEMU raspi3b); Pi 4/Pi 5 por provar
# em hardware - ver docs/PLACAS.md.

CLANG ?= clang
LLD   ?= ld.lld

SRC = boot.S hal.S gui.S topbar_draw.S apps.S topbar_state.S topbar_menu.S files.S sd.S fs.S fs4.S users.S \
      fonts.S fonts_data.inc usb.S usbgadget.S net.S web_css.S mail.S html.S js.S sound.S \
      media.S mp3.S mp3_tables.inc aac.S aac_tables.inc \
      settings.S crypto.S tls_crypto.S wifi.S wifi_wpa.S tls_x509.S tls_roots.inc tls.S \
      browser_net.S ssh.S session.S pia.S zip.S zipfile.S pish.S browser.S terminal.S \
      font.inc font_prop.inc \
      $(wildcard h264*.S h264_tables.inc) \
      $(wildcard tools/examples/embed/*) linker.ld

all: kernel8.img

placas: kernel8.img kernel8-2711.img kernel_2712.img

pi4: kernel8-2711.img

pi5: kernel_2712.img

kernel8.img: $(SRC)
	$(CLANG) --target=aarch64-none-elf -DPIOS_BOARD=3 -c boot.S -o boot-pi3.o
	$(LLD) --oformat=binary -T linker.ld boot-pi3.o -o $@

kernel8-2711.img: $(SRC)
	$(CLANG) --target=aarch64-none-elf -DPIOS_BOARD=4 -c boot.S -o boot-pi4.o
	$(LLD) --oformat=binary -T linker.ld boot-pi4.o -o $@

kernel_2712.img: $(SRC)
	$(CLANG) --target=aarch64-none-elf -DPIOS_BOARD=5 -c boot.S -o boot-pi5.o
	$(LLD) --oformat=binary -T linker.ld boot-pi5.o -o $@

clean:
	rm -f boot.o boot-pi3.o boot-pi4.o boot-pi5.o \
	      kernel8.img kernel8-2711.img kernel_2712.img

.PHONY: all placas pi4 pi5 clean
