// SPDX-License-Identifier: GPL-3.0-or-later
//
// arm_host and hng64_host_ddr (tb_host.sv) against a model of the ARM: random rings of every command,
// in sessions that end at the ring's tail, are cut off by a new epoch, or by the core's reset.
// Checked: the board's writes and its LINE and VBLANK one for one and in order, a fence written only
// after everything before it, the status words, head and count, the poll's interval, no DDR3 access
// outside 0x30000000-0x3FFFFFFF, the input ring, the OSD's words, the display word, and how many
// replies wait in hng64_host_ddr. From the Hornet core's sim/host_tb.
//
//     scripts/run_verilator.sh host_tb [+seed=N] [+sessions=N] [+lat=N] [+busy=N]
#include "Vtb_host.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <vector>

double sc_time_stamp() { return 0; }
static const uint32_t CTRL = 0x31000000, RING = 0x31800000, DATA = 0x32000000, POLL = 1024, TAG = 0x34364850;
static std::vector<uint8_t> mem(0x10000000);           // 0x30000000 on
static int errors = 0;
static uint64_t now = 0;                                // clk1x clocks
#define FAIL(...) do { if (errors++ < 20) { fprintf(stderr, "clock %llu: ", (unsigned long long)now); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
static uint32_t rd32(uint32_t a) { uint32_t v; memcpy(&v, &mem[a - 0x30000000], 4); return v; }
static uint64_t rd64(uint32_t a) { uint64_t v; memcpy(&v, &mem[a - 0x30000000], 8); return v; }
static void wr32(uint32_t a, uint32_t v) { memcpy(&mem[a - 0x30000000], &v, 4); }
static uint32_t rnd(uint32_t n) { return ((uint32_t)rand() << 15 ^ (uint32_t)rand()) % n; }
static uint32_t rnd32() { return (uint32_t)rand() << 30 ^ (uint32_t)rand() << 15 ^ (uint32_t)rand(); }

// what the board is to see: a write (ev 0), a LINE (1) or a VBLANK (2)
struct It {
    unsigned ev, sel, addr, be, data, clear, frame, line;
    bool operator==(const It &o) const {
        if (ev != o.ev) return false;
        if (ev == 0) return sel == o.sel && addr == o.addr && be == o.be && data == o.data;
        if (ev == 1) return frame == o.frame && line == o.line;
        return frame == o.frame && clear == o.clear;
    }
};
static std::deque<It> expect;
static uint64_t taken = 0;                              // ... and those gone in this session
static std::map<uint32_t, std::pair<uint32_t, uint64_t>> fences; // address: value, the items before it
static bool in_session = false;
static uint64_t last_poll = 0, max_poll = 0;
static unsigned max_fill = 0;
static uint64_t n_ev = 0;

static Vtb_host *t;
static int lat = 30, busy_pct = 15, ready_pct = 80;
struct Rd { std::vector<uint64_t> d; size_t k = 0; uint64_t ready; };
static std::deque<Rd> rq;
static uint64_t now2 = 0;                               // clk2x clocks

static void got(const It &w) {
    if (expect.empty()) FAIL("the board got what is not in the ring: %u %u %06X %X %08X", w.ev, w.sel, w.addr, w.be, w.data);
    else {
        const It &x = expect.front();
        if (!(x == w)) FAIL("the board got %u: %u %06X %X %08X / %u %u %u, expected %u: %u %06X %X %08X / %u %u %u",
                            w.ev, w.sel, w.addr, w.be, w.data, w.frame, w.line, w.clear, x.ev, x.sel, x.addr, x.be, x.data, x.frame, x.line, x.clear);
        expect.pop_front();
    }
    taken++;
}

// one clk2x edge: the DDR3 port's model
static void edge2(bool with1x) {
    bool ddr_we = t->DDRAM_WE && !t->DDRAM_BUSY, ddr_rd = t->DDRAM_RD && !t->DDRAM_BUSY;
    uint32_t a = t->DDRAM_ADDR; unsigned n = t->DDRAM_BURSTCNT; uint64_t din = t->DDRAM_DIN; unsigned be = t->DDRAM_BE;
    if ((ddr_we || ddr_rd) && (a >> 25) != 3) FAIL("DDR3 access at %08X", a * 8);
    t->clk2x = 1; if (with1x) t->clk1x = 1;
    t->eval(); now2++;
    if (ddr_we) {
        uint32_t b = a * 8;
        if (n != 1) FAIL("a write of %u beats", n);
        if (b >= 0x30000000 && b < 0x40000000) for (int k = 0; k < 8; k++) if (be >> k & 1) mem[b - 0x30000000 + k] = (uint8_t)(din >> 8 * k);
        for (int h = 0; h < 2; h++) if (be >> (4 * h) & 1) {
            auto f = fences.find(b + 4 * h);
            if (f == fences.end()) continue;
            if (rd32(f->first) != f->second.first) FAIL("fence %08X: %08X, expected %08X", f->first, rd32(f->first), f->second.first);
            if (taken < f->second.second) FAIL("fence %08X after %llu of %llu items", f->first, (unsigned long long)taken, (unsigned long long)f->second.second);
            fences.erase(f);
        }
    }
    if (ddr_rd) {
        Rd r; r.ready = now2 + lat + rnd(lat + 1);
        for (unsigned k = 0; k < n; k++) r.d.push_back((a >> 25) == 3 ? rd64((a + k) * 8) : 0);
        rq.push_back(std::move(r));
        if (a * 8 == CTRL + 0x20) {
            if (last_poll && in_session) {
                if (now - last_poll > POLL + 400) FAIL("%llu clocks since the last poll", (unsigned long long)(now - last_poll));
                if (now - last_poll > max_poll) max_poll = now - last_poll;
            }
            last_poll = now;
        }
    }
    t->DDRAM_DOUT_READY = 0;
    if (!rq.empty() && rq.front().ready <= now2) {
        t->DDRAM_DOUT_READY = 1; t->DDRAM_DOUT = rq.front().d[rq.front().k++];
        if (rq.front().k == rq.front().d.size()) rq.pop_front();
    }
    t->DDRAM_BUSY = (int)rnd(100) < busy_pct;
    t->eval(); t->clk2x = 0; if (!with1x) t->clk1x = 0;
    t->eval();
}

// the menu text as arm_host writes it
static uint8_t str[1024];
static unsigned str_n, str_low;

// one clk1x clock
static void clock1() {
    if (t->str_we) { str[t->str_wa] = t->str_wd; str_n++; if (t->str_wa < 96) str_low++; }
    t->hw_ready = (int)rnd(100) < ready_pct && !t->brd_rst;
    t->ev_ready = (int)rnd(100) < ready_pct / 4 && !t->brd_rst;
    t->eval();
    bool take = t->hw_valid && t->hw_ready, etake = t->ev_valid && t->ev_ready;
    It w{0, t->hw_sel, t->hw_addr, t->hw_be, t->hw_wdata, 0, 0, 0};
    It e{t->ev_vblank ? 2u : 1u, 0, 0, 0, 0, t->ev_clear, t->ev_frame, t->ev_line};
    if (t->hw_valid && t->ev_valid) FAIL("a write and a wait together");
    if (t->rq_fill > max_fill) max_fill = t->rq_fill;
    now++;
    edge2(true);
    if (take) got(w);
    if (etake) { got(e); n_ev++; }
    edge2(false);
    if (rnd(700) == 0) t->st_frames = (uint64_t)rnd32() << 32 | rnd32();
    if (rnd(5000) == 0) t->st_late = (uint64_t)rnd32() << 32 | rnd32();
}
template <class F> static bool until(F f, uint64_t limit, const char *what) {
    uint64_t e = now + limit;
    while (!f()) { clock1(); if (now > e) { FAIL("no %s in %llu clocks", what, (unsigned long long)limit); return false; } }
    return true;
}

// the ARM's side of a session
struct Arm {
    uint32_t size = 1024, tail = 0, epoch = 0, cmds = 0, data = 0, fence_n = 0;
    uint64_t made = 0;                                  // items put in the ring
    void put(uint32_t w) { wr32(RING + 4 * tail, w); tail = (tail + 1) % size; }
    uint32_t room() { return (rd32(CTRL + 0x38) - tail - 1) & (size - 1); }
    void item(It w) { expect.push_back(w); made++; }
    void ring() { wr32(CTRL + 0x30, epoch << 20 | tail); }
    void start(uint32_t sz) {
        size = sz; tail = cmds = 0; made = taken = 0; epoch = (epoch + 1) & 0xFFF;
        wr32(CTRL + 0x20, RING); wr32(CTRL + 0x24, size); ring();
    }
    bool wrap = false;                                  // commands go across the ring's end (the ARM's never do)
    void begin(uint32_t n) { if (!wrap && tail + n > size) while (tail) { put(0); cmds++; } cmds++; }
    // k: 0-44 WRITE, 45-64 COPY, 65-71 LINE, 72-79 VBLANK, 80-89 FENCE, 90-99 NOP
    void command() { command(rnd(100)); }
    void command(unsigned k) {
        if (k < 45) {
            unsigned sel = rnd(9), be = 1 + rnd(15); uint32_t ad = rnd(1 << 22), d = rnd32();
            begin(3); put(0x81u << 24 | sel << 20 | be << 16); put(ad * 4); put(d); item({0, sel, ad, be, d, 0, 0, 0});
        } else if (k < 65) {
            unsigned sel = rnd(9); uint32_t n = rnd(8) ? rnd(40) : rnd(600), ad = rnd((1 << 22) - 600);
            if (data + 4 * n + 8 > 0x100000) data = 0;
            begin(4); put(0x80u << 24 | sel << 16); put(ad * 4); put(DATA + data); put(n);
            for (uint32_t i = 0; i < n; i++) {
                uint32_t v = rnd32(); wr32(DATA + data + 4 * i, v); item({0, sel, ad + i, 15, v, 0, 0, 0});
            }
            data = (data + 4 * n + 7) & ~7u;
        } else if (k < 72) {
            unsigned fr = rnd(1 << 16), ln = rnd(512);
            begin(2); put(0x83u << 24 | rnd(1 << 16)); put(fr << 16 | rnd(128) << 9 | ln); item({1, 0, 0, 0, 0, 0, fr, ln});
        } else if (k < 80) {
            unsigned fr = rnd(1 << 16), cl = rnd(2);
            begin(2); put(0x84u << 24 | cl << 16 | rnd(1 << 16)); put(rnd(1 << 16) << 16 | fr); item({2, 0, 0, 0, 0, cl, fr, 0});
        } else if (k < 90) {
            uint32_t ad = CTRL + 0x1000 + 0x100 + 4 * (fence_n++ % 512), v = rnd32();
            while (fences.count(ad)) ad = CTRL + 0x1100 + 4 * (fence_n++ % 512);
            begin(3); put(0x05u << 24); put(ad); put(v); fences[ad] = {v, made};
        } else { begin(1); put(0); }
    }
};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    auto arg = [&](const char *n, int d) { const char *s = Verilated::commandArgsPlusMatch(n); return s && *s ? atoi(strchr(s, '=') + 1) : d; };
    int seed = arg("seed=", 1), sessions = arg("sessions=", 40);
    lat = arg("lat=", 30); busy_pct = arg("busy=", 15);
    srand(seed);
    t = new Vtb_host;
    for (auto &b : mem) b = (uint8_t)rand();
    // what an earlier core left: a tail, an epoch, OSD words with their tags
    wr32(CTRL + 0x60, 0xFFFF); wr32(CTRL + 0x64, 0x45444948); wr32(CTRL + 0x68, 0xFFFFFFFF); wr32(CTRL + 0x6C, 0x444C4F48);
    wr32(CTRL + 0x48, 0x00020F0F); wr32(CTRL + 0x4C, 0x534F5041); wr32(CTRL + 0x50, 0x1000); wr32(CTRL + 0x54, 0x54494157);
    t->disp_base = 0x3F500000; t->st_mem = 0x0000000700000009ull;
    t->rst = 1; t->restart = 1; t->status = 0; t->traffic = 1;
    for (int i = 0; i < 20; i++) clock1();
    t->rst = 0;
    for (int i = 0; i < 300; i++) clock1();
    if (rd32(CTRL + 0x10) == TAG) FAIL("the core's words are written while it is held in reset");
    if (!t->brd_rst) FAIL("the board is out of reset while the core is held in it");
    t->restart = 0;
    Arm arm;
    arm.epoch = rd32(CTRL + 0x30) >> 20;
    auto up = [&]() {
        until([&] { return rd32(CTRL + 0x10) == TAG && rd32(CTRL + 0x3C) == 0xFFFFFFFF; }, 20000, "identity");
        if (rd32(CTRL + 0x14) != 1 || rd64(CTRL + 0xC0) != ((uint64_t)TAG << 32 | 0x00010016) || rd64(CTRL + 0x58) != 0x30001ull || rd64(CTRL + 0x18) != 0)
            FAIL("identity words");
        if (rd64(CTRL + 0x180) != 0x46524D50ull || rd64(CTRL + 0x188) != 0x01C002003F400000ull || rd64(CTRL + 0x190) != 2048) FAIL("the frame's descriptor");
        if (rd64(CTRL + 0x8010) != 5ull << 32) FAIL("the panel's words: %016llX", (unsigned long long)rd64(CTRL + 0x8010));
    };
    wr32(CTRL + 0x8010, 0x31A00001); wr32(CTRL + 0x8014, 0);
    up();
    if (rd64(CTRL + 0x60) || rd64(CTRL + 0x68) || rd64(CTRL + 0x48) || rd64(CTRL + 0x50)) FAIL("an earlier core's words kept");
    for (int i = 0; i < 5000; i++) clock1();             // the old epoch's ring is left alone (expect is empty)
    if (t->osd_hide) FAIL("an earlier core's lines hidden");
    // the position and the flicker filter: the options' until 0x48 has its tag, then 0x48's, whatever the options say
    auto pos = [&](unsigned h, unsigned v, unsigned mix, const char *what) {
        for (int i = 0; i < 3 * POLL; i++) clock1();
        if ((t->pos_h & 31) != h || (t->pos_v & 31) != v || t->pos_mix != mix) FAIL("%s: position %u, %u, filter %u", what, t->pos_h & 31, t->pos_v & 31, t->pos_mix);
    };
    pos(0, 0, 0, "after the load");
    t->status = 21u << 8 | 9u << 13 | 2u << 18; pos(21, 9, 2, "the options'");
    wr32(CTRL + 0x48, 0x0001031Eu); pos(21, 9, 2, "0x48 without its tag");
    wr32(CTRL + 0x4C, 0x534F5041); pos(30, 3, 1, "0x48's");
    t->status = 0; pos(30, 3, 1, "0x48's after a change of the options");
    wr32(CTRL + 0x4C, 0); pos(0, 0, 0, "the tag gone");
    // the wait for a frame
    if (t->wait_max) FAIL("an earlier core's wait");
    wr32(CTRL + 0x50, 0xFF1F47D0); for (int i = 0; i < 3 * POLL; i++) clock1();
    if (t->wait_max) FAIL("a wait without its tag");
    wr32(CTRL + 0x54, 0x54494157); for (int i = 0; i < 3 * POLL; i++) clock1();
    if (t->wait_max != 0x1F47D0) FAIL("the wait %06X", t->wait_max);
    wr32(CTRL + 0x60, 0x0005); wr32(CTRL + 0x64, 0x45444948);
    // options held: bits 6:1 at 0x2A; hps_io's answer is the option word taking opt_new
    wr32(CTRL + 0x68, 0x007E002A); wr32(CTRL + 0x6C, 0x444C4F48); t->status = 0x100000001000ull;
    until([&] { return t->opt_set; }, 5000, "option request");
    if (t->opt_new != 0x102A) FAIL("held options %04X", t->opt_new);
    t->status = (t->status & ~0xFFFFull) | t->opt_new;

    unsigned edge_n = 0;
    uint64_t total = 0, aborts = 0, resets = 0, stops = 0, cmds = 0;
    for (int s = 0; s < sessions; s++) {
        t->traffic = rnd(2); ready_pct = rnd(3) ? 80 : 25;
        expect.clear(); fences.clear();
        arm.wrap = rnd(4) == 0;
        arm.start(16u << (rnd(3) ? 4 + rnd(8) : 2));
        if (!until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "epoch acknowledged")) break;
        in_session = true; last_poll = 0;
        int end = rnd(6), n = 20 + rnd(400), badk = 0;            // 0 a new epoch cuts it off, 1 the core's reset, 2 an unknown command
        for (int i = 0; i < n; i++) {
            if (arm.room() < 12) arm.ring();
            if (!until([&] { return arm.room() >= 12; }, 400000, "room")) break;
            arm.command();
            if (rnd(4) == 0) { arm.ring(); for (int k = rnd(rnd(8) ? 50 : 3000); k > 0; k--) clock1(); }
        }
        cmds += arm.cmds;
        if (end == 2) {
            static const uint32_t bad[3] = {0x03000000, 0x82000000, 0x81900000};       // unknown, READ, target 9
            arm.ring(); until([&] { return arm.room() >= 8; }, 400000, "room");
            badk = rnd(3);
            arm.put(bad[badk] + rnd(1000)); arm.put(0x81100000); arm.put(0); arm.put(0xBAD);
        }
        arm.ring();
        if (end == 0 || end == 1) {
            for (int k = rnd(3000); k > 0; k--) clock1();
            in_session = false;
            total += taken;
            if (end == 1) {
                resets++;
                t->restart = 1; t->status |= 1;
                until([&] { return t->brd_rst; }, 20000, "board reset");
                expect.clear(); fences.clear();
                for (int k = rnd(500); k > 0; k--) clock1();
                t->restart = 0; t->status &= ~1ull;
                wr32(CTRL + 0x10, 0);
                up();
                for (int k = 0; k < 4000; k++) clock1();  // the old epoch is not taken up again
                if (rd32(CTRL + 0x3C) != 0xFFFFFFFF) FAIL("a session after the reset");
                if (t->osd_hide != 5) FAIL("the hidden lines lost in the reset");
            } else {
                aborts++;
                // the old session's writes may go on until the board's reset
                uint32_t old = arm.epoch; arm.epoch = (old + 1) & 0xFFF; arm.tail = 0; arm.ring();
                until([&] { return t->brd_rst; }, 20000, "board reset");
                expect.clear(); fences.clear(); arm.epoch = (old + 1) & 0xFFF;
                until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "the cut session's epoch");
            }
            continue;
        }
        // a bad opcode stops the ring at its first word, a bad target after the command's three
        uint32_t want = end == 2 ? (arm.tail + arm.size - (badk == 2 ? 1 : 3)) % arm.size : arm.tail;
        until([&] { return rd32(CTRL + 0x38) == want && expect.empty() && fences.empty(); }, 1600000, "the ring's end");
        for (int k = 0; k < 3000; k++) clock1();
        in_session = false; total += taken;
        if (rd32(CTRL + 0x38) != want) FAIL("head %u, expected %u", rd32(CTRL + 0x38), want);
        if (rd32(CTRL + 0x18) != arm.cmds || rd32(CTRL + 0x1C) != (end == 2 ? 2u : 0u)) FAIL("%u commands (%X), expected %u", rd32(CTRL + 0x18), rd32(CTRL + 0x1C), arm.cmds);
        if (end == 2) stops++;
        until([&] { return rd64(CTRL + 0x8000) == t->st_frames && rd64(CTRL + 0x8008) == t->st_late; }, 1000, "status words");
    }
    // every command with 1 to 12 words left before the ring's end, NOPs filling what is too short for
    // it, rung with the words before it and on their own
    {
        t->traffic = 1; ready_pct = 80; expect.clear(); fences.clear(); arm.wrap = false;
        arm.start(64);
        until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "epoch acknowledged");
        in_session = true; last_poll = 0;
        auto drained = [&] { return rd32(CTRL + 0x38) == arm.tail && expect.empty() && fences.empty(); };
        static const unsigned kind[6] = {0, 45, 65, 72, 80, 90};
        for (int split = 0; split < 2; split++) for (unsigned left = 1; left <= 12; left++) for (int c = 0; c < 6; c++) {
            while (arm.tail != 64 - left) { arm.begin(1); arm.put(0); if (arm.room() < 12) { arm.ring(); until(drained, 20000, "NOPs"); } }
            if (split) { arm.ring(); until(drained, 20000, "NOPs"); }
            arm.command(kind[c]);
            arm.command(80);
            arm.ring();
            until(drained, 100000, "the command at the ring's end");
            for (int k = 0; k < 200; k++) clock1();
            if (rd32(CTRL + 0x18) != arm.cmds || rd32(CTRL + 0x1C)) FAIL("%u words left, command %d: %u commands (%X), expected %u", left, c, rd32(CTRL + 0x18), rd32(CTRL + 0x1C), arm.cmds);
            edge_n++;
        }
        in_session = false; cmds += arm.cmds; total += taken;
    }
    // a program's OSD lines: taken at a new number, 928 characters from 0x3000 to the text's 96 on; a
    // number given while they are copied starts the copy again; the same number or 0 copies nothing
    {
        auto lines = [&](unsigned num, unsigned salt) {
            for (unsigned i = 0; i < 928; i++) { wr32(CTRL + 0x3000 + 8 * i, 0xABCDEF00u | ((i * 7 + salt) & 0xFF)); wr32(CTRL + 0x3004 + 8 * i, 0x55AA55AA); }
            wr32(CTRL + 0x60, num << 16 | 0x0005); wr32(CTRL + 0x64, 0x45444948);
        };
        auto same = [&](unsigned salt) { for (unsigned i = 0; i < 928; i++) if (str[96 + i] != ((i * 7 + salt) & 0xFF)) return false; return true; };
        for (int k = 0; k < 3000; k++) clock1();
        if (str_n) FAIL("%u characters written with no lines given", str_n);
        lines(1, 3);
        until([&] { return str_n >= 928; }, 58 * (POLL + 400) + 4000, "the lines' copy");
        for (int k = 0; k < 4 * POLL; k++) clock1();
        if (str_n != 928 || str_low || !same(3)) FAIL("the lines: %u characters, %u below 96, %s", str_n, str_low, same(3) ? "right" : "wrong");
        if (t->osd_hide != 5) FAIL("lines hidden %04X with a number given", t->osd_hide);
        lines(2, 91);
        until([&] { return str_n >= 928 + 320; }, 30 * (POLL + 400), "the second copy");
        lines(3, 200);
        until([&] { return same(200); }, 70 * (POLL + 400), "the copy begun again");
        unsigned n = str_n;
        lines(3, 17); lines(0, 17);
        for (int k = 0; k < 6 * POLL; k++) clock1();
        if (str_n != n + 0 && !same(200)) FAIL("the lines copied again with no new number");
        for (int k = 0; k < 62 * POLL; k++) clock1();
        if (!same(200) || str_low) FAIL("the lines changed with no new number (%u characters)", str_n - n);
    }
    // the input ring: a key, pad 0, then the framework's events for pads 1 and 2 as they come; the options,
    // a pulsed line, the display word
    for (int k = 0; k < 2000; k++) clock1();
    uint32_t n0 = rd32(CTRL + 0x2000); if (n0 > 100000) n0 = 0;
    uint32_t trig = rd32(CTRL + 0x201C);
    t->ps2_key ^= 0x600 | 0x16; for (int k = 0; k < 400; k++) clock1();
    t->joy0 = 0x810; for (int k = 0; k < 400; k++) clock1();
    static const uint64_t pe[7] = {5ull << 32 | 0x021, 6ull << 32 | 0x7F81, 7ull << 32 | 0x1F000, 8ull << 32 | 0x0180, 5ull << 32 | 0x022,
        6ull << 32 | 0x1107F, 7ull << 32};
    for (int i = 0; i < 7; i++) { t->pad_ev = (~t->pad_ev & 1ull << 36) | pe[i]; for (int k = 0; k < 200; k++) clock1(); }
    t->status |= 1ull << 25; for (int k = 0; k < 10; k++) clock1();
    t->status |= 3ull << 62; for (int k = 0; k < 100; k++) clock1();
    t->status &= ~(3ull << 62); for (int k = 0; k < 600; k++) clock1();
    for (unsigned v = 0x1234; v < 0x1237; v++) {
        t->vid_frame = v; for (int k = 0; k < 500; k++) clock1();
        if (v == 0x1235) { wr32(CTRL + 0x50, 0); for (int k = 0; k < 3 * POLL; k++) clock1(); }
        if (rd64(CTRL + 0x40) != t->st_mem) FAIL("0x40: %016llX", (unsigned long long)rd64(CTRL + 0x40));
        t->st_mem += 0x100000003ull;
        if (rd32(CTRL + 0x2008) != (v | (v > 0x1235 ? 0x20000u : 0x60000u)) || rd32(CTRL + 0x200C) != 0x3F500000) FAIL("display word %08X %08X, expected %04X", rd32(CTRL + 0x200C), rd32(CTRL + 0x2008), v);
    }
    uint32_t n1 = rd32(CTRL + 0x2000);
    static const uint64_t ev[9] = {1ull << 44 | 0x216, 3ull << 44 | 0x810, 5ull << 44 | 0x021, 6ull << 44 | 0x7F81, 7ull << 44 | 0x1F000,
        8ull << 44 | 0x0180, 5ull << 44 | 0x022, 6ull << 44 | 0x1107F, 7ull << 44};
    if (n1 != n0 + 9) FAIL("%u input events, expected 9", n1 - n0);
    for (int i = 0; i < 9; i++) {
        uint64_t e = rd64(CTRL + 0x2800 + 8 * ((n0 + i) & 255)), x = ev[i] | (uint64_t)((n0 + i) & 0xFFFF) << 48;
        if (e != x) FAIL("input event %d: %016llX, expected %016llX", i, (unsigned long long)e, (unsigned long long)x);
    }
    if (rd64(CTRL + 0x2010) != t->status) FAIL("option word");
    if ((rd32(CTRL + 0x201C) ^ trig) != 0xC0000000) FAIL("pulsed lines");
    if (max_fill > 40) FAIL("%u replies waiting in hng64_host_ddr", max_fill);
    printf("%d sessions (%llu cut off, %llu resets, %llu stopped at a bad command), %llu commands, %llu board writes and waits (%llu waits), "
           "%u commands at the ring's end, polls at most %llu clocks apart, at most %u replies waiting, %llu clocks; %d errors: %s\n", sessions, (unsigned long long)aborts,
           (unsigned long long)resets, (unsigned long long)stops, (unsigned long long)cmds, (unsigned long long)total, (unsigned long long)n_ev, edge_n,
           (unsigned long long)max_poll, max_fill, (unsigned long long)now, errors, errors ? "FAIL" : "PASS");
    return errors != 0;
}
