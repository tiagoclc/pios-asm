# Firmware Pi 3 (BCM2837)

Arquivos oficiais Raspberry Pi/Broadcom desta placa, montados na
particao de arranque por `tools/make_sd_image.py --board pi3`
(ou `--board all`). Desenvolvido por tiagoclc (PiOS-ASM);
firmware e licencas sao dos respetivos donos.

- `bootcode.bin` - segundo estagio (so Pi 3 e anteriores)
- `start.elf` / `fixup.dat` - firmware VideoCore IV
- `bcm2710-rpi-3-b.dtb`, `bcm2710-rpi-3-b-plus.dtb` - device tree
  (deteccao da placa em hal.S)
- `BCM43430A1.hcd` - patchram Bluetooth CYW43438
- `LICENCE.broadcom`, `BCM-LEGAL.txt` - licencas
- Kernel: `kernel8.img` (raiz do projeto, `make`)
- `config.txt` partilhado na raiz (seccao [pi3])

Origem: github.com/raspberrypi/firmware (stable/boot) e
RPi-Distro/bluez-firmware. Por provar em hardware real.
