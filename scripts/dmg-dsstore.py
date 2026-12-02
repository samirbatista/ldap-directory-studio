#!/usr/bin/env python3
"""Gera o .DS_Store da janela do DMG sem depender do Finder.

    python3 scripts/dmg-dsstore.py "/Volumes/LDAP Directory Studio"

Grava na raiz do volume (montado para escrita) um .DS_Store com:
  - janela de 660x400 pt sem barra de ferramentas, barra de status nem barra lateral;
  - visualização em ícones de 128 pt, sem organização automática, com o fundo
    .background/background.tiff (referenciado por um alias, como o Finder faz);
  - o app em (170, 190) e o atalho Aplicativos em (490, 190).

O formato (arquivo "Bud1" com alocador buddy e uma árvore B de registros) e o registro de alias
versão 2 seguem a documentação pública usada por ferramentas como ds_store/mac_alias.
"""
import os
import plistlib
import struct
import sys

APP = "LDAP Directory Studio.app"
APPS = "Aplicativos"
BACKGROUND = ".background/background.tiff"
WIDTH, HEIGHT = 660, 400
POSITIONS = {APP: (170, 190), APPS: (490, 190)}
MAC_EPOCH_OFFSET = 2082844800  # segundos entre 1904-01-01 e 1970-01-01


def pascal(s: bytes, size: int) -> bytes:
    s = s[: size - 1]
    return bytes([len(s)]) + s + b"\0" * (size - 1 - len(s))


def tag(t: int, value: bytes) -> bytes:
    out = struct.pack(">hH", t, len(value)) + value
    return out + (b"\0" if len(value) % 2 else b"")


def alias(volume: str, rel_path: str) -> bytes:
    """Registro de alias (versão 2) para um arquivo dentro do volume."""
    vol_name = os.path.basename(volume.rstrip("/"))
    target = os.path.join(volume, rel_path)
    folder = os.path.dirname(target)
    st_vol, st_dir, st_file = os.stat(volume), os.stat(folder), os.stat(target)
    filename = os.path.basename(target)
    carbon = lambda s: s.encode("utf-8").replace(b":", b"/")
    body = struct.pack(
        ">h28sI2shI64sII4s4shhI2s10s",
        0,                                                  # tipo: arquivo
        pascal(carbon(vol_name), 28),
        int(st_vol.st_birthtime) + MAC_EPOCH_OFFSET,        # criação do volume
        b"H+", 0,                                           # HFS+, disco fixo
        st_dir.st_ino,                                      # CNID da pasta
        pascal(carbon(filename), 64),
        st_file.st_ino,                                     # CNID do arquivo
        int(st_file.st_birthtime) + MAC_EPOCH_OFFSET,
        b"\0\0\0\0", b"\0\0\0\0",                           # criador e tipo
        -1, -1,                                             # níveis de/até
        0, b"\0\0", b"\0" * 10,
    )
    utf16 = lambda s: struct.pack(">H", len(s)) + s.encode("utf-16-be")
    tags = b"".join([
        tag(0, carbon(os.path.basename(folder))),                       # nome da pasta
        tag(1, struct.pack(">I", st_dir.st_ino)),                       # CNIDs do caminho
        tag(2, carbon(vol_name) + b":" + b":".join(carbon(p) for p in rel_path.split("/"))),
        tag(14, utf16(filename)),
        tag(15, utf16(vol_name)),
        tag(18, ("/" + rel_path).encode("utf-8")),                     # caminho POSIX no volume
        tag(19, volume.rstrip("/").encode("utf-8")),                    # ponto de montagem
    ]) + struct.pack(">hH", -1, 0)
    record = body + tags
    return struct.pack(">4shh", b"\0\0\0\0", 8 + len(record), 2) + record


def record(name: str, code: bytes, kind: bytes, value) -> bytes:
    out = struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + kind
    if kind == b"blob":
        out += struct.pack(">I", len(value)) + value
    elif kind == b"long":
        out += struct.pack(">I", value)
    else:
        raise ValueError(kind)
    return out


def ds_store(volume: str) -> bytes:
    bwsp = plistlib.dumps({
        "ContainerShowSidebar": False, "ShowSidebar": False, "ShowStatusBar": False,
        "ShowTabView": False, "ShowToolbar": False, "PreviewPaneVisibility": False,
        "WindowBounds": "{{200, 120}, {%d, %d}}" % (WIDTH, HEIGHT + 28),
    }, fmt=plistlib.FMT_BINARY)
    icvp = plistlib.dumps({
        "arrangeBy": "none", "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "backgroundImageAlias": alias(volume, BACKGROUND), "backgroundType": 2,
        "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "iconSize": 128.0,
        "labelOnBottom": True, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        "showIconPreview": True, "showItemInfo": False, "textSize": 13.0, "viewOptionsVersion": 1,
    }, fmt=plistlib.FMT_BINARY)
    iloc = lambda x, y: struct.pack(">IIII", x, y, 0xFFFFFFFF, 0xFFFF0000)

    entries = [(".", b"bwsp", b"blob", bwsp), (".", b"icvp", b"blob", icvp), (".", b"vSrn", b"long", 1)]
    entries += [(n, b"Iloc", b"blob", iloc(*p)) for n, p in POSITIONS.items()]
    # Ordem da árvore: nome (sem diferenciar maiúsculas), depois o código.
    entries.sort(key=lambda e: (e[0].lower(), e[1]))
    leaf = struct.pack(">II", 0, len(entries)) + b"".join(record(*e) for e in entries)
    assert len(leaf) <= 0x1000, "registros não cabem em um nó"

    # Alocador buddy em um espaço de 0x2000 bytes (endereços relativos ao byte 4 do arquivo):
    #   0x0000-0x0020 cabeçalho | 0x0020 DSDB (32) | 0x0800 bloco raiz (2048) | 0x1000 folha (4096)
    def addr(offset: int, log2: int) -> int:
        return offset | log2
    blocks = [addr(0x800, 11), addr(0x20, 5), addr(0x1000, 12)]  # 0 = raiz, 1 = DSDB, 2 = folha
    free = [[] for _ in range(32)]
    for off, lg in [(0x40, 6), (0x80, 7), (0x100, 8), (0x200, 9), (0x400, 10)]:
        free[lg].append(off)

    root = struct.pack(">II", len(blocks), 0) + struct.pack(">%dI" % len(blocks), *blocks)
    root += b"\0" * 4 * (256 - len(blocks) % 256)
    root += struct.pack(">I", 1) + bytes([4]) + b"DSDB" + struct.pack(">I", 1)
    for lst in free:
        root += struct.pack(">I", len(lst)) + b"".join(struct.pack(">I", o) for o in lst)
    assert len(root) <= 0x800

    dsdb = struct.pack(">IIIII", 2, 0, len(entries), 1, 0x1000)

    space = bytearray(0x2000)
    space[0:32] = struct.pack(">4sIII16s", b"Bud1", 0x800, 0x800, 0x800, b"\0" * 16)
    space[0x20:0x20 + len(dsdb)] = dsdb
    space[0x800:0x800 + len(root)] = root
    space[0x1000:0x1000 + len(leaf)] = leaf
    return struct.pack(">I", 1) + bytes(space)


if __name__ == "__main__":
    vol = sys.argv[1]
    with open(os.path.join(vol, ".DS_Store"), "wb") as f:
        f.write(ds_store(vol))
    print("OK: %s/.DS_Store" % vol)
