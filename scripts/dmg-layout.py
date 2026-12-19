"""Write a single-leaf Finder icon layout on an HFS+ staging volume without a GUI."""
import plistlib
import struct
import sys
from pathlib import Path


def words(*values):
    return struct.pack(">" + "I" * len(values), *values)


def background_alias(root, volume):
    """HFS+ Alias v2. Keep the path volume-relative, with no build-host bookmark."""
    background = root / ".background" / "background.tiff"
    filename = background.name
    vol_date, file_date = (int(p.stat().st_birthtime) + 2082844800 for p in (root, background))
    parent_id = background.parent.stat().st_ino
    alias = bytearray(struct.pack(
        ">4sHHH28pI2sHI64pI I 8s hh I H 10x", b"", 0, 2, 0, volume.encode(),
        vol_date, b"H+", 5, parent_id, filename.encode(), background.stat().st_ino,
        file_date, b"", -1, -1, 0x0D02, 0
    ))
    assert len(alias) == 150

    def field(tag, value):
        alias.extend(struct.pack(">hH", tag, len(value)) + value + bytes(len(value) % 2))

    field(0, b".background")
    field(16, struct.pack(">Q", vol_date << 16))
    field(17, struct.pack(">Q", file_date << 16))
    field(1, words(parent_id))
    field(2, volume.encode() + b":.background:\x00" + filename.encode())
    for tag, name in [(14, filename), (15, volume)]:
        field(tag, struct.pack(">H", len(name)) + name.encode("utf-16be"))
    field(18, b"/.background/background.tiff")
    field(19, b"/Volumes/" + volume.encode())
    field(-1, b"")
    struct.pack_into(">H", alias, 4, len(alias))
    return bytes(alias)


def layout(root, volume):
    window = dict(ShowStatusBar=False, ShowToolbar=False, ShowTabView=False,
                  ContainerShowSidebar=False, WindowBounds="{{200, 200}, {660, 448}}", ShowSidebar=False)
    icons = dict(backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0,
                 backgroundType=2, backgroundImageAlias=background_alias(root, volume),
                 iconSize=112.0, textSize=13.0, labelOnBottom=True, showIconPreview=True,
                 gridOffsetX=0.0, gridOffsetY=0.0, gridSpacing=100.0, arrangeBy="none",
                 showItemInfo=False, viewOptionsVersion=1)
    entries = []

    def record(name, key, data):
        entries.append(words(len(name)) + name.encode("utf-16be") + key + data)

    for key, properties in [(b"bwsp", window), (b"icvp", icons)]:
        blob = plistlib.dumps(properties, fmt=plistlib.FMT_BINARY)
        record(".", key, b"blob" + words(len(blob)) + blob)
    record(".", b"vSrn", b"long" + words(1))
    for name, x, y in [(".background", 182, 620), (".DS_Store", 600, 620), (".fseventsd", 330, 620),
                       (".VolumeIcon.icns", 478, 620), ("Applications", 478, 184), ("Saum.app", 182, 184)]:
        record(name, b"Ilocblob", words(16, x, y, 0xffffffff, 0xffff0000))

    # Bud1 block offsets exclude the leading version word. The allocator, tree
    # header and leaf have block indices 0, 1 and 2 respectively.
    leaf = words(0, len(entries)) + b"".join(entries)
    allocator = words(3, 0, 8192 | 11, 64 | 5, 4096 | 12) + bytes(253 * 4)
    allocator += words(1) + b"\x04DSDB" + words(1)
    for power in range(32):
        free = {5: [32, 96], 6: [], 11: [2048, 10240], 12: [12288]}.get(power, [1 << power] if 7 <= power < 31 else [])
        allocator += words(len(free), *free)
    assert len(leaf) <= 4096 and len(allocator) <= 2048
    header = words(1) + b"Bud1" + words(8192, 2048, 8192)
    tree = words(2, 0, len(entries), 1, 4096)
    data = (header.ljust(68, b"\x00") + tree).ljust(4100, b"\x00") + leaf.ljust(4096, b"\x00") + allocator.ljust(2048, b"\x00")
    (root / ".DS_Store").write_bytes(data)


if __name__ == "__main__":
    layout(Path(sys.argv[1]), sys.argv[2])
