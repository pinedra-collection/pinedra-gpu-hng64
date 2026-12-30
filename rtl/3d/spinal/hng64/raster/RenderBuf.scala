// SPDX-License-Identifier: GPL-3.0-or-later
package hng64.raster

import spinal.core._
import spinal.lib._

/** The render buffer in DDR3 (docs/VIDEO_3D.md, DDR3 traffic; user decision): one depth plane
  * shared by every frame and a colour plane per buffer.
  *
  * Depth: a 32-bit word a pixel, row-major, the frame tag in the top 8 bits and z's top 24 bits
  * below (render_3d_fx.py Z_DROP). A word whose tag is not this frame's reads as cleared, so the
  * plane is never cleared; instead each frame first rewrites 1/128 of it with a tag 128 away from
  * its own, so no word can keep a tag long enough to come round again (every region is rewritten
  * within 128 frames, and tags repeat after 256). `full` rewrites all of it, for the first frame.
  *
  * The depth cache: 1 KB, 2-way, 64-byte lines (16 pixels), write-back, prefetching as TexCache
  * does: tags and LRU in registers, checked as a fragment enters; a miss requests its line (a
  * burst of eight 8-byte words) and reserves its victim; beats are gathered into whole lines as they arrive; at
  * the line's turn the victim is read out whole, the new line written whole, and a dirty victim
  * drained to DDR3 behind, through a second buffer. A victim stays in `pending` until its last beat has left, and a miss for
  * a pending line waits, so a line is never read back before its write-back is ahead of the read.
  * The line's 16 pixels are 16 one-word banks, so a line fills in one clock and a pixel is read and
  * written on its own. Only the beats written to are drained, and a line nothing of this frame has
  * been drained to is not read: it is all cleared (`written`, a bit a line).
  *
  * Colour: 16 bits a pixel, written through a write combiner of 32-pixel lines: one fills while the
  * one before is written out. The display reads colour alone, so every line is written each frame:
  * the first write of a line is of all of it, zero where nothing was drawn, and a sweep writes the
  * lines still untouched while DDR3 has nothing else to write (`cSeen`, a bit a line).
  */
case class RenderBuf(c: RasterConfig, fifoDepth: Int = 256, setBits: Int = 3, fillLines: Int = 16) extends Component {
  val io = new Bundle {
    val i = slave(Stream(TexCache.Texeled(c)))
    val rdAddr = master(Stream(UInt(28 bits)))       // a line: eight words
    val rdData = slave(Flow(Bits(64 bits)))
    val wr = master(Stream(RenderBuf.Beat()))
    val urgent = out Bool ()                         // hng64_ddram's w_urgent: writes before reads

    val start = in Bool ()                           // one clock: begin a frame with these
    val full = in Bool ()
    val tag = in UInt (8 bits)
    val scrub = in UInt (7 bits)
    val colourBase = in UInt (28 bits)
    val depthBase = in UInt (28 bits)
    val finish = in Bool ()                          // one clock: no more fragments this frame
    val done = out Bool ()                           // one clock: every write of the frame issued
    val farWr = master(Flow(SpanSplit.Far()))        // SpanSplit's table: a line's farthest z
    val farOn = out Bool ()
    val farClear = out Bool ()                       // clear its eight entries at farClearAt
    val farClearAt = out UInt (11 bits)
    val busy = out Bool ()
  }

  val nSets = 1 << setBits
  val nWays = 2
  val nSlots = nSets * nWays
  val slotBits = setBits + 1
  val pendBits = log2Up(fillLines)

  // ---- frame control ----------------------------------------------------------------------------
  object F extends SpinalEnum { val Idle, Clear, Scrub, Render, Drain, Flush, Done = newElement() }
  val fs = RegInit(F.Idle)
  val tag = Reg(UInt(8 bits))
  val full = Reg(Bool())
  val scrubPhase = Reg(UInt(7 bits))
  val cBase, dBase = Reg(UInt(28 bits))
  val finishing = RegInit(False)
  val count = Reg(UInt(18 bits))
  io.done := False

  when(fs === F.Idle && io.start) {
    tag := io.tag
    full := io.full
    scrubPhase := io.scrub
    cBase := io.colourBase
    dBase := io.depthBase
    count := 0
    finishing := False
    fs := F.Clear
  }
  when(io.finish) { finishing := True }

  // ---- writes: the scrub, write-backs, colour; one FIFO to hng64_ddram ---------------------
  val clearW = Stream(RenderBuf.QBeat(pendBits))
  val backW = Stream(RenderBuf.QBeat(pendBits))
  val colourW = Stream(RenderBuf.QBeat(pendBits))
  val wq = StreamFifo(RenderBuf.QBeat(pendBits), 32)
  // colourW through a register: from fBeat through cData's select and the arbiter into wq's RAM it
  // missed clk3d by 0.23 ns (1e45b50 seed 6649). The frame's end waits for it too (colourWq).
  val colourWq = colourW.m2sPipe()
  // backW too: from dLeft through its first beat's pick of dBuf and the arbiter into wq's RAM, -0.13 ns
  // (75cfd98 seed 3)
  val backWq = backW.m2sPipe()
  wq.io.push << StreamArbiterFactory.lowerFirst.on(Seq(backWq, colourWq, clearW))
  io.wr << wq.io.pop.translateWith(wq.io.pop.b)
  io.urgent := wq.io.occupancy >= 8

  // F.Clear: the tables of a bit or an entry a line, eight of the depth's 16,384 lines a clock.
  // F.Scrub: 1,024 beats of depth (8 KB, 1/128) or all 131,072.
  val stale = (tag + 128).asBits
  clearW.valid := fs === F.Scrub
  clearW.payload.rel := False
  clearW.payload.relSlot := 0
  clearW.payload.b.addr :=
    dBase + ((full ? count(16 downto 0) | (scrubPhase @@ count(9 downto 0))) @@ U(0, 3 bits)).resize(28 bits)
  clearW.payload.b.data := stale ## B(0, 24 bits) ## stale ## B(0, 24 bits)
  clearW.payload.b.be := B"8'xFF"
  when(fs === F.Clear) {
    count := count + 1
    when(count === 2047) {
      count := 0
      fs := F.Scrub
    }
  }
  when(clearW.fire) {
    count := count + 1
    when((full && count === 131071) || (!full && count === 1023)) { fs := F.Render }
  }

  // ---- the fragment: colour, draw, z ---------------------------------------------------------------
  // registered before the tag lookup (pV, pD: an m2sPipe written out): from the texture cache's
  // output through the prep, the lookup and the pending-slot pick in one clock missed clk2x by 3.6 ns.
  // The hold outside F.Render comes after the register, so no fragment passes it during a clear or flush.
  val pin = io.i ~~ { t =>
    val o = RenderBuf.Frag()
    val f = t.f
    val pen = f.tex4bpp ? (f.nib ? t.texel(7 downto 4) | t.texel(3 downto 0)).resize(8 bits).asUInt | t.texel.asUInt
    val pal = (f.pal.asUInt + pen).resize(11 bits)
    o.colour := f.flat ? f.pal | (f.light(3 downto 0) ## f.blend ## pal.asBits)
    val zs = f.z >> 4
    o.z := (zs < 0) ? U(0, 24 bits) | ((zs >= (1 << 24)) ? U((1 << 24) - 1, 24 bits) | zs.asUInt.resize(24 bits))
    o.x := f.x
    o.y := f.y
    o
  }
  val prep = Stream(RenderBuf.Frag())
  val pV = RegInit(False)
  val pD = Reg(RenderBuf.Frag())
  prep.valid := pV && fs === F.Render
  prep.payload := pD
  pin.ready := !pV || (prep.ready && fs === F.Render)
  when(pin.ready) {
    pV := pin.valid
    pD := pin.payload
  }

  // ---- entry: tags, LRU, pending victims ------------------------------------------------------------
  val tValid = Vec.fill(nSlots)(RegInit(False))
  val tTag = Vec.fill(nSlots)(Reg(UInt(14 - setBits bits)))
  val lru = Vec.fill(nSets)(RegInit(False))           // the way to replace next
  // a miss holds a pending slot from entry until its victim is written back (or found clean)
  val pOcc = Vec.fill(fillLines)(RegInit(False))
  val pVic = Vec.fill(fillLines)(Reg(Bool()))       // the slot's victim is a real line
  val pLine = Vec.fill(fillLines)(Reg(UInt(14 bits)))
  val credits = Reg(UInt(log2Up(fillLines + 1) bits)) init (fillLines)
  val frags = StreamFifo(RenderBuf.Waiting(slotBits), fifoDepth)
  val missQ = StreamFifo(UInt(14 bits), fillLines)

  val e = prep.payload
  val line = e.y @@ e.x(8 downto 4)                  // 14 bits: 32 lines a row
  val set = line(setBits - 1 downto 0)
  val ltag = line(13 downto setBits)
  // The fragment's set, read as the fragment is registered: its two tags, their valid bits and its
  // LRU bit, with what the fragment ahead writes on that clock. The tags change only as a fragment
  // leaves the register, so these stay those of the set. Picked from the sixteen tags in the lookup's
  // own clock, from the fragment's x through the pick, the compare, the hit and the miss into the
  // pending slots it missed clk3d by 0.12 ns (a3f3bc0 seed 3), and by 0.17 ns into a tag (4d85be9
  // seed 3).
  val setV = Vec.fill(nWays)(Reg(Bool()))
  val setTag = Vec.fill(nWays)(Reg(UInt(14 - setBits bits)))
  val setLru = Reg(Bool())
  val hitW = Vec((0 until nWays).map(w => setV(w) && setTag(w) === ltag))
  val hit = hitW.orR
  val way = hit ? hitW(1).asUInt | setLru.asUInt
  val slot = set @@ way
  val vicV = setV(setLru.asUInt)                      // the LRU way's line: a miss's victim
  val vicTag = setTag(setLru.asUInt)
  val nLine = pin.payload.y @@ pin.payload.x(8 downto 4)
  val nSet = nLine(setBits - 1 downto 0)
  when(pin.ready) {
    val sameSet = prep.fire && set === nSet
    for (w <- 0 until nWays) {
      val wr = sameSet && !hit && way === w
      setV(w) := wr || tValid(nSet @@ U(w, 1 bits))
      setTag(w) := wr ? ltag | tTag(nSet @@ U(w, 1 bits))
    }
    setLru := sameSet ? !way.asBool | lru(nSet)
  }
  // simulation only
  assert(!(prep.valid && ((0 until nWays).map(w => setV(w) =/= tValid(set @@ U(w, 1 bits)) ||
    setTag(w) =/= tTag(set @@ U(w, 1 bits))).orR || setLru =/= lru(set))),
    "RenderBuf: the registered set differs from the tags", FAILURE)
  val pendingHit = (0 until fillLines).map(k => pOcc(k) && pVic(k) && pLine(k) === line).orR
  val free = Vec(pOcc.map(!_)).asBits
  val freeSlot = OHToUInt(OHMasking.first(free))
  // the lookup's record goes into the FIFO through a register (fragIn): from the tags through the
  // hit, way and slot into the FIFO's write data missed clk2x by 2.25 ns. The tags, LRU and
  // pending slots still change on the lookup's clock; the FIFO keeps the order.
  val fragIn = Stream(RenderBuf.Waiting(slotBits))
  frags.io.push << fragIn.m2sPipe()
  val canGo = fragIn.ready &&
    (hit || (!pendingHit && free.orR && credits =/= 0 && missQ.io.push.ready))

  prep.ready := canGo
  fragIn.valid := prep.valid && canGo
  fragIn.payload.f := e
  fragIn.payload.slot := slot
  fragIn.payload.miss := !hit
  // the miss's own record, for the fill to work ahead of the fragment. `safe`: no fragment since the
  // miss before uses the victim's slot, so only those up to that miss must be through.
  // A miss's slot is the LRU way's, so its record is read through the set's LRU bit (mSlot, below), not the
  // hit: from the tags through the compare, way and slot into the FIFO's write data it missed clk3d
  // by 0.02 ns (98ff04b seed 3).
  val fillRecs = StreamFifo(RenderBuf.Miss(slotBits, pendBits), 2 * fillLines)     // credits bound it
  // MLABs, whose read is a register: as a block RAM its output, later than a register's by the RAM's
  // own delay and its later clock, missed clk3d by 0.12 ns into the banks' write address (8d2d0ae
  // seed 1) and by 0.08 ns through the victim's dirty bits into `written` (836f1f4 seed 5)
  fillRecs.logic.ram.addAttribute("ramstyle", "MLAB, no_rw_check")
  val used = Reg(Bits(nSlots bits)) init (0)
  val mSlot = set @@ setLru.asUInt
  fillRecs.io.push.valid := prep.fire && !hit
  fillRecs.io.push.payload.slot := mSlot
  fillRecs.io.push.payload.victim := vicV
  fillRecs.io.push.payload.vLine := vicTag @@ set
  fillRecs.io.push.payload.pend := freeSlot
  fillRecs.io.push.payload.safe := !used(mSlot)
  when(prep.fire) {
    when(!hit) { used := B(0, nSlots bits) }
    used(slot) := True
  }
  missQ.io.push.valid := prep.valid && canGo && !hit
  missQ.io.push.payload := line

  val consume = Bool()
  val release = Flow(UInt(log2Up(fillLines) bits))    // a clean victim, at its fill
  val releaseWb = Flow(UInt(log2Up(fillLines) bits))  // a dirty victim, its last beat gone
  val allocate = prep.fire && !hit
  // a free slot's victim fields are not looked at (pendingHit needs pOcc), so every free slot takes
  // the victim a miss here would have, and an allocation only marks one occupied. A miss replaces
  // the LRU way, so that victim is read through the set's LRU bit, not the hit: from the lookup's hit into
  // these missed clk3d by 0.95 ns.
  for (k <- 0 until fillLines) when(!pOcc(k)) {
    pVic(k) := vicV
    pLine(k) := vicTag @@ set
  }
  when(prep.fire) {
    lru(set) := !way.asBool
    when(!hit) {
      tValid(slot) := True
      tTag(slot) := ltag
      pOcc(freeSlot) := True
    }
  }
  // a clock after the fill: from the fill record through the victim's dirty bits into pOcc it missed
  // clk3d by 0.11 ns (a3f3bc0 seed 3). The slot is free a clock later.
  val releaseQ = release.stage()
  when(releaseQ.valid) { pOcc(releaseQ.payload) := False }
  when(releaseWb.valid) { pOcc(releaseWb.payload) := False }
  credits := credits - U(allocate) + U(consume)

  // ---- misses out, lines in ----------------------------------------------------------------------------
  // The line's `written` bit is read as its miss leaves the queue: a victim still being drained
  // holds a miss for its line back at the lookup (pendingHit), so the bit is set by then. fillQ
  // tells the head, in order, whether a line comes from DDR3 or is a cleared one.
  val written = LineBits(14, 3)
  written.io.clear := fs === F.Clear
  written.io.clearAt := count(10 downto 0)
  val looked = missQ.io.pop.m2sPipe()
  written.io.rdLine := missQ.io.pop.payload
  written.io.rdEn := missQ.io.pop.fire
  // the bit in a register: from its RAMs through the bridge's pick into the vertex port's ready it missed
  // clk3d by 0.21 ns (48c4fc5 seed 2); and a buffer, so ready is a register too: from the vertex port's request
  // through the pick into missQ's read it missed by 0.32 ns (ae913c1 seed 2)
  val asked = (looked ~~ { l =>
    val o = RenderBuf.Asked()
    o.line := l
    o.real := written.io.rd
    o
  }).s2mPipe().m2sPipe()
  val askedReal = asked.payload.real
  val fillQ = StreamFifo(Bool(), 2 * fillLines)
  val wrote = Flow(UInt(14 bits))                     // a victim's drain starting
  written.io.set << wrote
  // fillQ is never full: a miss holds a credit from the lookup to its fill, and there are fillLines of
  // them for the queue's 2 * fillLines. So its ready is not in the read's valid: from its pointers
  // through that and the bridge's pick it missed clk3d by 0.55 ns into the bridge's command (836f1f4
  // seed 5), and reached the texture side's block reads at +0.13 (f43a939 seed 3).
  io.rdAddr.valid := asked.valid && askedReal
  io.rdAddr.payload := dBase + (asked.payload.line @@ U(0, 6 bits)).resize(28 bits)
  asked.ready := !askedReal || io.rdAddr.ready
  fillQ.io.push.valid := asked.valid && (!askedReal || io.rdAddr.ready)
  assert(!(fillQ.io.push.valid && !fillQ.io.push.ready), "RenderBuf: fillQ is full", FAILURE)
  fillQ.io.push.payload := askedReal

  val gather = Reg(Vec(Bits(64 bits), 8))
  val gBeat = Reg(UInt(3 bits)) init (0)
  val lineQ = StreamFifo(Bits(512 bits), fillLines)
  lineQ.logic.ram.addAttribute("ramstyle", "MLAB, no_rw_check")      // 13 M10K otherwise, 16 deep
  lineQ.io.push.valid := io.rdData.valid && gBeat === 7
  lineQ.io.push.payload := io.rdData.payload ## gather.reverse.drop(1).reduce(_ ## _)
  when(io.rdData.valid) {
    gather(gBeat) := io.rdData.payload
    gBeat := gBeat + 1
  }

  // ---- the line store: 16 banks of one 32-bit word, one a pixel of the line --------------------------
  // MLABs: as M10K each bank of 256 bits took a whole block, 32 of the 512 in use of 553, and sat in
  // whatever column had one left, up to nine rows from the test (83ae5bf seed 4, -0.40 ns). Their
  // reads are registered, and a read in the clock of a write to the same word is not used: C's word is
  // bypassed, and a line fills only while no fragment of its group is in R, S or C (checked below).
  // They read every clock: each use of a read is one clock after its address was given, and an enable
  // for the rest was the clock's worst path once in MLABs (-0.49 ns from flushSlot through the drain's
  // test of the slot into 1,024 cells' enables, 75cfd98 seed 3).
  // Two groups of them, for the even and the odd lines of a row: a line fills in one while the depth
  // test works in the other, as it does from one line of a span to the next.
  val banks = (0 until 2).map(_ => (0 until 16).map { k =>
    val m = Mem(Bits(32 bits), nSlots / 2)
    m.addAttribute("ramstyle", "MLAB, no_rw_check")
    m
  })
  def grp(slot: UInt): UInt = slot(1 downto 1)
  def inGrp(slot: UInt): UInt = slot(slotBits - 1 downto 2) @@ slot(0 downto 0)
  val dirty = Vec.fill(nSlots)(Reg(Bits(8 bits)) init (B(0, 8 bits)))      // a bit a beat (two pixels)

  // ---- the fill, ahead of its fragment, and the head: the depth test ----------------------------------------------------
  val head = frags.io.pop
  val h = head.payload
  object H extends SpinalEnum { val Wait, ReadVictim, Fill = newElement() }
  val hs = RegInit(H.Wait)
  val filled = RegInit(False)                         // the next miss's line is in, its fragment not yet through
  // the record in registers: from the queue's MLAB through mayFill and the fill's start into the banks'
  // read address it missed clk3d by 0.11 ns (a502d6c seed 4)
  val recs = fillRecs.io.pop.m2sPipe()
  val m = recs.payload
  recs.ready := False
  val vBuf = Reg(Vec(Bits(64 bits), 8))
  val vNow = Reg(Bits(16 bits))                       // an evicted line's words written this frame
  val vLeft = Reg(Bits(8 bits)) init (B(0, 8 bits))              // the victim's beats still to drain
  // vLeft is not 0, set with it: from vLeft through the test, the fill's start and the address select
  // into the banks' read it missed clk3d by 0.09 ns (4bf4d9b seed 4)
  val vSome = RegInit(False)
  val vAddr = Reg(UInt(14 bits))
  val vPend = Reg(UInt(log2Up(fillLines) bits))
  val vRelease = Reg(Bool())                          // the drain frees vPend when it ends

  // the depth pipeline: R reads the banks, C compares and writes
  val rValid = RegInit(False)
  val rF = Reg(RenderBuf.Waiting(slotBits))
  val sValidW, cValidW = Bool()                       // S and C hold a fragment (below)
  val rIdle = !rValid && !sValidW && !cValidW

  val bankRdAddr = Vec(UInt(slotBits bits), 2)
  val bankRd = Vec((0 until 2).map(g => Vec(banks(g).map(_.readSync(inGrp(bankRdAddr(g)))))))
  val grpBusy = Bool()                                // R, S or C holds a fragment of the fill's group

  consume := False
  release.valid := False
  release.payload := vPend
  lineQ.io.pop.ready := False
  fillQ.io.pop.ready := False
  wrote.valid := False
  wrote.payload := m.vLine
  val lineHere = fillQ.io.pop.valid && (!fillQ.io.pop.payload || lineQ.io.pop.valid)

  // The line fills once every fragment that needs its slot's old line is through: the miss's own
  // fragment is at the head, or the miss before is through and none since wants the slot.
  val atHead = head.valid && h.miss
  val mayFill = recs.valid && !filled && (atHead || (m.safe && !(head.valid && grp(h.slot) === grp(m.slot))))
  val go = Bool()
  for (g <- 0 until 2) bankRdAddr(g) := go ? h.slot | rF.slot      // below: the fill's and drain's reads override
  when(hs === H.Wait && mayFill && lineHere && !vSome && !grpBusy) {
    bankRdAddr(grp(m.slot)) := m.slot                  // the victim's words, whole
    hs := H.ReadVictim
  }
  when(hs === H.ReadVictim) {
    val mask = m.victim ? dirty(m.slot) | B(0, 8 bits)
    val drain = mask =/= 0
    val vic = bankRd(grp(m.slot))
    for (j <- 0 until 8) vBuf(j) := vic(2 * j + 1) ## vic(2 * j)
    for (k <- 0 until 16) vNow(k) := vic(k)(31 downto 24).asUInt === tag
    vAddr := m.vLine
    vPend := m.pend
    vRelease := True
    vLeft := mask
    vSome := drain
    wrote.valid := drain
    when(!drain) { release.valid := True; release.payload := m.pend }
    lineQ.io.pop.ready := fillQ.io.pop.payload
    fillQ.io.pop.ready := True
    dirty(m.slot) := B(0, 8 bits)
    consume := True
    recs.ready := True
    filled := True
    hs := H.Wait
  }

  // An evicted line's farthest z to SpanSplit's table, three clocks after vBuf has it; every line's
  // entry is made 1023 as the frame's colour is cleared.
  val farV = RegNext(hs === H.ReadVictim && m.victim) init (False)
  val farIn = RegNext(Vec((0 until 16).map { k =>
    val w = vBuf(k / 2).subdivideIn(32 bits)(k % 2)
    vNow(k) ? w(23 downto 14).asUInt | U(1023, 10 bits)
  }))
  def max2(x: UInt, y: UInt): UInt = (x > y) ? x | y
  val farMid = RegNext(Vec((0 until 4).map(k => max2(max2(farIn(4 * k), farIn(4 * k + 1)), max2(farIn(4 * k + 2), farIn(4 * k + 3))))))
  val farMax = RegNext(max2(max2(farMid(0), farMid(1)), max2(farMid(2), farMid(3))))
  val farV2 = Delay(farV, 3, init = False)
  val farClear = fs === F.Clear
  io.farOn := fs === F.Render
  io.farWr.valid := farV2
  io.farWr.payload.line := Delay(vAddr, 3)
  io.farWr.payload.z := (farMax === 1023) ? U(1023, 10 bits) | (farMax + 1)
  io.farClear := farClear
  io.farClearAt := count(10 downto 0)

  // The victim moves to a second buffer to be written out, so the next can be read meanwhile.
  val dBuf = Reg(Vec(Bits(64 bits), 8))
  val dLeft = Reg(Bits(8 bits)) init (B(0, 8 bits))              // its beats still to write
  val dAddr = Reg(UInt(14 bits))
  val dPend = Reg(UInt(log2Up(fillLines) bits))
  val dRelease = Reg(Bool())

  // the victim's last beat frees its pending slot as it leaves for DDR3, not as it enters the
  // queue: a read of the line must not reach DDR3 ahead of the write-back
  backW.valid := dLeft =/= 0
  val dFirst = OHMasking.first(dLeft)
  val dBeat = OHToUInt(dFirst)
  val dRest = dLeft & ~dFirst
  backW.payload.b.addr := dBase + (dAddr @@ dBeat @@ U(0, 3 bits)).resize(28 bits)
  backW.payload.b.data := dBuf(dBeat)
  backW.payload.b.be := B"8'xFF"
  backW.payload.rel := dRest === 0 && dRelease
  backW.payload.relSlot := dPend
  when(backW.fire) { dLeft := dRest }
  when(vSome && (dLeft === 0 || (backW.ready && dRest === 0))) {
    dBuf := vBuf
    dLeft := vLeft
    dAddr := vAddr
    dPend := vPend
    dRelease := vRelease
    vLeft := B(0, 8 bits)
    vSome := False
  }
  releaseWb.valid := io.wr.fire && wq.io.pop.rel
  releaseWb.payload := wq.io.pop.relSlot

  // R: the fragment's line is present and its words are read (again every clock while it waits,
  // so the read has every write but the latest). S: the fragment's word, from that read or from a
  // write not yet in it (the fragment ahead in S, then C, then the last write), and the depth test,
  // registered. C: the write, and the colour. The compare's long path ends in S's registers; the
  // write enables of the sixteen banks start from C's.
  val sValid = RegInit(False)
  val cValid = RegInit(False)
  val sF, cF = Reg(RenderBuf.Waiting(slotBits))
  // S's result, one-hot: the test on the read's word, by two banks, or that on a bypassed word. The
  // pick of all 32 banks ahead of one register missed clk3d by 0.40 ns (83ae5bf seed 4), and by four
  // banks it was the clock's worst or second path in four seeds of six (84e5f17 seed 3, -0.02 ns).
  val sPassRd = Reg(Bits(16 bits))
  // the bypassed words', one register each: the pick of the three ahead of one register missed clk3d by
  // 0.090 ns (3c3a24a seed 3)
  val sPassBy = Reg(Bits(3 bits))
  val sPass = sPassRd.orR || sPassBy.orR
  val cPass = Reg(Bool())
  val sWord, cWord = Reg(Bits(32 bits))
  val lastWr = RegInit(False)
  val lastSlot = Reg(UInt(slotBits bits))
  val lastPx = Reg(UInt(4 bits))
  val lastWord = Reg(Bits(32 bits))

  val comb = Stream(RenderBuf.Colour())
  val cDone = !cValid || !cPass || comb.ready       // C empty, or leaving this clock
  val sMove = sValid && cDone
  val sFree = !sValid || cDone
  val rMove = rValid && sFree
  val rFree = !rValid || sFree
  go := head.valid && (!h.miss || filled) && rFree
  head.ready := go
  when(go && h.miss) { filled := False }
  when(go) { rF := h; rValid := True }.elsewhen(rMove) { rValid := False }

  // S
  val px = rF.f.x(3 downto 0)
  def same(v: Bool, f: RenderBuf.Waiting) = v && f.slot === rF.slot && f.f.x(3 downto 0) === px
  // The depth test made on each candidate word, then the result picked by the same priority: picked
  // as a word ahead of the tag and depth compares, from sPass through the bypass select into sPass it
  // missed clk3d by 0.44 ns (6063e54 seed 2 with the stronger fitter settings).
  // A word of another frame's tag is farther than any z. The tag's compare beside the depth's, not a
  // select ahead of it: through the select a bank's tag bit missed clk3d by 0.02 ns (84e5f17 seed 3).
  def passOf(w: Bits): Bool = w(31 downto 24).asUInt =/= tag || rF.f.z < w(23 downto 0).asUInt
  // the read's test made in each bank and the pixel's picked after it: with the word picked first
  // (sixteen banks' 32 bits) it missed clk3d by 0.33 ns from the banks into sPass (64f9bd4 seed 6649)
  val passRead = Vec((0 until 2).flatMap(g => bankRd(g).map(passOf)))
  val byS = same(sValid && sPass, sF)               // the newest word first
  val byC = same(cValid && cPass, cF) && !byS
  val byL = lastWr && lastSlot === rF.slot && lastPx === px && !same(cValid && cPass, cF) && !byS
  val bypass = byS || byC || byL
  val bank = grp(rF.slot) @@ px
  when(rMove) {
    sF := rF
    for (q <- 0 until 16)
      sPassRd(q) := !bypass && bank(4 downto 1) === q && (bank(0) ? passRead(2 * q + 1) | passRead(2 * q))
    sPassBy := (byL && passOf(lastWord)) ## (byC && passOf(cWord)) ## (byS && passOf(sWord))
    sWord := tag.asBits ## rF.f.z.asBits
    sValid := True
  }.elsewhen(sMove) { sValid := False }
  when(sMove) {
    cF := sF
    cPass := sPass
    cWord := sWord
    cValid := True
  }.elsewhen(cDone) { cValid := False }

  // C
  comb.valid := cValid && cPass
  comb.payload.pixel := cF.f.y @@ cF.f.x
  comb.payload.colour := cF.f.colour

  // one write port a bank (an MLAB has one): the whole line at a fill, or the pixel's word.
  // Mem.write's explicit enable is not qualified by an enclosing `when`, so it carries all of it.
  val fillNow = hs === H.ReadVictim
  val cWrite = cValid && cPass && comb.ready
  // The banks take C's word on every clock it waits, the same word each time: a read of it is bypassed from C
  // meanwhile and from lastWr after. From cLine's compare through comb.ready into their write enables it
  // missed clk3d by 0.32 ns (b6f5731 seed 2).
  val cHeld = cValid && cPass
  val cPx = cF.f.x(3 downto 0)
  for (g <- 0 until 2; k <- 0 until 16) {
    val fillG = fillNow && grp(m.slot) === g
    banks(g)(k).write(
      address = inGrp(fillG ? m.slot | cF.slot),
      data = fillG ? (fillQ.io.pop.payload ? lineQ.io.pop.payload(32 * k + 31 downto 32 * k) | stale ## B(0, 24 bits)) | cWord,
      enable = fillG || (cHeld && cPx === k && grp(cF.slot) === g))
  }

  // simulation only: S must not take a word read in the clock it was written
  val fillPrev = RegNext(fillNow) init (False)
  val fillSlotPrev = RegNext(m.slot)
  val heldPrev = RegNext(cHeld) init (False)
  val heldSlotPrev = RegNext(cF.slot)
  val heldPxPrev = RegNext(cPx)
  assert(!(rMove && ((fillPrev && rF.slot === fillSlotPrev) ||
    (heldPrev && rF.slot === heldSlotPrev && px === heldPxPrev && !bypass))),
    "RenderBuf: a bank's word read in the clock of its write is used", FAILURE)

  lastWr := False
  when(cWrite) {
    dirty(cF.slot)(cPx(3 downto 1)) := True
    lastWr := True
    lastSlot := cF.slot
    lastPx := cPx
    lastWord := cWord
  }

  grpBusy := (rValid && grp(rF.slot) === grp(m.slot)) || (sValid && grp(sF.slot) === grp(m.slot)) ||
    (cValid && grp(cF.slot) === grp(m.slot))
  sValidW := sValid
  cValidW := cValid

  // ---- colour: a write combiner of two lines ---------------------------------------------------------
  // cData fills; as a pixel of another line comes it moves whole to fData, which is written out while
  // the next fills. A line waits only for the one before it to be out.
  val cLine, fLine = Reg(UInt(13 bits))
  val cData, fData = Reg(Vec(Bits(64 bits), 8))
  val cBe, fBe = Vec.fill(8)(Reg(Bits(8 bits)) init (B(0, 8 bits)))
  // the combiner holds a pixel: set as one enters, cleared as the line moves. A register rather than
  // the OR of all 64 enables, which sat in front of the depth banks' read address through comb.ready
  // and go (the first full fit, -5.5 ns).
  val anyBe = RegInit(False)
  val fLeft = Reg(Bits(8 bits)) init (B(0, 8 bits))               // fData's beats still to write
  val cLineOf = comb.pixel(17 downto 5)
  // C's fragment is of another line than cLine: compared as the fragment enters C, with the line C's
  // last sets if that one goes in on the same clock. From cLine's compare through comb.ready and go
  // into the banks' read address it missed clk3d by 0.27 ns (8d2d0ae seed 1).
  val cDiff = Reg(Bool())
  val needFlush = comb.valid && anyBe && cDiff
  val frameFlush = fs === F.Flush && anyBe
  val flushing = fLeft =/= 0

  val cMove = !flushing && (needFlush || frameFlush)
  // whether cLine has been written this frame. A line the sweep has just done may still read as not:
  // it is then written whole again, over zeros.
  val cSeen, sSeen = LineBits(13, 2)                  // the same bits, read at cLine and at the sweep's line
  val cLineNext = comb.fire ? cLineOf | cLine
  val sLine = Reg(UInt(14 bits)) init (0)             // the sweep's line; the msb: all done
  // the bit read is sLine's: not in the clocks after a start, nor from before the last flush, whose
  // line may be this one (a flush holds the sweep off for longer than the read takes)
  val sLineNext = UInt(14 bits)
  val sValid2 = RegNext(fs === F.Render || fs === F.Flush) init (False)
  val sweepOn = sValid2 && !sLine.msb && (fs === F.Render || fs === F.Flush)
  val sSkip = sweepOn && sSeen.io.rd
  val sGo = sweepOn && !sSeen.io.rd && !flushing && !needFlush && !frameFlush &&
    (fs === F.Flush || (wq.io.occupancy === 0 && !colourWq.valid && !backWq.valid))
  val fFirst = OHMasking.first(fLeft)
  val fBeat = OHToUInt(fFirst)
  colourW.valid := flushing
  colourW.payload.rel := False
  colourW.payload.relSlot := 0
  colourW.payload.b.addr := cBase + (fLine @@ fBeat @@ U(0, 3 bits)).resize(28 bits)
  colourW.payload.b.data := fData(fBeat)
  colourW.payload.b.be := fBe(fBeat)
  when(colourW.fire) { fLeft := fLeft & ~fFirst }
  comb.ready := !needFlush
  when(cMove) {
    fLine := cLine
    for (j <- 0 until 8) {
      for (b <- 0 until 8) fData(j)(8 * b + 7 downto 8 * b) := cBe(j)(b) ? cData(j)(8 * b + 7 downto 8 * b) | B(0, 8 bits)
      fBe(j) := cSeen.io.rd ? cBe(j) | B(255, 8 bits)
      cBe(j) := B(0, 8 bits)
      fLeft(j) := cBe(j).orR || !cSeen.io.rd
    }
    anyBe := False
  }
  when(sGo) {
    fLine := sLine(12 downto 0)
    for (j <- 0 until 8) {
      fData(j) := B(0, 64 bits)
      fBe(j) := B(255, 8 bits)
    }
    fLeft := B(255, 8 bits)
  }
  sLineNext := (sGo || sSkip) ? (sLine + 1) | sLine
  sLine := (fs === F.Clear) ? U(0, 14 bits) | sLineNext
  for ((m, a) <- Seq((cSeen, cLineNext), (sSeen, sLineNext(12 downto 0)))) {
    m.io.clear := fs === F.Clear
    m.io.clearAt := count(10 downto 0)
    m.io.rdLine := a
    m.io.rdEn := True
    m.io.set.valid := cMove || sGo
    m.io.set.payload := cMove ? cLine | sLine(12 downto 0)
  }
  when(sMove) {
    val sLineOf = (sF.f.y @@ sF.f.x)(17 downto 5)
    cDiff := comb.fire ? (sLineOf =/= cLineOf) | (sLineOf =/= cLine)
  }
  when(comb.fire) {
    val off = comb.pixel(4 downto 0)
    anyBe := True
    cLine := cLineOf
    for (j <- 0 until 8; l <- 0 until 4) {
      when(off === j * 4 + l) {
        cData(j)(16 * l + 15 downto 16 * l) := comb.colour
        cBe(j)(2 * l + 1 downto 2 * l) := B"11"
      }
    }
  }

  // ---- the frame's end: every fragment through, every dirty line and the combiner written -------------
  val pipeEmpty = !prep.valid && !frags.io.push.valid && frags.io.occupancy === 0 && rIdle && missQ.io.occupancy === 0 &&
    fillRecs.io.occupancy === 0 && !recs.valid &&
    lineQ.io.occupancy === 0 && !looked.valid && !asked.valid && fillQ.io.occupancy === 0 && !vSome && dLeft === 0 && hs === H.Wait
  val flushSlot = Reg(UInt(slotBits + 1 bits))
  // The pipe was empty a clock ago and nothing has come since: tested in one clock, from the input's
  // valid through pipeEmpty's terms into fs it missed clk3d by 0.28 ns (5af08cc seed 4).
  val quiet = RegNext(fs === F.Render && finishing && pipeEmpty) init (False)
  when(fs === F.Render && quiet && !prep.valid && !io.i.valid) {
    flushSlot := 0
    fs := F.Drain
  }
  // Drain: each dirty slot read whole into the victim buffer and written back
  val drainRead = RegInit(False)
  when(fs === F.Drain) { for (g <- 0 until 2) bankRdAddr(g) := flushSlot(slotBits - 1 downto 0) }     // nothing else reads then
  when(fs === F.Drain && !vSome && !drainRead) {
    when(flushSlot.msb) {
      fs := F.Flush
    }.elsewhen(tValid(flushSlot(slotBits - 1 downto 0)) && dirty(flushSlot(slotBits - 1 downto 0)) =/= 0) {
      drainRead := True
    }.otherwise {
      flushSlot := flushSlot + 1
    }
  }
  when(drainRead) {
    val s = flushSlot(slotBits - 1 downto 0)
    val vic = bankRd(grp(s))
    for (j <- 0 until 8) vBuf(j) := vic(2 * j + 1) ## vic(2 * j)
    vAddr := tTag(s) @@ s(slotBits - 1 downto 1)
    vLeft := dirty(s)
    vSome := dirty(s) =/= 0
    vRelease := False
    dirty(s) := B(0, 8 bits)
    drainRead := False
    flushSlot := flushSlot + 1
  }
  when(fs === F.Flush && !vSome && dLeft === 0 && !anyBe && sLine.msb && !flushing && !colourWq.valid && !backWq.valid && wq.io.occupancy === 0 && !wq.io.pop.valid) {
    fs := F.Done
  }
  when(fs === F.Done) {
    io.done := True
    for (k <- 0 until nSlots) tValid(k) := False      // the next frame's tag makes every line stale
    setV.foreach(_ := False)
    fs := F.Idle
  }

  io.busy := fs =/= F.Idle
  // simulation only
  assert(vSome === (vLeft =/= 0), "RenderBuf: vSome differs from vLeft", FAILURE)
}

/** A bit for each of 2^lineBits lines, in 2^bankBits block RAMs: one set or, in each bank, one cleared
  * a clock. A read in the clock of its set gives either.
  */
case class LineBits(lineBits: Int, bankBits: Int) extends Component {
  val aw = lineBits - bankBits
  val io = new Bundle {
    val clear = in Bool ()
    val clearAt = in UInt (aw bits)
    val set = slave(Flow(UInt(lineBits bits)))
    val rdLine = in UInt (lineBits bits)
    val rdEn = in Bool ()
    val rd = out Bool ()
  }
  val bits = Vec((0 until (1 << bankBits)).map { b =>
    val m = Mem(Bool(), 1 << aw)
    m.addAttribute("ramstyle", "M10K, no_rw_check")
    m.write(io.clear ? io.clearAt | io.set.payload(lineBits - 1 downto bankBits), !io.clear,
      io.clear || (io.set.valid && io.set.payload(bankBits - 1 downto 0) === b))
    m.readSync(io.rdLine(lineBits - 1 downto bankBits), io.rdEn)
  })
  io.rd := bits(RegNextWhen(io.rdLine(bankBits - 1 downto 0), io.rdEn))
}

object RenderBuf {
  case class Asked() extends Bundle {
    val line = UInt(14 bits)
    val real = Bool()                              // in DDR3; else a cleared line
  }
  case class Beat() extends Bundle {
    val addr = UInt(28 bits)                         // byte offset from the core's DDR3 base
    val data = Bits(64 bits)
    val be = Bits(8 bits)
  }

  case class QBeat(pendBits: Int) extends Bundle {
    val b = Beat()
    val rel = Bool()                                 // the last beat of a victim: free relSlot
    val relSlot = UInt(pendBits bits)
  }

  case class Frag() extends Bundle {
    val x, y = UInt(9 bits)
    val z = UInt(24 bits)
    val colour = Bits(16 bits)
  }

  case class Waiting(slotBits: Int) extends Bundle {
    val f = Frag()
    val slot = UInt(slotBits bits)
    val miss = Bool()
  }

  /** A line to be filled: its slot, and the line there now. */
  case class Miss(slotBits: Int, pendBits: Int) extends Bundle {
    val slot = UInt(slotBits bits)
    val victim = Bool()
    val vLine = UInt(14 bits)
    val pend = UInt(pendBits bits)
    val safe = Bool()
  }

  case class Colour() extends Bundle {
    val pixel = UInt(18 bits)
    val colour = Bits(16 bits)
  }
}
