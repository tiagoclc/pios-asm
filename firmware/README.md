# Firmware oficial Raspberry Pi (por placa)

Desenvolvido por tiagoclc — o PiOS-ASM; os binários desta
pasta **não são código nosso**.

Estes arquivos são o **firmware oficial redistribuível**
da Raspberry Pi/Broadcom, necessário para a placa
arrancar e carregar o kernel do PiOS-ASM. Estão no
repositório para a imagem SD poder ser montada sem
descarregar nada (`tools/make_sd_image.py` usa estas
pastas), separados por placa:

- `pi3/` — Pi 3 (BCM2837): `bootcode.bin`, `start.elf`,
  `fixup.dat`, `bcm2710-rpi-3-b.dtb`, patchram Bluetooth
  `BCM43430A1.hcd`, `config.txt`, licenças.
- `pi4/` — Pi 4 (BCM2711): `start4.elf`, `fixup4.dat`,
  `bcm2711-*.dtb`, patchram `BCM4345C0.hcd`,
  `config.txt`, licenças. (O bootcode do Pi 4 vive na
  EEPROM da placa.)
- `pi5/` — Pi 5 (BCM2712): `bcm2712-rpi-5-b.dtb`,
  patchram `BCM4345C0.hcd`, `config.txt`, licenças. (O
  firmware de arranque do Pi 5 vive na EEPROM; não há
  `start*.elf` para ele.)

O `config.txt` é o mesmo nas três pastas (multi-placa,
seções `[pi3]`/`[pi4]`/`[pi5]`): um único cartão com as
três imagens de kernel arranca em qualquer das placas —
só o Pi 3 está provado, e só em QEMU `raspi3b`; Pi 4/Pi 5
estão por provar em hardware (ver `docs/PLACAS.md`).

Origem: `github.com/raspberrypi/firmware` (branch
`stable`, pasta `boot/`) e, para os patchrams Bluetooth,
`github.com/RPi-Distro/bluez-firmware`. Licenças de
redistribuição incluídas em cada pasta
(`LICENCE.broadcom`, `BCM-LEGAL.txt`): redistribuição em
forma binária permitida para uso com dispositivos
Raspberry Pi, reproduzindo o aviso de copyright e a
isenção de garantia. O código do PiOS-ASM é MIT
(`licences/LICENSE-MIT-PiOS-ASM.txt`); estes binários
não são MIT nem código nosso.
