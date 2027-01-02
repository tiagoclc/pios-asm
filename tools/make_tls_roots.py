#!/usr/bin/env python3
"""Gera tls_roots.inc a partir da selecao Mozilla local do ca-certificates.

As raizes sao as do Mozilla Root Store, distribuidas pelo pacote
ca-certificates da distribuicao. A origem por omissao e SO a pasta
/usr/share/ca-certificates/mozilla/ (*.crt do pacote), nunca o bundle
do sistema /etc/ssl/certs/ca-certificates.crt: esse bundle mistura a
selecao Mozilla com CAs adicionadas localmente (ex. as de
/usr/local/share/ca-certificates/), que nao sao raizes Mozilla, podem
rodar sem aviso e tornariam a geracao nao reproduzivel -- e o PiOS
passaria a confiar numa CA local da maquina que gerou o ficheiro.
Com --bundle pode indicar-se outra pasta ou um ficheiro bundle, mas
tem de conter apenas a selecao Mozilla.
Os certificados raiz em si sao dados publicos da Mozilla; a lista e a
selecao sao licenciadas sob a Mozilla Public License 2.0 (MPL-2.0):
https://www.mozilla.org/en-US/MPL/2.0/  -- nota tambem no cabecalho do
ficheiro gerado. Nao ha download: so se le o que ja esta instalado,
para a geracao ser reproduzivel e auditavel offline. Atualizar as
raizes = atualizar o pacote ca-certificates e voltar a correr isto.

Formato emitido (o mesmo que x509_verify_chain_roots aceita para raizes
personalizadas): registos [u32 LE comprimento][DER do certificado],
concatenados, ordenados deterministicamente pelo SPKI e depois pelo
DER completo. Simbolos:
  tls_roots_data      inicio dos registos
  tls_roots_data_end  fim (comprimento = end - data)
  tls_roots_count     .word com o numero de raizes

Uso: python3 tools/make_tls_roots.py [--bundle CAMINHO] [--out CAMINHO]
Desenvolvido por tiagoclc
"""
import argparse
import base64
import hashlib
import os
import re
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def der_read(buf, pos, end):
    """Le um TLV DER estrito; devolve (tag, ini_conteudo, fim, proximo)."""
    if pos >= end:
        raise ValueError("TLV fora dos limites")
    tag = buf[pos]
    if tag & 0x1F == 0x1F:
        raise ValueError("tag multi-byte nao suportada")
    pos += 1
    if pos >= end:
        raise ValueError("sem byte de comprimento")
    first = buf[pos]
    pos += 1
    if first < 0x80:
        length = first
    else:
        n = first & 0x7F
        if n == 0 or n > 4:
            raise ValueError("comprimento indefinido ou grande demais")
        if pos + n > end:
            raise ValueError("comprimento truncado")
        if buf[pos] == 0:
            raise ValueError("comprimento nao minimo")
        length = int.from_bytes(buf[pos:pos + n], "big")
        if length < 0x80:
            raise ValueError("forma longa para comprimento curto")
        pos += n
    if pos + length > end:
        raise ValueError("conteudo alem do fim")
    return tag, pos, pos + length, pos + length


def spki_der(cert):
    """DER completo (TLV) do subjectPublicKeyInfo, chave de ordenacao.

    (Chamava-se subject_der, mas apos serial/assinatura/issuer/
    validade/subject o campo seguinte e o SPKI; a ordem emitida
    sempre foi esta, por isso so o nome/comentario foram corrigidos.)
    """
    tag, ini, fim, _ = der_read(cert, 0, len(cert))
    if tag != 0x30:
        raise ValueError("certificado nao e SEQUENCE")
    tag, tbs_ini, tbs_fim, _ = der_read(cert, ini, fim)
    if tag != 0x30:
        raise ValueError("tbsCertificate nao e SEQUENCE")
    pos = tbs_ini
    tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    if tag == 0xA0:  # [0] version explicita
        tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    # ja consumido o serial; saltar signature, issuer, validity, subject
    for _ in range(4):
        tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    ini_spki = pos
    tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    if tag != 0x30:
        raise ValueError("SPKI nao e SEQUENCE")
    return cert[ini_spki:pos]


def read_origem(path):
    """Le a origem (pasta *.crt ou ficheiro PEM); devolve (pem, sha256).

    Numa pasta, o sha cobre nome+conteudo de cada *.crt por ordem
    alfabetica; num ficheiro, cobre os bytes do ficheiro.
    """
    if os.path.isdir(path):
        names = sorted(n for n in os.listdir(path)
                       if n.endswith(".crt"))
        if not names:
            raise ValueError("nenhum .crt em " + path)
        h = hashlib.sha256()
        parts = []
        for name in names:
            with open(os.path.join(path, name), "rb") as f:
                data = f.read()
            h.update(name.encode("utf-8") + b"\0" + data + b"\0")
            parts.append(data.decode("ascii", errors="strict"))
        return "".join(parts), h.hexdigest()
    with open(path, "rb") as f:
        data = f.read()
    return (data.decode("ascii", errors="strict"),
            hashlib.sha256(data).hexdigest())


def parse_pem(pem, path):
    blocks = re.findall(
        r"-----BEGIN CERTIFICATE-----(.+?)-----END CERTIFICATE-----",
        pem, re.S)
    if not blocks:
        raise ValueError("nenhum certificado PEM em " + path)
    certs = []
    seen = set()
    for block in blocks:
        der = base64.b64decode(re.sub(r"\s+", "", block), validate=True)
        # DER estrito: um unico SEQUENCE a ocupar tudo.
        tag, ini, fim, nxt = der_read(der, 0, len(der))
        if tag != 0x30 or nxt != len(der):
            raise ValueError("certificado DER malformado no bundle")
        digest = hashlib.sha256(der).digest()
        if digest in seen:
            continue
        seen.add(digest)
        certs.append(der)
    certs.sort(key=lambda d: (spki_der(d), d))
    return certs


def load_bundle(path):
    pem, _sha = read_origem(path)
    return parse_pem(pem, path)


def emit(certs, bundle_path, bundle_sha):
    total = sum(4 + len(c) for c in certs)
    lines = []
    lines.append("// tls_roots.inc - GERADO por tools/make_tls_roots.py; "
                 "nao editar a mao.")
    lines.append("// Raizes de confianca: Mozilla Root Store, tal como "
                 "distribuidas")
    lines.append("// pelo pacote ca-certificates local (origem: "
                 + os.path.basename(os.path.normpath(bundle_path))
                 + "; so a selecao Mozilla,")
    lines.append("// CAs adicionadas localmente ao sistema ficam de fora).")
    lines.append("// A lista/selecao de raizes da Mozilla e licenciada sob "
                 "a")
    lines.append("// Mozilla Public License 2.0 (MPL-2.0): "
                 "https://www.mozilla.org/en-US/MPL/2.0/")
    lines.append("// Os certificados em si sao dados publicos das "
                 "autoridades emissoras.")
    lines.append("// sha256 da origem: " + bundle_sha)
    lines.append("// %d raizes, %d bytes de registos "
                 "[u32 LE comprimento][DER]." % (len(certs), total))
    lines.append("// Atualizar: atualizar ca-certificates e correr "
                 "tools/make_tls_roots.py.")
    lines.append("// Desenvolvido por tiagoclc")
    lines.append('.section .rodata,"a",@progbits')
    lines.append(".balign 8")
    lines.append("tls_roots_data:")
    for cert in certs:
        record = struct.pack("<I", len(cert)) + cert
        for i in range(0, len(record), 16):
            chunk = record[i:i + 16]
            lines.append("    .byte " +
                         ",".join(str(b) for b in chunk))
    lines.append("tls_roots_data_end:")
    lines.append(".balign 4")
    lines.append("tls_roots_count:")
    lines.append("    .word %d" % len(certs))
    lines.append('.section .text,"ax",@progbits')
    return "\n".join(lines) + "\n", total


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--bundle",
                    default="/usr/share/ca-certificates/mozilla",
                    help="pasta *.crt ou ficheiro PEM so com a selecao "
                         "Mozilla (nunca o bundle do sistema, que "
                         "inclui CAs locais)")
    ap.add_argument("--out", default=os.path.join(ROOT, "tls_roots.inc"))
    args = ap.parse_args()
    if not os.path.exists(args.bundle):
        print("origem nao encontrada: %s\nInstalar o pacote "
              "ca-certificates ou indicar --bundle com uma pasta/"
              "ficheiro so-Mozilla." % args.bundle, file=sys.stderr)
        return 2
    pem, bundle_sha = read_origem(args.bundle)
    certs = parse_pem(pem, args.bundle)
    text, total = emit(certs, args.bundle, bundle_sha)
    with open(args.out, "w", encoding="ascii") as f:
        f.write(text)
    print("%s: %d raizes, %d bytes de registos, sha256(origem)=%s"
          % (args.out, len(certs), total, bundle_sha))
    return 0


if __name__ == "__main__":
    sys.exit(main())
