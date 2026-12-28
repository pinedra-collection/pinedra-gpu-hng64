// SPDX-License-Identifier: GPL-3.0-or-later
//
// The whole core on a MAME capture, driven the way the ARM will drive it: every write and wait is a
// ring command (docs/HOST_PORT.md) through hng64_host_file, and the displayed frame is compared.
//
//     python scripts/bench_3d.py --prep sams64:2500 && python scripts/core_prep.py sams64:2500
//     scripts/run_verilator.sh core_tb +set=sams64 +frame=2500 [+flip=1] [+save=file.hng]
//
// The set-up and go, the capture's 2D memories, the last two 3D frames' uploads with a VBLANK after
// each; then, once the last is on the display, one frame of the picture against core_want.bin. A
// capture whose game changed registers on screen has them changed there again, behind LINEs. +flip=1
// compares with the picture turned 180 degrees (without the LINEs: docs/HACKS.md, Flip Screen).
// +save writes the commands as a file. Then the waits themselves: a LINE
// in time, late LINEs and a late VBLANK, and the status counts; and a reset, which has to leave the
// picture black and the counts zero.
//
// A pass that starts late is reported and is not a failure while the picture is right: the passes run
// two lines ahead of the display.

#include "Vtb_core.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <utility>
#include <vector>

namespace {

std::string arg(const char *key, const char *def) {
    const char *v = Verilated::commandArgsPlusMatch(key);
    if (v && v[0]) {
        const char *eq = strchr(v, '=');
        if (eq) return std::string(eq + 1);
    }
    return def;
}

std::vector<uint8_t> slurp(const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) { fprintf(stderr, "cannot open %s%c", path.c_str(), 10); exit(2); }
    fseek(f, 0, SEEK_END);
    std::vector<uint8_t> out(size_t(ftell(f)));
    fseek(f, 0, SEEK_SET);
    if (fread(out.data(), 1, out.size(), f) != out.size()) exit(2);
    fclose(f);
    return out;
}

uint32_t be32(const std::vector<uint8_t> &v, size_t a) {
    return uint32_t(v[a]) << 24 | uint32_t(v[a + 1]) << 16 | uint32_t(v[a + 2]) << 8 | v[a + 3];
}

enum { SPR, SPRREG, VREG, PAL, TCRAM, TVRAM, DL, CTL3D, SETUP };

}  // namespace

double sc_time_stamp() { return 0; }

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const std::string set = arg("set", "sams64"), frame = arg("frame", "2500");
    const std::string cap = "debug/" + set + "-f" + frame;
    const bool flip = atoi(arg("flip", "0").c_str()) != 0;
    const int lat = atoi(arg("lat", "60").c_str()), busy = atoi(arg("busy", "20").c_str());
    const uint64_t gap = strtoull(arg("gap", "0").c_str(), nullptr, 10);   // clocks DDR3 spends on a read command besides its words
    uint64_t ddr_at = 0;               // when DDR3 is through with the reads it has

    // ---- DDR3: the ROM regions, each on a 1 MB boundary; the 3D's buffers start as noise ------------
    std::vector<uint8_t> mem(0x10000000);
    uint32_t rnd = 0x2468ACEu;
    for (size_t a = 0xE000000; a < mem.size(); a += 4) {
        rnd = rnd * 1103515245u + 12345u;
        memcpy(&mem[a], &rnd, 4);
    }
    uint32_t base[4], size[4], pos = 0;
    const char *names[4] = {"scrtile", "sprtile", "textures0", "verts"};
    for (int i = 0; i < 4; i++) {
        const auto d = slurp("debug/rom/" + set + "-" + names[i] + ".bin");
        base[i] = pos;
        size[i] = uint32_t(d.size());
        std::copy(d.begin(), d.end(), mem.begin() + pos);
        pos += (size[i] + 0xFFFFF) & ~0xFFFFFu;
    }

    // ---- the commands -------------------------------------------------------------------------------
    std::vector<uint32_t> cmd;
    auto wr = [&](int target, uint32_t byte, uint32_t data) {
        cmd.insert(cmd.end(), {0x81000000u | uint32_t(target) << 20 | 0xF0000u, byte, data});
    };
    auto line = [&](uint32_t f, uint32_t l) { cmd.insert(cmd.end(), {0x83000000u, (f & 0xFFFF) << 16 | l}); };
    auto vbl = [&](uint32_t f, bool clear) { cmd.insert(cmd.end(), {0x84000000u | uint32_t(clear) << 16, f & 0xFFFF}); };
    auto file = [&](int target, const char *nm, size_t bytes) {
        const auto d = slurp(cap + "/" + nm);
        for (size_t a = 0; a + 3 < d.size() && a < bytes; a += 4) wr(target, uint32_t(a), be32(d, a));
    };

    // the events, as sim/g3d_tb takes them
    struct Event { bool up; std::vector<uint32_t> dl; std::vector<uint32_t> wrap; };
    std::vector<Event> all;
    int samsho = 0;
    {
        FILE *f = fopen((cap + "/geo_events.txt").c_str(), "r");
        if (!f) { fprintf(stderr, "no geo_events.txt in %s%c", cap.c_str(), 10); return 2; }
        static char buf[65536];
        while (fgets(buf, sizeof buf, f)) {
            char *s = buf + 1;
            if (buf[0] == 'I') samsho = int(strtol(s, &s, 10));
            else if (buf[0] == 'C') all.push_back({false, {}, {}});
            else if (buf[0] == 'U') {
                Event e{true, {}, {}};
                for (int k = 0; k < 128; k++) {
                    const uint32_t hi = uint32_t(strtoul(s, &s, 16));
                    e.dl.push_back(hi << 16 | uint32_t(strtoul(s, &s, 16)));
                }
                for (int k = 0; k < 8; k++) {
                    uint32_t w = 0;
                    for (int b = 0; b < 4; b++) w = w << 8 | uint32_t(strtoul(s, &s, 16));
                    e.wrap.push_back(w);
                }
                all.push_back(e);
            }
        }
        fclose(f);
    }
    size_t first = 0;
    for (size_t i = all.size(), seen = 0; i-- > 0;)
        if (!all[i].up && ++seen == 2) { first = i; break; }
    Event st{true, std::vector<uint32_t>(128, 0), std::vector<uint32_t>(8, 0)};
    size_t n = 0;
    for (const uint32_t t : {0x0001u, 0x0010u, 0x0011u, 0x0012u}) {
        bool found = false;
        for (size_t i = first; i-- > 0 && !found;) {
            if (!all[i].up) continue;
            for (int k = 16; k-- > 0 && !found;)
                if (all[i].dl[8 * k] >> 16 == t) {
                    std::copy_n(all[i].dl.begin() + 8 * k, 8, st.dl.begin() + long(8 * n++));
                    found = true;
                }
        }
    }
    std::vector<Event> evs{st};
    evs.insert(evs.end(), all.begin() + long(first), all.end());
    evs.push_back({false, {}, {}});

    for (int i = 0; i < 4; i++) {
        wr(SETUP, uint32_t(8 * i), 0x30000000u + base[i]);
        wr(SETUP, uint32_t(8 * i + 4), size[i]);
    }
    wr(SETUP, 32, uint32_t(samsho) | uint32_t(set == "roadedge") << 1);
    wr(SETUP, 60, 1);
    const auto fb = slurp(cap + "/reg_fbctrl.bin");
    wr(CTL3D, 0, be32(fb, 0));
    wr(CTL3D, 8, be32(fb, 8));
    file(TVRAM, "videoram.bin", 0x80000);
    file(SPR, "spriteram.bin", 0xC000);
    file(SPRREG, "spriteregs.bin", 20);
    file(PAL, "palette.bin", 0x4000);
    file(TCRAM, "tcram.bin", 0x60);
    file(VREG, "videoregs.bin", 0x38);
    uint32_t vbls = 0;
    for (const Event &e : evs) {
        if (!e.up) { vbl(0, true); vbls++; continue; }       // number 0: always due, so the next vblank
        for (size_t k = 0; k < 8; k++) wr(CTL3D, uint32_t(16 + 4 * k), e.wrap[k]);
        for (size_t k = 0; k < 128; k++) wr(DL, uint32_t(4 * k), e.dl[k]);
        wr(DL, 0x200, 0);
    }
    const std::string save = arg("save", "");
    if (!save.empty()) {
        FILE *f = fopen(save.c_str(), "wb");
        fwrite(cmd.data(), 4, cmd.size(), f);
        fclose(f);
        printf("core: %zu bytes of commands in %s%c", 4 * cmd.size(), save.c_str(), 10);
        return 0;
    }
    std::vector<std::pair<uint32_t, std::vector<uint32_t>>> splits;
    if (FILE *f = fopen((cap + "/core_splits.txt").c_str(), "r")) {
        static char buf[1024];
        while (fgets(buf, sizeof buf, f)) {
            char *s = buf;
            const uint32_t v = uint32_t(strtoul(s, &s, 10));
            std::vector<uint32_t> r;
            for (int k = 0; k < 14; k++) r.push_back(uint32_t(strtoul(s, &s, 16)));
            splits.emplace_back(v, r);
        }
        fclose(f);
    }

    // ---- the clocks -----------------------------------------------------------------------------------
    auto *dut = new Vtb_core;
    dut->flip = flip;
    dut->por = 1;
    dut->reset = 1;
    dut->ioctl_download = 1;
    dut->ioctl_wr = 0;
    std::deque<std::pair<uint64_t, uint64_t>> rq;
    uint64_t cyc = 0, tns = 0, t3 = 0;
    int c3 = 0;
    size_t ci = 0, cb = 0;                  // the next command word and its byte
    std::vector<uint32_t> px;               // the frame being shown, and the last whole one
    std::vector<uint32_t> shown;
    uint64_t frames = 0;
    bool vs_q = false;
    long late_run = 0, late_pic = 0;        // late passes before the picture, and in it
    bool pic = false;
    uint32_t ev_at_pass = 0, ev_at_frame = 0, ev_n = 0;
    auto run3 = [&](uint64_t until) {
        while (t3 <= until) {
            c3 ^= 1;
            dut->clk3d = c3;
            dut->eval();
            t3 += 5;
        }
    };
    auto tick = [&]() {
        run3(tns);
        rnd = rnd * 1103515245u + 12345u;
        dut->DDRAM_BUSY = int((rnd >> 16) % 100) < busy;
        dut->DDRAM_DOUT_READY = !rq.empty() && rq.front().first <= cyc;
        if (dut->DDRAM_DOUT_READY) { dut->DDRAM_DOUT = rq.front().second; rq.pop_front(); }
        const bool rise1 = !(cyc & 1);
        if (rise1) {                        // for the clk1x edge that ends this clock
            dut->ioctl_wr = 0;
            if (!dut->reset && ci < cmd.size() && !dut->ioctl_wait) {
                dut->ioctl_wr = 1;
                dut->ioctl_dout = uint8_t(cmd[ci] >> (8 * cb));
                if (++cb == 4) { cb = 0; ci++; }
            }
        }
        dut->clk2x = 0;
        dut->clk1x = rise1 ? 0 : 1;
        dut->eval();
        if (!dut->por && !dut->DDRAM_BUSY) {
            const uint64_t a = uint64_t(dut->DDRAM_ADDR & 0x1FFFFFF) << 3;
            if (dut->DDRAM_WE) {
                for (int k = 0; k < 8; k++)
                    if ((dut->DDRAM_BE >> k) & 1) mem[a + k] = uint8_t(dut->DDRAM_DIN >> (8 * k));
            } else if (dut->DDRAM_RD) {
                ddr_at = std::max(ddr_at + gap, uint64_t(cyc) + lat);
                for (int n = 0; n < int(dut->DDRAM_BURSTCNT); n++) {
                    uint64_t w = 0;
                    memcpy(&w, &mem[a + 8 * n], 8);
                    rq.emplace_back(ddr_at++, w);
                }
            }
        }
        if (rise1 && dut->ev_done) {
            ev_n++;
            ev_at_frame = dut->vid_frame;
            ev_at_pass = dut->vid_pass_v ? dut->vid_pass : 0xFFFF;
        }
        run3(tns + 4);
        dut->clk2x = 1;
        dut->clk1x = rise1 ? 1 : 0;
        dut->eval();
        if (dut->late_now) (pic ? late_pic : late_run)++;
        if (dut->ce_pix) {
            if (dut->vsync && !vs_q) {
                shown.swap(px);
                px.clear();
                frames++;
            }
            vs_q = dut->vsync;
            if (!dut->hblank && !dut->vblank)
                px.push_back(uint32_t(dut->r) << 16 | uint32_t(dut->g) << 8 | dut->b);
        }
        cyc++;
        tns += 8;
    };
    int bad = 0;
    auto check = [&](bool ok, const char *what, long got, long want) {
        if (!ok) { bad++; printf("core: %s: %ld, not %ld%c", what, got, want, 10); }
    };
    auto until = [&](auto &&cond, const char *what, int vblanks) {
        const uint64_t end = cyc + uint64_t(vblanks) * 2027520;
        while (!cond() && cyc < end) tick();
        if (!cond()) { printf("core: STOPPED waiting for %s%c", what, 10); exit(1); }
    };
    auto n_vb = [&] { return uint32_t(dut->st_frames & 0xFFFF); };
    auto n_end = [&] { return uint32_t(dut->st_frames >> 16 & 0xFFFF); };
    auto n_fin = [&] { return uint32_t(dut->st_frames >> 32 & 0xFFFF); };
    auto next = [&](size_t k) { const uint64_t f = frames + k; until([&] { return frames >= f; }, "a frame", 8); };

    for (int i = 0; i < 16; i++) tick();
    dut->por = 0;
    for (int i = 0; i < 3000; i++) tick();
    dut->reset = 0;

    // ---- the picture ------------------------------------------------------------------------------------
    until([&] { return ci == cmd.size() && n_vb() == vbls && n_end() == n_fin() && dut->showing; },
          "the last 3D frame on the display", 60);
    pic = true;
    dut->pass_en = 1;
    const uint32_t late3d = dut->st_late & 0xFFFF;
    if (!splits.empty() && !flip) {
        // this frame: the registers as they were at its start, then each change behind its line
        const uint32_t f = dut->vid_frame + 2;
        auto regs = [&](const std::vector<uint32_t> &r) { for (size_t k = 0; k < 14; k++) wr(VREG, uint32_t(4 * k), r[k]); };
        vbl(f, false);
        regs(splits[0].second);
        for (size_t s = 0; s < splits.size(); s++) {
            line(f, splits[s].first - 1);           // the change shows from the line after
            if (s + 1 < splits.size()) regs(splits[s + 1].second);
            else file(VREG, "videoregs.bin", 0x38);
        }
        until([&] { return ci == cmd.size() && !dut->ioctl_wait; }, "the LINEs", 6);
        check((dut->st_late >> 16) == 0, "LINEs late", dut->st_late >> 16, 0);
        next(1);
    } else {
        next(2);
    }
    pic = false;
    dut->pass_en = 0;
    const long late_before = late_run;
    const auto want = slurp(cap + "/core_want.bin");
    uint32_t win[4];
    memcpy(win, want.data(), 16);
    const size_t np = size_t(win[2]) * win[3];
    long diff = 0;
    check(shown.size() == np, "pixels in the window", long(shown.size()), long(np));
    for (size_t i = 0; i < np && i < shown.size(); i++) {
        const size_t o = 16 + 3 * (flip ? 2 * np - 1 - i : i);
        const uint32_t w = uint32_t(want[o]) << 16 | uint32_t(want[o + 1]) << 8 | want[o + 2];
        if (shown[i] != w && diff++ < 5)
            printf("core: (%zu,%zu) %06x, the model %06x%c", i % win[2], i / win[2] + win[1], shown[i], w, 10);
    }
    if (FILE *f = fopen((cap + (flip ? "/rtl_core_flip.bin" : "/rtl_core.bin")).c_str(), "wb")) {
        for (const uint32_t p : shown) { const uint8_t c[3] = {uint8_t(p >> 16), uint8_t(p >> 8), uint8_t(p)}; fwrite(c, 1, 3, f); }
        fclose(f);
    }

    // ---- the waits ------------------------------------------------------------------------------------------
    {
        const uint32_t vb0 = n_vb(), end0 = n_end(), l0 = dut->st_late >> 16;
        uint32_t e = ev_n;
        const uint32_t f = dut->vid_frame + 1;
        line(f, 100);
        until([&] { return ev_n == e + 1; }, "a LINE", 4);
        check(ev_at_frame == f, "the LINE's frame", ev_at_frame, f);
        check(ev_at_pass == 100, "the LINE's pass", ev_at_pass, 100);
        check(dut->st_late >> 16 == l0, "late LINEs after one in time", dut->st_late >> 16, l0);
        line(f, 50);                                    // passed, this frame
        line(f - 3, 440);                               // passed, an old one
        until([&] { return ev_n == e + 3; }, "the late LINEs", 1);
        for (int i = 0; i < 8; i++) tick();
        check(dut->st_late >> 16 == l0 + 2, "late LINEs", dut->st_late >> 16, l0 + 2);
        vbl(f - 1, false);                              // late: done at the next vblank
        until([&] { return ev_n == e + 4; }, "a late VBLANK", 2);
        check(ev_at_frame == f + 1, "the late VBLANK's frame", ev_at_frame, f + 1);
        vbl(f + 3, true);                               // in time, two vblanks on
        until([&] { return ev_n == e + 5; }, "a VBLANK", 4);
        check(ev_at_frame == f + 3, "the VBLANK's frame", ev_at_frame, f + 3);
        for (int i = 0; i < 8; i++) tick();
        check(n_vb() == vb0 + 2, "VBLANKs done", n_vb(), vb0 + 2);
        check(n_end() == end0 + 1, "3D frames ended", n_end(), end0 + 1);
        until([&] { return n_fin() == n_end(); }, "the 3D frame", 4);
    }
    // ---- a reset while everything runs -------------------------------------------------------------------------
    dut->reset = 1;
    for (int i = 0; i < 16; i++) tick();
    dut->reset = 0;
    next(2);
    long lit = 0;
    for (const uint32_t p : shown) lit += p != 0;
    check(lit == 0, "pixels lit in reset", lit, 0);
    check(dut->board_reset && dut->st_frames == 0 && dut->st_late == 0, "counts in reset", long(dut->st_frames), 0);

    const bool pass = bad == 0 && diff == 0;
    printf("core: %s %s%s: %ld of %zu pixels differ from the model, %zu LINE changes; %u uploads' frames, "
           "%u vblanks with the 3D late; longest line %u of 3840 clocks, %ld late in the picture, %ld while loading: %s%c", set.c_str(), frame.c_str(), flip ? " flipped" : "", diff, np,
           flip ? size_t(0) : splits.size(), vbls, late3d, dut->pass_max, late_pic, late_before,
           pass ? "PASS" : "FAIL", 10);
    delete dut;
    return pass ? 0 : 1;
}
