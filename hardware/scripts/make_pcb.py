"""Build PocketOBD.kicad_pcb: place footprints from design.py, auto-route, pour ground.

Run with KiCad's bundled Python (it provides the `pcbnew` module):
  /Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/Current/bin/python3 scripts/make_pcb.py

Routing is done by a small two-layer grid router (Dijkstra with 8-way moves, vias, and
string-pulling to straighten the result). Clearances are enforced with a safety margin, and
KiCad's own DRC is run afterwards by build.sh.
"""
import heapq
import math
import os
import sys

import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import design  # noqa: E402
from make_schematic import pin_names, symbol_field, uid  # noqa: E402  (same UUIDs as the schematic)

OUT = os.path.dirname(HERE)
PCB_PATH = os.path.join(OUT, design.PROJECT + ".kicad_pcb")
FPDIR = "/Applications/KiCad/KiCad.app/Contents/SharedSupport/footprints/"

W, H = design.BOARD_W, design.BOARD_H
OX, OY = design.ORIGIN
CLR = design.CLEARANCE
EDGE_CLR = 0.35
VIA_D, VIA_DRILL = 0.6, 0.3
G = 0.15                      # router grid (mm)
MARGIN = G * 0.72             # any point inside a free cell is >= clearance from copper
NX, NY = int(round(W / G)) + 1, int(round(H / G)) + 1
NC = NX * NY
VIA_COST = 12.0
BOTTOM_COST = 1.6             # keep the bottom layer mostly for the ground plane


def mm(v):
    return pcbnew.FromMM(v)


def V(x, y):
    """Board-relative mm -> KiCad internal units."""
    return pcbnew.VECTOR2I(mm(x + OX), mm(y + OY))


def to_rel(p):
    return pcbnew.ToMM(p.x) - OX, pcbnew.ToMM(p.y) - OY


# ---------------------------------------------------------------------------
# Geometry helpers
# ---------------------------------------------------------------------------
class Shape:
    """Copper outline used by the router. kind: rect(cx,cy,hx,hy) | circle(cx,cy,r) | seg(x1,y1,x2,y2,hw)."""

    def __init__(self, kind, params, net, layers, is_pad=False):
        self.kind, self.p, self.net, self.layers, self.is_pad = kind, params, net, layers, is_pad

    def dist(self, x, y):
        k, p = self.kind, self.p
        if k == "rect":
            dx = max(abs(x - p[0]) - p[2], 0.0)
            dy = max(abs(y - p[1]) - p[3], 0.0)
            return math.hypot(dx, dy)
        if k == "circle":
            return max(math.hypot(x - p[0], y - p[1]) - p[2], 0.0)
        x1, y1, x2, y2, hw = p
        vx, vy = x2 - x1, y2 - y1
        L2 = vx * vx + vy * vy
        t = 0.0 if L2 == 0 else max(0.0, min(1.0, ((x - x1) * vx + (y - y1) * vy) / L2))
        return max(math.hypot(x - (x1 + t * vx), y - (y1 + t * vy)) - hw, 0.0)

    def bbox(self):
        k, p = self.kind, self.p
        if k == "rect":
            return p[0] - p[2], p[1] - p[3], p[0] + p[2], p[1] + p[3]
        if k == "circle":
            return p[0] - p[2], p[1] - p[2], p[0] + p[2], p[1] + p[2]
        return min(p[0], p[2]) - p[4], min(p[1], p[3]) - p[4], max(p[0], p[2]) + p[4], max(p[1], p[3]) + p[4]

    def contains(self, x, y):
        return self.dist(x, y) <= 0.0


def cells_near(shape, R):
    x0, y0, x1, y1 = shape.bbox()
    i0, i1 = max(0, int((x0 - R) / G)), min(NX - 1, int((x1 + R) / G) + 1)
    j0, j1 = max(0, int((y0 - R) / G)), min(NY - 1, int((y1 + R) / G) + 1)
    for j in range(j0, j1 + 1):
        y = j * G
        for i in range(i0, i1 + 1):
            if shape.dist(i * G, y) < R:
                yield j * NX + i


# ---------------------------------------------------------------------------
# Board construction
# ---------------------------------------------------------------------------
def load_fp(fpid):
    lib, name = fpid.split(":")
    path = os.path.join(OUT, "PocketOBD.pretty") if lib == design.PROJECT else FPDIR + lib + ".pretty"
    fp = pcbnew.FootprintLoad(path, name)
    if fp is None:
        raise SystemExit(f"footprint not found: {fpid}")
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp


def add_outline(board):
    r = 1.5
    pts = [(r, 0, W - r, 0), (W, r, W, H - r), (W - r, H, r, H), (0, H - r, 0, r)]
    for x1, y1, x2, y2 in pts:
        s = pcbnew.PCB_SHAPE(board)
        s.SetShape(pcbnew.SHAPE_T_SEGMENT)
        s.SetStart(V(x1, y1))
        s.SetEnd(V(x2, y2))
        s.SetLayer(pcbnew.Edge_Cuts)
        s.SetWidth(mm(0.1))
        board.Add(s)
    k = 1 - 1 / math.sqrt(2)
    for (cx, cy, sx, sy, mx, my, ex, ey) in [
        (r, r, 0, r, r * k, r * k, r, 0),
        (W - r, r, W - r, 0, W - r * k, r * k, W, r),
        (W - r, H - r, W, H - r, W - r * k, H - r * k, W - r, H),
        (r, H - r, r, H, r * k, H - r * k, 0, H - r)]:
        s = pcbnew.PCB_SHAPE(board)
        s.SetShape(pcbnew.SHAPE_T_ARC)
        s.SetArcGeometry(V(sx, sy), V(mx, my), V(ex, ey))
        s.SetLayer(pcbnew.Edge_Cuts)
        s.SetWidth(mm(0.1))
        board.Add(s)


def add_text(board, text, x, y, layer, size=1.0, angle=0, mirror=False, bold=False):
    t = pcbnew.PCB_TEXT(board)
    t.SetText(text)
    t.SetPosition(V(x, y))
    t.SetLayer(layer)
    t.SetTextSize(pcbnew.VECTOR2I(mm(size), mm(size)))
    t.SetTextThickness(mm(size * (0.2 if bold else 0.15)))
    t.SetTextAngleDegrees(angle)
    if mirror:
        t.SetMirrored(True)
    board.Add(t)
    return t


def build_board():
    board = pcbnew.NewBoard(PCB_PATH)
    ds = board.GetDesignSettings()
    ds.m_CopperEdgeClearance = mm(0.3)
    ds.m_TrackMinWidth = mm(0.2)
    ds.m_ViasMinSize = mm(0.5)
    ds.m_MinThroughDrill = mm(0.3)
    ds.SetBoardThickness(mm(1.6))
    # Drill/place origin at the board's bottom-left corner: Gerbers, drill and centroid files
    # then all start at (0, 0), which is what assembly houses expect.
    ds.SetAuxOrigin(V(0, H))
    nc = ds.m_NetSettings.GetDefaultNetclass()
    nc.SetClearance(mm(CLR))
    nc.SetTrackWidth(mm(design.SIGNAL_W))
    nc.SetViaDiameter(mm(VIA_D))
    nc.SetViaDrill(mm(VIA_DRILL))

    nets = {}
    for name in sorted(design.nets()):
        ni = pcbnew.NETINFO_ITEM(board, name)
        board.Add(ni)
        nets[name] = ni

    # KiCad gives every no-connect pin its own "unconnected-(...)" net; mirror that for parity.
    for p in design.PARTS:
        if p.get("nc"):
            names = pin_names(p["lib"])
            for num in p["nc"]:
                pn = names[str(num)].replace("/", "{slash}").replace(" ", "_")
                name = f"unconnected-({p['ref']}-{pn}-Pad{num})"
                ni = pcbnew.NETINFO_ITEM(board, name)
                board.Add(ni)
                nets[name] = ni

    fps = {}
    for p in design.PARTS:
        fp = load_fp(p["fp"])
        fp.SetReference(p["ref"])
        fp.SetValue(p["value"])
        x, y, rot = p["pcb"]
        fp.SetPosition(V(x, y))
        fp.SetOrientationDegrees(rot)
        fp.SetPath(pcbnew.KIID_PATH("/" + uid("sym", p["ref"])))
        fp.SetSheetname("/")
        fp.SetSheetfile(design.PROJECT + ".kicad_sch")
        board.Add(fp)
        for pad in fp.Pads():
            num = pad.GetNumber()
            if num and num.isdigit() and int(num) in p["pins"]:
                pad.SetNet(nets[p["pins"][int(num)]])
            elif num and num.isdigit() and int(num) in p.get("nc", []):
                pad.SetNet(next(n for k, n in nets.items() if k.startswith(f"unconnected-({p['ref']}-") and k.endswith(f"-Pad{num})")))
        # Same fields / BOM flag as the schematic symbol (keeps schematic parity clean)
        for name, val in (("Manufacturer", p.get("mfr", "")), ("MPN", p.get("mpn", "")), ("Notes", p.get("desc", "")),
                          ("Description", symbol_field(p["lib"], "Description"))):
            fp.SetField(name, val)
            fp.GetField(name).SetVisible(False)
        ds_url = symbol_field(p["lib"], "Datasheet")
        if ds_url and ds_url != "~":
            fp.GetField("Datasheet").SetText(ds_url)
        fp.SetAttributes(fp.GetAttributes() & ~pcbnew.FP_EXCLUDE_FROM_BOM)
        # Small, tidy reference designators
        ref = fp.Reference()
        ref.SetTextSize(pcbnew.VECTOR2I(mm(0.8), mm(0.8)))
        ref.SetTextThickness(mm(0.12))
        ref.SetTextAngleDegrees(0)
        ref.SetKeepUpright(True)
        fp.Value().SetVisible(False)
        fps[p["ref"]] = fp
    add_outline(board)
    return board, nets, fps


# ---------------------------------------------------------------------------
# Router
# ---------------------------------------------------------------------------
class Router:
    def __init__(self, board, nets):
        self.board, self.nets = board, nets
        self.shapes = []      # copper already on the board (pads, tracks, vias)
        self.pads = {}        # net -> list of (Shape, layers)
        for fp in board.GetFootprints():
            for pad in fp.Pads():
                net = pad.GetNetname()
                layers = {l for l, lid in ((0, pcbnew.F_Cu), (1, pcbnew.B_Cu)) if pad.IsOnLayer(lid)}
                if not layers:
                    continue
                cx, cy = to_rel(pad.GetPosition())
                if pad.GetShape(pcbnew.F_Cu) == pcbnew.PAD_SHAPE_CIRCLE:
                    shp = Shape("circle", (cx, cy, pcbnew.ToMM(pad.GetSize(pcbnew.F_Cu).x) / 2), net, layers, True)
                else:
                    bb = pad.GetBoundingBox()
                    hx, hy = pcbnew.ToMM(bb.GetWidth()) / 2, pcbnew.ToMM(bb.GetHeight()) / 2
                    shp = Shape("rect", (cx, cy, hx, hy), net, layers, True)
                self.shapes.append(shp)
                if net:
                    self.pads.setdefault(net, []).append(shp)
        self.failed = []

    # -- obstacle maps -------------------------------------------------------
    def maps(self, net, w):
        R = CLR + w / 2 + MARGIN
        blocked = [bytearray(NC), bytearray(NC)]
        edge = EDGE_CLR + w / 2 + MARGIN
        for j in range(NY):
            for i in range(NX):
                x, y = i * G, j * G
                if x < edge or y < edge or x > W - edge or y > H - edge:
                    blocked[0][j * NX + i] = blocked[1][j * NX + i] = 1
        viaok = bytearray(b"\x01") * NC
        vr = VIA_D / 2
        vedge = EDGE_CLR + vr + MARGIN
        for j in range(NY):
            for i in range(NX):
                x, y = i * G, j * G
                if x < vedge or y < vedge or x > W - vedge or y > H - vedge:
                    viaok[j * NX + i] = 0
        for shp in self.shapes:
            other = shp.net != net
            if other:
                for l in shp.layers:
                    b = blocked[l]
                    for idx in cells_near(shp, R):
                        b[idx] = 1
            # vias stay clear of every pad (hole spacing) and of other-net copper
            if other or shp.is_pad or shp.kind == "circle":
                rr = vr + CLR + MARGIN + (0.1 if shp.is_pad else 0)
                for idx in cells_near(shp, rr):
                    viaok[idx] = 0
        return blocked, viaok

    # -- search -----------------------------------------------------------------
    @staticmethod
    def terminals(shp, blocked):
        out = set()
        for l in shp.layers:
            for idx in cells_near(shp, 1e-6):
                if not blocked[l][idx]:
                    out.add(l * NC + idx)
        if not out:  # tiny pad: nearest free cell to its centre on any of its layers
            cx, cy = shp.p[0], shp.p[1]
            i, j = int(round(cx / G)), int(round(cy / G))
            for l in shp.layers:
                out.add(l * NC + j * NX + i)
        return out

    def search(self, sources, targets, blocked, viaok):
        INF = float("inf")
        dist = [INF] * (2 * NC)
        prev = [-1] * (2 * NC)
        heap = []
        for s in sources:
            dist[s] = 0.0
            heap.append((0.0, s))
        heapq.heapify(heap)
        D = math.sqrt(2)
        steps = [(1, 0, 1.0), (-1, 0, 1.0), (0, 1, 1.0), (0, -1, 1.0),
                 (1, 1, D), (1, -1, D), (-1, 1, D), (-1, -1, D)]
        while heap:
            d, node = heapq.heappop(heap)
            if d > dist[node]:
                continue
            if node in targets:
                path = [node]
                while prev[path[-1]] != -1:
                    path.append(prev[path[-1]])
                return path[::-1]
            l, idx = divmod(node, NC)
            j, i = divmod(idx, NX)
            b = blocked[l]
            mult = BOTTOM_COST if l else 1.0
            for di, dj, c in steps:
                ni, nj = i + di, j + dj
                if ni < 0 or nj < 0 or ni >= NX or nj >= NY:
                    continue
                nidx = nj * NX + ni
                if b[nidx]:
                    continue
                if di and dj and (b[j * NX + ni] or b[nj * NX + i]):
                    continue
                nn = l * NC + nidx
                nd = d + c * mult
                if nd < dist[nn]:
                    dist[nn] = nd
                    prev[nn] = node
                    heapq.heappush(heap, (nd, nn))
            if viaok[idx]:
                nn = (1 - l) * NC + idx
                nd = d + VIA_COST
                if nd < dist[nn] and not blocked[1 - l][idx]:
                    dist[nn] = nd
                    prev[nn] = node
                    heapq.heappush(heap, (nd, nn))
        return None

    # -- geometry ---------------------------------------------------------------
    @staticmethod
    def clear_line(b, x1, y1, x2, y2):
        L = math.hypot(x2 - x1, y2 - y1)
        n = max(1, int(L / (G / 3)))
        for k in range(n + 1):
            t = k / n
            i = int(round((x1 + (x2 - x1) * t) / G))
            j = int(round((y1 + (y2 - y1) * t) / G))
            if i < 0 or j < 0 or i >= NX or j >= NY or b[j * NX + i]:
                return False
        return True

    def pull(self, pts, b):
        """String-pull a polyline of cell centres into as few straight segments as possible."""
        out = [pts[0]]
        i = 0
        while i < len(pts) - 1:
            k = len(pts) - 1
            while k > i + 1 and not self.clear_line(b, *pts[i], *pts[k]):
                k -= 1
            out.append(pts[k])
            i = k
        return out

    def commit(self, net, path, w, blocked):
        """Turn a node path into tracks + vias, add to board and obstacle list. Returns new tree nodes."""
        netinfo = self.nets[net]
        runs, cur, layer = [], [], None
        vias = []
        for node in path:
            l, idx = divmod(node, NC)
            j, i = divmod(idx, NX)
            p = (i * G, j * G)
            if layer is None or l == layer:
                cur.append(p)
            else:
                runs.append((layer, cur))
                vias.append(cur[-1])
                cur = [p]
            layer = l
        runs.append((layer, cur))

        tree = set()
        for l, pts in runs:
            pts = self.pull(pts, blocked[l]) if len(pts) > 2 else pts
            for (x1, y1), (x2, y2) in zip(pts, pts[1:]):
                t = pcbnew.PCB_TRACK(self.board)
                t.SetStart(V(x1, y1))
                t.SetEnd(V(x2, y2))
                t.SetWidth(mm(w))
                t.SetLayer(pcbnew.F_Cu if l == 0 else pcbnew.B_Cu)
                t.SetNet(netinfo)
                self.board.Add(t)
                seg = Shape("seg", (x1, y1, x2, y2, w / 2), net, {l})
                self.shapes.append(seg)
                for idx in cells_near(seg, w * 0.4):
                    tree.add(l * NC + idx)
            if len(pts) == 1:
                i, j = int(round(pts[0][0] / G)), int(round(pts[0][1] / G))
                tree.add(l * NC + j * NX + i)
        for x, y in vias:
            self.add_via(net, x, y)
            i, j = int(round(x / G)), int(round(y / G))
            tree.add(j * NX + i)
            tree.add(NC + j * NX + i)
        return tree

    def add_via(self, net, x, y):
        v = pcbnew.PCB_VIA(self.board)
        v.SetPosition(V(x, y))
        v.SetViaType(pcbnew.VIATYPE_THROUGH)
        v.SetLayerPair(pcbnew.F_Cu, pcbnew.B_Cu)
        v.SetDrill(mm(VIA_DRILL))
        try:
            v.SetWidth(mm(VIA_D))
        except TypeError:
            v.SetWidth(pcbnew.F_Cu, mm(VIA_D))
        v.SetNet(self.nets[net])
        self.board.Add(v)
        self.shapes.append(Shape("circle", (x, y, VIA_D / 2), net, {0, 1}))

    # -- public -------------------------------------------------------------------
    def route_net(self, net):
        w = design.NET_WIDTHS.get(net, design.SIGNAL_W)
        pads = self.pads.get(net, [])
        if len(pads) < 2:
            return
        blocked, viaok = self.maps(net, w)
        term = [self.terminals(p, blocked) for p in pads]
        # start from the pad nearest the middle of the net
        tree = set(term[0])
        todo = list(range(1, len(pads)))
        while todo:
            targets = {}
            for k in todo:
                for n in term[k]:
                    targets[n] = k
            path = self.search(tree, targets, blocked, viaok)
            if not path:
                self.failed.append(net)
                print(f"  !! could not route {net} ({len(todo)} pad(s) left)")
                return
            k = targets[path[-1]]
            todo.remove(k)
            tree |= self.commit(net, path, w, blocked)
            tree |= term[k]
        print(f"  routed {net:<11} w={w}")

    def stitch_ground(self, net="GND"):
        """Give every top-only GND pad its own via into the bottom ground plane."""
        w = 0.4
        blocked, viaok = self.maps(net, w)
        count = 0
        for shp in self.pads.get(net, []):
            if shp.layers != {0}:
                continue
            cx, cy = shp.p[0], shp.p[1]
            best = None
            for r_cells in range(1, int(3.0 / G)):
                for dj in range(-r_cells, r_cells + 1):
                    for di in range(-r_cells, r_cells + 1):
                        if max(abs(di), abs(dj)) != r_cells:
                            continue
                        i, j = int(round(cx / G)) + di, int(round(cy / G)) + dj
                        if i < 0 or j < 0 or i >= NX or j >= NY:
                            continue
                        idx = j * NX + i
                        if not viaok[idx] or blocked[0][idx] or blocked[1][idx]:
                            continue
                        x, y = i * G, j * G
                        if self.clear_line(blocked[0], cx, cy, x, y):
                            d = math.hypot(x - cx, y - cy)
                            if best is None or d < best[0]:
                                best = (d, x, y)
                if best:
                    break
            if not best:
                print(f"  !! no GND via spot near pad at ({cx:.1f},{cy:.1f})")
                continue
            _, x, y = best
            t = pcbnew.PCB_TRACK(self.board)
            t.SetStart(V(cx, cy))
            t.SetEnd(V(x, y))
            t.SetWidth(mm(w))
            t.SetLayer(pcbnew.F_Cu)
            t.SetNet(self.nets[net])
            self.board.Add(t)
            self.shapes.append(Shape("seg", (cx, cy, x, y, w / 2), net, {0}))
            self.add_via(net, x, y)
            count += 1
            # refresh maps so the next via respects this one
            blocked, viaok = self.maps(net, w)
        print(f"  GND vias: {count}")


def place_references(board):
    """Move each reference designator to the first spot around its part that is clear of
    pads, other silkscreen and other references."""
    def box(bb, grow=0.0):
        return (pcbnew.ToMM(bb.GetLeft()) - grow, pcbnew.ToMM(bb.GetTop()) - grow,
                pcbnew.ToMM(bb.GetRight()) + grow, pcbnew.ToMM(bb.GetBottom()) + grow)

    def hit(a, b):
        return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]

    avoid = []
    for fp in board.GetFootprints():
        for pad in fp.Pads():
            avoid.append(box(pad.GetBoundingBox(), 0.25))
        for g in fp.GraphicalItems():
            if g.GetLayer() == pcbnew.F_SilkS and g.GetClass() != "PCB_FIELD":
                avoid.append(box(g.GetBoundingBox(), 0.2))
    for d in board.GetDrawings():
        if d.GetLayer() == pcbnew.F_SilkS:
            avoid.append(box(d.GetBoundingBox(), 0.2))
    bx0, by0, bx1, by1 = OX + 0.4, OY + 0.4, OX + W - 0.4, OY + H - 0.4

    for fp in sorted(board.GetFootprints(), key=lambda f: f.GetReference()):
        ref = fp.Reference()
        body = box(fp.GetCourtyard(pcbnew.F_CrtYd).BBox()) if fp.GetCourtyard(pcbnew.F_CrtYd).OutlineCount() \
            else box(fp.GetBoundingBox(False))
        cx, cy = (body[0] + body[2]) / 2, (body[1] + body[3]) / 2
        cands = []
        for d in (0.55, 0.9, 1.4):
            cands += [(cx, body[1] - d, 0), (cx, body[3] + d, 0),
                      (body[0] - d - 0.4, cy, 90), (body[2] + d + 0.4, cy, 90),
                      (body[0] - d - 0.9, cy, 0), (body[2] + d + 0.9, cy, 0),
                      (body[0] + 0.8, body[1] - d, 0), (body[2] - 0.8, body[1] - d, 0),
                      (body[0] + 0.8, body[3] + d, 0), (body[2] - 0.8, body[3] + d, 0)]
        cands.append((cx, cy, 0))
        placed = False
        for x, y, a in cands:
            ref.SetTextAngleDegrees(a)
            ref.SetPosition(pcbnew.VECTOR2I(mm(x), mm(y)))
            r = box(ref.GetBoundingBox(), 0.1)
            if r[0] < bx0 or r[1] < by0 or r[2] > bx1 or r[3] > by1:
                continue
            if any(hit(r, a) for a in avoid):
                continue
            avoid.append(r)
            placed = True
            break
        if not placed:
            ref.SetVisible(False)
            print(f"  (reference {fp.GetReference()} hidden: no clear spot)")


def add_ground_zones(board, gnd):
    c, e = 1.6, 0.3  # chamfer inside the rounded corners, inset from the edge
    outline = [(c, e), (W - c, e), (W - e, c), (W - e, H - c), (W - c, H - e), (c, H - e), (e, H - c), (e, c)]
    for layer in (pcbnew.F_Cu, pcbnew.B_Cu):
        z = pcbnew.ZONE(board)
        z.SetLayer(layer)
        z.SetNet(gnd)
        z.SetIsRuleArea(False)
        ol = z.Outline()
        ol.NewOutline()
        for x, y in outline:
            ol.Append(mm(x + OX), mm(y + OY))
        z.SetLocalClearance(mm(0.3))
        z.SetMinThickness(mm(0.25))
        z.SetThermalReliefGap(mm(0.3))
        z.SetThermalReliefSpokeWidth(mm(0.45))
        z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
        z.SetIslandRemovalMode(pcbnew.ISLAND_REMOVAL_MODE_ALWAYS)
        z.SetZoneName("GND_" + ("TOP" if layer == pcbnew.F_Cu else "BOT"))
        board.Add(z)
    pcbnew.ZONE_FILLER(board).Fill(board.Zones())


ROUTE_ORDER = ["VBAT_IN", "VBAT_F", "VBAT_P", "+5V", "5V_XIAO", "CANL", "CANH",
               "CAN_RX", "CAN_TX", "CAN_STBY", "+3V3", "VBAT_SENSE"]


def main():
    board, nets, fps = build_board()

    # Silkscreen helpers
    labels = ["CANL  OBD 14", "CANH  OBD 6", "SGND  OBD 5", "CGND  OBD 4", "+12V  OBD 16"]
    j1 = next(p for p in design.PARTS if p["ref"] == "J1")
    for k, lab in enumerate(labels):
        t = add_text(board, lab, j1["pcb"][0] + 1.6, j1["pcb"][1] + 4.6 * k, pcbnew.B_SilkS, 0.9, mirror=True)
        t.SetHorizJustify(pcbnew.GR_TEXT_H_ALIGN_RIGHT)  # mirrored: "right" reads as left-aligned
    add_text(board, "PocketOBD v1.0", 40.0, 29.4, pcbnew.B_SilkS, 1.2, mirror=True, bold=True)
    add_text(board, "XIAO ESP32-C5  CAN OBD-II", 40.0, 27.2, pcbnew.B_SilkS, 0.8, mirror=True)
    add_text(board, "PocketOBD", 46.0, 29.0, pcbnew.F_SilkS, 1.0, bold=True)

    router = Router(board, nets)
    for net in ROUTE_ORDER:
        router.route_net(net)
    leftovers = [n for n in design.nets() if n not in ROUTE_ORDER and n != "GND"]
    for net in leftovers:
        router.route_net(net)
    router.stitch_ground()
    place_references(board)
    add_ground_zones(board, nets["GND"])

    pcbnew.SaveBoard(PCB_PATH, board)
    print("saved", PCB_PATH)
    if router.failed:
        print("FAILED NETS:", ", ".join(router.failed))
        sys.exit(1)


if __name__ == "__main__":
    main()
