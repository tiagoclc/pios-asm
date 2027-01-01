# Firmware Pi 5 (BCM2712 + RP1)

Arquivos oficiais desta placa, montados por
`tools/make_sd_image.py --board pi5` (ou `--board all`).
Desenvolvido por tiagoclc (PiOS-ASM); firmware/licencas dos donos.

- Sem `start.elf`/`bootcode.bin`: o bootloader vive na EEPROM
  da placa e le diretamente config.txt + kernel_2712.img.
- `bcm2712-rpi-5-b.dtb` - device tree (deteccao em hal.S)
- `BCM4345C0.hcd` - patchram Bluetooth (sem driver ainda)
- `LICENCE.broadcom`, `BCM-LEGAL.txt` - licencas
- Kernel: `kernel_2712.img` (`make pi5`); config.txt [pi5]
  com pciex4_reset=0 (manter RP1 inicializado)
- Futuro KMS: overlays/vc4-kms-v3d-pi5.dtbo (subpasta ainda
  nao escrita pelo FAT do make_sd_image - ver docs/PLACAS.md)

Origem: github.com/raspberrypi/firmware (stable/boot) e
RPi-Distro/bluez-firmware. Por provar em hardware real;
nao ha maquina QEMU Pi 5 conhecida.
