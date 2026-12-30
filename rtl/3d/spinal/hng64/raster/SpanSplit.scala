// SPDX-License-Identifier: GPL-3.0-or-later
package hng64.raster

import spinal.core._
import spinal.lib._

/** Spans cut at the depth buffer's 16-pixel lines, less the pieces that are wholly hidden.
  *
  * `far` holds, for each line, a z no pixel of it is farther than: RenderBuf writes it from the line's
  * 16 words as the depth cache evicts it. A piece whose nearest z is not in front of that fails the
  * depth test at every pixel (z is linear along it, and stored depths only come nearer within a
  * frame, so an old entry only hides less), and is dropped in a clock instead of up to 16.
  *
  * An entry is z's top 10 bits, plus 1; 1023 hides nothing (a pixel not yet drawn, or that far).
  *
  * A piece a clock. The first starts where the span does and may be short: its step to the next line
  * is a product, the others' is 16 dx.
  */
case class SpanSplit(c: RasterConfig) extends Component {
  val io = new Bundle {
    val i = slave(Stream(SpanWalker.Span(c)))
    val o = master(Stream(SpanWalker.Span(c)))
    val farWr = slave(Flow(SpanSplit.Far()))
    val farClear = in Bool ()                      // set the eight entries at farClearAt to 1023
    val farClearAt = in UInt (11 bits)
    val farOn = in Bool ()                         // the frame's entries are in: the table may be used
    val busy = out Bool ()
  }

  // ---- the first piece's length and the span's, times the steps ------------------------------------
  // The lengths in registers of their own: from the queue's x1 through the compare and the subtraction
  // into the multiplier clk3d had 0.03 ns to spare (83ae5bf seed 4).
  val l = (io.i ~~ { s =>
    val o = SpanSplit.Lens(c)
    // SpanPixels ends a span whose end is left of its start (column 512, 0 in 9 bits) at one pixel.
    // One subtract, its borrow the compare: as a compare, a select and then the subtract, from the
    // queue's x0 into `whole` it missed clk3d by 0.130 ns (d363cc6 seed 5).
    val d = s.x1.resize(10 bits) - s.x0.resize(10 bits)
    val x1 = d.msb ? s.x0 | s.x1
    o.s := s
    o.s.x1.allowOverride
    o.s.x1 := x1
    o.first := U(16, 5 bits) - s.x0(3 downto 0)
    o.whole := d.msb ? U(0, 9 bits) | d(8 downto 0)
    o
  }).m2sPipe()
  val a = (l ~~ { r =>
    val o = SpanSplit.Prods(c)
    o.s := r.s
    for (k <- 0 until c.nParams)
      o.m.v(k) := (r.first.intoSInt * r.s.dx.v(k)).resize(c.paramBits(k) bits)
    o.zOff := (r.whole.intoSInt * r.s.dx.v(0)).resize(c.paramBits(0) bits)
    o
  }).m2sPipe()
  val b = (a ~~ { r =>
    val o = SpanSplit.Run(c)
    o.s := r.s
    for (k <- 0 until c.nParams) o.next.v(k) := r.s.p.v(k) + r.m.v(k)
    o.zEnd := r.s.p.v(0) + r.zOff
    o
  }).m2sPipe()

  // ---- a piece a clock ---------------------------------------------------------------------------------
  val running = RegInit(False)
  val r = Reg(SpanSplit.Run(c))
  val piece = Stream(SpanSplit.Piece(c))
  val last = r.s.x0(8 downto 4) === r.s.x1(8 downto 4)
  piece.valid := running
  piece.payload.s := r.s
  when(!last) { piece.payload.s.x1 := r.s.x0(8 downto 4) @@ U(15, 4 bits) }
  // the nearest z is at an end; a piece that is not the last has its line's last pixel
  val dz = r.s.dx.v(0)
  piece.payload.z := dz.msb ? (last ? r.zEnd | (r.next.v(0) - dz)) | r.s.p.v(0)
  piece.payload.farOn := io.farOn
  b.ready := !running || (piece.ready && last)
  when(b.fire) {
    r := b.payload
    running := True
  }.elsewhen(piece.fire) {
    when(last) { running := False }.otherwise {
      r.s.x0 := (r.s.x0(8 downto 4) + 1) @@ U(0, 4 bits)
      for (k <- 0 until c.nParams) {
        r.s.p.v(k) := r.next.v(k)
        r.next.v(k) := r.next.v(k) + (r.s.dx.v(k) |<< 4)
      }
    }
  }

  // ---- the line's entry, and the test ------------------------------------------------------------------
  // A read in the clock of a write to its entry gives the old one (so no no_rw_check here).
  // Eight RAMs, so F.Clear can set them all in 2,048 clocks.
  val rd = piece.m2sPipe()
  val rdLine = piece.payload.s.y @@ piece.payload.s.x0(8 downto 4)
  // The table's writes through a register: from RenderBuf's farthest z into the RAMs' data clk3d
  // missed by 0.32 ns (7324896 seed 3). An entry a clock late only hides less.
  val farWr = RegNext(io.farWr.payload)
  val farWrV = RegNext(io.farWr.valid) init (False)
  val farClear = RegNext(io.farClear) init (False)
  val farClearAt = RegNext(io.farClearAt)
  val farOut = Vec((0 until 8).map { b =>
    val m = Mem(UInt(10 bits), 1 << 11)
    m.addAttribute("ramstyle", "M10K")
    m.write(farClear ? farClearAt | farWr.line(13 downto 3),
      farClear ? U(1023, 10 bits) | farWr.z,
      farClear || (farWrV && farWr.line(2 downto 0) === b))
    m.readSync(rdLine(13 downto 3), piece.fire)
  })
  val farZ = farOut(rd.payload.s.x0(6 downto 4))
  val zs = rd.payload.z >> 4                          // as RenderBuf's prep: z's top 24 bits, clamped
  val z10 = (zs < 0) ? U(0, 10 bits) |
    ((zs >= (1 << 24)) ? U(1023, 10 bits) | zs.asUInt(23 downto 14))
  // the entry in a register, then the test's result in another: from the RAMs through the test and
  // back up the pieces' ready into the multipliers' enables it missed clk3d by 0.52 ns (a32b2ac seed 1)
  val got = (rd ~~ { p =>
    val o = SpanSplit.Test(c)
    o.s := p.s
    o.on := p.farOn && farZ =/= 1023
    o.far := farZ
    o.z := z10
    o
  }).m2sPipe()
  val tested = (got ~~ { p =>
    val o = SpanSplit.Tested(c)
    o.s := p.s
    o.hidden := p.on && p.z >= p.far
    o
  }).m2sPipe()
  val q = StreamFifo(SpanWalker.Span(c), 16)
  q.logic.ram.addAttribute("ramstyle", "MLAB, no_rw_check")          // 10 M10K otherwise
  q.io.push << tested.throwWhen(tested.payload.hidden).translateWith(tested.payload.s)
  io.o << q.io.pop
  io.busy := l.valid || a.valid || b.valid || running || rd.valid || got.valid || tested.valid || q.io.occupancy =/= 0
}

object SpanSplit {
  case class Test(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val on = Bool()
    val far, z = UInt(10 bits)
  }
  case class Tested(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val hidden = Bool()
  }
  case class Far() extends Bundle {
    val line = UInt(14 bits)
    val z = UInt(10 bits)
  }
  case class Lens(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val first = UInt(5 bits)
    val whole = UInt(9 bits)
  }
  case class Prods(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val m = Params(c)
    val zOff = SInt(c.paramBits(0) bits)
  }
  /** What is left of a span: s from its next pixel, the parameters at the next line, z at its end. */
  case class Run(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val next = Params(c)
    val zEnd = SInt(c.paramBits(0) bits)
  }
  case class Piece(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val z = SInt(c.paramBits(0) bits)
    val farOn = Bool()
  }
}
