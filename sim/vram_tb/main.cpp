// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_sdram's tile VRAM port against a model: random reads and the ARM's random writes at once,
// over addresses chosen to share granules and cache entries. A write is one of byte enables and
// is in flight from the clock it is taken until the port is ready again.
// Checked: replies come one for each read and in order; a reply is the word as it stood at some
// moment between its read being taken and the reply, where a write in flight at either end counts
// as both done and not; and, with the writes stopped, every word reads as the model has it, twice
// (the second from the cache); and no read or write waits 2,000 clocks to be taken; and each
// way's index keeps every granule apart (tb_vram.sv's maps_ok).
//
// The cache's ways are 16 granules here, so nearly every read puts a granule out; +full=1 runs
// the cache at its size.
//
//     scripts/run_verilator.sh vram_tb [+seed=N] [+ops=N] [+full=1]
#include "Vtb_vram.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <set>
#include <string>
#include <vector>

double sc_time_stamp() { return 0; }

namespace {
std::string arg(const char *key, const char *dflt) {
    const char *v = Verilated::commandArgsPlusMatch(key);
    const char *eq = (v && *v) ? strchr(v, '=') : nullptr;
    return eq ? std::string(eq + 1) : std::string(dflt);
}
uint32_t rnd(uint32_t n) { return ((uint32_t(rand()) << 15) ^ uint32_t(rand())) % n; }

struct Read {
    uint32_t addr;
    std::set<uint32_t> ok;      // every value the word may be read as
};
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    srand(atoi(arg("seed", "1").c_str()));
    const long OPS = atol(arg("ops", "200000").c_str());
    auto *dut = new Vtb_vram;
    dut->full = atoi(arg("full", "0").c_str());

    // a pool that collides: a few tile rows of two maps, scroll words, and sets with more
    // granules than ways
    std::vector<uint32_t> pool;
    for (uint32_t map : {0u, 2u})
        for (uint32_t row : {0u, 1u, 32u, 127u})
            for (uint32_t col = 0; col < 128; col += (row == 0 ? 1 : 5))
                pool.push_back((map << 14) | (row << 7) | col);
    for (uint32_t i = 0; i < 64; i++) pool.push_back(0x10000 + i);
    for (uint32_t i = 0; i < 32; i++) pool.push_back(0x10800 + i * 4);
    // six granules to a place of the cache's first way, three of them a bit of a[16:12] apart:
    // a[16:12] each, and the low bits that way's index (hng64_sdram's pmap) folds them back onto
    for (uint32_t set = 0; set < 0x800; set += 0x2b)
        for (uint32_t tag : {0u, 1u, 16u, 5u, 18u, 31u}) {
            const uint32_t fold = (((tag >> 2) & 3) << 8) | ((tag >> 4) << 7) | ((tag & 1) << 5) | (((tag >> 1) & 1) << 4);
            const uint32_t a = (tag << 12) | ((set ^ fold) << 1);
            pool.push_back(a);
            pool.push_back(a + 1);
        }

    std::vector<uint32_t> mem(1 << 17, 0);
    std::vector<bool> known(1 << 17, false);
    std::deque<Read> out;
    long errors = 0, cyc = 0, replies = 0, reads = 0, writes = 0;

    bool w_fly = false;
    uint32_t w_fly_a = 0, w_fly_old = 0;

    auto tick = [&]() {
        dut->clk = 0; if (cyc & 1) dut->clk_ram = 0; dut->eval();
        dut->clk = 1; if (cyc & 1) dut->clk_ram = 1; dut->eval();
        cyc++;
    };
    // one clock: what the port took and gave is read before the edge, from the settled inputs
    auto step = [&]() {
        dut->eval();
        const bool r_take = dut->v_rd && dut->v_ready;
        const bool w_take = dut->w_we && dut->w_ready;
        if (w_fly && dut->w_ready) w_fly = false;           // the write before has ended
        if (w_take) {
            uint32_t a = dut->w_addr, v = mem[a];
            for (int b = 0; b < 4; b++)
                if ((dut->w_be >> b) & 1) v = (v & ~(0xffu << (8 * b))) | (dut->w_data & (0xffu << (8 * b)));
            w_fly = true; w_fly_a = a; w_fly_old = mem[a];
            if (dut->w_be == 0xf) known[a] = true;
            mem[a] = v;
            writes++;
            for (auto &r : out) if (r.addr == a) r.ok.insert(v);
        }
        if (r_take) {
            Read r{dut->v_addr, {}};
            r.ok.insert(mem[r.addr]);
            if (w_fly && w_fly_a == r.addr) r.ok.insert(w_fly_old);
            out.push_back(r);
            reads++;
        }
        tick();
        if (dut->v_valid) {
            replies++;
            if (out.empty()) { if (errors++ < 10) printf("clock %ld: a reply with no read%c", cyc, 10); }
            else {
                Read r = out.front(); out.pop_front();
                if (known[r.addr] && !r.ok.count(dut->v_data) && errors++ < 10)
                    printf("clock %ld: word %05x read as %08x, the model has %08x%c", cyc, r.addr,
                           dut->v_data, mem[r.addr], 10);
            }
        }
    };

    dut->reset = 1; dut->v_rd = 0; dut->w_we = 0;
    for (int i = 0; i < 8; i++) tick();
    dut->reset = 0;

    // every word of the pool written once, whole, and the clocks from one write taken to the next
    long w_last = 0, w_min = 1 << 30, w_max = 0;
    for (uint32_t a : pool) {
        dut->w_addr = a; dut->w_data = rnd(0xffffffffu) ^ (a * 2654435761u); dut->w_be = 0xf; dut->w_we = 1;
        long guard = 0;
        do { dut->eval(); if (dut->w_ready) break; tick(); } while (++guard < 100000);
        if (w_last) { w_min = std::min(w_min, cyc - w_last); w_max = std::max(w_max, cyc - w_last); }
        w_last = cyc;
        step();
        dut->w_we = 0;
    }

    // phase 0: reads and writes at once; phase 1: reads alone, every word twice
    bool r_hold = false, w_hold = false;
    long r_wait = 0, w_wait = 0;
    for (long op = 0; op < OPS; op++) {
        if (!r_hold && rnd(100) < 70) {
            // runs of neighbours as a line's walk gives, and jumps
            static uint32_t at = 0;
            at = rnd(100) < 60 ? (at + 1) % pool.size() : rnd(pool.size());
            dut->v_addr = pool[at]; dut->v_rd = 1; r_hold = true;
        }
        if (!w_hold && rnd(100) < 8) {
            dut->w_addr = pool[rnd(pool.size())]; dut->w_data = rnd(0xffffffffu);
            dut->w_be = rnd(100) < 50 ? 0xf : rnd(16); dut->w_we = 1; w_hold = true;
        }
        dut->eval();
        const bool rt = dut->v_rd && dut->v_ready, wt = dut->w_we && dut->w_ready;
        step();
        if (rt) { dut->v_rd = 0; r_hold = false; }
        if (wt) { dut->w_we = 0; w_hold = false; }
        // a read or a write the port never takes: a fetch and a write are some 60 clocks together
        r_wait = (r_hold && !rt) ? r_wait + 1 : 0;
        w_wait = (w_hold && !wt) ? w_wait + 1 : 0;
        if (r_wait > 2000 || w_wait > 2000) {
            errors++;
            printf("clock %ld: a %s held for 2000 clocks and not taken%c", cyc, r_wait > 2000 ? "read" : "write", 10);
            break;
        }
    }
    dut->v_rd = 0; dut->w_we = 0;
    for (int i = 0; i < 400; i++) step();
    if (!out.empty()) { errors++; printf("%zu reads never answered%c", out.size(), 10); }
    const long mixed = replies;

    for (int pass = 0; pass < 2; pass++)
        for (uint32_t a : pool) {
            dut->v_addr = a; dut->v_rd = 1;
            long guard = 0;
            do { dut->eval(); if (dut->v_ready) break; step(); } while (++guard < 100000);
            step();
            dut->v_rd = 0;
        }
    for (int i = 0; i < 400; i++) step();
    if (!out.empty()) { errors++; printf("%zu reads never answered at the end%c", out.size(), 10); }
    if (replies != reads) { errors++; printf("%ld replies for %ld reads%c", replies, reads, 10); }
    if (!dut->maps_ok) { errors++; printf("a way's index puts two granules in one place%c", 10); }

    printf("vram: %ld reads and %ld writes at once, then %ld reads alone, %ld clocks; a write alone %ld to %ld: %s%c", mixed, writes,
           replies - mixed, cyc, w_min, w_max, errors ? "FAIL" : "PASS", 10);
    delete dut;
    return errors ? 1 : 0;
}
