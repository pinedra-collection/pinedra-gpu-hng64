#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The geometry engines' microcode (geo_engine.py has the instruction set).

`program()` is the front engine's, `back_program()` the back's (rtl/3d/hng64_geo.sv): the front works
the display list down to clipped polygons and sends each through the link, the back makes its
triangles' setup records. Each returns (code, entries, regs); the back's only entry is `init`, which
runs on into its loop. The front's entries: entries are `init` (constants, then `clear`), `clear`
(a clearing vblank: camera and projection to identity, the palette state to 0; hng64_3d.ipp
clear3d) and `upload` (dl_upload: the 16 packets of the display list). The glue sets `samsho`
(1 for sams64, sams64_2: init_ss64) and `vlen` (the vertex ROM's length in words) before `init`.

It is geom_int.py's IntMachine step for step, with one reordering (the culls before the lighting,
which they do not depend on) and one departure logged in docs/HACKS.md: a chunk of an unknown
type is skipped, where MAME transforms whatever its reused polygon slot last held.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from geo_engine import Asm  # noqa: E402


def helpers(A):
    """movi and rdiv, for either program: rdiv(q, den, bits, t) with two scratch registers."""
    def movi(d, v):
        """Any constant: MOVI, then shifted into place."""
        if -32768 <= v <= 32767:
            A.movi(d, imm=v)
            return
        sh = (v & -v).bit_length() - 1
        assert -32768 <= (v >> sh) <= 32767, v
        A.movi(d, imm=v >> sh)
        A.shli(d, d, imm=sh)
    return movi


def program():
    A = Asm()
    R = A.reg

    # ---- registers --------------------------------------------------------------------------------
    ONE, C17, WONE, Q1, Y512, LCLAMP, THREE32, P20 = (
        R(n) for n in ("one", "c17", "w_one", "q15_one", "y512", "lclamp", "three32", "p20"))
    TWO32, TWO25, TWO24 = R("two32"), R("two25"), R("two24")
    SAMSHO, VLEN = R("samsho"), R("vlen")
    CAM, PROJ = R("cam", 16), R("proj", 16)
    LV, LVN = R("lv", 3), R("lvn", 3)
    LST, LVOK = R("lst"), R("lvok")
    SCRX, SCRY, PALST, SCX, SCY, SCZ = (R(n) for n in ("scrx", "scry", "palst", "scx", "scy", "scz"))
    PK, PKS = R("pk", 16), R("pk_saved", 16)
    PKB, FLAGS = R("pkbase"), R("flags")
    OBJ, MV = R("obj", 16), R("mv", 16)
    T = R("t", 12)                                   # scratch
    HDR = R("hdr", 11)
    CHADDR, CHSIZE = R("chaddr", 4), R("chsize", 4)
    CI, CK, CN = R("ci"), R("ck"), R("cn")          # chunk list k, polygon i of size n
    # a polygon: three vertices of world (4), tex (2), normal (3); the face; the last polygon's
    # vertices 0 and 2 and face (strip chunks)
    VW = [R(f"v{m}w", 4) for m in range(3)]
    VT = [R(f"v{m}t", 2) for m in range(3)]
    VN = [R(f"v{m}n", 3) for m in range(3)]
    FACE = R("face", 3)
    FLAT, CIDX, PAL, W1, W2 = R("flat"), R("cidx"), R("pal"), R("w1"), R("w2")
    EYE0, FNRM = R("eye0", 3), R("fnrm", 3)
    LIGHT = R("light", 3)
    TN = R("tn", 3)
    EYE = R("eye", 4)
    # the polygon's vertices, x, y, z, w, u, v, light each: its own three, then those the clipper makes
    # (at most two a plane)
    POOL = R("pool", 7 * 17)
    FREE = R("free")                                 # the next vertex's address in it
    LA, LB = R("lista", 10), R("listb", 10)          # the clipper's lists: vertices' addresses
    PA, PB, NA, NB = R("pa"), R("pb"), R("na"), R("nb")   # the lists' own addresses, and counts
    RI, FI, FP, TT = R("ri"), R("fi"), R("fp"), R("tt")
    CLIPPED, IP, PP = R("clipped"), R("ip"), R("pp")
    TW, TG = R("tw", 3), R("tg", 3)
    CA, CD = R("ca", 7), R("cd", 7)
    RSQ_IN, RSQ_Y, RSQ_S = R("rsq_in"), R("rsq_y"), R("rsq_s")
    DEN, D2 = R("den"), R("d2")
    SZ, NEAR, FAR, FOK = R("sz"), R("near"), R("far"), R("fok")
    SM, PALBITS, ASX, ASY = R("sm", 3), R("palbits"), R("asx"), R("asy")
    PAX = R("pax")
    KI = [0] + R("kidx", 6)                          # constants 0-6, LDX's field index (R0 is 0)
    # the packet and chunk types the dispatch compares against, loaded once by init: a compare is
    # then one BEQ, where a MOVI before it was a clock and made the BEQ wait on M's result
    # (rtl/3d/hng64_geo.sv, brFwd)
    KTYPES = (0x0001, 0x0010, 0x0011, 0x0012, 0x0100, 0x0101, 0x0102,
              0x0F, 0x04, 0x0E, 0x24, 0x2E, 0x87, 0x97, 0xD7, 0xC7, 0x86, 0x96, 0xB6, 0xC6, 0xD6)
    KTYPE = {v: R(f"ktype_{v:x}") for v in KTYPES}

    L = A.label
    movi = helpers(A)

    def beqi(a, v, target):
        A.beq(a=a, b=KTYPE[v], imm=target)

    def matmul(dst, a, b, shift):
        """matmul4's layout: dst[4j+i] = sum_k a[4k+i] b[4j+k], rounded by `shift`."""
        for i in range(4):
            for j in range(4):
                A.mul(a=a[i], b=b[4 * j])
                for k in (1, 2, 3):
                    A.mac(a=a[4 * k + i], b=b[4 * j + k])
                A.st(dst[4 * j + i], imm=shift)

    def vm(dst, m, v, n_in, shift, comps=range(4)):
        """dst[i] = round(sum_k v[k] m[4k+i]) for k < n_in."""
        for i in comps:
            A.mul(a=v[0], b=m[i])
            for k in range(1, n_in):
                A.mac(a=v[k], b=m[4 * k + i])
            A.st(dst[i], imm=shift)

    def rdiv(q, den, bits):
        """q = ACC / den rounded half away from zero (geom_int.rdiv): ACC = 2 ACC +- |den| by ACC's
        sign, divided by 2 den; the quotient under 2^bits."""
        pos = L()
        done = L()
        A.abs(T[10], a=den)
        A.ashl(imm=1)
        A.baccn(imm=pos + "_neg")
        A.ada(a=T[10], imm=0)
        A.j(imm=done)
        A.here(pos + "_neg")
        A.movi(T[9], imm=-1)                          # ACC - |den|
        A.mac(a=T[10], b=T[9])
        A.here(done)
        A.add(D2, a=den, b=den)
        A.div(b=D2, imm=bits)
        A.divr(q)

    # r0 reads 0: SUB d, r0, x is NEG d, x in one clock (NEG is a two-step ALU op in rtl/3d/hng64_geo.sv)
    R0 = 0

    # ---- init, clear --------------------------------------------------------------------------------
    entries = {}
    entries["init"] = len(A.code)
    A.here("init")
    movi(ONE, 1)
    for k in range(1, 7):
        A.movi(KI[k], imm=k)
    movi(C17, gi_W_MIN)
    movi(WONE, 1 << 23)
    movi(Q1, 1 << 15)
    movi(Y512, 512 << 12)
    movi(LCLAMP, 255 << 8)
    movi(THREE32, 3 << 32)
    movi(P20, 1 << 20)
    movi(TWO32, 1 << 32)
    movi(TWO25, 1 << 25)
    movi(TWO24, 1 << 24)
    for v, r in KTYPE.items():
        A.movi(r, imm=v)
    A.here("clear")
    entries["clear"] = len(A.code)
    for k in range(16):
        A.movi(CAM[k], imm=0)
        A.movi(PROJ[k], imm=0)
    for k in (0, 5, 10, 15):
        A.add(CAM[k], a=Q1, b=R0)
        A.add(PROJ[k], a=P20, b=R0)
    A.movi(PALST, imm=0)
    A.halt()

    # ---- upload: 16 packets -------------------------------------------------------------------------
    entries["upload"] = len(A.code)
    A.here("upload")
    A.movi(PKB, imm=0)
    A.here("packet")
    for k in range(16):
        A.addi(T[0], a=PKB, imm=k)
        A.dl(PK[k], a=T[0])
    A.bz(a=PK[0], imm="upload_done")
    beqi(PK[0], 0x0001, "cmd_camera")
    beqi(PK[0], 0x0010, "cmd_light")
    beqi(PK[0], 0x0011, "cmd_scroll")
    beqi(PK[0], 0x0012, "cmd_proj")
    beqi(PK[0], 0x0100, "cmd_block")
    beqi(PK[0], 0x0101, "cmd_block")
    beqi(PK[0], 0x0102, "cmd_mini")
    A.here("next_packet")
    A.addi(PKB, a=PKB, imm=16)
    movi(T[11], 256)
    A.blt(a=PKB, b=T[11], imm="packet")
    A.here("upload_done")
    A.halt()

    # camera: c[0], c[4], c[8] = pk1-3; c[1], c[5], c[9] = pk4-6; c[2], c[6], c[10] = pk7-9;
    # c[12..14] = pk10-12; c[3] = c[7] = c[11] = 0, c[15] = 1.0
    A.here("cmd_camera")
    for dst, src in ((0, 1), (4, 2), (8, 3), (1, 4), (5, 5), (9, 6), (2, 7), (6, 8), (10, 9),
                     (12, 10), (13, 11), (14, 12)):
        A.sext16(CAM[dst], a=PK[src])
    for k in (3, 7, 11):
        A.movi(CAM[k], imm=0)
    A.add(CAM[15], a=Q1, b=R0)
    A.j(imm="next_packet")

    # light: the vector pk3-5 and strength pk9; its normalised form for every polygon after
    A.here("cmd_light")
    for k in range(3):
        A.sext16(LV[k], a=PK[3 + k])
    A.sext16(LST, a=PK[9])
    A.mul(a=LV[0], b=LV[0])
    A.mac(a=LV[1], b=LV[1])
    A.mac(a=LV[2], b=LV[2])
    A.st(RSQ_IN, imm=0)
    A.movi(LVOK, imm=0)
    A.bz(a=RSQ_IN, imm="next_packet")
    A.movi(LVOK, imm=1)
    A.jal(imm="rsq")
    A.addi(T[0], a=RSQ_S, imm=-16)
    for k in range(3):
        A.mul(a=LV[k], b=RSQ_Y)
        A.stv(LVN[k], b=T[0], imm=0)
    A.j(imm="next_packet")

    A.here("cmd_scroll")
    A.add(SCRX, a=PK[1], b=R0)
    A.add(SCRY, a=PK[2], b=R0)
    A.add(PALST, a=PK[8], b=R0)
    A.add(SCX, a=PK[5], b=R0)
    A.add(SCY, a=PK[6], b=R0)
    A.add(SCZ, a=PK[7], b=R0)
    A.j(imm="next_packet")

    # projection (geom_int.IntMachine.set_projection)
    A.here("cmd_proj")
    LEFT, RIGHT, TOP, BOT = T[0], T[1], T[2], T[3]
    A.sext16(LEFT, a=PK[11])
    A.sext16(RIGHT, a=PK[10])
    A.sext16(TOP, a=PK[12])
    A.sext16(BOT, a=PK[13])
    A.sext16(T[4], a=PK[4])
    A.sext16(T[5], a=PK[5])
    A.sext16(T[6], a=PK[6])
    A.mul(a=T[6], b=T[4])
    A.ada(a=T[6], imm=15)
    A.st(SZ, imm=0)
    A.mul(a=T[5], b=T[4])
    A.ada(a=T[5], imm=15)
    A.st(NEAR, imm=0)
    for k in range(16):
        A.movi(PROJ[k], imm=0)
    A.sub(PROJ[11], a=R0, b=P20)
    A.sub(T[7], a=RIGHT, b=LEFT)                     # rl
    A.sub(T[8], a=TOP, b=BOT)                        # tb
    # far = rdiv(-(sz near), sz - 2 near)
    A.movi(FOK, imm=0)
    A.sub(DEN, a=SZ, b=NEAR)
    A.sub(DEN, a=DEN, b=NEAR)
    A.bz(a=DEN, imm="proj_nofar")
    A.lda(a=R0, imm=0)
    A.msb(a=SZ, b=NEAR)
    rdiv(FAR, DEN, 46)
    A.movi(FOK, imm=1)
    A.here("proj_nofar")
    # m0 = rdiv(2 sz << 5, rl), m5 = rdiv(2 sz << 5, tb)
    A.bz(a=T[7], imm="proj_m0z")
    A.lda(a=SZ, imm=6)
    A.add(DEN, a=T[7], b=R0)
    rdiv(PROJ[0], DEN, 46)
    A.lda(a=RIGHT, imm=20)
    A.ada(a=LEFT, imm=20)
    rdiv(PROJ[8], DEN, 46)
    A.here("proj_m0z")
    A.bz(a=T[8], imm="proj_m5z")
    A.lda(a=SZ, imm=6)
    A.add(DEN, a=T[8], b=R0)
    rdiv(PROJ[5], DEN, 46)
    A.lda(a=TOP, imm=20)
    A.ada(a=BOT, imm=20)
    rdiv(PROJ[9], DEN, 46)
    A.here("proj_m5z")
    A.bz(a=FOK, imm="next_packet")
    A.sub(DEN, a=FAR, b=NEAR)
    A.bz(a=DEN, imm="next_packet")
    A.lda(a=R0, imm=0)                               # m10 = rdiv(-(far + near) << 20, far - near)
    A.movi(T[9], imm=-1)
    A.add(T[4], a=FAR, b=NEAR)
    A.mul(a=T[4], b=T[9])
    A.ashl(imm=20)
    rdiv(PROJ[10], DEN, 46)
    A.shli(DEN, a=DEN, imm=10)                       # m14 = rdiv(-(2 far near), (far - near) << 10)
    A.lda(a=R0, imm=0)
    A.msb(a=FAR, b=NEAR)
    A.ashl(imm=1)
    rdiv(PROJ[14], DEN, 46)
    A.j(imm="next_packet")

    # ---- polygon blocks ----------------------------------------------------------------------------
    A.here("cmd_block")
    A.jal(imm="block")
    A.j(imm="next_packet")

    # 0x0102: pk0-6 with an identity object matrix; a second from pk8-14 if pk7 = 1, pk8 = 0x0102
    A.here("cmd_mini")
    for k in range(16):
        A.add(PKS[k], a=PK[k], b=R0)
    def mini_matrix():
        for k in range(7, 16):
            A.movi(PK[k], imm=0x7FFF if k in (7, 11, 15) else 0)
    mini_matrix()
    A.jal(imm="block")
    movi(T[11], 1)
    A.bne(a=PKS[7], b=T[11], imm="next_packet")
    movi(T[11], 0x0102)
    A.bne(a=PKS[8], b=T[11], imm="next_packet")
    for k in range(7):
        A.add(PK[k], a=PKS[8 + k], b=R0)
    mini_matrix()
    A.jal(imm="block")
    A.j(imm="next_packet")

    # block: the object matrix, the model-view, the block's header in the vertex ROM, four chunk
    # lists; per block, what every polygon of it shares (scale, palette state, scroll)
    A.here("block")
    A.add(FLAGS, a=PK[1], b=R0)
    for dst, src in ((8, 7), (4, 8), (0, 9), (9, 10), (5, 11), (1, 12), (10, 13), (6, 14), (2, 15),
                     (12, 4), (13, 5), (14, 6)):
        A.sext16(OBJ[dst], a=PK[src])
    for k in (3, 7, 11):
        A.movi(OBJ[k], imm=0)
    A.add(OBJ[15], a=Q1, b=R0)
    A.bz(a=SAMSHO, imm="block_cam")
    for k in range(16):
        A.shli(MV[k], a=OBJ[k], imm=15)
    A.j(imm="block_mv")
    A.here("block_cam")
    matmul(MV, CAM, OBJ, 0)
    A.here("block_mv")
    # the polygon slots double as MAME's `last` (a strip chunk reads the previous polygon's
    # vertices 0 and 2 and face in place), so a block starts them as a new Poly(): all zero
    for m in range(3):
        for r_ in VW[m] + VT[m] + VN[m]:
            A.movi(r_, imm=0)
    for r_ in FACE:
        A.movi(r_, imm=0)
    # the world scale: x by scale z, y by y, z by x if flags & 0x40 (MAME's order), else 256
    A.andi(T[0], a=FLAGS, imm=0x40)
    A.movi(T[1], imm=256)
    for k in range(3):
        A.add(SM[k], a=T[1], b=R0)
    A.bz(a=T[0], imm="block_noscale")
    for k, sc in enumerate((SCZ, SCY, SCX)):
        A.add(SM[k], a=sc, b=R0)
    A.here("block_noscale")
    # the palette state's bits, if flags & 0x100
    A.movi(PALBITS, imm=0)
    A.andi(T[0], a=FLAGS, imm=0x100)
    A.bz(a=T[0], imm="block_nopal")
    A.shri(PALBITS, a=PALST, imm=8)
    A.andi(PALBITS, a=PALBITS, imm=0x3F)
    A.shli(PALBITS, a=PALBITS, imm=7)
    A.here("block_nopal")
    # the texture scroll, if flags & 0x80
    A.movi(ASX, imm=0)
    A.movi(ASY, imm=0)
    A.andi(T[0], a=FLAGS, imm=0x80)
    A.bz(a=T[0], imm="block_noscroll")
    A.andi(ASX, a=SCRX, imm=0x3FFF)
    A.shri(ASX, a=ASX, imm=5)
    A.andi(ASY, a=SCRY, imm=0x3FFF)
    A.shri(ASY, a=ASY, imm=5)
    A.here("block_noscroll")
    # off = pk2 << 16 | pk3; the header at off * 3, 11 words
    A.shli(T[0], a=PK[2], imm=16)
    A.emit("OR", T[0], T[0], PK[3], 0)
    A.shli(T[1], a=T[0], imm=1)
    A.add(T[0], a=T[0], b=T[1])
    A.bge(a=T[0], b=VLEN, imm="block_ret")
    A.vseek(a=T[0])
    for k in range(11):
        A.vrd(HDR[k])
    A.shli(T[2], a=HDR[2], imm=16)                   # megaoff << 16
    for k, h in enumerate((0, 1, 3, 4)):
        A.emit("OR", CHADDR[k], HDR[h], T[2], 0)
        A.shli(T[3], a=CHADDR[k], imm=1)
        A.add(CHADDR[k], a=CHADDR[k], b=T[3])        # * 3
    for k, h in enumerate((6, 7, 9, 10)):
        A.add(CHSIZE[k], a=HDR[h], b=R0)
    for k in range(4):
        A.vseek(a=CHADDR[k])
        A.movi(CI, imm=0)
        A.here(f"chunk{k}_loop")
        A.bge(a=CI, b=CHSIZE[k], imm=f"chunk{k}_done")
        A.jal(imm="poly")                            # T[0] = 1: the list stops
        A.bnz(a=T[0], imm=f"chunk{k}_done")
        A.addi(CI, a=CI, imm=1)
        A.j(imm=f"chunk{k}_loop")
        A.here(f"chunk{k}_done")
    A.here("block_ret")
    A.ret()

    def std(m):
        """recoverStandardVerts: world (times the block's scale), a skipped word, tex. The colour
        index (the first tex word >> 5) is taken always; only a flat polygon uses it."""
        for k in range(3):
            A.vrds(VW[m][k])
        A.vrd(T[3])
        A.vrd(T[4])
        A.sext16(VT[m][0], a=T[4])
        A.shri(CIDX, a=T[4], imm=5)
        A.vrds(VT[m][1])
        for k in range(3):
            A.mul(a=VW[m][k], b=SM[k])
            A.st(VW[m][k], imm=0)
        A.add(VW[m][3], a=WONE, b=R0)

    def rd3(dst):
        for k in range(3):
            A.vrds(dst[k])

    def copy(dst, src):
        for d, s_ in zip(dst, src):
            A.add(d, a=s_, b=R0)

    # ---- poly: one polygon of the current chunk list. Laid out so the usual case (chunk type 5,
    # visible, lit, unclipped, one triangle) falls through from start to end; returns T[0] = 1
    # when the list stops.
    A.here("poly")
    A.vrd(T[1])
    A.andi(T[2], a=T[1], imm=0xFF00 - 0x10000)
    A.andi(CN, a=T[1], imm=0xFF)                     # ctype; between the test and its branch
    A.bnz(a=T[2], imm="poly_stop")
    A.vrd(W1)
    A.vrd(W2)
    A.shri(T[3], a=W1, imm=15)                       # flat: not (w1 & 0x8000)
    A.andi(T[3], a=T[3], imm=1)
    A.sub(FLAT, a=ONE, b=T[3])
    A.andi(PAL, a=W1, imm=0x0FF0)                    # ((w1 & 0x0FF0) >> 4) << 3 | palette state
    A.shri(PAL, a=PAL, imm=1)
    A.emit("OR", PAL, PAL, PALBITS, 0)
    A.bne(a=CN, b=KI[5], imm="ct_other")
    A.here("ct_full")
    for m in range(3):
        std(m)
        rd3(VN[m])
    rd3(FACE)
    A.here("poly_have")

    # culls: eye of vertex 0 (Q26) and the face normal (Q26); back face if flags & 0x10
    A.andi(T[0], a=FLAGS, imm=0x10)                 # ahead of its branch
    vm(EYE0, MV, VW[0], 4, 27, comps=range(3))
    vm(FNRM, MV, FACE, 3, 19, comps=range(3))
    A.bz(a=T[0], imm="cull_front")
    A.mul(a=EYE0[0], b=FNRM[0])
    A.mac(a=EYE0[1], b=FNRM[1])
    A.mac(a=EYE0[2], b=FNRM[2])
    A.baccnn(imm="poly_hidden")
    A.here("cull_front")
    A.bgtz(a=EYE0[2], imm="poly_hidden")

    # lighting (flags & 8, strength > 0, a non-zero light vector)
    A.andi(T[0], a=FLAGS, imm=0x08)                 # ahead of its branch
    for k in range(3):
        A.movi(LIGHT[k], imm=0)
    A.bz(a=T[0], imm="light_done")
    A.bltz(a=LST, imm="light_done")
    A.bz(a=LST, imm="light_done")
    A.bz(a=LVOK, imm="light_done")
    for vi in range(3):
        nxt = f"light_v{vi}_done"
        for i in range(3):                           # tn = round(obj3x3 . normal, 14): Q16
            A.mul(a=VN[vi][0], b=OBJ[i])
            A.mac(a=VN[vi][1], b=OBJ[4 + i])
            A.mac(a=VN[vi][2], b=OBJ[8 + i])
            A.st(TN[i], imm=14)
        A.mul(a=TN[0], b=TN[0])
        A.mac(a=TN[1], b=TN[1])
        A.mac(a=TN[2], b=TN[2])
        A.st(RSQ_IN, imm=0)
        A.lda(a=R0, imm=0)
        A.msb(a=TN[0], b=LVN[0])
        A.msb(a=TN[1], b=LVN[1])
        A.msb(a=TN[2], b=LVN[2])
        A.st(T[6], imm=0)                            # dot, Q32
        # 1/length: 1 - (n - 1) / 2 within 1/128 of 1.0 (geom_int.rsq_normal), else rsq. Its
        # operands come first, so neither the tests nor its compare wait on the one before.
        far = f"light_v{vi}_far"
        have = f"light_v{vi}_have"
        A.sub(T[7], a=RSQ_IN, b=TWO32)
        A.abs(T[8], a=T[7])
        A.bz(a=RSQ_IN, imm=nxt)
        A.bltz(a=T[6], imm=nxt)
        A.bz(a=T[6], imm=nxt)
        A.bge(a=T[8], b=TWO25, imm=far)
        A.lda(a=T[7], imm=0)
        A.st(T[8], imm=9)
        A.sub(RSQ_Y, a=TWO24, b=T[8])
        A.movi(RSQ_S, imm=40)
        A.here(have)
        A.addi(T[7], a=RSQ_S, imm=-8)
        A.mul(a=T[6], b=RSQ_Y)
        A.stv(T[8], b=T[7], imm=0)                   # cos, Q24
        A.mul(a=T[8], b=LST)
        A.st(T[8], imm=17)
        A.min(LIGHT[vi], a=T[8], b=LCLAMP)
        A.here(nxt)
    A.here("light_done")

    # eye and clip per vertex, into the pool: x, y, z, w (Q24), u, v (Q23), light (Q8). The eye's w
    # is 1.0 (Q26): the camera's and object's fourth rows are 0, 0, 0, 1 and the world's w 1.0; the
    # projection's entries other than 0, 5, 8-11, 14, 15 are 0 (a packet's and clear's alike).
    for m in range(3):
        if m == 0:
            copy(EYE[:3], EYE0)                      # the cull's
        else:
            vm(EYE, MV, VW[m], 4, 27, comps=range(3))
        base = POOL[7 * m:7 * m + 7]
        for dst, (e1, p1), (e2, p2) in ((0, (0, 0), (2, 8)), (1, (1, 5), (2, 9))):
            A.mul(a=EYE[e1], b=PROJ[p1])
            A.mac(a=EYE[e2], b=PROJ[p2])
            A.st(base[dst], imm=22)
        for dst, p1, p2 in ((2, 10, 14), (3, 11, 15)):
            A.mul(a=EYE[2], b=PROJ[p1])
            A.ada(a=PROJ[p2], imm=26)
            A.st(base[dst], imm=22)
        A.shli(base[4], a=VT[m][0], imm=8)
        A.shli(base[5], a=VT[m][1], imm=8)
        A.add(base[6], a=LIGHT[m], b=R0)
    A.movi(NA, imm=3)
    A.movi(CLIPPED, imm=0)
    # every vertex inside every plane: no clipping. The magnitudes first, so no compare waits on
    # the ABS before it.
    for m in range(3):
        x, y, z, w = POOL[7 * m:7 * m + 4]
        for k, c in enumerate((x, y, z)):
            A.abs(T[k], a=c)
        A.blt(a=w, b=C17, imm="clip_slow")
        for k in range(3):
            A.blt(a=w, b=T[k], imm="clip_slow")
    A.here("out_done")

    # the attributes (Pixel.scala Attr): flat, blend, 4bpp, texture index, sub-page, h and v
    # page offsets, palette (a flat polygon's colour), scroll x and y, wrap exponents
    A.aout(0, a=FLAT)
    A.shri(T[0], a=W1, imm=14)
    A.andi(T[0], a=T[0], imm=1)
    A.aout(1, a=T[0])
    A.shri(T[0], a=W1, imm=12)
    A.andi(T[0], a=T[0], imm=1)
    A.aout(2, a=T[0])
    A.andi(T[5], a=W1, imm=15)
    A.aout(3, a=T[5])
    A.shri(T[0], a=W2, imm=14)
    A.andi(T[0], a=T[0], imm=3)
    A.aout(4, a=T[0])
    A.shri(T[0], a=W2, imm=7)
    A.andi(T[0], a=T[0], imm=0x7F)
    A.aout(5, a=T[0])
    A.andi(T[0], a=W2, imm=0x7F)
    A.aout(6, a=T[0])
    A.bnz(a=FLAT, imm="attr_flat")
    A.aout(7, a=PAL)
    A.here("attr_pal")
    A.aout(8, a=ASX)
    A.aout(9, a=ASY)
    A.movi(T[3], imm=31)
    A.add(T[2], a=T[5], b=T[5])
    A.wrap(T[0], a=T[2])
    A.min(T[0], a=T[0], b=T[3])
    A.aout(10, a=T[0])
    A.addi(T[2], a=T[2], imm=1)
    A.wrap(T[0], a=T[2])
    A.min(T[0], a=T[0], b=T[3])
    A.aout(11, a=T[0])

    # the polygon to the back engine: the count, the attributes, then each vertex, w first
    A.put(a=NA)
    A.puta(imm=0)
    A.puta(imm=1)
    A.bnz(a=CLIPPED, imm="send_list")
    for m in range(3):
        for c in SENT:
            A.put(a=POOL[7 * m + c])
    A.movi(T[0], imm=0)
    A.ret()
    A.here("send_list")
    A.movi(RI, imm=0)
    A.here("send_loop")
    A.ldx(IP, a=PA, b=RI)
    A.addi(RI, a=RI, imm=1)
    for c in SENT:
        A.ldx(T[1], a=IP, b=KI[c])
        A.put(a=T[1])
    A.blt(a=RI, b=NA, imm="send_loop")
    A.movi(T[0], imm=0)
    A.ret()

    # ---- the rest of poly, off the usual path ------------------------------------------------------
    A.here("poly_hidden")
    A.movi(T[0], imm=0)
    A.ret()
    A.here("poly_stop")
    A.movi(T[0], imm=1)                              # MAME re-reads the same word: the list ends
    A.ret()

    A.here("attr_flat")
    A.add(T[0], a=PAL, b=CIDX)
    A.andi(T[0], a=T[0], imm=0x7FFF)
    A.aout(7, a=T[0])
    A.j(imm="attr_pal")

    for vi in range(3):
        A.here(f"light_v{vi}_far")
        A.jal(imm="rsq")
        A.j(imm=f"light_v{vi}_have")

    A.here("ct_other")
    beqi(CN, 0x0F, "ct_full")
    for ct in (0x04, 0x0E, 0x24, 0x2E):
        beqi(CN, ct, "ct_flatn")
    for ct in (0x87, 0x97, 0xD7, 0xC7):
        beqi(CN, ct, "ct_strip")
    for ct in (0x86, 0x96, 0xB6, 0xC6, 0xD6):
        beqi(CN, ct, "ct_stripf")
    A.movi(T[0], imm=0)                              # unknown: skipped (docs/HACKS.md)
    A.ret()

    A.here("ct_flatn")
    for m in range(3):
        std(m)
    rd3(FACE)
    for m in range(3):
        copy(VN[m], FACE)
    A.j(imm="poly_have")

    A.here("ct_strip")                              # v1 = last v0, v2 = last v2 (in place)
    copy(VW[1], VW[0])
    copy(VT[1], VT[0])
    copy(VN[1], VN[0])
    std(0)
    rd3(VN[0])
    rd3(FACE)
    A.j(imm="poly_have")

    A.here("ct_stripf")                             # and normal 0 = face = last face (in place)
    copy(VW[1], VW[0])
    copy(VT[1], VT[0])
    copy(VN[1], VN[0])
    std(0)
    copy(VN[0], FACE)
    for k in range(3):
        A.vrd(T[k])
    A.j(imm="poly_have")

    # The clipper (geom_int._clip_all): seven planes in turn, f >= 0 inside, f = w - 17 for the first,
    # then w + x, w - x, w + y, w - y, w + z, w - z.
    #
    # A plane is worked only if one of the polygon's own three vertices has f < 8. A vertex the
    # clipper makes lies between two others but for the rounding of its w and its coordinate, half a
    # unit each, so each of the seven planes can take 1 off an f at most: with f >= 8 at all three,
    # f >= 0 at every vertex there will be, and clip() would copy the list. The same way f < -8 at
    # all three leaves nothing.
    A.here("clip_slow")
    A.movi(CLIPPED, imm=1)
    for m in range(3):
        A.movi(LA[m], imm=POOL[7 * m])
        A.addi(TW[m], a=POOL[7 * m + 3], imm=-8)
    A.movi(FREE, imm=POOL[21])
    A.movi(PA, imm=LA[0])
    A.movi(PB, imm=LB[0])
    planes = [None] + [(ax, sg) for ax in range(3) for sg in (0, 1)]    # the axis; 0: w + c, 1: w - c

    for p, pl in enumerate(planes):
        for m in range(3):
            if pl is None:
                A.addi(TG[m], a=TW[m], imm=-gi_W_MIN)
            elif pl[1] == 0:
                A.add(TG[m], a=TW[m], b=POOL[7 * m + pl[0]])
            else:
                A.sub(TG[m], a=TW[m], b=POOL[7 * m + pl[0]])
        A.emit("OR", T[3], TG[0], TG[1], 0)
        A.emit("OR", T[3], T[3], TG[2], 0)
        A.bltz(a=T[3], imm=f"plane{p}_out")
        A.here(f"plane{p}_next")
    A.movi(T[0], imm=3)
    A.bge(a=NA, b=T[0], imm="out_done")              # else nothing left (or a line)
    A.j(imm="poly_hidden")
    for p, pl in enumerate(planes):
        A.here(f"plane{p}_out")
        for m in range(3):
            A.addi(TG[m], a=TG[m], imm=16)
        A.emit("AND", T[3], TG[0], TG[1], 0)
        A.emit("AND", T[3], T[3], TG[2], 0)
        if pl is not None:
            A.movi(PAX, imm=pl[0])
        A.bltz(a=T[3], imm="poly_hidden")
        A.jal(imm="plane_w" if pl is None else ("plane_plus", "plane_minus")[pl[1]])
        A.bz(a=NA, imm="poly_hidden")
        A.j(imm=f"plane{p}_next")

    # one plane: list A clipped into list B, and the two exchanged. IP, FI the vertex and its f; PP, FP
    # the one before (the last, at the start).
    for kind in ("plane_w", "plane_plus", "plane_minus"):
        def dist(dst, ptr):
            A.ldx(T[3], a=ptr, b=KI[3])
            if kind == "plane_w":
                A.sub(dst, a=T[3], b=C17)
            else:
                A.ldx(T[4], a=ptr, b=PAX)
                A.emit("ADD" if kind == "plane_plus" else "SUB", dst, T[3], T[4], 0)
        A.here(kind)
        A.movi(RI, imm=0)
        A.movi(NB, imm=0)
        A.addi(T[1], a=NA, imm=-1)
        A.ldx(PP, a=PA, b=T[1])
        dist(FP, PP)
        A.here(kind + "_loop")
        A.ldx(IP, a=PA, b=RI)
        dist(FI, IP)
        A.addi(RI, a=RI, imm=1)
        A.bltz(a=FI, imm=kind + "_outside")
        A.bltz(a=FP, imm=kind + "_cross")
        A.here(kind + "_in")
        A.stx(IP, a=PB, b=NB)
        A.addi(NB, a=NB, imm=1)
        A.here(kind + "_next")
        A.add(PP, a=IP, b=R0)
        A.add(FP, a=FI, b=R0)
        A.blt(a=RI, b=NA, imm=kind + "_loop")
        A.add(T[0], a=PA, b=R0)
        A.add(PA, a=PB, b=R0)
        A.add(PB, a=T[0], b=R0)
        A.add(NA, a=NB, b=R0)
        A.ret()
        A.here(kind + "_outside")
        A.bltz(a=FP, imm=kind + "_next")             # both out
        A.here(kind + "_cross")
        # t = rdiv(|fp| << 12, |fp - fi|): (2 |fp| 2^12 + |fp - fi|) / (2 |fp - fi|)
        A.abs(T[5], a=FP)
        A.sub(T[6], a=FP, b=FI)
        A.abs(DEN, a=T[6])
        A.lda(a=T[5], imm=13)
        A.add(D2, a=DEN, b=DEN)
        A.ada(a=DEN, imm=0)
        A.div(b=D2, imm=14)
        A.jal(imm="lerp")
        A.stx(FREE, a=PB, b=NB)
        A.addi(NB, a=NB, imm=1)
        A.addi(FREE, a=FREE, imm=7)
        A.bltz(a=FI, imm=kind + "_next")
        A.j(imm=kind + "_in")

    # the new vertex: prev + (i - prev) t, rounded, at FREE
    A.here("lerp")
    for k in range(7):
        A.ldx(CA[k], a=PP, b=KI[k])
        A.ldx(CD[k], a=IP, b=KI[k])
    for k in range(7):
        A.sub(CD[k], a=CD[k], b=CA[k])
    A.divr(TT)
    for k in range(7):
        A.mul(a=CD[k], b=TT)
        A.st(CD[k], imm=12)
    for k in range(7):
        A.add(CD[k], a=CD[k], b=CA[k])
    for k in range(7):
        A.stx(CD[k], a=FREE, b=KI[k])
    A.ret()

    # ---- subroutines -------------------------------------------------------------------------------
    # rsq: RSQ_IN > 0 -> RSQ_Y, RSQ_S (geom_int.rsq); uses T[9..11] only
    A.here("rsq")
    A.log2(T[9], a=RSQ_IN)
    A.addi(T[9], a=T[9], imm=-30)
    A.shri(T[9], a=T[9], imm=1)
    A.shli(T[9], a=T[9], imm=1)                      # k, even, floor
    A.sub(T[10], a=R0, b=T[9])
    A.shlv(T[10], a=RSQ_IN, b=T[10])                 # nn in [2^30, 2^32)
    A.shri(T[11], a=T[10], imm=24)
    A.trsq(RSQ_Y, a=T[11])                           # y0
    A.mul(a=T[10], b=RSQ_Y)
    A.stf(T[11], imm=13)
    A.mul(a=T[11], b=RSQ_Y)
    A.stf(T[11], imm=17)                             # t
    A.sub(T[11], a=THREE32, b=T[11])
    A.mul(a=RSQ_Y, b=T[11])
    A.stf(RSQ_Y, imm=33)
    A.shri(T[9], a=T[9], imm=1)
    A.addi(RSQ_S, a=T[9], imm=31)
    A.ret()

    code = A.assemble()
    return code, entries, A.reg_names


# the order a vertex crosses the link in: w first, for its reciprocal to start on
SENT = (3, 0, 1, 2, 4, 5, 6)


def back_program():
    A = Asm()
    R = A.reg
    movi = helpers(A)
    L = A.label
    R0 = 0
    ONE, TWO33, TWO32, ONE41, C27, Y512 = (
        R(n) for n in ("one", "two33", "two32", "one41", "c27", "y512"))
    KI = [0] + R("kidx", 6)                          # constants 0-6, LDX's field index (R0 is 0)
    ADDR = R("addr", 3)                              # of OUT's first three vertices
    NA, OI, OB, JB, LEFT = R("na"), R("oi"), R("ob"), R("jb"), R("left")
    T10, T11 = R("t10"), R("t11")
    W, X, Y, Z, U, V, LL = R("vin", 7)
    RCP_R, RCP_SH = R("rcp_r"), R("rcp_sh")
    OUT = R("out", 70)                               # per vertex: x, y, z, 1/w, light/w, u/w, v/w
    OUTS = R("outs", 7)
    # setup: the record G (22 words, EMIT's order), then its temporaries
    G = R("rec", 22)
    S_SA, S_SB, S_SC, S_YA, S_YB, S_YC = R("s_v", 6)
    S_PB, S_PC = R("s_pb", 5), R("s_pc", 5)
    S_DX21, S_DX31, S_DY21, S_DY31 = R("s_d", 4)
    S_DP2, S_DP3 = R("s_dp2", 5), R("s_dp3", 5)
    S_DET, S_MAG, S_E, S_DN, S_RR, S_NEGF, S_SWT = R("s_t", 7)
    S_RWM, S_SH, S_HALF = R("s_s", 3)
    S_HI, S_LO = R("s_hi", 10), R("s_lo", 10)

    entries = {"init": 0}
    A.here("init")
    movi(ONE, 1)
    for k in range(1, 7):
        A.movi(KI[k], imm=k)
    for k in range(3):
        A.movi(ADDR[k], imm=OUT[7 * k])
    A.movi(C27, imm=27)
    movi(Y512, 512 << 12)
    movi(TWO33, 1 << 33)
    movi(TWO32, 1 << 32)
    movi(ONE41, 1 << 41)

    def vertex(o):
        """One vertex off the link into o[0..6]: x, y, z, 1/w, light/w, u/w, v/w. 1/w = r / 2^(21 + e)
        (geom_int.rcp) in RCP_R, RCP_SH; the link's other words are read where a store's result is
        waited for."""
        A.get(W)
        A.log2(T10, a=W)
        A.norm(T11, a=W, imm=20)                     # wn
        A.addi(RCP_SH, a=T10, imm=21)
        A.shri(T10, a=T11, imm=10)
        A.andi(T10, a=T10, imm=1023)
        A.trcp(RCP_R, a=T10)                         # y0
        A.mul(a=T11, b=RCP_R)
        A.stf(T11, imm=0)
        A.get(X)
        A.get(Y)
        A.sub(T11, a=TWO33, b=T11)
        A.mul(a=RCP_R, b=T11)
        A.stf(RCP_R, imm=23)
        A.get(Z)
        A.get(U)
        A.get(V)
        A.get(LL)
        for f, src, sh in ((0, X, -20), (1, Y, -20), (2, Z, -27)):
            A.mul(a=src, b=RCP_R)
            A.adav(a=ONE, b=RCP_SH)
            A.stv(o[f], b=RCP_SH, imm=sh)
        A.lda(a=RCP_R, imm=0)
        A.stv(o[3], b=RCP_SH, imm=-50)
        A.sub(o[1], a=Y512, b=o[1])
        for f, src, sh in ((4, LL, -24), (5, U, -25), (6, V, -25)):
            A.mul(a=src, b=RCP_R)
            A.stv(o[f], b=RCP_SH, imm=sh)

    # ---- the loop: a polygon ------------------------------------------------------------------------
    A.here("loop")
    A.get(NA, imm=1)                                 # 1: where the engine is idle
    A.geta(imm=0)
    A.geta(imm=1)
    for m in range(3):
        vertex(OUT[7 * m:7 * m + 7])
    # the fan: (0, j, j + 1)
    A.addi(LEFT, a=NA, imm=-3)                       # the triangles after the first
    for d, a in ((S_SA, 0), (S_SB, 1), (S_SC, 2)):
        A.add(d, a=ADDR[a], b=R0)
    A.bnz(a=LEFT, imm="more")

    # ---- setup: the triangle S_SA, S_SB, S_SC (vertex record addresses, fan order) to the rasteriser -------
    # geo_engine.setup_record is the definition; this is the rasteriser's old gradient unit
    # (Gradients.scala) in microcode.
    A.here("setup")
    for sp, yp in ((S_SA, S_YA), (S_SB, S_YB), (S_SC, S_YC)):
        A.ldx(yp, a=sp, b=KI[1])

    def swap(p, q, yp, yq):
        skip = L()
        A.bge(a=yq, b=yp, imm=skip)                  # stable: only a strictly lower y moves up
        for u, v in ((yp, yq), (p, q)):
            A.add(S_SWT, a=u, b=R0)
            A.add(u, a=v, b=R0)
            A.add(v, a=S_SWT, b=R0)
        A.here(skip)
    swap(S_SA, S_SB, S_YA, S_YB)
    swap(S_SB, S_SC, S_YB, S_YC)
    swap(S_SA, S_SB, S_YA, S_YB)

    for n, (sp, yp) in enumerate(((S_SA, S_YA), (S_SB, S_YB), (S_SC, S_YC))):
        A.ldx(G[2 * n], a=sp, b=KI[0])
        A.add(G[2 * n + 1], a=yp, b=R0)
    for k in range(5):
        A.ldx(G[7 + k], a=S_SA, b=KI[2 + k])
        A.ldx(S_PB[k], a=S_SB, b=KI[2 + k])
        A.ldx(S_PC[k], a=S_SC, b=KI[2 + k])
    # a triangle at the camera: 1/w, light/w, u/w and v/w scaled together (geo_engine.near_scaled),
    # out of line at setup_scale
    A.max(S_RWM, a=G[8], b=S_PB[1])
    A.max(S_RWM, a=S_RWM, b=S_PC[1])
    A.sub(S_DX21, a=G[2], b=G[0])                    # ahead of the test's branch
    A.bge(a=S_RWM, b=TWO32, imm="setup_scale")
    A.here("setup_scaled")
    A.sub(S_DX31, a=G[4], b=G[0])
    A.sub(S_DY21, a=G[3], b=G[1])
    A.sub(S_DY31, a=G[5], b=G[1])
    A.mul(a=S_DX21, b=S_DY31)
    A.msb(a=S_DX31, b=S_DY21)
    A.stf(S_DET, imm=0)
    for k in range(5):
        A.sub(S_DP2[k], a=S_PB[k], b=G[7 + k])
        A.sub(S_DP3[k], a=S_PC[k], b=G[7 + k])
    A.movi(G[6], imm=0)
    A.bz(a=S_DET, imm="next_tri")                    # nothing drawn
    A.bgez(a=S_DET, imm="setup_pos")
    A.movi(G[6], imm=1)
    A.here("setup_pos")
    # 1/|det| = r / 2^(21 + e): its top 21 bits dn, r = floor(2^41 / dn). The divide runs beside
    # the numerators.
    A.abs(S_MAG, a=S_DET)
    A.log2(S_E, a=S_MAG)
    A.norm(S_DN, a=S_MAG, imm=20)
    A.lda(a=ONE41, imm=0)
    A.div(b=S_DN, imm=22)

    # each gradient: n r rounded half up by e + 9. n (the numerator, to 64 bits) is split at bit 35
    # so both products fit the multiplier: n = hi 2^35 + lo, 0 <= lo < 2^35. With e <= 26, n r
    # itself fits the accumulator (under 2^70 for gradients under 2^35); above, the sum is taken
    # as floor(n r / 2^35), which rounds the same: floor(floor(x / 2^35) / 2^k) = floor(x / 2^(35 + k)).
    outs = []
    for k in range(5):
        for (a1, b1), (a2, b2), out in (
                ((S_DP2[k], S_DY31), (S_DP3[k], S_DY21), G[12 + k]),    # nx = dp2 dy31 - dp3 dy21
                ((S_DP3[k], S_DX21), (S_DP2[k], S_DX31), G[17 + k])):   # ny = dp3 dx21 - dp2 dx31
            n = len(outs)
            A.mul(a=a1, b=b1)
            A.msb(a=a2, b=b2)
            A.stf(S_HI[n], imm=35)
            A.stlo(S_LO[n], imm=35)
            outs.append(out)
    A.divr(S_RR)
    A.bge(a=S_E, b=C27, imm="setup_big")
    for n, out in enumerate(outs):
        A.mul(a=S_HI[n], b=S_RR)
        A.ashl(imm=35)
        A.mac(a=S_LO[n], b=S_RR)
        A.stvw(out, b=S_E, imm=9)
    A.here("setup_sign")
    A.bz(a=G[6], imm="setup_emit")
    for k in range(10):
        A.sub(G[12 + k], a=R0, b=G[12 + k])
    A.here("setup_emit")
    A.emit("EMIT", a=G[0])
    A.here("next_tri")
    A.bz(a=LEFT, imm="loop")
    A.addi(LEFT, a=LEFT, imm=-1)
    A.addi(JB, a=JB, imm=7)
    A.add(S_SA, a=ADDR[0], b=R0)
    A.add(S_SB, a=JB, b=R0)
    A.addi(S_SC, a=JB, imm=7)
    A.j(imm="setup")

    A.here("setup_big")
    for n, out in enumerate(outs):
        A.mul(a=S_LO[n], b=S_RR)
        A.ashl(imm=-35)
        A.mac(a=S_HI[n], b=S_RR)
        A.stvw(out, b=S_E, imm=9 - 35)
    A.j(imm="setup_sign")

    # s = 1/w's top bit - 31 (at least 1), each value (v + 2^(s - 1)) >> s
    A.here("setup_scale")
    A.log2(S_SH, a=S_RWM)
    A.addi(S_SH, a=S_SH, imm=-31)
    A.addi(S_HALF, a=S_SH, imm=-1)
    A.shlv(S_HALF, a=ONE, b=S_HALF)
    A.sub(S_SH, a=R0, b=S_SH)                        # SHLV shifts right by a negative count
    for k in range(1, 5):
        for r in (G[7 + k], S_PB[k], S_PC[k]):
            A.add(r, a=r, b=S_HALF)
            A.shlv(r, a=r, b=S_SH)
    A.j(imm="setup_scaled")

    # vertices 3 on, by address
    A.here("more")
    A.add(JB, a=ADDR[1], b=R0)
    A.movi(OI, imm=3)
    A.addi(OB, a=ADDR[2], imm=7)
    A.here("more_loop")
    vertex(OUTS)
    for f in range(7):
        A.stx(OUTS[f], a=OB, b=KI[f])
    A.addi(OI, a=OI, imm=1)
    A.addi(OB, a=OB, imm=7)
    A.blt(a=OI, b=NA, imm="more_loop")
    A.j(imm="setup")
    code = A.assemble()
    return code, entries, A.reg_names


gi_W_MIN = 17


def export(out_dir):
    """The assembled microcode and tables for rtl/3d/hng64_geo.sv, into out_dir (rtl/3d):
    hng64_geo_front.hex (2,048 words) and hng64_geo_back.hex (512), 49 bits a line (op 6 | d 9 | a 9
    | b 9 | imm 16, from the top), zero after the program; hng64_geo_rsq.hex and hng64_geo_rcp.hex,
    the tables; hng64_geo_ucode_pkg.sv, the entry points, the registers the glue sets and the immediate
    shifts each program uses."""
    import geom_int as gi
    from geo_engine import OP
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    code, entries, regs = program()
    back = back_program()[0]
    for name, prog, size in (("front", code, 2048), ("back", back, 512)):
        assert len(prog) <= size, f"{name}: {len(prog)} words, over {size}"
        with open(out / f"hng64_geo_{name}.hex", "w", newline="\n") as f:
            for op, d, a, b, i in prog:
                w = (OP[op] << 43) | (d << 34) | (a << 25) | (b << 16) | (i & 0xFFFF)
                f.write(f"{w:013x}\n")
            for _ in range(size - len(prog)):
                f.write(f"{0:013x}\n")
    with open(out / "hng64_geo_rsq.hex", "w", newline="\n") as f:
        for k in range(256):
            f.write(f"{gi._RSQ_TABLE.get(k, 0):05x}\n")
    with open(out / "hng64_geo_rcp.hex", "w", newline="\n") as f:
        for v in gi._RCP_TABLE:
            f.write(f"{v:03x}\n")
    with open(out / "hng64_geo_ucode_pkg.sv", "w", newline="\n") as f:
        f.write("// SPDX-License-Identifier: GPL-3.0-or-later\n//\n")
        f.write("// GENERATED by scripts/geo_ucode.py --export; edit that, not this.\n//\n")
        f.write(f"// The geometry microcode's entry points and the registers the glue writes"
                f" (front {len(code)}\n// words, back {len(back)}).\n\n")
        f.write("package hng64_geo_ucode_pkg;\n")
        for k in ("init", "clear", "upload"):
            f.write(f"    localparam int GEO_ENTRY_{k.upper()} = {entries[k]};\n")
        for k in ("samsho", "vlen"):
            f.write(f"    localparam int GEO_REG_{k.upper()} = {regs[k]};\n")
        # the immediate shifts each program uses: the engine picks among these, each a wiring
        f.write("    // ASHL's, SHLI's and SHRI's amounts in each program: 8-bit fields, the first lowest\n")
        for name, prog in (("front", code), ("back", back)):
            for op in ("ASHL", "SHLI", "SHRI"):
                ks = sorted({i for o, _, _, _, i in prog if o == op})
                assert len(ks) <= 16, f"{name}: {len(ks)} {op} amounts, over 16"
                assert all(-128 < k < 128 if op == "ASHL" else 0 <= k < 64 for k in ks), f"{name}: {op} {ks}"
                bits = "".join(f"{k & 0xFF:02x}" for k in reversed(ks + [0] * (16 - len(ks))))
                f.write(f"    localparam int GEO_{op}_N_{name.upper()} = {len(ks)};\n")
                f.write(f"    localparam logic [127:0] GEO_{op}_{name.upper()} = 128'h{bits};    // {ks}\n")
        f.write("endpackage\n")
    return len(code), len(back)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--export"]:
        print(export(sys.argv[2]), "words")
