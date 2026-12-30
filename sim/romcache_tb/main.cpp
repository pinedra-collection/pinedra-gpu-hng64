// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_romcache against a model: two engines' random requests, over granules chosen to share
// sets and to repeat at once, with a DDR3 that takes its time and refuses requests at random. Each
// engine keeps at most 62 requests outstanding, as hng64_tilemap does: the cache's queues are
// sized by that.
// Checked: every request has one reply, for its engine, in the order of the requests, with the
// granule's data; DDR3 is asked for no granule that was not requested; nothing waits 4,000
// clocks; and after a reset in the middle the cache starts again.
//
//     scripts/run_verilator.sh romcache_tb [+seed=N] [+ops=N]
#include "Vtb_romcache.h"
#include "verilated.h"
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
uint64_t rom(uint32_t a) {
    uint64_t x = (uint64_t(a) + 1) * 0x9E3779B97F4A7C15ull;
    x ^= x >> 29; x *= 0xBF58476D1CE4E5B9ull; x ^= x >> 32;
    return x;
}
struct Req { int e; uint32_t a; };
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    srand(atoi(arg("seed", "1").c_str()));
    const long OPS = atol(arg("ops", "300000").c_str());
    auto *dut = new Vtb_romcache;

    // runs of neighbours, and sets with seven granules for their two ways, three of them one bit of
    // the tag apart: the high bits each, and the low nine that the cache's index (cidx) folds them
    // back onto
    std::vector<uint32_t> pool;
    for (uint32_t base : {0x000000u, 0x412340u, 0x7ffe00u})
        for (uint32_t i = 0; i < 96; i++) pool.push_back(base + i);
    for (uint32_t set = 0; set < 0x200; set += 13)
        for (uint32_t hi : {0x0000u, 0x0001u, 0x2000u, 0x0155u, 0x1234u, 0x2aaau, 0x3fffu})
            pool.push_back((hi << 9) | ((set ^ (hi & 0x1ff) ^ ((hi >> 9) << 4)) & 0x1ff));

    std::deque<Req> out;                        // requests taken and not answered, oldest first
    std::deque<std::pair<long, uint64_t>> ddr;  // replies on their way: when, what
    std::set<uint32_t> asked;                   // granules requested since the reset
    int n_out[2] = {0, 0};
    long errors = 0, cyc = 0, reqs = 0, replies = 0, reads = 0, wait = 0, ddr_at = 0;

    auto tick = [&]() {
        dut->clk = 0; dut->eval();
        dut->clk = 1; dut->eval();
        cyc++;
    };
    auto fail = [&](const char *what, long a, long b) {
        if (errors++ < 10) printf("clock %ld: %s (%lx, %lx)%c", cyc, what, a, b, 10);
    };

    auto restart = [&]() {
        dut->reset = 1; dut->rq_v = 0; dut->m_valid = 0; dut->m_ready = 0;
        for (int i = 0; i < 8; i++) tick();
        dut->reset = 0;
        out.clear(); ddr.clear(); asked.clear(); n_out[0] = n_out[1] = 0; wait = 0;
    };
    restart();

    int lat = 8, busy = 20, rate = 80, gap = 0;
    uint32_t last[4] = {0, 0, 0, 0};
    bool held = false;
    for (long op = 0; op < OPS && errors < 10; op++) {
        if (op % 5000 == 0) {                   // a stretch of DDR3 and of the engines
            lat = 4 + int(rnd(4) == 0 ? rnd(200) : rnd(40));
            busy = int(rnd(90));
            gap = int(rnd(3) == 0 ? rnd(8) : 0);
            rate = 20 + int(rnd(81));
        }
        if (op == OPS / 2) restart();

        if (!held && int(rnd(100)) < rate) {
            const int e = int(rnd(2));
            if (n_out[e] < 62) {
                const uint32_t k = rnd(100);
                // a granule of the last few requests, the next of a run, or any
                const uint32_t a = k < 25 ? last[rnd(4)] : k < 60 ? pool[(last[0] * 7 + 1) % pool.size()] : pool[rnd(pool.size())];
                dut->rq_v = 1; dut->rq_e = e; dut->rq_a = k < 25 ? a : (k < 60 ? last[0] + 1 : a) & 0x7fffff;
                held = true;
            }
        }
        dut->m_ready = int(rnd(100)) >= busy;
        dut->m_valid = 0;
        if (!ddr.empty() && ddr.front().first <= cyc) {
            dut->m_valid = 1; dut->m_data = ddr.front().second;
            ddr.pop_front();
        }
        dut->eval();
        // what the cache takes and gives in this clock
        const bool taken = dut->rq_v && dut->rq_ready;
        if (taken) {
            out.push_back({int(dut->rq_e), uint32_t(dut->rq_a)});
            asked.insert(dut->rq_a);
            n_out[dut->rq_e]++; reqs++;
            for (int i = 3; i > 0; i--) last[i] = last[i - 1];
            last[0] = dut->rq_a;
        }
        if (dut->m_rd && dut->m_ready) {
            if (!asked.count(dut->m_addr)) fail("DDR3 asked for a granule nobody requested", dut->m_addr, 0);
            ddr_at = std::max(ddr_at + 1 + gap, cyc + lat);
            ddr.emplace_back(ddr_at, rom(dut->m_addr));
            reads++;
        }
        if (dut->o_valid) {
            if (out.empty()) fail("a reply with no request", dut->o_valid, 0);
            else {
                const Req r = out.front(); out.pop_front();
                if (dut->o_valid != (1u << r.e)) fail("a reply for the wrong engine", dut->o_valid, r.e);
                if (dut->o_data != rom(r.a)) fail("a reply with another granule's data", r.a, long(dut->o_data));
                n_out[r.e]--; replies++;
            }
        }
        wait = (held && !taken) || !out.empty() ? wait + 1 : 0;
        if (dut->o_valid || taken) wait = 0;
        if (wait > 4000) { fail("nothing taken or answered for 4000 clocks", long(out.size()), 0); break; }
        tick();
        if (taken) { dut->rq_v = 0; held = false; }
    }
    dut->rq_v = 0;
    for (int i = 0; i < 6000 && !out.empty(); i++) {
        dut->m_ready = 1; dut->m_valid = 0;
        if (!ddr.empty() && ddr.front().first <= cyc) { dut->m_valid = 1; dut->m_data = ddr.front().second; ddr.pop_front(); }
        dut->eval();
        if (dut->m_rd && dut->m_ready) { ddr_at = std::max(ddr_at + 1, cyc + 8); ddr.emplace_back(ddr_at, rom(dut->m_addr)); reads++; }
        if (dut->o_valid && !out.empty()) {
            const Req r = out.front(); out.pop_front();
            if (dut->o_valid != (1u << r.e) || dut->o_data != rom(r.a)) fail("a wrong reply at the end", r.a, r.e);
            replies++;
        }
        tick();
    }
    if (!out.empty()) fail("requests never answered", long(out.size()), 0);

    printf("romcache: %ld requests, %ld replies, %ld DDR3 reads, %ld clocks: %s%c", reqs, replies, reads, cyc,
           errors ? "FAIL" : "PASS", 10);
    delete dut;
    return errors ? 1 : 0;
}
