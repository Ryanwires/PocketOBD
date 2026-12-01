"""Write the project footprint library (PocketOBD.pretty).

XIAO_ESP32C5_THT: the XIAO's 14 castellated pins on a 2.54 mm grid, rows 15.24 mm apart,
drilled for pin headers. Oriented with the USB-C connector toward +X.
Top row (y = -7.62), from the USB end: D0..D6  (pins 1..7)
Bottom row (y = +7.62), from the USB end: 5V, GND, 3V3, D10, D9, D8, D7 (pins 14..8)
"""
import os
import uuid

from sexpr import dumps, q, s

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "PocketOBD.pretty")
NS = uuid.UUID("6f1c2b1e-0b7d-4c3e-9a51-4f42d0020000")


def uid(k):
    return q(str(uuid.uuid5(NS, k)))


def line(x1, y1, x2, y2, layer, w, k):
    return ["fp_line", ["start", x1, y1], ["end", x2, y2],
            ["stroke", ["width", w], ["type", s("solid")]], ["layer", q(layer)], ["uuid", uid(k)]]


def rect(x1, y1, x2, y2, layer, w, k):
    return ["fp_rect", ["start", x1, y1], ["end", x2, y2],
            ["stroke", ["width", w], ["type", s("solid")]], ["fill", s("no")],
            ["layer", q(layer)], ["uuid", uid(k)]]


def fptext(t, x, y, layer, k, size=1.0, angle=0):
    return ["fp_text", s("user"), q(t), ["at", x, y, angle], ["layer", q(layer)], ["uuid", uid(k)],
            ["effects", ["font", ["size", size, size], ["thickness", 0.15]]]]


def prop(name, value, x, y, layer, k, hide=False, angle=0):
    eff = ["effects", ["font", ["size", 1, 1], ["thickness", 0.15]]]
    p = ["property", q(name), q(value), ["at", x, y, angle], ["layer", q(layer)]]
    if hide:
        p.append(["hide", s("yes")])
    p += [["uuid", uid(k)], eff]
    return p


def xiao():
    L, R, T, B = -10.5, 10.5, -8.9, 8.9
    fp = ["footprint", q("XIAO_ESP32C5_THT"), ["version", 20241229], ["generator", q("pocketobd")],
          ["generator_version", q("10.0")], ["layer", q("F.Cu")],
          ["descr", q("Seeed Studio XIAO ESP32-C5 on 2.54 mm headers (21 x 17.8 mm), USB-C toward +X")],
          ["tags", q("XIAO ESP32-C5 Seeed")],
          prop("Reference", "REF**", L - 1.3, 0, "F.SilkS", "ref", angle=90),
          prop("Value", "XIAO_ESP32C5", 0, 0, "F.Fab", "val"),
          prop("Datasheet", "https://wiki.seeedstudio.com/xiao_esp32c5_getting_started/", 0, 0, "F.Fab", "ds", hide=True),
          prop("Description", "Seeed Studio XIAO ESP32-C5", 0, 0, "F.Fab", "desc", hide=True),
          ["attr", s("through_hole")]]
    # Silkscreen: three sides (the USB end sits on the board edge)
    fp += [line(R - 0.2, T, L, T, "F.SilkS", 0.12, "s1"), line(L, T, L, B, "F.SilkS", 0.12, "s2"),
           line(L, B, R - 0.2, B, "F.SilkS", 0.12, "s3")]
    # Pin-1 marker
    fp += [line(8.9, -9.4, 6.4, -9.4, "F.SilkS", 0.12, "p1")]
    fp += [fptext("USB-C", 7.4, 0, "F.SilkS", "usb", 0.8, 90)]
    # Fab / courtyard
    fp += [rect(L, T, R, B, "F.Fab", 0.1, "fab"), rect(R - 3.3, -4.5, R + 1.4, 4.5, "F.Fab", 0.1, "usbfab"),
           rect(L - 0.25, T - 0.25, R, B + 0.25, "F.CrtYd", 0.05, "crt")]
    fp += [fptext("${REFERENCE}", 0, 0, "F.Fab", "fabref", 1.0)]

    pads = []
    for i in range(7):  # D0..D6 along the top row, starting at the USB end
        pads.append((str(i + 1), 7.62 - 2.54 * i, -7.62))
    for i, num in enumerate([14, 13, 12, 11, 10, 9, 8]):  # 5V, GND, 3V3, D10, D9, D8, D7
        pads.append((str(num), 7.62 - 2.54 * i, 7.62))
    for num, x, y in sorted(pads, key=lambda p: int(p[0])):
        shape = "rect" if num == "1" else "circle"
        fp.append(["pad", q(num), s("thru_hole"), s(shape), ["at", x, y], ["size", 1.7, 1.7],
                   ["drill", 1.0], ["layers", q("*.Cu"), q("*.Mask")],
                   ["remove_unused_layers", s("no")], ["uuid", uid("pad" + num)]])
    fp.append(["embedded_fonts", s("no")])
    return fp


def main():
    os.makedirs(OUT, exist_ok=True)
    open(os.path.join(OUT, "XIAO_ESP32C5_THT.kicad_mod"), "w").write(dumps(xiao()) + "\n")
    print("footprint written")


if __name__ == "__main__":
    main()
