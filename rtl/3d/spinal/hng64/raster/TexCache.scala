// SPDX-License-Identifier: GPL-3.0-or-later
package hng64.raster

import spinal.core._
import spinal.lib._

/** The texture cache: two ways of 2^setBits 32-byte lines, the older replaced, over the blocked copy of textures0
  * (docs/VIDEO_3D.md, DDR3 traffic: 4 x 8-byte blocks, one a line).
  *
  * Prefetching, after Igehy, Eldridge and Proudfoot (1998): a fragment's tag is checked as it
  * enters and a miss requests its line at once; the fragment then waits in a FIFO long enough to
  * cover DDR3's latency. Lines arrive in order into a fill FIFO, and a miss's line is written into
  * the data RAM only when that fragment reaches the FIFO's head, so no fragment ahead of it can
  * lose the line it was promised. Tags change at entry: a later fragment wanting an evicted line
  * misses and fetches it again.
  *
  * The blocked address of texel byte A (row A >> 10, column A & 1023) is
  * (row >> 3) : (column >> 2) : (row & 7) : (column & 3), so a 32-byte line is 8 rows of 4 bytes and
  * the cache index is column >> 2 and the row's low bits above it. Flat fragments pass through untouched.
  *
  * Memory: bursts of four 8-byte words at `texBase` + the blocked address, a request held until accepted, the
  * replies in order (hng64_ddram's client port).
  */
case class TexCache(c: RasterConfig, setBits: Int = 10, fifoDepth: Int = 256, fillLines: Int = 16) extends Component {
  val io = new Bundle {
    val i = slave(Stream(TexHoles.Group(c)))
    val o = master(Stream(TexCache.Texeled(c)))    // the fragments whose texel is not transparent
    val texBase = in UInt (28 bits)
    val rdAddr = master(Stream(UInt(28 bits)))
    val rdData = slave(Flow(Bits(64 bits)))
    val busy = out Bool ()
  }

  val sets = 1 << setBits
  val tagBits = 20 - setBits                         // valid, tag

  // ---- invalidate every tag out of reset ------------------------------------------------------------
  val tagRam = Seq.fill(2)(Mem(Bits(tagBits bits), sets))
  val newer = Mem(Bool(), sets)                       // the way used last
  val clearIdx = Reg(UInt(setBits + 1 bits)) init (0)
  val clearing = !clearIdx.msb
  when(clearing) { clearIdx := clearIdx + 1 }

  // ---- entry: read the tags ------------------------------------------------------------------------
  val entry = io.i.haltWhen(clearing)
  val entryIdx = TexCache.line(entry.f.addr)(setBits - 1 downto 0)
  val tagRd = entry.m2sPipe()                         // its RAMs are read as it is loaded
  // The RAMs are read every clock, and what they gave as tagRd was loaded is kept beside them for while
  // it waits. As their read enable, the load came from tagRd's address through the tag compare, the
  // miss and canGo: 0.02 ns short of clk3d into `newer`'s (d4249d1 seed 5).
  val loaded = RegNext(entry.fire) init (False)
  def kept[T <: Data](q: T): T = {
    val k = Reg(cloneOf(q))
    when(loaded) { k := q }
    loaded ? q | k
  }
  val tagQ = tagRam.map(m => kept(m.readSync(entryIdx)))
  val newerQ = kept(newer.readSync(entryIdx))

  // ---- compare, allocate, request -----------------------------------------------------------------
  val lastWrValid = RegInit(False)
  val lastWrIdx = Reg(UInt(setBits bits))
  val lastWrTag = Reg(Bits(tagBits bits))
  val lastWrWay = Reg(Bool())
  val lastUseIdx = Reg(UInt(setBits bits)) init (0)
  val lastUseWay = RegInit(False)

  val credits = Reg(UInt(log2Up(fillLines + 1) bits)) init (fillLines)
  val missQ = StreamFifo(UInt(19 bits), 8)
  val frags = StreamFifo(TexCache.Waiting(c, setBits), fifoDepth)

  val f = tagRd.payload.f
  val ba = TexCache.line(f.addr) @@ TexCache.offset(f.addr)
  val idx = ba(setBits + 4 downto 5)
  val tag = B"1" ## ba(23 downto setBits + 5).asBits
  // the RAMs were read as the fragment before was written: its write is taken from the registers.
  // Whether that write is this fragment's set and way (useLast), and its tag too (hitLast), is settled
  // as the fragment is loaded, from the registers or from the allocation made on that clock: compared
  // here, from the waiting fragment's address through both compares and the miss into a tag RAM's write
  // enable it missed clk3d by 0.04 ns (5af08cc seed 5).
  val useLast, hitLast = Vec.fill(2)(Reg(Bool()))
  val hits = (0 until 2).map(w => hitLast(w) || (!useLast(w) && tagQ(w) === tag))
  val miss = !f.flat && !hits(0) && !hits(1)
  // simulation only
  assert(!(tagRd.valid && (0 until 2).map(w => hits(w) =/=
    (((lastWrValid && lastWrIdx === idx && lastWrWay === Bool(w == 1)) ? lastWrTag | tagQ(w)) === tag)).orR),
    "TexCache: a hit differs from the tags", FAILURE)
  val victim = !((lastUseIdx === idx) ? lastUseWay | newerQ)
  val way = miss ? victim | hits(1)
  val consume = Bool()

  // The fragment goes to its queue through a register: from the waiting fragment's address through the
  // tag compare, the miss and the way into the queue's RAM it missed clk3d by 0.27 ns (5af08cc seed 4).
  val judged = Stream(TexCache.Waiting(c, setBits))
  val judgedQ = judged.m2sPipe()
  frags.io.push << judgedQ
  val canGo = judged.ready && (!miss || (missQ.io.push.ready && credits =/= 0))
  tagRd.ready := canGo
  judged.valid := tagRd.valid && canGo
  judged.payload.g := tagRd.payload
  judged.payload.line := way.asUInt @@ idx
  judged.payload.off := ba(4 downto 0)
  judged.payload.miss := miss
  missQ.io.push.valid := tagRd.valid && canGo && miss
  missQ.io.push.payload := ba(23 downto 5)

  val allocate = tagRd.fire && miss
  val entryTag = B"1" ## TexCache.line(entry.f.addr)(18 downto setBits).asBits
  when(entry.fire) {
    for (w <- 0 until 2) {
      val nowSet = idx === entryIdx
      val oldSet = lastWrValid && lastWrIdx === entryIdx && lastWrWay === Bool(w == 1)
      useLast(w) := allocate ? (nowSet && way === Bool(w == 1)) | oldSet
      hitLast(w) := allocate ? (nowSet && way === Bool(w == 1) && tag === entryTag) | (oldSet && lastWrTag === entryTag)
    }
  }
  when(allocate) {
    lastWrValid := True
    lastWrIdx := idx
    lastWrTag := tag
    lastWrWay := way
  }
  for (w <- 0 until 2) {
    tagRam(w).write(clearing ? clearIdx(setBits - 1 downto 0) | idx, clearing ? B(0, tagBits bits) | tag,
      clearing || (allocate && way === Bool(w == 1)))
  }
  when(tagRd.fire && !f.flat) {
    lastUseIdx := idx
    lastUseWay := way
  }
  newer.write(idx, way, tagRd.fire && !f.flat)
  when(clearing) { lastWrValid := False }
  credits := credits - U(allocate) + U(consume)

  // ---- issue each missed line as a burst of four words -----------------------------------------------------------
  io.rdAddr << missQ.io.pop.translateWith(io.texBase + (missQ.io.pop.payload @@ U(0, 5 bits)).resize(28 bits))

  // the replies gathered into whole lines
  val gather = Reg(Vec(Bits(64 bits), 3))
  val gBeat = Reg(UInt(2 bits)) init (0)
  val fill = StreamFifo(Bits(256 bits), fillLines)
  fill.logic.ram.addAttribute("ramstyle", "MLAB, no_rw_check")       // 7 M10K otherwise, 16 deep
  fill.io.push.valid := io.rdData.valid && gBeat === 3
  fill.io.push.payload := io.rdData.payload ## gather(2) ## gather(1) ## gather(0)
  when(io.rdData.valid) {
    when(gBeat =/= 3) { gather(gBeat) := io.rdData.payload }
    gBeat := gBeat + 1
  }

  // ---- the head: write a miss's line, then read the texel's word ---------------------------------------
  // four RAMs, one for each word of a line, so a line is written in one clock
  val dataRam = Seq.fill(4)(Mem(Bits(64 bits), sets * 2))
  val head = frags.io.pop
  val filled = RegInit(False)
  val filling = !filled && head.valid && head.miss && fill.io.pop.valid
  fill.io.pop.ready := filling
  for (k <- 0 until 4)
    dataRam(k).write(head.line, fill.io.pop.payload(64 * k + 63 downto 64 * k), filling)
  consume := filling
  when(filling) { filled := True }

  val go = head.haltWhen(head.miss && !filled)
  when(go.fire) { filled := False }
  val rd = go.m2sPipe()                               // the RAMs are read as it is loaded
  val rdQ = Vec(dataRam.map(_.readSync(go.payload.line, go.fire)))

  val texeled = (rd ~~ { r =>
    val o = TexCache.Pair(c)
    o.g := r.g
    for ((t, off) <- Seq((o.texel0, r.off), (o.texel1, r.g.off1)))
      t := rdQ(off(4 downto 3)).subdivideIn(8 bits)(off(2 downto 0))     // DDR3 is little-endian
    o
  }).m2sPipe()

  // ---- the transparent dropped, two a clock; the others out one a clock ----------------------------------
  val shown = (texeled ~~ { t =>
    val o = TexCache.Shown(c)
    def solid(x: Bits, nib: Bool) =
      t.g.f.flat || (t.g.f.tex4bpp ? (nib ? (x(7 downto 4) =/= 0) | (x(3 downto 0) =/= 0)) | (x =/= 0))
    o.t := t
    o.on0 := solid(t.texel0, t.g.f.nib)
    o.on1 := t.g.two && solid(t.texel1, t.g.nib1)
    o
  }).m2sPipe()
  val out1 = shown.throwWhen(!shown.payload.on0 && !shown.payload.on1)
  val firstGone = RegInit(False)
  val second = firstGone || !shown.payload.on0
  io.o.valid := out1.valid
  io.o.payload.f := shown.payload.t.g.f
  io.o.payload.texel := second ? shown.payload.t.texel1 | shown.payload.t.texel0
  when(second) {
    io.o.payload.f.x := shown.payload.t.g.f.x + 1
    io.o.payload.f.z := shown.payload.t.g.z1
    io.o.payload.f.light := shown.payload.t.g.light1
    io.o.payload.f.nib := shown.payload.t.g.nib1
  }
  out1.ready := io.o.ready && (second || !shown.payload.on1)
  when(io.o.fire) { firstGone := !second && shown.payload.on1 }

  io.busy := clearing || tagRd.valid || judgedQ.valid || frags.io.occupancy =/= 0 || rd.valid || texeled.valid || shown.valid ||
    missQ.io.occupancy =/= 0 || fill.io.occupancy =/= 0
}

object TexCache {
  /** Byte A's line of the blocked copy, and its byte in the line. */
  def line(a: UInt): UInt = a(23 downto 13) @@ a(9 downto 2)
  def offset(a: UInt): UInt = a(12 downto 10) @@ a(1 downto 0)

  case class Pair(c: RasterConfig) extends Bundle {
    val g = TexHoles.Group(c)
    val texel0, texel1 = Bits(8 bits)
  }
  case class Shown(c: RasterConfig) extends Bundle {
    val t = Pair(c)
    val on0, on1 = Bool()
  }
  case class Waiting(c: RasterConfig, setBits: Int) extends Bundle {
    val g = TexHoles.Group(c)
    val line = UInt(setBits + 1 bits)              // the way and the line's index
    val off = UInt(5 bits)                         // the first texel's byte in the line
    val miss = Bool()
  }

  case class Texeled(c: RasterConfig) extends Bundle {
    val f = Fragment(c)
    val texel = Bits(8 bits)
  }
}
