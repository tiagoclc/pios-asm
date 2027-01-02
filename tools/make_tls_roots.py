#!/usr/bin/env python3
"""Gera tls_roots.inc a partir do bundle Mozilla local (/etc/ssl/certs).

As raizes sao as do Mozilla Root Store, distribuidas pelo pacote
ca-certificates da distribuicao (bundle /etc/ssl/certs/ca-certificates.crt,
que em Ubuntu/Debian vem de /usr/share/ca-certificates/mozilla/).
Os certificados raiz em si sao dados publicos da Mozilla; a lista e a
selecao sao licenciadas sob a Mozilla Public License 2.0 (MPL-2.0):
https://www.mozilla.org/en-US/MPL/2.0/  -- nota tambem no cabecalho do
ficheiro gerado. Nao ha download: so se le o bundle ja instalado, para
a geracao ser reproduzivel e auditavel offline. Atualizar as raizes =
atualizar o pacote ca-certificates e voltar a correr este script.

Formato emitido (o mesmo que x509_verify_chain_roots aceita para raizes
personalizadas): registos [u32 LE comprimento][DER do certificado],
concatenados, ordenados pelo DER do subject (deterministico). Simbolos:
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


def subject_der(cert):
    """DER completo (TLV) do subject, para ordenacao deterministica."""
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
    # serial, signature, issuer, validity, subject
    for _ in range(4):
        tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    ini_subj = pos
    tag, ini2, fim2, pos = der_read(cert, pos, tbs_fim)
    if tag != 0x30:
        raise ValueError("subject nao e Name/SEQUENCE")
    return cert[ini_subj:pos]


def load_bundle(path):
    with open(path, "r", encoding="ascii", errors="strict") as f:
        pem = f.read()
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
    certs.sort(key=lambda d: (subject_der(d), d))
    return certs


def emit(certs, bundle_path, bundle_sha):
    total = sum(4 + len(c) for c in certs)
    lines = []
    lines.append("// tls_roots.inc - GERADO por tools/make_tls_roots.py; "
                 "nao editar a mao.")
    lines.append("// Raizes de confianca: Mozilla Root Store, tal como "
                 "distribuidas")
    lines.append("// pelo pacote ca-certificates local (bundle "
                 + os.path.basename(bundle_path) + ").")
    lines.append("// A lista/selecao de raizes da Mozilla e licenciada sob "
                 "a")
    lines.append("// Mozilla Public License 2.0 (MPL-2.0): "
                 "https://www.mozilla.org/en-US/MPL/2.0/")
    lines.append("// Os certificados em si sao dados publicos das "
                 "autoridades emissoras.")
    lines.append("// sha256 do bundle de origem: " + bundle_sha)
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
    ap.add_argument("--bundle", default="/etc/ssl/certs/ca-certificates.crt")
    ap.add_argument("--out", default=os.path.join(ROOT, "tls_roots.inc"))
    args = ap.parse_args()
    with open(args.bundle, "rb") as f:
        bundle_sha = hashlib.sha256(f.read()).hexdigest()
    certs = load_bundle(args.bundle)
    text, total = emit(certs, args.bundle, bundle_sha)
    with open(args.out, "w", encoding="ascii") as f:
        f.write(text)
    print("%s: %d raizes, %d bytes de registos, sha256(bundle)=%s"
          % (args.out, len(certs), total, bundle_sha))
    return 0


if __name__ == "__main__":
    sys.exit(main())
