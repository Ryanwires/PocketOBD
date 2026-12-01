"""Generate the KiCad schematic, project symbol library and lib tables from design.py.

Run with any Python 3:  python3 scripts/make_schematic.py
Every pin gets a short wire stub and a net label, so the netlist is exactly design.PARTS.
"""
import copy
import json
import os
import uuid

import design
from sexpr import dumps, find, find_all, parse, q, s

KICAD_SYM = "/Applications/KiCad/KiCad.app/Contents/SharedSupport/symbols/"
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.dirname(HERE)  # hardware/
NS = uuid.UUID("6f1c2b1e-0b7d-4c3e-9a51-4f42d0010000")
ROOT_UUID = str(uuid.uuid5(NS, "root"))


def uid(*parts):
    return str(uuid.uuid5(NS, "/".join(str(p) for p in parts)))


def font(size=1.27):
    return ["effects", ["font", ["size", size, size]]]


def prop(name, value, x=0.0, y=0.0, angle=0, hide=False):
    eff = font()
    if hide:
        eff.append(["hide", s("yes")])
    return ["property", q(name), q(value), ["at", x, y, angle], eff]


# ---------------------------------------------------------------------------
# Custom symbols
# ---------------------------------------------------------------------------
def pin(ptype, x, y, angle, name, number, length=5.08):
    return ["pin", s(ptype), s("line"), ["at", x, y, angle], ["length", length],
            ["name", q(name), font()], ["number", q(str(number)), font()]]


def custom_symbol(name, ref, value, fp, desc, rect, pins, ds="~"):
    return ["symbol", q(name),
            ["pin_names", ["offset", 1.016]],
            ["exclude_from_sim", s("no")], ["in_bom", s("yes")], ["on_board", s("yes")],
            prop("Reference", ref, rect[0], rect[1] + 1.27),
            prop("Value", value, rect[0], rect[3] - 1.27),
            prop("Footprint", fp, 0, 0, hide=True),
            prop("Datasheet", ds, 0, 0, hide=True),
            prop("Description", desc, 0, 0, hide=True),
            ["symbol", q(name + "_0_1"),
             ["rectangle", ["start", rect[0], rect[1]], ["end", rect[2], rect[3]],
              ["stroke", ["width", 0.254], ["type", s("default")]],
              ["fill", ["type", s("background")]]]],
            ["symbol", q(name + "_1_1")] + pins,
            ["embedded_fonts", s("no")]]


XIAO_LEFT = ["D0/A0/GPIO1", "D1/GPIO0", "D2/GPIO25", "D3/GPIO7", "D4/GPIO23", "D5/GPIO24", "D6/TX/GPIO11"]
XIAO_RIGHT = [("5V", 14, "power_in"), ("GND", 13, "power_in"), ("3V3", 12, "power_out"),
              ("D10/GPIO10", 11, "bidirectional"), ("D9/GPIO9", 10, "bidirectional"),
              ("D8/GPIO8", 9, "bidirectional"), ("D7/RX/GPIO12", 8, "bidirectional")]


def xiao_symbol():
    pins = []
    for i, name in enumerate(XIAO_LEFT):
        pins.append(pin("bidirectional", -20.32, 7.62 - 2.54 * i, 0, name, i + 1))
    for i, (name, num, t) in enumerate(XIAO_RIGHT):
        pins.append(pin(t, 20.32, 7.62 - 2.54 * i, 180, name, num))
    return custom_symbol("XIAO_ESP32C5", "U", "XIAO_ESP32C5", "PocketOBD:XIAO_ESP32C5_THT",
                         "Seeed Studio XIAO ESP32-C5 (dual-band Wi-Fi 6, BLE 5)",
                         (-15.24, 10.16, 15.24, -10.16), pins,
                         "https://wiki.seeedstudio.com/xiao_esp32c5_getting_started/")


def sip3_buck_symbol():
    """5 V SIP-3 switching regulator with the LM78xx pin-out (1 VIN, 2 GND, 3 VOUT).
    Fits RECOM R-78K5.0-0.5, Mornsun K7805-500R3, Murata OKI-78SR-5/1.5-W36-C."""
    pins = [pin("power_in", -10.16, 0, 0, "VIN", 1), pin("power_in", 0, -7.62, 90, "GND", 2),
            pin("power_out", 10.16, 0, 180, "VOUT", 3)]
    return custom_symbol("SIP3_Buck_5V", "U", "R-78K5.0-0.5",
                         "Converter_DCDC:Converter_DCDC_Murata_OKI-78SR_Vertical",
                         "5 V SIP-3 switching regulator, LM7805 pin-out, 6.5-36 V in (RECOM R-78K5.0-0.5 / Mornsun K7805-500R3 / Murata OKI-78SR)",
                         (-5.08, 2.54, 5.08, -2.54), pins,
                         "https://recom-power.com/pdf/Innoline/R-78K-0.5.pdf")


def custom_symbols():
    return {"XIAO_ESP32C5": xiao_symbol(), "OBD2_Pigtail": obd_symbol(), "SIP3_Buck_5V": sip3_buck_symbol()}


OBD_PINS = ["CANL (OBD 14)", "CANH (OBD 6)", "SGND (OBD 5)", "CGND (OBD 4)", "+12V (OBD 16)"]


def obd_symbol():
    pins = [pin("passive", 7.62, 5.08 - 2.54 * i, 180, n, i + 1) for i, n in enumerate(OBD_PINS)]
    return custom_symbol("OBD2_Pigtail", "J", "OBD2_Pigtail",
                         "Connector_Wire:SolderWire-0.5sqmm_1x05_P4.6mm_D0.9mm_OD2.1mm",
                         "Wire pads for an OBD-II (SAE J1962) male pigtail cable",
                         (-12.7, 7.62, 2.54, -7.62), pins,
                         "https://en.wikipedia.org/wiki/On-board_diagnostics#OBD-II_diagnostic_connector")


# ---------------------------------------------------------------------------
# Library symbol loading (with `extends` flattening)
# ---------------------------------------------------------------------------
_lib_cache = {}


def load_lib(lib):
    if lib not in _lib_cache:
        tree = parse(open(KICAD_SYM + lib + ".kicad_sym").read())
        _lib_cache[lib] = {x[1]: x for x in find_all(tree, "symbol")}
    return _lib_cache[lib]


def flatten(lib, name):
    syms = load_lib(lib)
    sym = copy.deepcopy(syms[name])
    ext = find(sym, "extends")
    if not ext:
        return sym
    parent = flatten(lib, ext[1])
    out = copy.deepcopy(parent)
    out[1] = q(name)
    child_props = {p[1]: p for p in find_all(sym, "property")}
    for i, x in enumerate(out):
        if isinstance(x, list) and x and x[0] == "property" and x[1] in child_props:
            out[i] = child_props.pop(x[1])
        elif isinstance(x, list) and x and x[0] == "symbol":
            x[1] = q(x[1].replace(ext[1], name, 1))
    # any child-only properties go after the existing ones
    insert_at = max(i for i, x in enumerate(out) if isinstance(x, list) and x and x[0] == "property") + 1
    for p in child_props.values():
        out.insert(insert_at, p)
        insert_at += 1
    return out


def lib_symbol(lib_id, custom):
    lib, name = lib_id.split(":")
    sym = copy.deepcopy(custom[name]) if lib == design.PROJECT else flatten(lib, name)
    sym[1] = q(lib_id)
    return sym


def symbol_pins(sym):
    """{number: (x, y, angle, type)} in symbol coordinates (y up)."""
    pins = {}

    def walk(node):
        for x in node:
            if isinstance(x, list) and x and x[0] == "pin":
                at = find(x, "at")
                num = find(x, "number")[1]
                pins[str(num)] = (float(at[1]), float(at[2]), float(at[3]), str(x[1]))
            elif isinstance(x, list):
                walk(x)
    walk(sym)
    return pins


# ---------------------------------------------------------------------------
# Schematic writer
# ---------------------------------------------------------------------------
STUB = 2.54


def snap(v):
    return round(v / 1.27) * 1.27


def wire(x1, y1, x2, y2, key):
    return ["wire", ["pts", ["xy", x1, y1], ["xy", x2, y2]],
            ["stroke", ["width", 0], ["type", s("default")]], ["uuid", q(uid("w", key))]]


def label(name, x, y, outward, key):
    # Global labels so the net is called e.g. "CANL" (local labels would be "/CANL").
    # outward: direction the stub points away from the symbol body
    angle, just = {"left": (180, "right"), "right": (0, "left"),
                   "up": (90, "left"), "down": (270, "right")}[outward]
    return ["global_label", q(name), ["shape", s("passive")], ["at", x, y, angle],
            ["fields_autoplaced", s("yes")],
            ["effects", ["font", ["size", 1.27, 1.27]], ["justify", s(just)]],
            ["uuid", q(uid("l", key))],
            ["property", q("Intersheetrefs"), q("${INTERSHEET_REFS}"), ["at", x, y, 0],
             ["effects", ["font", ["size", 1.27, 1.27]], ["justify", s(just)], ["hide", s("yes")]]]]


def place_symbol(lib_sym, lib_id, ref, value, fp, x, y, extra_props, in_bom=True, val_at=None):
    inst = ["symbol", ["lib_id", q(lib_id)], ["at", x, y, 0], ["unit", 1],
            ["exclude_from_sim", s("no")], ["in_bom", s("yes" if in_bom else "no")],
            ["on_board", s("yes")], ["dnp", s("no")], ["uuid", q(uid("sym", ref))]]
    for p in find_all(lib_sym, "property"):
        name = str(p[1])
        at = find(p, "at")
        px, py, pa = float(at[1]), float(at[2]), float(at[3]) if len(at) > 3 else 0
        val = {"Reference": ref, "Value": value, "Footprint": fp}.get(name, str(p[2]))
        if name.startswith("ki_"):
            continue
        # KiCad 10 libraries put (hide yes) on the property itself; older ones inside (effects)
        hide = find(p, "hide") is not None or find(find(p, "effects") or [], "hide") is not None
        if name in ("Footprint", "Datasheet", "Description"):
            hide = True
        if name == "Value" and val_at:
            px, py, pa = val_at[0], -val_at[1], 0
        inst.append(prop(name, val, x + px, y - py, pa, hide=hide))
    for k, v in extra_props.items():
        inst.append(prop(k, v, x, y, hide=True))
    for num in symbol_pins(lib_sym):
        inst.append(["pin", q(num), ["uuid", q(uid("pin", ref, num))]])
    inst.append(["instances", ["project", q(design.PROJECT),
                               ["path", q("/" + ROOT_UUID), ["reference", q(ref)], ["unit", 1]]]])
    return inst


def outward_dir(angle):
    # pin angle = direction from the pin's connection point toward the body (symbol coords, y up)
    return {0: "left", 90: "down", 180: "right", 270: "up"}[int(angle) % 360]


def connect_pin(items, ref, num, net, sx, sy, pin_xyz):
    px, py, pa, _ = pin_xyz
    wx, wy = sx + px, sy - py
    d = outward_dir(pa)
    dx, dy = {"left": (-STUB, 0), "right": (STUB, 0), "up": (0, -STUB), "down": (0, STUB)}[d]
    ex, ey = wx + dx, wy + dy
    if net is None:
        items.append(["no_connect", ["at", wx, wy], ["uuid", q(uid("nc", ref, num))]])
        return
    items.append(wire(wx, wy, ex, ey, f"{ref}.{num}"))
    items.append(label(net, ex, ey, d, f"{ref}.{num}"))


def text(t, x, y, size=1.27, key=None, bold=False):
    f = ["font", ["size", size, size]]
    if bold:
        f.append(["bold", s("yes")])
    return ["text", q(t), ["exclude_from_sim", s("no")], ["at", x, y, 0],
            ["effects", f, ["justify", s("left"), s("bottom")]], ["uuid", q(uid("t", key or t))]]


NOTES = """Design notes
- OBD pin 16 is always-on battery power. Firmware deep-sleeps when the engine is off.
- Do NOT add a 120 ohm CAN terminator: the car's bus is already terminated.
- D2 clamps load-dump transients; U1 (R-78K5.0-0.5) accepts 6.5-36 V.
- D3 lets you plug USB into the XIAO while it is in the car.
- Mount the XIAO on 2.54 mm headers, USB-C toward the board edge.
- R1/R2: 16 V battery reads as 2.89 V at XIAO D0."""


def pin_names(lib_id):
    """{pin number: pin name} for a symbol, used by the PCB script for unconnected-pin nets."""
    custom = custom_symbols()
    sym = lib_symbol(lib_id, custom)
    names = {}

    def walk(node):
        for x in node:
            if isinstance(x, list) and x and x[0] == "pin":
                names[str(find(x, "number")[1])] = str(find(x, "name")[1])
            elif isinstance(x, list):
                walk(x)
    walk(sym)
    return names


def symbol_field(lib_id, field):
    custom = custom_symbols()
    for p in find_all(lib_symbol(lib_id, custom), "property"):
        if p[1] == field:
            return str(p[2])
    return ""


def main():
    custom = custom_symbols()

    # Project symbol library
    lib = ["kicad_symbol_lib", ["version", 20251024], ["generator", q("pocketobd")],
           ["generator_version", q("10.0")]] + [copy.deepcopy(v) for v in custom.values()]
    open(os.path.join(OUT, design.PROJECT + ".kicad_sym"), "w").write(dumps(lib) + "\n")

    open(os.path.join(OUT, "sym-lib-table"), "w").write(
        '(sym_lib_table\n\t(version 7)\n\t(lib (name "PocketOBD")(type "KiCad")'
        '(uri "${KIPRJMOD}/PocketOBD.kicad_sym")(options "")(descr "PocketOBD project symbols"))\n)\n')
    open(os.path.join(OUT, "fp-lib-table"), "w").write(
        '(fp_lib_table\n\t(version 7)\n\t(lib (name "PocketOBD")(type "KiCad")'
        '(uri "${KIPRJMOD}/PocketOBD.pretty")(options "")(descr "PocketOBD project footprints"))\n)\n')

    lib_ids = sorted({p["lib"] for p in design.PARTS} | {"power:PWR_FLAG"})
    lib_syms = {lid: lib_symbol(lid, custom) for lid in lib_ids}

    items = []
    for p in design.PARTS:
        sym = lib_syms[p["lib"]]
        sx, sy = p["sch"]
        items.append(place_symbol(sym, p["lib"], p["ref"], p["value"], p["fp"], sx, sy,
                                  {"Manufacturer": p.get("mfr", ""), "MPN": p.get("mpn", ""), "Notes": p.get("desc", "")},
                                  val_at=p.get("sch_val")))
        pins = symbol_pins(sym)
        for num, xyz in pins.items():
            net = p["pins"].get(int(num))
            if net is None and int(num) not in p.get("nc", []):
                raise SystemExit(f"{p['ref']} pin {num} has no net and isn't marked NC")
            connect_pin(items, p["ref"], num, net, sx, sy, xyz)

    # PWR_FLAGs, lined up along the bottom
    flag = lib_syms["power:PWR_FLAG"]
    for i, net in enumerate(design.PWR_FLAG_NETS):
        ref = f"#FLG0{i + 1}"
        x, y = 50.8 + 25.4 * i, 254.0
        items.append(place_symbol(flag, "power:PWR_FLAG", ref, "PWR_FLAG", "", x, y, {}, in_bom=False))
        connect_pin(items, ref, "1", net, x, y, symbol_pins(flag)["1"])

    # Section titles and notes
    items.append(text("Power input: OBD pin 16 -> fuse -> reverse protection -> TVS -> 5 V buck", 30.48, 38.1, 2.0, bold=True))
    items.append(text("CAN interface: OBD pins 6 / 14 -> ESD -> MCP2562 transceiver", 30.48, 116.84, 2.0, bold=True))
    items.append(text("MCU: XIAO ESP32-C5 + car battery sense", 243.84, 116.84, 2.0, bold=True))
    items.append(text("ERC power flags", 45.72, 238.76, 1.5, bold=True))
    items.append(text(NOTES, 243.84, 215.9, 1.5, key="notes"))

    sch = ["kicad_sch", ["version", 20250114], ["generator", q("eeschema")],
           ["generator_version", q("9.0")], ["uuid", q(ROOT_UUID)], ["paper", q("A3")],
           ["title_block", ["title", q("PocketOBD - XIAO ESP32-C5 OBD-II BLE dongle")],
            ["date", q("2026-11-30")], ["rev", q("1.0")],
            ["comment", 1, q("CAN-only (ISO 15765-4). 2-layer, 58 x 32 mm.")]],
           ["lib_symbols"] + [lib_syms[k] for k in lib_ids]]
    sch += items
    sch += [["sheet_instances", ["path", q("/"), ["page", q("1")]]], ["embedded_fonts", s("no")]]
    open(os.path.join(OUT, design.PROJECT + ".kicad_sch"), "w").write(dumps(sch) + "\n")

    pro_path = os.path.join(OUT, design.PROJECT + ".kicad_pro")
    if not os.path.exists(pro_path):
        json.dump({"meta": {"filename": design.PROJECT + ".kicad_pro", "version": 1},
                   "board": {"design_settings": {"defaults": {}, "rules": {}}},
                   "net_settings": {"classes": [], "meta": {"version": 0}},
                   "sheets": [[ROOT_UUID, "Root"]]},
                  open(pro_path, "w"), indent=2)
    print("schematic written:", len(design.PARTS), "parts,", len(design.nets()), "nets")


if __name__ == "__main__":
    main()
