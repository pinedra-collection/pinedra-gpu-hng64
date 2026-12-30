// SPDX-License-Identifier: GPL-3.0-or-later
//
// The whole core on a MAME capture, driven the way the ARM will drive it: every write and wait is a
// ring command (docs/HOST_PORT.md) through hng64_host_file, and the displayed frame is compared.
//
//     python scripts/bench_3d.py --prep sams64:2500 && python scripts/core_prep.py sams64:2500
//     scripts/run_verilator.sh core_tb +set=sams64 +frame=2500 [+flip=1] [+ilace=1 [+prog=1] [+mix=N]] [+posh=N] [+posv=N] [+save=file.hng]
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
//
// THE PICTURE FOR HDMI (hng64_fbout). The buffer the core names when the compared frame has been shown
// has to hold that frame, black outside the game's window. A reader stands for HDMI: every 2,083,333
// clocks (60 Hz) it takes the buffer named then, and no burst may write to it or to the one named.
// The bursts cost the model's DDR3 +wcost clocks a word (1), which the reads behind them wait.
//
// +border=1: the light gun's border, drawn into the model's frame too. Not with +panel, which is read by the pixel it covers.
//
// +panel=1: the ARM's panel (hng64_panel). Two copies, at 0x31A00000 and 0x31A08000; at each vblank
// the copy the word at 0x8010 does not name gets a new picture and then the word names it, as the ARM
// does it. The frame compared has to show one such picture whole, where the panel lies, on the display
// and in HDMI's buffer; interlaced, the display's two fields are two frames, so each has its own
// picture, and HDMI's buffer the later one. +panel=2 turns it off again before the frame compared.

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
    // +ilace=1: the 15 kHz output. Two fields in a row are put together line by line and compared as the
    // frame is, and the syncs are measured
    const bool ilace = atoi(arg("ilace", "0").c_str()) != 0;
    // +prog=1: 15 kHz of the even lines every field. +mix=1, 2: the flicker filter. +posh, +posv: the
    // position, -16 to 15; what it leaves black near the VSync is not compared but counted
    const bool prog = ilace && atoi(arg("prog", "0").c_str()) != 0;
    const int mix = ilace && !prog ? atoi(arg("mix", "0").c_str()) : 0;
    const int posh = atoi(arg("posh", "0").c_str()), posv = atoi(arg("posv", "0").c_str());
    const int lat = atoi(arg("lat", "60").c_str()), busy = atoi(arg("busy", "20").c_str());
    const uint64_t gap = strtoull(arg("gap", "0").c_str(), nullptr, 10);   // clocks DDR3 spends on a read command besides its words
    const uint64_t wcost = strtoull(arg("wcost", "1").c_str(), nullptr, 10); // ... and on a word of a write burst
    const int panel = atoi(arg("panel", "0").c_str());
    const int border = atoi(arg("border", "0").c_str());
    uint64_t ddr_at = 0;               // when DDR3 is through with the reads it has

    // ---- DDR3: the ROM regions from 0x33000000 as the ARM has them, each on a 1 MB boundary (below
    // them its control block, ring and panel); the 3D's buffers start as noise ---------------------
    std::vector<uint8_t> mem(0x10000000);
    uint32_t rnd = 0x2468ACEu;
    for (size_t a = 0xE000000; a < mem.size(); a += 4) {
        rnd = rnd * 1103515245u + 12345u;
        memcpy(&mem[a], &rnd, 4);
    }
    uint32_t base[4], size[4], pos = 0x3000000;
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
    dut->ilace = ilace;
    dut->prog = prog;
    dut->mix = uint8_t(mix);
    dut->border = uint8_t(border);
    dut->pos_h = uint8_t(posh & 31);
    dut->pos_v = uint8_t(posv & 31);
    dut->por = 1;
    dut->reset = 1;
    dut->ioctl_download = 1;
    dut->ioctl_wr = 0;
    std::deque<std::pair<uint64_t, uint64_t>> rq;
    uint64_t cyc = 0, tns = 0, t3 = 0;
    // the burst being written, HDMI's reader, and what the bursts did
    uint64_t w_a = 0;
    int w_left = 0, w_len = 0;
    uint32_t scan = 2;
    uint64_t bursts = 0, w_bad = 0, w_words = 0, w_cut = 0;   // w_cut: a read or another write inside a burst
    // the panel: picture k's pixel, and the copy named last
    const uint32_t PAN_CTL = 0x1008010, PAN_A = 0x1A00000, PAN_COPY = 0x8000;
    auto pan_px = [](uint32_t k, int x, int y) { return uint16_t((x * 2029u + y * 977u + k * 7919u) ^ (uint32_t(x ^ y) << 9)); };
    uint32_t pan_k = 0, pan_frame = 0xFFFFFFFFu;
    int pan_copy = 0;
    bool pan_live = panel != 0;
    dut->fb_scan = 2;
    int c3 = 0;
    size_t ci = 0, cb = 0;                  // the next command word and its byte
    std::vector<uint32_t> px;               // the frame being shown, and the last whole one
    std::vector<uint32_t> shown;
    std::vector<uint32_t> prev;             // the one before it: the other field
    bool px_f1 = false, shown_f1 = false, prev_f1 = false;
    uint64_t frames = 0;
    bool vs_q = false, hs_q = false, vs_seen = false;
    // the syncs, in clk2x clocks: [1] counts the pixel enables and lines of the right length; by field (f1), the
    // time since the VSync before, where in its line that VSync rose, and from it to the first pixel
    uint64_t ce_at = 0, hs_at = 0, vs_at = 0, vs_per = 0, vs_in_line = 0;
    long ce_gap[2] = {0, 0}, hs_per[2] = {0, 0};
    uint64_t f_per[2] = {0, 0}, f_phase[2] = {0, 0}, f_top[2] = {0, 0};
    long hs_px[2] = {0, 0};                 // lines whose first pixel is where it should be from the HSync: [1]
    bool hb_q = true;
    long late_run = 0, late_pic = 0;        // late passes before the picture, and in it
    long late_all = 0;                      // ... and since the board left reset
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
                // a burst's first word has its address and length; the others follow it in memory
                if (w_left != 0 && dut->DDRAM_BURSTCNT != w_len) w_cut++;
                if (w_left == 0) {
                    w_a = a;
                    w_len = dut->DDRAM_BURSTCNT;
                    w_left = dut->DDRAM_BURSTCNT;
                    if (w_left > 1) {
                        bursts++;
                        const uint32_t buf = uint32_t(a >> 20) - 0xF4;
                        if (buf > 2 || buf == scan || buf == dut->fb_pub) w_bad++;
                    }
                }
                if (dut->DDRAM_BURSTCNT > 1) { ddr_at = std::max(ddr_at, uint64_t(cyc)) + wcost; w_words++; }
                for (int k = 0; k < 8; k++)
                    if ((dut->DDRAM_BE >> k) & 1) mem[w_a + k] = uint8_t(dut->DDRAM_DIN >> (8 * k));
                w_a += 8;
                w_left--;
            } else if (dut->DDRAM_RD) {
                if (w_left != 0) w_cut++;
                ddr_at = std::max(ddr_at + gap, uint64_t(cyc) + lat);
                for (int n = 0; n < int(dut->DDRAM_BURSTCNT); n++) {
                    uint64_t w = 0;
                    memcpy(&w, &mem[a + 8 * n], 8);
                    rq.emplace_back(ddr_at++, w);
                }
            }
        }
        if (cyc % 2083333 == 1500000) { scan = dut->fb_pub; dut->fb_scan = scan; }
        if (pan_live && !dut->board_reset && dut->vid_frame != pan_frame) {
            // a vblank: a new picture into the copy not named, then its name
            pan_frame = dut->vid_frame;
            pan_copy ^= 1;
            pan_k++;
            for (int y = 0; y < 70; y++)
                for (int x = 0; x < 132; x++) {
                    const uint16_t p = pan_px(pan_k, x, y);
                    memcpy(&mem[PAN_A + uint32_t(pan_copy) * PAN_COPY + 2 * uint32_t(y * 132 + x)], &p, 2);
                }
            const uint32_t w = 0x30000000u + PAN_A + uint32_t(pan_copy) * PAN_COPY + 1;
            memcpy(&mem[PAN_CTL], &w, 4);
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
        if (dut->late_now && !dut->board_reset) late_all++;
        if (dut->ce_pix) {
            if (ce_at && pic) ce_gap[cyc - ce_at == (ilace ? 10u : 5u)]++;
            ce_at = cyc;
            if (dut->hsync && !hs_q) {
                if (hs_at && pic) hs_per[cyc - hs_at == (ilace ? 7680u : 3840u)]++;
                hs_at = cyc;
            }
            hs_q = dut->hsync;
            if (dut->vsync && !vs_q) {
                prev.swap(shown);
                prev_f1 = shown_f1;
                shown.swap(px);
                shown_f1 = px_f1;
                px.clear();
                frames++;
                vs_per = cyc - vs_at;
                vs_at = cyc;
                vs_in_line = cyc - hs_at;
                vs_seen = true;
            }
            vs_q = dut->vsync;
            if (!dut->hblank && hb_q && pic) hs_px[cyc - hs_at == uint64_t(160 + 2 * posh) * (ilace ? 10 : 5)]++;
            hb_q = dut->hblank;
            if (!dut->hblank && !dut->vblank) {
                if (px.empty()) px_f1 = dut->f1;
                if (vs_seen) {                          // a field's first pixel: where its VSync was
                    vs_seen = false;
                    f_per[dut->f1] = vs_per;
                    f_phase[dut->f1] = vs_in_line;
                    f_top[dut->f1] = cyc - vs_at;
                }
                px.push_back(uint32_t(dut->r) << 16 | uint32_t(dut->g) << 8 | dut->b);
            }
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
    if (panel == 2) {                       // off again: two frames with it, then the word is 0
        next(3);
        pan_live = false;
        memset(&mem[PAN_CTL], 0, 4);
        next(2);
    }
    pic = true;
    dut->pass_en = 1;
    const uint32_t late3d = dut->st_late & 0xFFFF;
    auto n_ll = [&] { return uint32_t(dut->st_late >> 16) & 0xFFFF; };     // LINEs that came late
    if (!splits.empty() && !flip) {
        // this frame: the registers as they were at its start, then each change behind its line
        // interlaced, the frame after it the same way: a field each
        const uint32_t f0 = dut->vid_frame + 2;
        auto regs = [&](const std::vector<uint32_t> &r) { for (size_t k = 0; k < 14; k++) wr(VREG, uint32_t(4 * k), r[k]); };
        for (uint32_t f = f0; f < f0 + (ilace ? 2u : 1u); f++) {
            vbl(f, false);
            regs(splits[0].second);
            for (size_t s = 0; s < splits.size(); s++) {
                line(f, splits[s].first - 1);           // the change shows from the line after
                if (s + 1 < splits.size()) regs(splits[s + 1].second);
                else file(VREG, "videoregs.bin", 0x38);
            }
        }
        until([&] { return ci == cmd.size() && !dut->ioctl_wait; }, "the LINEs", 8);
        check(n_ll() == 0, "LINEs late", n_ll(), 0);
        next(1);
    } else {
        next(ilace ? 3 : 2);        // interlaced, both fields from after the 3D frame is on the display
    }
    pic = false;
    dut->pass_en = 0;
    // HDMI's buffer as it is now, the frame just shown in it
    const uint32_t fb_at = (0xF4u + dut->fb_pub) << 20;
    const std::vector<uint8_t> fbuf(mem.begin() + fb_at, mem.begin() + fb_at + 448 * 2048);
    const bool fb_live = dut->fb_live, pan_shown = dut->pan_on;
    const long late_before = late_run;
    const auto want = slurp(cap + "/core_want.bin");
    uint32_t win[4];
    memcpy(win, want.data(), 16);
    const size_t np = size_t(win[2]) * win[3];
    long diff = 0;
    const uint64_t s_per[2] = {f_per[0], f_per[1]}, s_phase[2] = {f_phase[0], f_phase[1]}, s_top[2] = {f_top[0], f_top[1]};
    // the lines the position leaves: from the line before VSync's on there is none
    std::vector<char> seen(win[3], 1);
    size_t n_seen = 0;
    for (size_t r = 0; r < win[3]; r++) {
        const int L = int(win[1] + r);
        seen[r] = ilace ? !(prog && (L & 1)) && L + 2 - (L & 1) < 470 - 2 * posv : L < 451 - posv;
        n_seen += size_t(seen[r]);
    }
    check(hs_px[0] == 0 && hs_px[1] > 200, "lines whose picture is not where it should be from the HSync", hs_px[0], 0);
    const size_t L0 = win[1] + (win[1] & 1);            // the window's first even line
    // from the VSync, line 473 pixel 448 of the raster in an even field, moved by the position
    const long top15 = (528 - (473 - 2 * posv) + long(L0) + 2) * 3840 - (448 - 4 * posh) * 5;
    if (ilace && prog) {
        check(!shown_f1 && !prev_f1, "a field of the odd lines", shown_f1, 0);
        check(shown.size() == n_seen * win[2], "pixels in the field", long(shown.size()), long(n_seen * win[2]));
        check(shown == prev || panel, "two fields in a row differ", 1, 0);
        check(long(s_per[0]) == 2027520, "a field's clocks", long(s_per[0]), 2027520);
        check(s_phase[0] == 0, "the VSync is not at an HSync's beginning", long(s_phase[0]), 0);
        check(long(s_top[0]) == top15, "VSync to the first pixel", long(s_top[0]), top15);
        std::vector<uint32_t> img(np, 0xFF00FFu);
        for (size_t r = 0, n = 0; r < win[3]; r++)
            if (seen[r]) {
                for (size_t x = 0; x < win[2] && n * win[2] + x < shown.size(); x++) img[r * win[2] + x] = shown[n * win[2] + x];
                n++;
            }
        shown.swap(img);
    } else if (ilace) {
        // the two fields into one frame: line L of the raster is in the field of its parity
        check(shown_f1 != prev_f1, "two fields in a row of one parity", shown_f1, !prev_f1);
        const std::vector<uint32_t> &ev = shown_f1 ? prev : shown, &od = shown_f1 ? shown : prev;
        for (int k = 0; k < 2; k++)
            if (FILE *f = fopen((cap + (k ? "/rtl_core_il_f1.bin" : "/rtl_core_il_f0.bin")).c_str(), "wb")) {
                for (const uint32_t p : k ? od : ev) { const uint8_t c[3] = {uint8_t(p >> 16), uint8_t(p >> 8), uint8_t(p)}; fwrite(c, 1, 3, f); }
                fclose(f);
            }
        check(ev.size() + od.size() == n_seen * win[2], "pixels in the two fields", long(ev.size() + od.size()), long(n_seen * win[2]));
        std::vector<uint32_t> img(np, 0xFF00FFu);
        size_t n[2] = {0, 0};
        for (size_t r = 0; r < win[3]; r++) {
            const int o = (win[1] + r) & 1;
            const std::vector<uint32_t> &src = o ? od : ev;
            if (!seen[r]) continue;
            for (size_t x = 0; x < win[2]; x++)
                if (n[o] * win[2] + x < src.size()) img[r * win[2] + x] = src[n[o] * win[2] + x];
            n[o]++;
        }
        const size_t n_ev = ev.size(), n_od = od.size();
        shown.swap(img);
        // 264 lines of 7,680 clocks a field, a pixel every ten; the VSync before the even field begins with an HSync
        // and the one before the odd field half a line before that place, so the fields are 264.5 and 263.5 lines
        // after the VSync before them, and the odd field's first line half a line further from its VSync
        const long half = (win[1] & 1) ? -3840 : 3840;
        check(long(s_top[0]) == top15, "VSync to the even field's first pixel", long(s_top[0]), top15);
        check(hs_per[0] == 0 && hs_per[1] > 400, "lines not 7,680 clocks", hs_per[0], 0);
        check(ce_gap[0] == 0, "pixel enables not ten clocks apart", ce_gap[0], 0);
        check(s_per[0] + s_per[1] == 2 * 2027520, "two fields' clocks", long(s_per[0] + s_per[1]), 2 * 2027520);
        check(long(s_per[0]) - long(s_per[1]) == 7680, "the even field's VSync is not a line further from the last than the odd's", long(s_per[0]) - long(s_per[1]), 7680);
        check(s_phase[0] == 0, "the even field's VSync is not at an HSync's beginning", long(s_phase[0]), 0);
        check(s_phase[1] == 3840, "the odd field's VSync is not half a line after an HSync's", long(s_phase[1]), 3840);
        check(long(s_top[1]) - long(s_top[0]) == half, "the odd field's first line is not half a line from the even's", long(s_top[1]) - long(s_top[0]), half);
        printf("core: fields %zu and %zu pixels; VSync to VSync %llu and %llu clocks, in its line at %llu and %llu, to the first pixel %llu and %llu%c",
               n_ev, n_od, (unsigned long long)s_per[0], (unsigned long long)s_per[1], (unsigned long long)s_phase[0],
               (unsigned long long)s_phase[1], (unsigned long long)s_top[0], (unsigned long long)s_top[1], 10);
    } else {
        const long top31 = (528 - (452 - posv) + long(win[1])) * 3840;
        check(hs_per[0] == 0 && ce_gap[0] == 0, "lines not 3,840 clocks or pixel enables not five apart", hs_per[0] + ce_gap[0], 0);
        check(long(s_per[0]) == 2027520 && long(s_top[0]) == top31, "VSync to the first pixel", long(s_top[0]), top31);
        check(shown.size() == n_seen * win[2], "pixels in the lines left", long(shown.size()), long(n_seen * win[2]));
        shown.resize(np, 0xFF00FFu);
    }
    check(dut->slow == ilace, "the 15 kHz level", dut->slow, ilace);
    check(shown.size() == np, "pixels in the window", long(shown.size()), long(np));
    // the panel: 8 from the window's top and right edge; which picture it shows is read from its first pixel
    const size_t pn_x = win[0] + win[2] - 140, pn_y = win[1] + 8;
    auto in_pan = [&](size_t x, size_t y) { return x >= pn_x && x < pn_x + 132 && y >= pn_y && y < pn_y + 70; };
    auto rgb565 = [](uint16_t p) {
        const uint32_t r = p >> 11, g = p >> 5 & 63, b = p & 31;
        return (r << 3 | r >> 2) << 16 | (g << 2 | g >> 4) << 8 | (b << 3 | b >> 2);
    };
    // which picture a row shows, from its first pixel: a row of the display's, by its line's parity,
    // and one of HDMI's buffer
    uint32_t pan_was[2] = {0, 0}, pan_fb = 0;
    long pan_diff = 0;
    auto which = [&](uint32_t p0, int row) {
        for (uint32_t k = pan_k; k + 6 > pan_k && k > 0; k--)
            if (rgb565(pan_px(k, 0, row)) == p0) return k;
        return 0u;
    };
    if (panel == 1 && shown.size() == np) {
        for (int r = 0; r < 2; r++) {
            pan_was[(pn_y + r) & 1] = which(shown[(pn_y + r - win[1]) * win[2] + (pn_x - win[0])], r);
            check(pan_was[(pn_y + r) & 1] != 0, "a panel row's first pixel is of no picture written", r, 0);
        }
        check(ilace || pan_was[0] == pan_was[1], "the panel's rows are of two pictures", pan_was[0], pan_was[1]);
        uint32_t p;
        memcpy(&p, &fbuf[pn_y * 2048 + 4 * pn_x], 4);
        pan_fb = which(p, 0);
        check(pan_fb != 0, "the first pixel of the panel in HDMI's buffer is of no picture written", long(p), 0);
    }
    check(pan_shown == (panel == 1), "the panel is on", pan_shown, panel == 1);
    std::vector<uint32_t> canvas(512 * 448, 0);
    for (size_t i = 0; i < np && i < shown.size(); i++) {
        auto model = [&](size_t j) {
            if (border) {
                const size_t x = j % win[2], y = j / win[2], bw = 16;
                auto out = [&](size_t k) { return x < bw + k || x >= win[2] - bw - k || y < 8 + k || y >= win[3] - bw - k; };
                if (out(0)) return 0xffffffu;
                if (out(4)) return 0u;
            }
            const size_t o = 16 + 3 * (flip ? 2 * np - 1 - j : j);
            return uint32_t(want[o]) << 16 | uint32_t(want[o + 1]) << 8 | want[o + 2];
        };
        uint32_t w = model(i);
        const uint32_t whole = w;                       // HDMI has the line as it is
        const size_t x = i % win[2] + win[0], y = i / win[2] + win[1];
        if (mix && i + win[2] < np) {
            const uint32_t u = model(i + win[2]);
            w = 0;
            for (int s = 0; s < 24; s += 8) {
                const uint32_t p = whole >> s & 255, q = u >> s & 255;
                w |= (mix == 1 ? (3 * p + q + 2) / 4 : (2 * p + 2 * q + 2) / 4) << s;
            }
        }
        if (!seen[i / win[2]]) shown[i] = w;            // no line there: counted above
        if (panel == 1 && in_pan(x, y)) {
            w = rgb565(pan_px(pan_was[y & 1], int(x - pn_x), int(y - pn_y)));
            pan_diff += shown[i] != w;
        }
        if (shown[i] != w && diff++ < 5)
            printf("core: (%zu,%zu) %06x, the model %06x%c", i % win[2], i / win[2] + win[1], shown[i], w, 10);
        if (x < 512 && y < 448)
            canvas[y * 512 + x] = (panel == 1 && in_pan(x, y)) ? rgb565(pan_px(pan_fb, int(x - pn_x), int(y - pn_y))) : mix || !seen[i / win[2]] ? whole : shown[i];
    }
    // HDMI's buffer against the picture shown, every pixel of the 512 x 448
    long fb_diff = 0;
    for (size_t i = 0; i < canvas.size(); i++) {
        uint32_t p;
        memcpy(&p, &fbuf[(i / 512) * 2048 + 4 * (i % 512)], 4);
        if (p != canvas[i] && fb_diff++ < 5)
            printf("core: HDMI's buffer (%zu,%zu) %08x, the display %06x%c", i % 512, i / 512, p, canvas[i], 10);
    }
    check(fb_live, "a frame named for HDMI", fb_live, 1);
    check(fb_diff == 0, "pixels of HDMI's buffer that differ from the display", fb_diff, 0);
    check(w_bad == 0, "bursts into the buffer shown or named", long(w_bad), 0);
    check(w_cut == 0, "reads or other writes inside a burst", long(w_cut), 0);
    check(dut->fb_drop == 0, "lines not written to HDMI's buffer", dut->fb_drop, 0);
    if (panel == 1) printf("core: the panel shows pictures %u and %u of %u, HDMI's buffer %u; %ld of its pixels differ on the display%c",
                           pan_was[0], pan_was[1], pan_k, pan_fb, pan_diff, 10);
    printf("core: HDMI's buffer %u: %ld of %zu pixels differ from the display; %llu bursts, %llu words%c", unsigned(fb_at >> 20) - 0xF4,
           fb_diff, canvas.size(), (unsigned long long)bursts, (unsigned long long)w_words, 10);
    if (FILE *f = fopen((cap + (ilace ? (flip ? "/rtl_core_il_flip.bin" : "/rtl_core_il.bin") : flip ? "/rtl_core_flip.bin" : "/rtl_core.bin")).c_str(), "wb")) {
        for (const uint32_t p : shown) { const uint8_t c[3] = {uint8_t(p >> 16), uint8_t(p >> 8), uint8_t(p)}; fwrite(c, 1, 3, f); }
        fclose(f);
    }

    // ---- the waits ------------------------------------------------------------------------------------------
    {
        const uint32_t vb0 = n_vb(), end0 = n_end(), l0 = n_ll();
        uint32_t e = ev_n;
        const uint32_t f = dut->vid_frame + 1;
        line(f, 100);
        until([&] { return ev_n == e + 1; }, "a LINE", 4);
        check(ev_at_frame == f, "the LINE's frame", ev_at_frame, f);
        check(ev_at_pass == 100, "the LINE's pass", ev_at_pass, 100);
        check(n_ll() == l0, "late LINEs after one in time", n_ll(), l0);
        line(f, 50);                                    // passed, this frame
        line(f - 3, 440);                               // passed, an old one
        until([&] { return ev_n == e + 3; }, "the late LINEs", 1);
        for (int i = 0; i < 8; i++) tick();
        check(n_ll() == l0 + 2, "late LINEs", n_ll(), l0 + 2);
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
    // the word's count of late passes is the bench's own, and none was left out unless one was late
    for (int i = 0; i < 8; i++) tick();
    const uint32_t w_late = uint32_t(dut->st_late >> 32) & 0xFFFF, w_skip = uint32_t(dut->st_late >> 48);
    check(w_late == uint32_t(late_all & 0xFFFF), "late passes in the status word", w_late, late_all & 0xFFFF);
    check(w_skip <= w_late, "passes not run, of those late", w_skip, w_late);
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
           "%u vblanks with the 3D late; longest line %u of 3840 clocks, %ld late in the picture, %ld while loading, %u not run: %s%c", set.c_str(), frame.c_str(), !ilace ? (flip ? " flipped" : "") : prog ? (flip ? " 15 kHz progressive, flipped" : " 15 kHz progressive") : flip ? " interlaced, flipped" : " interlaced", diff, np,
           flip ? size_t(0) : splits.size(), vbls, late3d, dut->pass_max, late_pic, late_before, w_skip,
           pass ? "PASS" : "FAIL", 10);
    delete dut;
    return pass ? 0 : 1;
}
