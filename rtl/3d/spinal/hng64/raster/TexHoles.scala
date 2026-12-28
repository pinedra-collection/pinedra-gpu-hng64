// SPDX-License-Identifier: GPL-3.0-or-later
package hng64.raster

import spinal.core._
import spinal.lib._

/** Pairs of fragments, less those whose texel is known to be transparent, to what one tag of the texture
  * cache serves: a fragment, or both of a pair whose texels are in one line (most are).
  *
  * Texel 0 is transparent, 4 or 8 bpp, whatever the palette. `map` has a bit for each 8 x 8 bytes of
  * textures0, set if all are zero: TexBlock fills it as it copies them at start-up. A fragment there is
  * dropped here, two a clock (bbust2 f2106: 37% of 1,678 K).
  *
  * The map's port A is written at start-up, when no fragment is about (what is read then does not
  * matter), and reads the pair's first.
  */
case class TexHoles(c: RasterConfig, fifoDepth: Int = 256) extends Component {
  val io = new Bundle {
    val i = slave(Stream(Vec(PixelUnit.Out(c), 2)))
    val wr = slave(Flow(TexHoles.Entry()))
    val o = master(Stream(TexHoles.Group(c)))
    val busy = out Bool ()
  }
  def at(a: UInt): UInt = a(23 downto 13) @@ a(9 downto 3)

  val rd = io.i.m2sPipe()
  val at0 = io.wr.valid ? io.wr.payload.at | at(io.i.payload(0).f.addr)
  val at1 = at(io.i.payload(1).f.addr)
  val q = (0 until 8).map { b =>
    val m = Mem(Bool(), 1 << 15)
    m.addAttribute("ramstyle", "M10K, no_rw_check")   // else Quartus makes two copies, 64 blocks for 32
    val hit = io.wr.valid && io.wr.payload.at(2 downto 0) === b
    (m.readWriteSync(at0(17 downto 3), io.wr.payload.zero, io.i.fire || hit, hit),
      m.readSync(at1(17 downto 3), io.i.fire))
  }
  val zero = Vec(Vec(q.map(_._1))(at(rd.payload(0).f.addr)(2 downto 0)),
    Vec(q.map(_._2))(at(rd.payload(1).f.addr)(2 downto 0)))

  val kept = (rd ~~ { p =>
    val o = TexHoles.Kept(c)
    for (w <- 0 until 2) {
      o.p(w).f := p(w).f
      o.p(w).ok := p(w).ok && (p(w).f.flat || !zero(w))
    }
    o.together := p(0).f.flat || TexCache.line(p(0).f.addr) === TexCache.line(p(1).f.addr)
    o
  }).m2sPipe()

  val pairs = StreamFifo(TexHoles.Kept(c), fifoDepth)
  pairs.io.push << kept.throwWhen(!kept.payload.p(0).ok && !kept.payload.p(1).ok)
  val pr = pairs.io.pop.m2sPipe()                    // the block RAM's output, registered
  val firstGone = RegInit(False)
  val second = firstGone || !pr.payload.p(0).ok
  val both = pr.payload.p(0).ok && pr.payload.p(1).ok
  val apart = both && !pr.payload.together
  io.o.valid := pr.valid
  io.o.payload.f := second ? pr.payload.p(1).f | pr.payload.p(0).f
  io.o.payload.two := both && pr.payload.together
  io.o.payload.z1 := pr.payload.p(1).f.z
  io.o.payload.light1 := pr.payload.p(1).f.light
  io.o.payload.nib1 := pr.payload.p(1).f.nib
  io.o.payload.off1 := TexCache.offset(pr.payload.p(1).f.addr)
  pr.ready := io.o.ready && (second || !apart)
  when(io.o.fire) { firstGone := !second && apart }
  io.busy := rd.valid || kept.valid || pairs.io.occupancy =/= 0 || pr.valid
}

object TexHoles {
  /** A fragment and, if `two`, the one to its right: of the same triangle and texture line, so only what
    * differs is carried. */
  case class Group(c: RasterConfig) extends Bundle {
    val f = Fragment(c)
    val two = Bool()
    val z1 = SInt(c.paramBits(0) bits)
    val light1 = Bits(8 bits)
    val nib1 = Bool()
    val off1 = UInt(5 bits)
  }
  case class Kept(c: RasterConfig) extends Bundle {
    val p = Vec(PixelUnit.Out(c), 2)
    val together = Bool()
  }
  case class Entry() extends Bundle {
    val at = UInt(18 bits)                         // row / 8, column / 8
    val zero = Bool()
  }
}
