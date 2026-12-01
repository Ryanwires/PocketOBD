"""Write assembly files for a PCB assembly service (PCBWay, JLCPCB, etc.).

  fab/PocketOBD-BOM.csv  one line per unique part, with manufacturer part numbers
  fab/PocketOBD-CPL.csv  pick-and-place (centroid) for the parts the assembler solders

Parts with fab_assembly=False in design.py (the XIAO module and the OBD pigtail cable) stay in the
BOM as "Do not assemble" so the assembler knows they exist but leaves them off.

Usage: python3 scripts/make_bom.py <kicad pos csv>
"""
import csv
import os
import sys

import design

HERE = os.path.dirname(os.path.abspath(__file__))
FAB = os.path.join(os.path.dirname(HERE), "fab")

PACKAGES = {
    "C_0805_2012Metric": "0805", "R_0805_2012Metric": "0805", "C_1206_3216Metric": "1206",
    "CP_Elec_6.3x7.7": "SMD electrolytic 6.3x7.7 mm", "D_SMA": "SMA (DO-214AC)",
    "D_SMB": "SMB (DO-214AA)", "D_SOD-123": "SOD-123", "SOT-23": "SOT-23",
    "SOIC-8_3.9x4.9mm_P1.27mm": "SOIC-8", "Fuse_1812_4532Metric": "1812",
    "Converter_DCDC_Murata_OKI-78SR_Vertical": "SIP-3 vertical (through-hole)",
    "XIAO_ESP32C5_THT": "XIAO module on 2.54 mm headers",
    "SolderWire-0.5sqmm_1x05_P4.6mm_D0.9mm_OD2.1mm": "Wire pads",
}
THROUGH_HOLE = {"Converter_DCDC", "PocketOBD", "Connector_Wire"}


def natural(ref):
    head = ref.rstrip("0123456789")
    return head, int(ref[len(head):] or 0)


def write_digikey_cart(kits):
    """Parts for `kits` hand-built dongles, in a file Digi-Key's cart / list upload accepts.
    Small resistors and ceramic caps round up to 10s (spares cost cents, Digi-Key prices break at 10)."""
    # The OBD pigtail cable isn't a stock Digi-Key item; buy it separately.
    sourced = {"U3": ("Seeed Technology", "100010048")}  # Digi-Key's listing of the XIAO ESP32-C5
    lines = {}
    for p in design.PARTS:
        if p["ref"] == "J1":
            continue
        mfr, mpn = sourced.get(p["ref"], (p["mfr"], p["mpn"]))
        e = lines.setdefault(mpn, {"mfr": mfr, "refs": [], "fp": p["fp"], "value": p["value"]})
        e["refs"].append(p["ref"])
    extras = [  # not on the schematic, but needed to mount the XIAO
        ("Sullins Connector Solutions", "PPTC071LFBN-RC", 2 * kits, "XIAO female header 1x7"),
        ("Sullins Connector Solutions", "PRPC040SAAN-RC", -(-kits * 14 // 40), "XIAO male header 1x40 (snap off 7s)"),
    ]
    with open(os.path.join(FAB, f"PocketOBD-DigiKey-{kits}kits.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["Manufacturer Part Number", "Manufacturer", "Quantity", "Customer Reference"])
        for mpn, e in lines.items():
            qty = len(e["refs"]) * kits
            if e["fp"].split(":")[0] in ("Resistor_SMD", "Capacitor_SMD") and not e["fp"].endswith("CP_Elec_6.3x7.7"):
                qty = -(-qty // 10) * 10
            refs = sorted(e["refs"], key=natural)
            w.writerow([mpn, e["mfr"], qty, f"PocketOBD {','.join(refs)}"])
        for mfr, mpn, qty, ref in extras:
            w.writerow([mpn, mfr, qty, f"PocketOBD {ref}"])


def main():
    groups = {}
    for p in design.PARTS:
        key = (p["mfr"], p["mpn"], p["value"], p["fp"], p["fab_assembly"])
        groups.setdefault(key, []).append(p)

    rows = []
    for (mfr, mpn, value, fp, assemble), parts in groups.items():
        refs = sorted((x["ref"] for x in parts), key=natural)
        lib, name = fp.split(":")
        rows.append({
            "Designator": ",".join(refs),
            "Qty": len(refs),
            "Manufacturer": mfr,
            "Manufacturer Part Number": mpn,
            "Description": f"{value}, {parts[0]['desc']}" if len(parts) == 1 else f"{value} capacitor, X7R 50 V",
            "Package": PACKAGES.get(name, name),
            "Type": "THT" if lib in THROUGH_HOLE else "SMD",
            "Assembly": "Assemble" if assemble else "Do not assemble (customer fits)",
        })
    rows.sort(key=lambda r: (r["Assembly"] != "Assemble", natural(r["Designator"].split(",")[0])))

    os.makedirs(FAB, exist_ok=True)
    with open(os.path.join(FAB, "PocketOBD-BOM.csv"), "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["Item"] + list(rows[0].keys()))
        w.writeheader()
        for i, r in enumerate(rows, 1):
            w.writerow({"Item": i, **r})

    # Centroid: KiCad's export, minus parts the assembler doesn't fit, with common column names.
    skip = {p["ref"] for p in design.PARTS if not p["fab_assembly"]}
    with open(sys.argv[1]) as f:
        pos = [r for r in csv.DictReader(f) if r["Ref"] not in skip]
    with open(os.path.join(FAB, "PocketOBD-CPL.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["Designator", "Mid X", "Mid Y", "Layer", "Rotation"])
        for r in sorted(pos, key=lambda r: natural(r["Ref"])):
            w.writerow([r["Ref"], f"{float(r['PosX']):.3f}mm", f"{float(r['PosY']):.3f}mm",
                        "Top" if r["Side"] == "top" else "Bottom", f"{float(r['Rot']) % 360:.0f}"])

    write_digikey_cart(int(os.environ.get("KITS", "5")))

    smd = sum(r["Qty"] for r in rows if r["Assembly"] == "Assemble" and r["Type"] == "SMD")
    tht = sum(r["Qty"] for r in rows if r["Assembly"] == "Assemble" and r["Type"] == "THT")
    unique = sum(1 for r in rows if r["Assembly"] == "Assemble")
    print(f"BOM: {unique} unique parts to assemble ({smd} SMD placements, {tht} through-hole), single-sided")


if __name__ == "__main__":
    main()
