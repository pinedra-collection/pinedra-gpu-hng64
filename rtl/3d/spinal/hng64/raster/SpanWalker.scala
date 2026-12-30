// SPDX-License-Identifier: CERN-OHL-W-2.0
// From SpinalVoodoo by fayalalebrun, https://github.com/fayalalebrun/SpinalVoodoo, src/voodoo/raster/SpanWalker.scala
// at commit 28d1435. Modified for this core from 2026-10-01 on: edges only, up to four pixels a step, one bug fixed.
// Source location of this version: https://github.com/pinedra-collection/pinedra-gpu-hng64
// Licence: rtl/3d/LICENSE.CERN-OHL-W-2.0. All changes: rtl/3d/PROVENANCE.md.
package hng64.raster

import spinal.core._
import spinal.lib._

/** Finds each row's covered span by walking pixel centres and testing the three edge values, as
  * SpinalVoodoo's `voodoo.raster.SpanWalker` (PROVENANCE.md), state for state. A pixel is inside
  * when all three edge values are >= 0 (the setup has applied the top-left rule).
  *
  * The parameters are not walked: SpanParams gives each span its start from the triangle's.
  *
  * HNG64's differences: positions are integer pixels (SpinalVoodoo keeps them in 12.4 with a zero
  * fraction); the parameters are HNG64's five; the clip is always MAME's 513 columns by 512 rows
  * (the span's x is 9 bits out, so column 512 is written to column 0, as MAME_KLUDGES logs); the
  * walk stops at the buffer's last row rather than the triangle's.
  */
case class SpanWalker(c: RasterConfig, nLook: Int = 4) extends Component {
  val io = new Bundle {
    val i = slave(Stream(TriangleSetup.Output(c)))
    val o = master(Stream(SpanWalker.Walk()))
    val drained = in Bool ()                         // SpanParams is through with this triangle's spans
    val busy = out Bool ()
  }

  object W extends SpinalEnum {
    val Idle, Decide, RecoverLeft, SearchRightToEnter, SearchLeftToExit, SearchRightToExit,
        EmitSpan, AdvanceRow = newElement()
  }

  val state = RegInit(W.Idle)
  // the triangle is read where the setup holds it, and let go after its last row: no copy
  val tri = io.i.payload
  // the step down and left, precomputed so the next row's guess is one add: b - a
  val bma = Reg(Vec(SInt(c.edgeBits bits), 3))
  // The row being walked: one register for every cursor below, which are all in it. With a y in each,
  // copied with the rest of the cursor, from AdvanceRow through the probe's selects into probe.y's
  // enable missed clk3d by 0.452 ns (3c3a24a seed 4).
  val rowY = Reg(SInt(c.pixBits bits))
  val rowGuess = Reg(SpanWalker.Cursor(c))
  val probe = Reg(SpanWalker.Cursor(c))
  val probeN = CombInit(probe)                        // what the states set it to; a jump goes over it (below)
  val bookmark = Reg(SpanWalker.Cursor(c))
  val leftEdge = Reg(SpanWalker.Cursor(c))
  val nextRowBase = Reg(SpanWalker.Cursor(c))
  val nextRowLeftBiased = RegInit(False)
  val emitRight = Reg(SInt(c.pixBits bits))
  val firstSpanPending = RegInit(False)
  val recoverFoundInside = RegInit(False)

  io.busy := state =/= W.Idle

  def inside(k: SpanWalker.Cursor): Bool = k.e.map(_ >= 0).reduce(_ && _)

  // the probe's edge values 1 to nLook pixels on in the search's direction, kept beside it (below)
  val ahead = Vec.fill(nLook)(Vec.fill(3)(Reg(SInt(c.edgeBits bits))))
  val aValid = RegInit(False)
  val aRight = Reg(Bool())
  val stepped = False                                 // a search stepped the probe a pixel
  val moved = False                                   // the probe was set otherwise
  val goRight = state === W.SearchRightToEnter || state === W.SearchRightToExit
  val aReady = aValid && aRight === goRight

  // a search's step waits a clock while `ahead` is made for the probe (the search's state then
  // holds, the same as a step later)
  def stepProbe(right: Boolean): Unit = when(aReady) {
    // a pixel on is `ahead`'s first, already added
    probeN.x := (if (right) probe.x + 1 else probe.x - 1)
    probeN.e := ahead(0)
    pInN := inE(ahead(0)); deadLN := deadLOf(ahead(0)); deadRN := deadROf(ahead(0))
    pSN := (if (right) pS + 1 else pS - 1)
    pEN := (if (right) pE + 1 else pE - 1)
    if (right) { pSnegN := pS < -1; pSzeroN := pS === -1; pEnegN := pE < -1 }
    else { pSnegN := pSneg || pSzero; pSzeroN := pS === 1; pEnegN := pE <= 0 }
    stepped := True
  }
  def probeFromBookmark(): Unit = {
    probeN := bookmark; pSN := bS; pEN := bE; moved := True
    pSnegN := bSneg; pSzeroN := bSzero; pEnegN := bEneg
    pInN := bIn; deadLN := bDeadL; deadRN := bDeadR
  }
  def bookmarkFromProbe(): Unit = {
    bookmark := probe; bS := pS; bE := pE
    bSneg := pSneg; bSzero := pSzero; bEneg := pEneg
    bIn := pIn; bDeadL := deadL; bDeadR := deadR
  }

  def step(dst: SpanWalker.Cursor, src: SpanWalker.Cursor, right: Boolean): Unit = {
    dst.x := (if (right) src.x + 1 else src.x - 1)
    for (n <- 0 until 3) {
      val an = tri.a(n).resize(c.edgeBits bits) |<< c.xyFrac
      dst.e(n) := (if (right) src.e(n) + an else src.e(n) - an)
    }
  }

  def stepDown(dst: SpanWalker.Cursor, src: SpanWalker.Cursor): Unit = {
    dst.x := src.x
    for (n <- 0 until 3) dst.e(n) := src.e(n) + (tri.b(n).resize(c.edgeBits bits) |<< c.xyFrac)
  }

  // SpinalVoodoo's clip, enabled, to the buffer. Registered as the triangle is taken (Decide, the
  // state after, does not use it): worked out from the setup's output on every clock, from x0
  // through the clip, the compare with the probe, the next state and the edge values' select it
  // missed clk3d by 0.29 ns (20b5e7d seed 2).
  val visibleStart = Reg(SInt(c.pixBits bits))
  // probe.x - visibleStart and probe.x - visibleEnd, and the bookmark's, kept beside probe.x so its
  // tests against the bounds are a sign or a compare with a small constant: the compares on probe.x
  // missed clk3d by 1.24 ns into probe (3f41ccc seed 1)
  val pS, pE, bS, bE = Reg(SInt(c.pixBits + 1 bits))
  val pSN = CombInit(pS)
  val pEN = CombInit(pE)
  // pS < 0, pS == 0 and pE < 0 in registers of their own, and the bookmark's: set through the same
  // selects as the values, from compares of what those are made from. From pS through its test
  // against 0, the search's step and the probe's select it missed clk3d by 0.19 ns into probe.x
  // (30d5415 seed 4).
  val pSneg, pSzero, pEneg, bSneg, bSzero, bEneg = Reg(Bool())
  val pSnegN = CombInit(pSneg)
  val pSzeroN = CombInit(pSzero)
  val pEnegN = CombInit(pEneg)
  def signsFrom(s: SInt, e: SInt): Unit = {
    pSnegN := s < 0; pSzeroN := s === 0; pEnegN := e < 0
    bSneg := s < 0; bSzero := s === 0; bEneg := e < 0
  }
  val visibleEnd = Reg(SInt(c.pixBits bits))
  val lastRow = Reg(SInt(c.pixBits bits))
  // Whether the row being walked is the last: worked out where nextRowBase is taken, so AdvanceRow
  // and io.i.ready test a register rather than add and compare there. From the row through
  // the add, the compare and pS's select it missed clk3d by 0.134 ns (build_seed2 of the 20261212
  // sys update).
  val lastRowReached = RegInit(False)
  io.i.ready := state === W.AdvanceRow && lastRowReached && io.drained
  // Whether the span is on screen, settled in SearchRightToExit, the only state before EmitSpan: the
  // left edge is not written there and the right end is set as it is left. Compared in EmitSpan, from
  // the row through the test, the span's valid and SpanParams' ready into the walker's state missed
  // clk3d by 0.015 ns (d95afa7 seed 3), and on through the setup's ready by 0.302 (a46ee1d seed 4).
  def visible(right: SInt) = leftEdge.x <= right && right >= 0 && leftEdge.x < c.clipW &&
    rowY >= 0 && rowY < c.clipH
  val emitVisible = Reg(Bool())

  io.o.valid := state === W.EmitSpan && emitVisible
  io.o.payload.x0 := leftEdge.x.resize(9 bits).asUInt
  io.o.payload.x1 := emitRight.resize(9 bits).asUInt
  io.o.payload.y := rowY.resize(9 bits).asUInt

  def nextRow(base: SpanWalker.Cursor, leftBiased: Boolean): Unit = {
    nextRowBase := base
    nextRowLeftBiased := Bool(leftBiased)
    lastRowReached := rowY + 1 >= lastRow
    state := W.AdvanceRow
  }

  def captureVisibleLeftEdgeFromProbe(): Unit = {
    when(pSneg) {
      step(leftEdge, probe, right = true)
    }.otherwise {
      leftEdge := probe
    }
  }

  // No pixel to the left (right) of the probe can be inside: an edge it is outside of only recedes
  // that way. The searches then end at once as they would at the bound, having found nothing.
  // Which edges recede which way is registered as the triangle is taken: from its `a` through the test for 0
  // and the jump into pS it missed clk3d by 0.77 ns (48c4fc5 seed 2).
  val recL, recR = Vec.fill(3)(Reg(Bool()))
  def deadLOf(e: Vec[SInt]): Bool = (0 until 3).map(n => e(n).msb && recL(n)).reduce(_ || _)
  def deadROf(e: Vec[SInt]): Bool = (0 until 3).map(n => e(n).msb && recR(n)).reduce(_ || _)
  // Those two and whether the probe is inside are registers kept with the probe, and the bookmark's with
  // it: set through the same selects as the edge values, from the signs of what those are made from. From
  // an edge value's sign through the inside test and the states' selects it missed clk3d by 0.066 ns into
  // pEneg (3440bae seed 5).
  val pIn, deadL, deadR, bIn, bDeadL, bDeadR = Reg(Bool())
  val emitRightN = (pIn ? visibleEnd | probe.x) - 1
  when(state === W.SearchRightToExit) { emitVisible := visible(emitRightN) }
  assert(!(state === W.EmitSpan && emitVisible =/= visible(emitRight)),
    "SpanWalker: the span's visible register differs from its test", FAILURE)
  val pInN = CombInit(pIn)
  val deadLN = CombInit(deadL)
  val deadRN = CombInit(deadR)

  // k pixels' step of each edge value, k = 1 to nLook, and its negation: the searches' lookahead
  val aK, aKn = Vec.fill(nLook)(Vec.fill(3)(Reg(SInt(c.edgeBits bits))))

  when(state === W.Idle && io.i.valid) {
    for (n <- 0 until 3)
      bma(n) := (io.i.payload.b(n).resize(c.edgeBits bits) - io.i.payload.a(n).resize(c.edgeBits bits)) |<< c.xyFrac
    for (k <- 1 to nLook; n <- 0 until 3) {
      val a1 = io.i.payload.a(n).resize(c.edgeBits bits) |<< c.xyFrac
      val ak = (0 until 3).filter(b => ((k >> b) & 1) == 1).map(b => a1 |<< b).reduce(_ + _)
      aK(k - 1)(n) := ak
      aKn(k - 1)(n) := -ak
    }
    for (n <- 0 until 3) {
      recL(n) := !tri.a(n).msb
      recR(n) := tri.a(n).msb || tri.a(n) === 0
    }
    pInN := inE(io.i.payload.edge); bIn := inE(io.i.payload.edge)
    moved := True
    for (k <- Seq(rowGuess, probeN, bookmark)) {
      k.x := io.i.payload.x0
      k.e := io.i.payload.edge
    }
    rowY := io.i.payload.y0
    visibleStart := Mux(tri.x0 > 0, tri.x0, S(0, c.pixBits bits))
    visibleEnd := Mux(tri.x1 < c.clipW, tri.x1, S(c.clipW, c.pixBits bits))
    // x0 against those two bounds, as the probe starts at x0: the compare and the subtract for each case
    // of the clip side by side. (W.Decide made them from the probe: from probe.x through the subtract,
    // the lookahead's compare and the jump's select into aS it missed clk3d by 0.083 ns, d038273 seed 3.)
    val x0w = tri.x0.resize(c.pixBits + 1 bits)
    val iS = Mux(tri.x0 > 0, S(0, c.pixBits + 1 bits), x0w)
    val endIn = tri.x1 < c.clipW
    val iE = Mux(endIn, x0w - tri.x1.resize(c.pixBits + 1 bits), x0w - S(c.clipW, c.pixBits + 1 bits))
    pSN := iS; pEN := iE; bS := iS; bE := iE
    pSnegN := tri.x0.msb; pSzeroN := !tri.x0.msb; pEnegN := Mux(endIn, tri.x0 < tri.x1, tri.x0 < c.clipW)
    bSneg := tri.x0.msb; bSzero := !tri.x0.msb; bEneg := Mux(endIn, tri.x0 < tri.x1, tri.x0 < c.clipW)
    lastRow := Mux(tri.y1 < c.clipH, tri.y1, S(c.clipH, c.pixBits bits))
    firstSpanPending := True
    state := W.Decide
  }

  // pS, pE and the bookmark's are the probe's already: set with it, as the triangle or the row is taken.
  // The receding tests of a triangle's first probe are made here, from recL and recR in their registers
  // (no state before the searches uses them): made as the triangle is taken, from the setup's `a` through
  // its test for 0, they missed clk3d by 0.049 ns (08e40ea seed 4).
  when(state === W.Decide) {
    deadLN := deadLOf(probe.e); bDeadL := deadLOf(probe.e)
    deadRN := deadROf(probe.e); bDeadR := deadROf(probe.e)
    when(pIn) {
      bookmark := probe
      state := W.SearchLeftToExit
    }.otherwise {
      state := W.SearchRightToEnter
    }
  }

  when(state === W.RecoverLeft) {
    when(pIn) {
      when(!recoverFoundInside) {
        bookmarkFromProbe()
        recoverFoundInside := True
      }
      when(pSneg || pSzero) {
        captureVisibleLeftEdgeFromProbe()
        // SpinalVoodoo takes the bookmark here even when this probe is the first inside pixel,
        // whose bookmark write lands only at this clock's end: the old bookmark is the row guess,
        // right of the span when it is outside, and the span then runs on to the guess.
        when(recoverFoundInside) { probeFromBookmark() }
        recoverFoundInside := False
        state := W.SearchRightToExit
      }.otherwise {
        stepProbe(right = false)
      }
    }.otherwise {
      when(recoverFoundInside) {
        step(leftEdge, probe, right = true)
        probeFromBookmark()
        recoverFoundInside := False
        state := W.SearchRightToExit
      }.elsewhen(pSneg || pSzero || deadL) {
        probeFromBookmark()
        state := W.SearchRightToEnter
      }.otherwise {
        stepProbe(right = false)
      }
    }
  }

  when(state === W.SearchRightToEnter) {
    when(pIn && !pSneg) {
      leftEdge := probe
      bookmarkFromProbe()
      state := W.SearchRightToExit
    }.elsewhen(!pEneg || deadR) {
      when(firstSpanPending) {
        nextRow(rowGuess, leftBiased = false)
      }.otherwise {
        nextRow(bookmark, leftBiased = true)
      }
    }.otherwise {
      stepProbe(right = true)
    }
  }

  when(state === W.SearchLeftToExit) {
    when(pIn) {
      when(pSneg || pSzero) {
        captureVisibleLeftEdgeFromProbe()
        probeFromBookmark()
        state := W.SearchRightToExit
      }.otherwise {
        stepProbe(right = false)
      }
    }.otherwise {
      step(leftEdge, probe, right = true)
      probeFromBookmark()
      state := W.SearchRightToExit
    }
  }

  when(state === W.SearchRightToExit) {
    when(pIn) {
      when(!pEneg) {
        emitRight := emitRightN
        state := W.EmitSpan
      }.otherwise {
        stepProbe(right = true)
      }
    }.otherwise {
      emitRight := emitRightN
      state := W.EmitSpan
    }
  }

  // Lookahead: a search state that steps the probe does nothing else on that clock, and steps while
  // its condition holds at the probe. So when the condition holds at the probe and the next
  // nLook - 1 pixels, the probe goes nLook pixels on; else a pixel, as before; the state's own logic
  // acts where it fails. The same states and spans as a pixel a clock (bbust2 f2000: 1.41 M of the
  // walker's 1.85 M clocks were these steps). The pixels' edge values are registers (ahead), so the
  // test is their signs: added from the probe in the test's clock it missed clk3d by 0.52 ns
  // (5367caf seed 1). `ahead` moves with the probe; when the probe is set otherwise, or the search
  // turns, it is made again from the probe, the step waiting that clock.
  def cont(in: Bool, gtS: Bool, geS: Bool, ltE: Bool): Bool = state.mux(
    W.RecoverLeft -> (in === recoverFoundInside && gtS),
    W.SearchRightToEnter -> (!(in && geS) && ltE),
    W.SearchLeftToExit -> (in && gtS),
    W.SearchRightToExit -> (in && ltE),
    default -> False)
  def inE(e: Vec[SInt]): Bool = e.map(_ >= 0).reduce(_ && _)
  // x + k against a bound is pS or pE against -k; x - k is pS against k (the right-going states test
  // only x >= start and x < end, the left-going only x > start)
  // Those tests are registers kept with `ahead`, for its direction: aS(k - 1) is pS >= -k going right and
  // pS > k going left, aE(k - 1) is pE < -k. Made from pE in the test's clock, through the jump and the
  // select of an edge value's base into its add, it missed clk3d by 0.03 ns (919ece3 seed 6).
  val aS, aE = Vec.fill(nLook - 1)(Reg(Bool()))
  val runR = (1 until nLook).map(k => cont(inE(ahead(k - 1)), False, aS(k - 1), aE(k - 1))).reduce(_ && _)
  val runL = (1 until nLook).map(k => cont(inE(ahead(k - 1)), aS(k - 1), False, False)).reduce(_ && _)
  val dead = (state === W.RecoverLeft && deadL) || (state === W.SearchRightToEnter && deadR)
  val here = cont(pIn, !pSneg && !pSzero, !pSneg, pEneg) && !dead
  val jump = aReady && here && (goRight ? runR | runL)
  // The jump is the latest signal here and the last select, over nets kept from being merged with it: folded
  // into the states' selects it missed clk3d by 0.85 ns into pS (48c4fc5 seed 2).
  def last(j: SInt, n: SInt): SInt = {
    val jk = CombInit(j).addAttribute("keep")
    val nk = CombInit(n).addAttribute("keep")
    jump ? jk | nk
  }
  probe.x := last(goRight ? (probe.x + nLook) | (probe.x - nLook), probeN.x)
  for (n <- 0 until 3) probe.e(n) := last(ahead(nLook - 1)(n), probeN.e(n))
  pS := last(goRight ? (pS + nLook) | (pS - nLook), pSN)
  pE := last(goRight ? (pE + nLook) | (pE - nLook), pEN)
  def lastB(j: Bool, n: Bool): Bool = {
    val jk = CombInit(j).addAttribute("keep")
    val nk = CombInit(n).addAttribute("keep")
    jump ? jk | nk
  }
  pSneg := lastB(goRight ? (pS < -nLook) | (pS < nLook), pSnegN)
  pSzero := lastB(goRight ? (pS === -nLook) | (pS === nLook), pSzeroN)
  pEneg := lastB(goRight ? (pE < -nLook) | (pE < nLook), pEnegN)
  pIn := lastB(inE(ahead(nLook - 1)), pInN)
  deadL := lastB(deadLOf(ahead(nLook - 1)), deadLN)
  deadR := lastB(deadROf(ahead(nLook - 1)), deadRN)
  // simulation only
  val searching = state === W.RecoverLeft || state === W.SearchRightToEnter || state === W.SearchLeftToExit ||
    state === W.SearchRightToExit
  assert(!(searching && (pSneg =/= (pS < 0) || pSzero =/= (pS === 0) || pEneg =/= (pE < 0))),
    "SpanWalker: a sign register differs from its value", FAILURE)
  assert(!((searching || state === W.Decide) && pIn =/= inside(probe)) &&
    !(searching && (deadL =/= deadLOf(probe.e) || deadR =/= deadROf(probe.e))),
    "SpanWalker: an edge sign register differs from the probe's", FAILURE)
  // one add a value: a jump adds nLook pixels' step, a step moves them along and adds a pixel's to
  // the last, a remake adds k pixels' to the probe
  def kStep(k: Int): Vec[SInt] = Vec((0 until 3).map(n => goRight ? aK(k - 1)(n) | aKn(k - 1)(n)))
  val remake = !aReady && !moved
  // `ahead` is written on a clock the probe is set otherwise too: aValid is then cleared and it is made
  // again. With `moved` in its enable, from the span's ready through the state's advance into `ahead`
  // it missed clk3d by 0.03 ns (d4249d1 seed 5).
  val aWrite = jump || stepped || !aReady
  for (k <- 1 to nLook; n <- 0 until 3) {
    val base = jump ? ahead(k - 1)(n) | (stepped ? ahead(k min (nLook - 1))(n) | probe.e(n))
    val delta = jump ? kStep(nLook)(n) |
      (stepped ? (if (k == nLook) kStep(1)(n) else S(0, c.edgeBits bits)) | kStep(k)(n))
    when(aWrite) { ahead(k - 1)(n) := base + delta }
  }
  // the bounds' tests the same way: k pixels on from where the probe will be
  def sAt(s: SInt, k: Int): Bool = goRight ? (s >= -k) | (s > k)
  def eAt(e: SInt, k: Int): Bool = e < -k
  for (k <- 1 until nLook) when(aWrite) {
    aS(k - 1) := lastB(sAt(pS, k + nLook), stepped ? (if (k == nLook - 1) sAt(pS, nLook) else aS(k)) | sAt(pS, k))
    aE(k - 1) := lastB(eAt(pE, k + nLook), stepped ? (if (k == nLook - 1) eAt(pE, nLook) else aE(k)) | eAt(pE, k))
  }
  // simulation only
  assert(!(aReady && searching && (1 until nLook).map(k => aS(k - 1) =/= sAt(pS, k) || (goRight && aE(k - 1) =/= eAt(pE, k))).orR),
    "SpanWalker: a lookahead bound register differs from its value", FAILURE)
  when(moved) { aValid := False }.elsewhen(remake) { aValid := True; aRight := goRight }

  when(state === W.EmitSpan && (!emitVisible || io.o.ready)) {
    firstSpanPending := False
    nextRow(leftEdge, leftBiased = true)
  }

  // After the last row the walker waits here for SpanParams. (It went on down the rows below the
  // triangle until then, finding nothing: from `drained` through the next row's probe into the sign
  // of its start bound it missed clk3d by 0.24 ns, 5bacd53 seed 4.)
  when(state === W.AdvanceRow) {
    when(lastRowReached) {
      when(io.drained) {
        state := W.Idle
        firstSpanPending := False
        recoverFoundInside := False
      }
    }.otherwise {
      val down = SpanWalker.Cursor(c)
      val downLeft = SpanWalker.Cursor(c)
      stepDown(down, nextRowBase)
      downLeft.x := nextRowBase.x - 1
      for (n <- 0 until 3) downLeft.e(n) := nextRowBase.e(n) + bma(n)
      val next = nextRowLeftBiased ? downLeft | down
      rowGuess := next
      rowY := rowY + 1
      probeN := next
      moved := True
      val nS = next.x.resize(c.pixBits + 1 bits) - visibleStart.resize(c.pixBits + 1 bits)
      val nE = next.x.resize(c.pixBits + 1 bits) - visibleEnd.resize(c.pixBits + 1 bits)
      pSN := nS; pEN := nE; bS := nS; bE := nE
      signsFrom(nS, nE)
      bookmark := next
      val nIn = nextRowLeftBiased ? inE(downLeft.e) | inE(down.e)
      val nDeadL = nextRowLeftBiased ? deadLOf(downLeft.e) | deadLOf(down.e)
      val nDeadR = nextRowLeftBiased ? deadROf(downLeft.e) | deadROf(down.e)
      pInN := nIn; bIn := nIn
      deadLN := nDeadL; bDeadL := nDeadL
      deadRN := nDeadR; bDeadR := nDeadR
      recoverFoundInside := False
      state := nextRowLeftBiased ? W.RecoverLeft | W.Decide
    }
  }
}

object SpanWalker {
  case class Cursor(c: RasterConfig) extends Bundle {
    val x = SInt(c.pixBits bits)
    val e = Vec(SInt(c.edgeBits bits), 3)
  }

  /** A covered span as the walker finds it: pixels x0 to x1 inclusive of row y. */
  case class Walk() extends Bundle {
    val x0, x1, y = UInt(9 bits)
  }

  /** Pixels x0 to x1 inclusive of row y; the parameters at x0 and their step per pixel. */
  case class Span(c: RasterConfig) extends Bundle {
    val x0, x1, y = UInt(9 bits)
    val p = Params(c)
    val dx = Params(c)
    val attr = Bits(c.attrBits bits)
  }
}
