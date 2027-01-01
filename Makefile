# Compilar com clang/lld ou com aarch64-linux-gnu-gcc
#   make            -> kernel8.img
#   make clean

CLANG ?= clang
LLD   ?= ld.lld

kernel8.img: boot.S gui.S apps.S files.S sd.S fs.S usb.S net.S mail.S sound.S media.S mp3.S mp3_tables.inc settings.S pia.S font.inc font_prop.inc $(wildcard tools/examples/embed/*) linker.ld
	$(CLANG) --target=aarch64-none-elf -c boot.S -o boot.o
	$(LLD) --oformat=binary -T linker.ld boot.o -o kernel8.img

clean:
	rm -f boot.o kernel8.img
