// SPDX-License-Identifier: CERN-OHL-W-2.0
// From SpinalVoodoo by fayalalebrun, https://github.com/fayalalebrun/SpinalVoodoo, src/voodoo/raster/Rasterizer.scala
// at commit 28d1435. Modified for this core from 2026-10-01 on: two pixels a clock, HNG64's parameters.
// Source location of this version: https://github.com/pinedra-collection/pinedra-gpu-hng64
// Licence: rtl/3d/LICENSE.CERN-OHL-W-2.0. All changes: rtl/3d/PROVENANCE.md.
package hng64.raster

import spinal.core._
import spinal.lib._

/** A span to pixels, two a clock: a pair is a pixel and the one to its right, the last of an odd span
  * alone (its second not `ok`). SpanSplit gives x1 >= x0.
  */
case class SpanPixels(c: RasterConfig) extends Component {
  val io = new Bundle {
    val i = slave(Stream(SpanWalker.Span(c)))
    val o = master(Stream(Vec(Raster.Pixel(c), 2)))
    val busy = out Bool ()
  }
  // the second pixel's parameters, then both step by 2 dx
  val load = (io.i ~~ { s =>
    val o = SpanPixels.Load(c)
    o.s := s
    for (k <- 0 until c.nParams) o.p1.v(k) := s.p.v(k) + s.dx.v(k)
    o
  }).m2sPipe()
  val running = RegInit(False)
  val s = Reg(SpanWalker.Span(c))
  val p1 = Reg(Params(c))

  val two = s.x0 =/= s.x1
  val ending = !two || s.x0 + 1 === s.x1
  load.ready := !running || (io.o.ready && ending)     // the next span follows without a gap
  io.busy := running || load.valid
  io.o.valid := running
  for (w <- 0 until 2) {
    io.o.payload(w).x := (if (w == 0) s.x0 else s.x0 + 1)
    io.o.payload(w).y := s.y
    io.o.payload(w).p := (if (w == 0) s.p else p1)
    io.o.payload(w).attr := s.attr
    io.o.payload(w).ok := (if (w == 0) True else two)
  }

  when(load.fire) {
    s := load.payload.s
    p1 := load.payload.p1
    running := True
  }.elsewhen(io.o.fire) {
    when(ending) {
      running := False
    }.otherwise {
      s.x0 := s.x0 + 2
      for (k <- 0 until c.nParams) {
        s.p.v(k) := s.p.v(k) + (s.dx.v(k) |<< 1)
        p1.v(k) := p1.v(k) + (s.dx.v(k) |<< 1)
      }
    }
  }
}

object SpanPixels {
  case class Load(c: RasterConfig) extends Bundle {
    val s = SpanWalker.Span(c)
    val p1 = Params(c)
  }
}

/** Triangles in (the setup record: vertices sorted by y, the plane's gradients, the pixel unit's
  * fields; computed by the geometry engine's microcode, geo_engine.setup_record), the render buffer
  * written in DDR3. `start` begins a frame (colour clear, depth scrub),
  * triangles follow, `finish` once the last is in; `done` when the frame is all in DDR3. `busy`
  * covers the raster and texturing, not the render buffer (whose `done` ends a frame), and is a
  * clock late.
  */
case class Raster(c: RasterConfig) extends Component {
  val io = new Bundle {
    val tri = slave(Stream(TriangleSetup.Input(c)))
    val depthRd = master(Stream(UInt(28 bits)))    // hng64_ddram's client port: eight words a read
    val depthData = slave(Flow(Bits(64 bits)))
    val wr = master(Stream(RenderBuf.Beat()))      // hng64_ddram's writer
    val urgent = out Bool ()
    val start = in Bool ()
    val full = in Bool ()
    val tag = in UInt (8 bits)
    val scrub = in UInt (7 bits)
    val colourBase = in UInt (28 bits)
    val depthBase = in UInt (28 bits)
    val finish = in Bool ()
    val done = out Bool ()
    val blockStart = in Bool ()                    // TexBlock: the start-up copy of textures0
    val blockSrc = in UInt (28 bits)
    val blockGroups = in UInt (12 bits)
    val blockDone = out Bool ()
    val texBase = in UInt (28 bits)                // the blocked textures' byte offset in DDR3
    val texRd = master(Stream(UInt(28 bits)))      // hng64_ddram's client port: four words a read
    val texData = slave(Flow(Bits(64 bits)))
    val busy = out Bool ()
  }
  val setup = TriangleSetup(c)
  val walker = SpanWalker(c)
  val split = SpanSplit(c)
  val pixels = SpanPixels(c)
  val pixUnit = Seq.fill(2)(PixelUnit(c))             // in step: the same valid and ready
  val holes = TexHoles(c)
  val texCache = TexCache(c)
  val renderBuf = RenderBuf(c)
  val texBlock = TexBlock()

  // A register between the geometry engine's triangle and the setup (2.7 ns over clk2x across them), whose
  // ready is "empty": with the setup's ready passed through it, from the walker's left edge row through
  // the span's visibility, the walker's and the setup's ready into the triangle queue's pop missed clk3d
  // by 0.302 ns (a46ee1d seed 4). The setup holds a triangle for clocks, so one in two is no limit.
  val triIn = io.tri.halfPipe()
  setup.io.i << triIn
  walker.io.i << setup.io.o
  val spanParams = SpanParams(c)
  // a skid buffer between the walker and SpanParams, so the walker's ready is a register (from
  // the span queue's fill back into the walker's state it missed clk2x by 2.1 ns)
  // The span's offsets from the triangle's first vertex are made ahead of it: made after it, from its
  // row through the subtract into SpanParams' input register, which sits in a multiplier's block,
  // missed clk3d by 0.084 ns, 8.3 of its 9.8 ns in two routes (76189a4 seed 3).
  val walkOut = (walker.io.o ~~ { w => SpanParams.offs(c, w, setup.io.o.payload) }).s2mPipe()
  spanParams.io.i << walkOut
  spanParams.io.tri := setup.io.o.payload
  walker.io.drained := spanParams.io.idle && !walker.io.o.valid && !walkOut.valid
  // long and short spans even out here: the walker's search and the pixels limit in turn
  val spanQ = StreamFifo(SpanWalker.Span(c), 256)
  // SpanParams' ready is a register, "the queue had more than two free a clock ago": as the queue's own
  // ready, from its pointers' compare back through SpanParams' stages into its input register's enable
  // it missed clk3d by 0.35 ns (5af08cc seed 6). The queue then holds two spans fewer.
  val spanRoom = RegNext(spanQ.io.availability > 2) init (False)
  spanQ.io.push.valid := spanParams.io.o.valid && spanRoom
  spanQ.io.push.payload := spanParams.io.o.payload
  spanParams.io.o.ready := spanRoom
  assert(!(spanQ.io.push.valid && !spanQ.io.push.ready), "Raster: the span queue is full", FAILURE)   // simulation only
  val spans = spanQ.io.pop.m2sPipe()                  // the block RAM's output, registered
  split.io.i << spans
  split.io.farWr << renderBuf.io.farWr
  split.io.farOn := renderBuf.io.farOn
  split.io.farClear := renderBuf.io.farClear
  split.io.farClearAt := renderBuf.io.farClearAt
  pixels.io.i << split.io.o
  val skid0 = pixels.io.o.s2mPipe()                   // skid buffers: ready is registered here
  skid0.ready := pixUnit(0).io.i.ready
  val pair = Stream(Vec(PixelUnit.Out(c), 2))
  pair.valid := pixUnit(0).io.o.valid
  for (w <- 0 until 2) {
    pixUnit(w).io.i.valid := skid0.valid
    pixUnit(w).io.i.payload := skid0.payload(w)
    pixUnit(w).io.o.ready := pair.ready
    pair.payload(w) := pixUnit(w).io.o.payload
  }
  holes.io.i << pair.s2mPipe()
  holes.io.wr << texBlock.io.hole
  val skid1 = holes.io.o.s2mPipe()
  texCache.io.i << skid1
  texCache.io.texBase := io.texBase
  // the texture read port and the writer are TexBlock's while it runs (the 3D is idle then)
  val blocking = texBlock.io.busy
  texBlock.io.start := io.blockStart
  texBlock.io.src := io.blockSrc
  texBlock.io.dst := io.texBase
  texBlock.io.groups := io.blockGroups
  io.blockDone := texBlock.io.done
  io.texRd << StreamMux(blocking.asUInt, Seq(texCache.io.rdAddr, texBlock.io.rdAddr))
  texCache.io.rdData.valid := io.texData.valid && !blocking
  texCache.io.rdData.payload := io.texData.payload
  texBlock.io.rdData.valid := io.texData.valid && blocking
  texBlock.io.rdData.payload := io.texData.payload
  val skid2 = texCache.io.o.s2mPipe()
  renderBuf.io.i << skid2
  io.depthRd << renderBuf.io.rdAddr
  renderBuf.io.rdData << io.depthData
  io.wr << StreamMux(blocking.asUInt, Seq(renderBuf.io.wr, texBlock.io.wr))
  io.urgent := renderBuf.io.urgent
  renderBuf.io.start := io.start
  renderBuf.io.full := io.full
  renderBuf.io.tag := io.tag
  renderBuf.io.scrub := io.scrub
  renderBuf.io.colourBase := io.colourBase
  renderBuf.io.depthBase := io.depthBase
  renderBuf.io.finish := io.finish
  io.done := renderBuf.io.done
  // the engine holds each triangle until the setup has read it
  // Every stage's valid, a clock late, in three registers ORed after them. As one register after the whole
  // OR (in hng64_3d) it missed clk3d by 0.014 ns from the setup's state (5910463 seed 4); a clock late
  // because from a stage's register through the OR into r_finish it missed by 0.06 (0bef6e5 seed 3).
  val busyA = RegNext(io.tri.valid || triIn.valid || setup.io.o.valid || walker.io.busy || walkOut.valid || !spanParams.io.idle)
  val busyB = RegNext(spanQ.io.occupancy =/= 0 || spans.valid || split.io.busy || pixels.io.busy || skid0.valid || pixUnit(0).io.busy)
  val busyC = RegNext(holes.io.i.valid || holes.io.busy || skid1.valid || texCache.io.busy || skid2.valid)
  io.busy := busyA || busyB || busyC
}

object Raster {
  case class Pixel(c: RasterConfig) extends Bundle {
    val x, y = UInt(9 bits)
    val p = Params(c)
    val attr = Bits(c.attrBits bits)
    val ok = Bool()                                // a pixel of the span; false: carried, not drawn
  }
}

/** Writes rtl/3d/hng64_raster.v (scripts/gen_3d_rtl.sh). */
object GenRaster extends App {
  SpinalConfig(
    mode = Verilog,
    targetDirectory = args.headOption.getOrElse("."),
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC),
    oneFilePerComponent = false,
    globalPrefix = "hng64_raster_",
    inlineRom = true                   // no $readmemb file: its path differs between tools
  ).generate(Raster(RasterConfig()).setDefinitionName("hng64_raster"))
}
