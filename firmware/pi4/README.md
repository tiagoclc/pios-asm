# Firmware Pi 4 (BCM2711)

Arquivos oficiais Raspberry Pi/Broadcom desta placa, montados por
`tools/make_sd_image.py --board pi4` (ou `--board all`).
Desenvolvido por tiagoclc (PiOS-ASM); firmware/licencas dos donos.

- `start4.elf` / `fixup4.dat` - firmware VideoCore VI
  (sem bootcode.bin: o bootloader vive na EEPROM da placa)
- `bcm2711-rpi-4-b.dtb`, `bcm2711-rpi-400.dtb`,
  `bcm2711-rpi-cm4.dtb` - device tree (deteccao em hal.S)
- `BCM4345C0.hcd` - patchram Bluetooth
- `LICENCE.broadcom`, `BCM-LEGAL.txt` - licencas
- Kernel: `kernel8-2711.img` (`make pi4`); config.txt [pi4]
- Futuro KMS: overlays/vc4-kms-v3d.dtbo (subpasta ainda nao
  escrita pelo FAT do make_sd_image - ver docs/PLACAS.md)

Origem: github.com/raspberrypi/firmware (stable/boot) e
RPi-Distro/bluez-firmware. Por provar em hardware real.
