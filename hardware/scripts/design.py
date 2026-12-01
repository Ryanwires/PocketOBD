"""PocketOBD hardware: single source of truth for parts, nets and placement.

Both the schematic generator and the PCB builder read this file, so the two always agree.

Signal flow
  OBD pin 16 (+12 V, always on) -> F1 polyfuse -> D1 reverse-polarity Schottky -> VBAT_P
  VBAT_P -> D2 TVS clamp, C1/C2 bulk -> U1 R-78K5.0-0.5 5 V buck -> +5V
  +5V -> U2 MCP2562 VDD, and via D3 (backfeed blocker) -> XIAO 5V pin
  XIAO 3V3 pin -> U2 VIO, STBY pull-up
  OBD pins 6/14 (CAN H/L) -> D4 ESD -> U2 -> XIAO D1 (RX) / D4 (TX), D5 (STBY)
  VBAT_P -> R1/R2 divider -> XIAO D0 (ADC)
"""

PROJECT = "PocketOBD"

# Board outline (mm). Origin is the top-left corner of the board.
BOARD_W = 58.0
BOARD_H = 32.0
ORIGIN = (100.0, 100.0)  # where the board sits on the KiCad page

# Each part:
#   ref, lib_id, value, footprint, pins {pin number: net}, nc [pins left open],
#   sch (x, y) schematic position in mm, pcb (x, y, rotation_deg) board position,
#   mpn / desc for the BOM.
PARTS = [
    dict(ref="J1", lib="PocketOBD:OBD2_Pigtail", value="OBD-II pigtail",
         fp="Connector_Wire:SolderWire-0.5sqmm_1x05_P4.6mm_D0.9mm_OD2.1mm",
         pins={1: "CANL", 2: "CANH", 3: "GND", 4: "GND", 5: "VBAT_IN"},
         sch=(50.8, 152.4), pcb=(2.6, 6.0, -90),
         mfr="Any", mpn="OBD-II 16-pin male to open-wire pigtail cable", fab_assembly=False, desc="Wires from OBD-II pins 14, 6, 5, 4, 16"),

    # ---- Power input protection ----
    dict(ref="F1", lib="Device:Polyfuse", value="0.3A/30V PTC",
         fp="Fuse:Fuse_1812_4532Metric", pins={1: "VBAT_IN", 2: "VBAT_F"},
         sch=(50.8, 66.04), pcb=(8.6, 28.2, 0),
         mfr="Bourns", mpn="MF-MSMF030-2", fab_assembly=True, desc="Resettable fuse, 1812"),
    dict(ref="D1", lib="Device:D_Schottky", value="SS14",
         fp="Diode_SMD:D_SMA", pins={1: "VBAT_P", 2: "VBAT_F"},
         sch=(88.9, 66.04), pcb=(16.4, 28.2, 180),
         mfr="onsemi", mpn="SS14", fab_assembly=True, desc="Reverse polarity protection (any 40 V 1 A SMA Schottky fits)"),
    dict(ref="D2", lib="Device:D_TVS", value="SMBJ22CA",
         fp="Diode_SMD:D_SMB", pins={1: "VBAT_P", 2: "GND"},
         sch=(132.08, 71.12), pcb=(24.6, 28.2, 180),
         mfr="Vishay", mpn="SMBJ22CA-E3/52", fab_assembly=True,
         desc="Bidirectional TVS, 22 V standoff, load-dump clamp (any SMBJ22CA fits: Bourns, Diodes SMBJ22CA-13-F, ST SMBJ22CA-TR, Littelfuse)"),
    dict(ref="C1", lib="Device:C_Polarized", value="47uF 50V",
         fp="Capacitor_SMD:CP_Elec_6.3x7.7", pins={1: "VBAT_P", 2: "GND"},
         sch=(167.64, 71.12), pcb=(11.4, 20.4, 0),
         mfr="Panasonic", mpn="EEE-FK1H470P", fab_assembly=True, desc="Aluminium electrolytic, damps hot-plug ringing"),
    dict(ref="C2", lib="Device:C", value="1uF 50V X7R",
         fp="Capacitor_SMD:C_1206_3216Metric", pins={1: "VBAT_P", 2: "GND"},
         sch=(182.88, 71.12), pcb=(17.5, 21.0, 90),
         mfr="Samsung Electro-Mechanics", mpn="CL31B105KBHNNNE", fab_assembly=True, desc="Regulator input bypass"),

    # ---- 5 V regulator ----
    dict(ref="U1", lib="PocketOBD:SIP3_Buck_5V", value="R-78K5.0-0.5",
         fp="Converter_DCDC:Converter_DCDC_Murata_OKI-78SR_Vertical",
         pins={1: "VBAT_P", 2: "GND", 3: "+5V"},
         sch=(220.98, 66.04), sch_val=(6.35, 6.35), pcb=(21.8, 22.2, 0),
         mfr="RECOM", mpn="R-78K5.0-0.5", fab_assembly=True,
         desc="5 V 0.5 A SIP-3 buck, 6.5-36 V in, 78xx pin-out (Mornsun K7805-500R3 or Murata OKI-78SR-5/1.5-W36-C also fit)"),
    dict(ref="C3", lib="Device:C", value="22uF 10V X5R",
         fp="Capacitor_SMD:C_1206_3216Metric", pins={1: "+5V", 2: "GND"},
         sch=(254, 71.12), pcb=(31.2, 22.2, 90),
         mfr="Samsung Electro-Mechanics", mpn="CL31A226KPHNNNE", fab_assembly=True, desc="Regulator output cap"),
    dict(ref="D3", lib="Device:D_Schottky", value="1N5819HW",
         fp="Diode_SMD:D_SOD-123", pins={1: "5V_XIAO", 2: "+5V"},
         sch=(289.56, 66.04), pcb=(34.4, 27.6, 180),
         mfr="Diodes Incorporated", mpn="1N5819HW-7-F", fab_assembly=True, desc="Stops USB 5 V back-feeding the car side"),

    # ---- CAN interface ----
    dict(ref="D4", lib="Power_Protection:NUP2105L", value="ESD2CAN24",
         fp="Package_TO_SOT_SMD:SOT-23", pins={1: "CANL", 2: "CANH", 3: "GND"},
         sch=(96.52, 170.18), sch_val=(5.08, 3.81), pcb=(7.6, 8.3, 0),
         mfr="Texas Instruments", mpn="ESD2CAN24DBZRQ1", fab_assembly=True,
         desc="CAN bus ESD protection, SOT-23 (onsemi NUP2105LT1G and Nexperia PESD2CAN are pin-compatible)"),
    dict(ref="U2", lib="Interface_CAN_LIN:MCP2562-E-SN", value="MCP2562-E/SN",
         fp="Package_SO:SOIC-8_3.9x4.9mm_P1.27mm",
         pins={1: "CAN_TX", 2: "GND", 3: "+5V", 4: "CAN_RX", 5: "+3V3",
               6: "CANL", 7: "CANH", 8: "CAN_STBY"},
         sch=(167.64, 154.94), sch_val=(15.24, 11.43), pcb=(16.2, 8.2, 180),
         mfr="Microchip", mpn="MCP2562-E/SN", fab_assembly=True,
         desc="CAN transceiver, 5 V bus side, 3.3 V logic, standby with bus wake-up"),
    dict(ref="C4", lib="Device:C", value="100nF",
         fp="Capacitor_SMD:C_0805_2012Metric", pins={1: "+5V", 2: "GND"},
         sch=(210.82, 152.4), pcb=(21.4, 11.4, 90),
         mfr="Samsung Electro-Mechanics", mpn="CL21B104KBCNNNC", fab_assembly=True, desc="U2 VDD bypass"),
    dict(ref="C5", lib="Device:C", value="100nF",
         fp="Capacitor_SMD:C_0805_2012Metric", pins={1: "+3V3", 2: "GND"},
         sch=(226.06, 152.4), pcb=(12.4, 3.0, 0),
         mfr="Samsung Electro-Mechanics", mpn="CL21B104KBCNNNC", fab_assembly=True, desc="U2 VIO bypass"),
    dict(ref="R3", lib="Device:R", value="10k",
         fp="Resistor_SMD:R_0805_2012Metric", pins={1: "+3V3", 2: "CAN_STBY"},
         sch=(116.84, 142.24), pcb=(12.6, 13.0, 0),
         mfr="Yageo", mpn="RC0805FR-0710KL", fab_assembly=True, desc="Keeps the transceiver in standby while the ESP32 sleeps"),

    # ---- Battery voltage sense ----
    dict(ref="R1", lib="Device:R", value="100k 1%",
         fp="Resistor_SMD:R_0805_2012Metric", pins={1: "VBAT_P", 2: "VBAT_SENSE"},
         sch=(256.54, 147.32), pcb=(29.0, 13.4, 90),
         mfr="Yageo", mpn="RC0805FR-07100KL", fab_assembly=True, desc="Battery divider top"),
    dict(ref="R2", lib="Device:R", value="22k 1%",
         fp="Resistor_SMD:R_0805_2012Metric", pins={1: "VBAT_SENSE", 2: "GND"},
         sch=(256.54, 185.42), pcb=(31.8, 13.4, 270),
         mfr="Yageo", mpn="RC0805FR-0722KL", fab_assembly=True, desc="Battery divider bottom (16 V -> 2.9 V)"),
    dict(ref="C6", lib="Device:C", value="100nF",
         fp="Capacitor_SMD:C_0805_2012Metric", pins={1: "VBAT_SENSE", 2: "GND"},
         sch=(271.78, 185.42), pcb=(34.6, 13.4, 270),
         mfr="Samsung Electro-Mechanics", mpn="CL21B104KBCNNNC", fab_assembly=True, desc="ADC filter"),

    # ---- MCU ----
    dict(ref="U3", lib="PocketOBD:XIAO_ESP32C5", value="XIAO ESP32-C5",
         fp="PocketOBD:XIAO_ESP32C5_THT",
         pins={1: "VBAT_SENSE", 2: "CAN_RX", 5: "CAN_TX", 6: "CAN_STBY",
               12: "+3V3", 13: "GND", 14: "5V_XIAO"},
         nc=[3, 4, 7, 8, 9, 10, 11],
         sch=(335.28, 154.94), pcb=(47.5, 15.0, 0),
         mfr="Seeed Studio", mpn="XIAO ESP32-C5", fab_assembly=False,
         desc="Mount on 2.54 mm pin headers (male on XIAO, female or direct on PCB)"),
]

# Nets that need a PWR_FLAG for ERC (driven only through passives / connectors).
PWR_FLAG_NETS = ["GND", "VBAT_P", "5V_XIAO", "VBAT_IN"]

# Track widths (mm) per net class. Everything else uses SIGNAL_W.
SIGNAL_W = 0.25
NET_WIDTHS = {
    "VBAT_IN": 0.8, "VBAT_F": 0.8, "VBAT_P": 0.8, "+5V": 0.6, "5V_XIAO": 0.6, "+3V3": 0.4,
    "CANH": 0.3, "CANL": 0.3,
}
CLEARANCE = 0.2


def nets():
    out = {}
    for p in PARTS:
        for pin, net in p["pins"].items():
            out.setdefault(net, []).append((p["ref"], pin))
    return out
