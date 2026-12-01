#!/bin/bash
# Regenerates the whole hardware package from scripts/design.py:
#   schematic + ERC, footprints, routed PCB + DRC, Gerbers/drill/BOM/placement, PDF + renders.
# Usage: ./build.sh            (needs KiCad 9 or 10 in /Applications/KiCad)
set -euo pipefail
cd "$(dirname "$0")"

KICAD=/Applications/KiCad/KiCad.app/Contents
CLI=$KICAD/MacOS/kicad-cli
KPY=$KICAD/Frameworks/Python.framework/Versions/Current/bin/python3
export KICAD10_SYMBOL_DIR=$KICAD/SharedSupport/symbols
export KICAD10_FOOTPRINT_DIR=$KICAD/SharedSupport/footprints
export KICAD10_3DMODEL_DIR=$KICAD/SharedSupport/3dmodels
# Use a throwaway config with the stock library tables if KiCad has never been opened.
if [ ! -f "$HOME/Library/Preferences/kicad/10.0/sym-lib-table" ]; then
  export KICAD_CONFIG_HOME="${TMPDIR:-/tmp}/pocketobd-kicadcfg"
  mkdir -p "$KICAD_CONFIG_HOME/10.0"
  cp "$KICAD/SharedSupport/template/sym-lib-table" "$KICAD/SharedSupport/template/fp-lib-table" "$KICAD_CONFIG_HOME/10.0/"
fi

echo "== Schematic"
"$KPY" scripts/make_schematic.py
"$KPY" scripts/make_footprints.py
"$CLI" sch erc --severity-error --exit-code-violations -o erc.rpt PocketOBD.kicad_sch

echo "== PCB (place + route)"
"$KPY" scripts/make_pcb.py
"$CLI" pcb drc --schematic-parity --severity-error --exit-code-violations -o drc.rpt PocketOBD.kicad_pcb

echo "== Fabrication outputs"
rm -rf fab && mkdir -p fab/gerbers
"$CLI" pcb export gerbers --use-drill-file-origin --no-protel-ext -l F.Cu,B.Cu,F.Paste,B.Paste,F.SilkS,B.SilkS,F.Mask,B.Mask,Edge.Cuts -o fab/gerbers/ PocketOBD.kicad_pcb
"$CLI" pcb export drill --drill-origin plot --format excellon --excellon-separate-th -o fab/gerbers/ PocketOBD.kicad_pcb
"$CLI" pcb export pos --format csv --units mm --side front --use-drill-file-origin -o fab/kicad-pos.csv PocketOBD.kicad_pcb
"$KPY" scripts/make_bom.py fab/kicad-pos.csv && rm fab/kicad-pos.csv
(cd fab/gerbers && zip -q -r ../PocketOBD-gerbers.zip .)

echo "== Docs"
"$CLI" sch export pdf -o PocketOBD-schematic.pdf PocketOBD.kicad_sch
"$CLI" pcb render --side top --quality high --width 1600 --height 1000 --zoom 1.0 -o images/pcb-top.png PocketOBD.kicad_pcb >/dev/null 2>&1 || true
"$CLI" pcb render --side bottom --quality high --width 1600 --height 1000 --zoom 1.0 -o images/pcb-bottom.png PocketOBD.kicad_pcb >/dev/null 2>&1 || true
echo "Done. Upload fab/PocketOBD-gerbers.zip to your PCB maker."
