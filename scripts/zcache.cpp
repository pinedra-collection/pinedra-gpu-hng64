// SPDX-License-Identifier: GPL-3.0-or-later
//
// What a frame's fragments would cost in DDR3 beats under different depth, colour and texture
// caches: a model for choosing them (docs/PERF.md), over a dump of g3d_tb's +fragdump=FILE.
//
//     g++ -O2 -o obj_verilator/zcache scripts/zcache.cpp && obj_verilator/zcache FILE TEXTURES0
//
// Depth: 16-pixel lines, write-back, LRU. "first": a line's first fill in a frame reads nothing.
// "linear": a line whose 16 values were written left to right as one plane is stored as its start and
// step in one beat (the state of each line, untouched, linear or whole, held on chip).
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <map>
#include <vector>

struct Frag { uint32_t xy, z, a; };

struct Depth {
    int sets, ways; bool first, linear, beats;
    struct Way { int tag = -1; bool dirty = false; uint64_t used = 0; uint8_t db = 0; int n = 0; int32_t p = 0, d = 0, last = 0; };
    std::vector<Way> w; std::vector<uint8_t> st;    // 0 untouched, 1 linear, 2 whole
    uint64_t t = 0, miss = 0, rd = 0, wr = 0, lin = 0, wb = 0;
    Depth(int s, int k, bool f, bool l, bool b) : sets(s), ways(k), first(f), linear(l), beats(b), w(s * k), st(1 << 14, 0) {}
    void evict(Way &v) {
        if (v.tag >= 0 && v.dirty) {
            wb++;
            if (linear && v.n == 16) { wr += 1; lin++; st[v.tag] = 1; }
            else { wr += beats && st[v.tag] == 2 ? __builtin_popcount(v.db) : 8; st[v.tag] = 2; }
        }
        v = Way();
    }
    Way &get(int line) {
        t++;
        const int s = line % sets;
        Way *b = nullptr;
        for (int k = 0; k < ways; k++) {
            Way &v = w[s * ways + k];
            if (v.tag == line) { v.used = t; return v; }
            if (!b || v.used < b->used) b = &v;
        }
        miss++;
        evict(*b);
        rd += (first && st[line] == 0) ? 0 : (linear && st[line] == 1) ? 1 : 8;
        b->tag = line; b->used = t;
        return *b;
    }
    void write(Way &v, int x, int32_t z30) {
        v.dirty = true; v.db |= 1 << (x >> 1);
        if (x == 0) { v.n = 1; v.p = z30; }
        else if (x == v.n && v.n == 1) { v.d = (z30 - v.last) & 0x3FFFFFFF; v.n = 2; }
        else if (x == v.n && ((z30 - v.last) & 0x3FFFFFFF) == v.d) v.n++;
        else v.n = 0;
        v.last = z30;
    }
    void end() { for (auto &v : w) evict(v); }
};

struct Tex {                                        // 32-byte lines of the blocked copy
    int sets, ways; std::vector<int64_t> tag; std::vector<uint64_t> used; uint64_t t = 0, miss = 0;
    Tex(int s, int k) : sets(s), ways(k), tag(s * k, -1), used(s * k, 0) {}
    void get(uint32_t a) {
        const uint32_t ba = ((a >> 13) << 13) | (((a >> 2) & 255) << 5) | (((a >> 10) & 7) << 2) | (a & 3);
        const int64_t line = ba >> 5; const int s = int(line % sets);
        t++;
        int b = 0;
        for (int k = 0; k < ways; k++) {
            if (tag[s * ways + k] == line) { used[s * ways + k] = t; return; }
            if (used[s * ways + k] < used[s * ways + b]) b = k;
        }
        miss++; tag[s * ways + b] = line; used[s * ways + b] = t;
    }
};

struct Colour {                                     // a write-back cache of 32-pixel lines
    int n; std::vector<int> tag; std::vector<uint8_t> be; std::vector<uint64_t> used; uint64_t t = 0, wr = 0, fl = 0;
    Colour(int k) : n(k), tag(k, -1), be(k, 0), used(k, 0) {}
    void put(int px) {
        const int line = px >> 5; t++;
        int b = 0;
        for (int k = 0; k < n; k++) {
            if (tag[k] == line) { used[k] = t; be[k] |= 1 << ((px & 31) >> 2); return; }
            if (used[k] < used[b]) b = k;
        }
        if (tag[b] >= 0) { wr += __builtin_popcount(be[b]); fl++; }
        tag[b] = line; used[b] = t; be[b] = 1 << ((px & 31) >> 2);
    }
    void end() { for (int k = 0; k < n; k++) if (tag[k] >= 0) wr += __builtin_popcount(be[k]); }
};

int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 2;
    std::vector<Frag> all;
    { Frag b[4096]; size_t n; while ((n = fread(b, 12, 4096, f)) > 0) all.insert(all.end(), b, b + n); }
    fclose(f);
    std::vector<uint8_t> tex(1 << 24);
    if (argc < 3 || !(f = fopen(argv[2], "rb"))) return 2;
    if (!fread(tex.data(), 1, tex.size(), f)) return 2;
    fclose(f);
    size_t bs = 0, be = 0;                          // the frame with the most fragments
    for (size_t i = 0, s = 0; i <= all.size(); i++)
        if (i == all.size() || all[i].xy == 0xFFFFFFFFu) { if (i - s > be - bs) { bs = s; be = i; } s = i + 1; }
    std::vector<Depth> dc;
    dc.emplace_back(8, 2, false, false, false);
    dc.emplace_back(8, 2, true, false, false);
    dc.emplace_back(8, 2, true, true, false);
    dc.emplace_back(8, 2, true, true, true);
    dc.emplace_back(32, 2, false, false, false);
    dc.emplace_back(32, 2, true, true, false);
    dc.emplace_back(128, 2, false, false, false);
    dc.emplace_back(128, 2, true, true, false);
    dc.emplace_back(256, 2, true, true, false);
    std::vector<Tex> tc; tc.emplace_back(256, 1); tc.emplace_back(256, 2); tc.emplace_back(512, 2); tc.emplace_back(1024, 2);
    std::vector<Colour> cc; cc.emplace_back(1); cc.emplace_back(2); cc.emplace_back(4); cc.emplace_back(16);
    std::vector<int32_t> zb(1 << 18, 1 << 24), lmax(1 << 14, 1 << 24);
    // the farthest z of each line kept in a table of `hb` bits, rounded up, written as an 8 x 2 (or
    // 16 x 2) cache evicts a line: the fragments it hides
    const int hb[4] = {10, 12, 14, 24};
    uint64_t hz[2][4] = {};
    std::vector<int32_t> ht[2] = {std::vector<int32_t>(1 << 14, 1 << 24), std::vector<int32_t>(1 << 14, 1 << 24)};
    struct S { int tag = -1; bool d = false; uint64_t u = 0; };
    std::vector<S> hs[2] = {std::vector<S>(16), std::vector<S>(32)};
    uint64_t n = 0, transp = 0, pass = 0, hiz = 0;
    for (size_t i = bs; i < be; i++) {
        const Frag &g = all[i];
        n++;
        if (!(g.a >> 24)) for (auto &c : tc) c.get(g.a & 0xFFFFFF);
        const int px = g.xy & 0x3FFFF, line = px >> 4;
        int32_t z = int32_t(g.z << 2) >> 6;
        z = z < 0 ? 0 : z > 0xFFFFFF ? 0xFFFFFF : z;
        if (z >= lmax[line]) hiz++;                 // hidden behind all 16 pixels: found from one value
        for (int c = 0; c < 2; c++)
            for (int k = 0; k < 4; k++) {
                const int q = 24 - hb[k];
                hz[c][k] += z >= (ht[c][line] == 1 << 24 ? 1 << 24 : ((ht[c][line] + (1 << q) - 1) >> q) << q);
            }
        const uint8_t t = tex[g.a & 0xFFFFFF];
        if (!(g.a >> 24) && !(g.xy >> 19 & 1 ? (g.xy >> 18 & 1 ? t >> 4 : t & 15) : t)) { transp++; continue; }
        const bool p = z < zb[px];
        for (auto &c : dc) { auto &w = c.get(line); if (p) c.write(w, px & 15, int32_t(g.z)); }
        for (int c = 0; c < 2; c++) {
            const int sets = 8 << c, st = line % sets;
            S *b = &hs[c][st * 2], *o = b + 1;
            S *h = b->tag == line ? b : o->tag == line ? o : nullptr;
            if (!h) {
                h = b->u < o->u ? b : o;
                if (h->tag >= 0 && h->d) ht[c][h->tag] = lmax[h->tag];
                h->tag = line; h->d = false;
            }
            h->u = n; h->d |= p;
        }
        if (p) {
            pass++;
            zb[px] = z;
            int32_t m = 0;
            for (int k = 0; k < 16; k++) m = zb[line * 16 + k] > m ? zb[line * 16 + k] : m;
            lmax[line] = m;
            for (auto &c : cc) c.put(px);
        }
    }
    for (auto &c : dc) c.end();
    for (auto &c : cc) c.end();
    const char *nm = strrchr(argv[1], '/') ? strrchr(argv[1], '/') + 1 : argv[1];
    printf("%-22s %5zuK frags, clear texel %2.0f%%, passed %2.0f%%, hidden by a line's farthest z %2.0f%%\n", nm, size_t(n / 1000),
           100.0 * transp / n, 100.0 * pass / n, 100.0 * hiz / n);
    printf("   hidden by the table, 10 12 14 24 bits: 8x2 %.0f %.0f %.0f %.0f%%, 16x2 %.0f %.0f %.0f %.0f%%\n",
           100.0 * hz[0][0] / n, 100.0 * hz[0][1] / n, 100.0 * hz[0][2] / n, 100.0 * hz[0][3] / n,
           100.0 * hz[1][0] / n, 100.0 * hz[1][1] / n, 100.0 * hz[1][2] / n, 100.0 * hz[1][3] / n);
    printf("   depth K beats (read+write):");
    for (auto &c : dc) printf(" %dx%d%s%s%s %d+%d", c.sets, c.ways, c.first ? "f" : "", c.linear ? "l" : "", c.beats ? "b" : "", int(c.rd / 1000), int(c.wr / 1000));
    printf("\n   colour:");
    for (auto &c : cc) printf(" %d: %d", c.n, int(c.wr / 1000));
    printf("   texture:");
    for (auto &c : tc) printf(" %dKB/%d %d", c.sets * c.ways / 32, c.ways, int(c.miss * 4 / 1000));
    printf("\n");
    return 0;
}
