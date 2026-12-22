// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship (Pocket) — whole-board harness (World Rally 2's,
// without the DS5002FP's side, with the EEPROM's).
//
//   tb_snowboar <set.rom> <frames> <outdir> [dump frames, comma list]
//       [--rom-lat N] [--trace file] [--trace-count N] [--trace-from F]
//       [--inputs plan.txt] [--release N] [--gen-dir dir] [--ticks file]
//       [--audio file] [--scene dumpdir] [--wlog file]
//       [--eeprom file] [--eeprom-out file] [--game N]
//       [--state-save F FILE | --state-load FILE [--load-at F] [--resave FILE]]
//       [--after N] [--crc]
//
// Hosts snowboar_board the way the Pocket shell does, with behavioural
// memories:
//
//   SDRAM   the .rom image; six independent line ports, fixed latency
//           (--rom-lat, 48 MHz clocks). Optimistic: no contention, no
//           refresh. It answers "does the board work", not "does it fit
//           the bandwidth". Built with SDR=real (sim/snowboar/build.sh),
//           the shell's own controller times the lines instead
//           (sim/snowboar/sdr_timing.sv: kaneko_sdram_x2, kaneko_sdram,
//           sdram_model, the read-back port asking once a frame) and
//           --rom-lat is ignored; the data still comes from the image.
//   SRAM    work + extra RAM, 128K words, timed as pocket_sram: the ack
//           five clocks after the request is seen, one dead clock after.
//   EEPROM  --eeprom loads MAME's nvram file (512 bytes, word w little-
//           endian at bytes 2w, 2w + 1) through the board's EEPROM port
//           before the CPU is released; without it the chip is blank (all
//           ffff), as MAME's is without one. --eeprom-out writes it back
//           in the same form at the end.
//
// The CPU is released --release clocks after the video's vblank (default
// 0): IRQ 6 is the board's own, counted in 68000 clocks from reset
// (IRQ_FIRST in sim/snowboar/build.sh), so this only places the picture
// against it.
//
// --trace writes the 68000's bus cycles in tools/mame_snowboar_bus_trace.lua's
// format, one line per cycle as it ends (IACK cycles left out, as MAME has
// none), with "# frame N" at each vblank IRQ. --trace-from F starts it at
// frame F's IRQ ("# frame F" first), as the Lua script's BUS_TRACE_FROM.
// --trace-data-only leaves out the program ROM's reads, as its
// BUS_TRACE_DATA_ONLY.
//
// Writes frame_NNNNN.ppm (384 x 240) for each requested frame and one line
// a frame to stats.csv: with the sprite engine's longest line in 48 MHz
// clocks, the lines it did not finish, the most cells on one line, the
// video line IRQ 6 fell on (240 = vblank's first) and the most board time
// owed in the frame (ticks; 8191 = the credit full, ticks dropped).
// --wlog writes every 68000 write to the VRAM, the palette and the vregs
// (200000-21800f) with the video line and pixel it landed on:
// "<frame> <line> <pixel> <addr> <data> <mask>".
// --scene draws a MAME dump (tools/mame_snowboar_dump.lua: vram.bin,
// vram_buffer.bin, palette.bin, vregs.bin) instead of running the game:
// board time paused from release, the dump written into the VRAM, the
// sprite buffer, the palette and the vregs, and `frames` counted in video
// frames; frame 3 on is the dump's picture, to set against its screen.png.
// Save states, through the board's state window (rtl/top/snowboar_state.sv),
// a word every 20 clocks as the Pocket's bridge gives them at its fastest:
//   --state-save F FILE  asks for a clean point at frame F, reads the state
//                        into FILE and lets the game go on; FILE.frame gets
//                        the frame and the picture it froze in, for a loaded
//                        run's numbering and inputs. Frames count IRQ 6, which
//                        is board time's, so the plan's inputs come at the
//                        same frames of the game whatever the freeze took
//   --save-every N       (with --state-save) and again N frames after each
//                        let-go, FILE then FILE_<frame>.sta
//   --save-spread L      (with --state-save) each ask waits for a line of its frame,
//                        L further round each time (0 at the first), rather
//                        than coming with IRQ 6 every time
//   --state-load FILE    writes FILE into the board at video frame --load-at
//                        (20) and lets it go; from there its frames and
//                        pictures are numbered as the saving run's, and the
//                        plan's inputs go on from the frame it froze in
//   --resave FILE        (with --state-load) reads the state back before the
//                        let-go, into FILE
//   --after N            run N frames after the let-go, writing after.txt:
//                        one line a video frame, "<k> <picture CRC> <sound
//                        CRC>", the sound's over every sample and the clock it
//                        came on, from the let-go
//   --pocket             both through pocket/src/fpga/core/pocket_state.sv, the
//                        Pocket's side, with the bridge's clock and commands as
//                        the Pocket gives them: a pair of words read or written
//                        every --pocket-period clocks of clk_74a (75, its
//                        fastest), a pause of 40,000 after each 4 KB with the
//                        last pair read again; --pocket-reset holds the
//                        Pocket's reset over a load's file until after it,
//                        --pocket-menu saves from under the menu's pause (as
//                        core_top makes it: lifted, and back, at a vblank)
//   --crc                pics.txt, a line a picture: its number, its CRC and
//                        the sound's over every clock it took; and board.txt,
//                        a line a frame (IRQ 6): its number, the samples and a
//                        CRC of them, the 68000's accesses and a CRC of them.
//                        A picture the board stood frozen in is not counted,
//                        one it was frozen for part of is counted and not
//                        written; a loaded run writes both from its let-go
//                        (tools/pocket/state_compare.py sets two runs side by
//                        side). A run that reads a state out writes held.txt too, a line a
//                        whole picture shown while the board stood frozen:
//                        the freeze, the picture's place in it and its CRC,
//                        which must all be one still
//   --held-dump          each of those pictures as held_<freeze>_<place>.ppm
//   --game N             the set, for the header (0 snowboar, 1 snowboara;
//                        by default from the image's name)
// The board's ROM-sum snoop sees the program region only, so a harness
// state's header isn't a Pocket state's. Each says the frame it froze in, the
// line, the 68000's PC and the CG-1V's voices playing.
//
// --audio writes the CG-1V's samples (7812 a second as MAME's stream; 7812.5,
// the chip's own, with PIX=pocket) as raw signed 16-bit
// little-endian pairs (its first output, then its second).

#include "Vsnowboar_board.h"
#include "Vsnowboar_board___024root.h"
#include "Vbridge.h"
#include "verilated.h"
#ifdef SDR_REAL
#include "Vsdr_timing.h"
#endif

#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <map>
#include <set>
#include <functional>
#include <sys/stat.h>
#include <unistd.h>

static const int NP = 6;
static const int SDR_AW = 25;


template <typename W>
static uint64_t getbits(const W& w, int lo, int n) {
    uint64_t v = 0;
    for (int i = 0; i < n; i++) {
        int b = lo + i;
        if ((w[b >> 5] >> (b & 31)) & 1) v |= 1ull << i;
    }
    return v;
}
template <typename W>
static void setbits(W& w, int lo, int n, uint64_t v) {
    for (int i = 0; i < n; i++) {
        int b = lo + i;
        if ((v >> i) & 1) w[b >> 5] |= (1u << (b & 31));
        else              w[b >> 5] &= ~(1u << (b & 31));
    }
}

static std::string absolute(const char* p) {
    if (!p) return "";
    if (p[0] == '/') return p;
    char cwd[PATH_MAX];
    if (!getcwd(cwd, sizeof cwd)) return p;
    return std::string(cwd) + "/" + p;
}

int main(int argc, char** argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: %s set.rom frames outdir [dumps] [--rom-lat N] [--trace f] "
                        "[--trace-count N] [--trace-from F] [--trace-data-only] [--inputs plan] "
                        "[--release N] [--gen-dir d] [--ticks f] [--audio f] [--scene dir] [--wlog f] "
                        "[--eeprom f] [--eeprom-out f]\n", argv[0]);
        return 2;
    }
    std::string rom_path = absolute(argv[1]);
    int frames = atoi(argv[2]);
    std::string outdir = absolute(argv[3]);
    std::set<int> dumps;
    bool held_dump = false;
    int rom_lat = 10;
    std::string trace_path, ticks_path, inputs_path, audio_path, wlog_path, scene_dir,
                eep_in, eep_out, gen_dir = absolute("build/gen");
    long trace_count = 0;
    int trace_from = 0;
    bool data_only = false;
    long long release = 0;
    int save_spread = 0, save_k = 0;      // --save-spread, the asks made
    int save_frame = -1, save_every = 0, load_frame = 20, after_frames = 300, game = -1;
    std::string save_path, load_path, resave_path;
    bool crc_all = false;
    bool pocket = false, p_reset = false, p_menu = false;
    int p_period = 75;
    for (int i = 4; i < argc; i++) {
        if (!strcmp(argv[i], "--rom-lat") && i + 1 < argc)          rom_lat = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--trace") && i + 1 < argc)       trace_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--trace-count") && i + 1 < argc) trace_count = atol(argv[++i]);
        else if (!strcmp(argv[i], "--trace-from") && i + 1 < argc)  trace_from = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--trace-data-only"))             data_only = true;
        else if (!strcmp(argv[i], "--ticks") && i + 1 < argc)       ticks_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--inputs") && i + 1 < argc)      inputs_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--release") && i + 1 < argc)     release = atoll(argv[++i]);
        else if (!strcmp(argv[i], "--gen-dir") && i + 1 < argc)     gen_dir = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--audio") && i + 1 < argc)       audio_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--wlog") && i + 1 < argc)        wlog_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--scene") && i + 1 < argc)       scene_dir = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--eeprom") && i + 1 < argc)      eep_in = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--eeprom-out") && i + 1 < argc)  eep_out = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--state-save") && i + 2 < argc)  { save_frame = atoi(argv[++i]); save_path = absolute(argv[++i]); }
        else if (!strcmp(argv[i], "--state-load") && i + 1 < argc)  load_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--save-every") && i + 1 < argc)  save_every = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--save-spread") && i + 1 < argc) save_spread = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--load-at") && i + 1 < argc)     load_frame = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--resave") && i + 1 < argc)      resave_path = absolute(argv[++i]);
        else if (!strcmp(argv[i], "--after") && i + 1 < argc)       after_frames = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--crc"))                         crc_all = true;
        else if (!strcmp(argv[i], "--held-dump"))                   held_dump = true;
        else if (!strcmp(argv[i], "--pocket"))                      pocket = true;
        else if (!strcmp(argv[i], "--pocket-reset"))                p_reset = true;
        else if (!strcmp(argv[i], "--pocket-menu"))                 p_menu = true;
        else if (!strcmp(argv[i], "--pocket-period") && i + 1 < argc) p_period = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--game") && i + 1 < argc)        game = atoi(argv[++i]);
        else {
            std::string s = argv[i];
            size_t p = 0;
            while (p < s.size()) {
                size_t q = s.find(',', p);
                if (q == std::string::npos) q = s.size();
                if (q > p) dumps.insert(atoi(s.substr(p, q - p).c_str()));
                p = q + 1;
            }
        }
    }
    mkdir(outdir.c_str(), 0755);
    if (game < 0) game = rom_path.find("snowboara") != std::string::npos ? 1 : 0;

    // -------------------------------------------------------------- memories
    std::vector<uint8_t> rom;
    {
        FILE* f = fopen(rom_path.c_str(), "rb");
        if (!f) { perror(rom_path.c_str()); return 1; }
        fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
        rom.resize(n);
        if (fread(rom.data(), 1, n, f) != (size_t)n) { perror("read"); return 1; }
        fclose(f);
    }
    rom.resize(64u << 20, 0);
    auto rom_word = [&](uint32_t w) -> uint16_t {
        return (uint16_t)rom[2 * w] | ((uint16_t)rom[2 * w + 1] << 8);
    };
    std::vector<uint8_t> eep(512, 0xff);
    if (!eep_in.empty()) {
        FILE* f = fopen(eep_in.c_str(), "rb");
        if (!f) { perror(eep_in.c_str()); return 1; }
        size_t n = fread(eep.data(), 1, eep.size(), f);
        fclose(f);
        if (n != eep.size()) { fprintf(stderr, "%s: %zu bytes, not 512\n", eep_in.c_str(), n); return 1; }
    }

    // The CG-1V's $readmemh("volume_table.mem") is relative: run from there.
    if (chdir(gen_dir.c_str()) != 0) { perror(gen_dir.c_str()); return 1; }

    Verilated::commandArgs(argc, argv);
    Vsnowboar_board* t = new Vsnowboar_board;
    auto& R = *t->rootp;
    // a word of the sprite buffer's bank b, at the entry's row (a, below)
#define SB(b) (uint16_t)(R.snowboar_board__DOT__u_vmem__DOT__g_sbuf__BRA__##b##__KET____DOT__u_hi__DOT__m[a >> 2] << 8 \
                       | R.snowboar_board__DOT__u_vmem__DOT__g_sbuf__BRA__##b##__KET____DOT__u_lo__DOT__m[a >> 2])

    t->rst = 1; t->rst_por = 1; t->rom_loaded = 0; t->rom_in = 0; t->game = game;
    t->dl_wr = 0; t->dl_data = 0;
    t->ss_save = 0; t->ss_go = 0; t->ss_rd = 0; t->ss_wr = 0; t->ss_addr = 0; t->ss_di = 0;
    t->p1 = 0; t->p2 = 0; t->coin = 0; t->start = 0; t->service = 0; t->service1 = 0;
    t->pause = 0;
    t->eep_we = 0; t->eep_addr = 0; t->eep_din = 0; t->eep_changed_clr = 0;

    uint64_t cyc = 0;
    Vbridge* br = nullptr;
    if (pocket) {
        br = new Vbridge;
        br->clk_74a = 0; br->clk = 0; br->bridge_endian_little = 0; br->reset_n = 1;
        br->bridge_rd = 0; br->bridge_wr = 0; br->savestate_start = 0; br->savestate_load = 0;
        br->rom_loaded = 0;
        br->eval();
    }
    // One 48 MHz clock
    auto tick = [&]() {
        if (br) {
            // the window between them, as each stood before this edge
            br->ss_status = t->ss_status; br->ss_loading = t->ss_loading;
            br->ss_refused = t->ss_refused; br->ss_do = t->ss_do; br->rom_loaded = t->rom_in;
            t->ss_save = br->ss_save; t->ss_go = br->ss_go; t->ss_addr = br->ss_addr;
            t->ss_rd = br->ss_rd; t->ss_wr = br->ss_wr; t->ss_di = br->ss_di;
            br->clk = 0; br->eval();
        }
        t->clk = 1; t->eval();
        t->clk = 0; t->eval();
        if (br) { br->clk = 1; br->eval(); }
        cyc++;
    };

    // ----------------------------------------------------------- ROM ports
    struct Port { int busy = 0; int cnt = 0; uint32_t addr = 0; };
    Port rp[NP];
    // The longest wait on each port, request to acknowledge, in 48 MHz
    // clocks (as the overlay's counters count them), this frame
    int w_cnt[NP] = {0}, w_max[NP] = {0};
    auto count_waits = [&](uint32_t req, uint32_t ack) {
        for (int p = 0; p < NP; p++) {
            if ((req >> p) & 1) { w_cnt[p]++; if (w_cnt[p] > w_max[p]) w_max[p] = w_cnt[p]; }
            if ((ack >> p) & 1) w_cnt[p] = 0;
        }
    };
#ifdef SDR_REAL
    Vsdr_timing* sd = new Vsdr_timing;
    sd->rst_n = 0; sd->s_req = 0;
    for (int i = 0; i < 8; i++) { sd->clk_fast = 1; sd->eval(); sd->clk_fast = 0; sd->eval(); }
    sd->rst_n = 1;
    bool rb_want = false;           // the read-back port's once-a-frame request
    auto serve_rom = [&]() {
        uint32_t req = t->rom_req;
        uint32_t sreq = req | (rb_want ? 1u << NP : 0);
        sd->s_req = sreq;
        for (int p = 0; p < NP; p++)
            setbits(sd->s_addr, p * SDR_AW, SDR_AW, getbits(t->rom_addr, p * SDR_AW, SDR_AW));
        setbits(sd->s_addr, NP * SDR_AW, SDR_AW, 0);
        uint32_t ack = 0;
        for (int k = 0; k < 2; k++) {
            sd->clk_fast = 1; sd->eval();
            sd->clk_fast = 0; sd->eval();
            ack |= sd->s_ack;
        }
        if ((ack >> NP) & 1) rb_want = false;
        ack &= (1u << NP) - 1;
        for (int p = 0; p < NP; p++) if ((ack >> p) & 1) {
            uint32_t w = (uint32_t)getbits(t->rom_addr, p * SDR_AW, SDR_AW) & ~3u;
            for (int k = 0; k < 4; k++)
                setbits(t->rom_dout, p * 64 + k * 16, 16, rom_word(w + k));
        }
        count_waits(req, ack);
        t->rom_ack = ack;
    };
#else
    auto serve_rom = [&]() {
        uint32_t req = t->rom_req;
        uint32_t ack = 0;
        for (int p = 0; p < NP; p++) {
            Port& P = rp[p];
            if (!P.busy && ((req >> p) & 1)) {
                P.busy = 1; P.cnt = rom_lat;
                P.addr = (uint32_t)getbits(t->rom_addr, p * SDR_AW, SDR_AW);
            }
            if (P.busy && --P.cnt <= 0) {
                ack |= 1u << p;
                uint32_t w = P.addr & ~3u;
                for (int k = 0; k < 4; k++)
                    setbits(t->rom_dout, p * 64 + k * 16, 16, rom_word(w + k));
                P.busy = 0;
            }
        }
        count_waits(req, ack);
        t->rom_ack = ack;
    };
#endif

    // ----------------------------------------------------------- SRAM
    std::vector<uint16_t> sram(1u << 17, 0);
    int sram_cnt = 0, sram_dead = 0;
    auto serve_sram = [&]() {
        t->sram_ack = 0;
        if (sram_dead) { sram_dead--; return; }
        if (!sram_cnt && t->sram_req) sram_cnt = 5;
        if (sram_cnt && --sram_cnt == 0) {
            uint32_t a = t->sram_addr & 0x1ffff;
            if (t->sram_we) {
                uint16_t m = (t->sram_be & 2 ? 0xff00 : 0) | (t->sram_be & 1 ? 0x00ff : 0);
                sram[a] = (sram[a] & ~m) | (t->sram_din & m);
            }
            t->sram_dout = sram[a];
            t->sram_ack = 1;
            sram_dead = 1;
        }
    };

    // Power-on: a few clocks of reset, then the EEPROM through its port,
    // video running throughout.
    for (int i = 0; i < 16; i++) tick();
    t->rst = 0; t->rst_por = 0;
    // the program region through the board's snoop, for a state's header
    for (uint32_t w = 0; w < 0x80000; w++) {
        t->dl_wr = 1; t->dl_data = rom_word(w);
        tick();
    }
    t->dl_wr = 0;
    t->rom_in = 1;
    for (int w = 0; w < 256; w++) {
        t->eep_we = 1; t->eep_addr = w; t->eep_din = eep[2 * w] | (eep[2 * w + 1] << 8);
        tick();
    }
    t->eep_we = 0;
    t->eep_changed_clr = 1; tick(); t->eep_changed_clr = 0;
    // Release the CPU `release` clocks after a vblank IRQ.
    {
        bool seen = false;
        uint64_t at = 0;
        while (!seen) { tick(); if (R.snowboar_board__DOT__dbg_vbirq) { seen = true; at = cyc; } }
        while (cyc < at + (uint64_t)release) tick();
    }
    const bool scene = !scene_dir.empty();
    if (scene) t->pause = 1;
    t->rom_loaded = 1;
    if (scene) {
        auto load = [&](const char* name, int sel, int words) {
            std::vector<uint8_t> d(words * 2, 0);
            FILE* f = fopen((scene_dir + "/" + name).c_str(), "rb");
            if (!f) { perror(name); exit(1); }
            size_t n = fread(d.data(), 1, d.size(), f);
            fclose(f);
            for (int w = 0; w < (int)(n / 2); w++) {
                uint16_t v = d[2 * w] | (d[2 * w + 1] << 8);
                if (sel < 3) {
                    R.snowboar_board__DOT__u_vmem__DOT__sc_we = 1;
                    R.snowboar_board__DOT__u_vmem__DOT__sc_sel = sel;
                    R.snowboar_board__DOT__u_vmem__DOT__sc_addr = w;
                    R.snowboar_board__DOT__u_vmem__DOT__sc_data = v;
                } else {
                    R.snowboar_board__DOT__u_main__DOT__sc_vwe = 1;
                    R.snowboar_board__DOT__u_main__DOT__sc_vsel = 2 + w;
                    R.snowboar_board__DOT__u_main__DOT__sc_vdata = v;
                }
                tick();
            }
            R.snowboar_board__DOT__u_vmem__DOT__sc_we = 0;
            R.snowboar_board__DOT__u_main__DOT__sc_vwe = 0;
        };
        load("vram.bin", 0, 0x8000);
        load("vram_buffer.bin", 1, 0x8000);
        load("palette.bin", 2, 0x1000);
        load("vregs.bin", 3, 3);
        R.snowboar_board__DOT__sc_vfollow = 1;   // the sprite engine's copy of them too
        tick();
        R.snowboar_board__DOT__sc_vfollow = 0;
        fprintf(stderr, "scene %s loaded\n", scene_dir.c_str());
    }
    const uint64_t cyc0 = cyc;
    fprintf(stderr, "CPU released at clock %llu\n", (unsigned long long)cyc0);

    // ------------------------------------------------------------ inputs
    // One line a frame, "<frame> coin=1 start=1 b1=1 right=0 ...", applied at
    // the start of the numbered frame (counting vblank IRQs from release).
    struct Step { int frame; std::string name; int val; };
    std::vector<Step> plan;
    size_t plan_i = 0;
    if (!inputs_path.empty()) {
        FILE* f = fopen(inputs_path.c_str(), "r");
        if (!f) { perror(inputs_path.c_str()); return 1; }
        char line[512];
        while (fgets(line, sizeof line, f)) {
            char* save = nullptr;
            char* tok = strtok_r(line, " \t\r\n", &save);
            if (!tok || tok[0] == '#') continue;
            int fr = atoi(tok);
            while ((tok = strtok_r(nullptr, " \t\r\n", &save))) {
                char* eq = strchr(tok, '=');
                if (!eq) continue;
                *eq = 0;
                plan.push_back({fr, tok, atoi(eq + 1)});
            }
        }
        fclose(f);
        fprintf(stderr, "inputs: %zu steps from %s\n", plan.size(), inputs_path.c_str());
    }
    uint8_t p1v = 0;
    auto apply_inputs = [&](int fr) {
        while (plan_i < plan.size() && plan[plan_i].frame <= fr) {
            const Step& st = plan[plan_i++];
            int bit = -1;
            // p1 = {b3, b2, b1, up, down, left, right}
            if      (st.name == "right") bit = 0;
            else if (st.name == "left")  bit = 1;
            else if (st.name == "down")  bit = 2;
            else if (st.name == "up")    bit = 3;
            else if (st.name == "b1")    bit = 4;
            else if (st.name == "b2")    bit = 5;
            else if (st.name == "b3")    bit = 6;
            else if (st.name == "coin")     { t->coin  = st.val ? (t->coin | 1) : (t->coin & ~1); continue; }
            else if (st.name == "start")    { t->start = st.val ? (t->start | 1) : (t->start & ~1); continue; }
            else if (st.name == "start2")   { t->start = st.val ? (t->start | 2) : (t->start & ~2); continue; }
            else if (st.name == "service")  { t->service = st.val ? 1 : 0; continue; }
            else if (st.name == "service1") { t->service1 = st.val ? 1 : 0; continue; }
            else if (st.name == "pause")    { t->pause = st.val ? 1 : 0; continue; }
            if (bit >= 0) {
                if (st.val) p1v |= (1u << bit); else p1v &= ~(1u << bit);
                t->p1 = p1v;
            }
        }
    };
    apply_inputs(0);

    // ------------------------------------------------------------ traces
    FILE* trace = trace_path.empty() ? nullptr : fopen(trace_path.c_str(), "w");
    long traced = 0;
    bool tracing = trace_from <= 0;
    // --ticks: the 68000 clock (board time since release) at the end of each
    // traced access, one line each, and "# irq <clock>" at each IRQ 6
    FILE* ticks = ticks_path.empty() ? nullptr : fopen(ticks_path.c_str(), "w");
    uint64_t bclk = 0;
    // the 68000: the bus cycle's last clock before AS rises
    bool as_prev = false;
    uint32_t c_addr = 0, c_data = 0, c_mask = 0; bool c_rd = false;

    // ------------------------------------------------------------- video
    std::vector<uint8_t> img(384 * 240 * 3, 0);
    int x = 0, y = 0, frame = 0;
    int prev_hb = 1, prev_vb = 1;
    // A picture is named after the IRQ 6 that ends it. IRQ 6 counts board
    // time and the picture wall time, so it can land on line 240, just past
    // the vblank edge (board time trails by what the vblank copy owes): the
    // picture is kept until that IRQ or eight lines into vblank, whichever
    // is first, so a late IRQ still names it.
    bool pic_pending = false;
    int pic_lines = 0;
    auto save_pic = [&](int n) {
        pic_pending = false;
        if (!dumps.count(n)) return;
        char fn[1024];
        snprintf(fn, sizeof fn, "%s/frame_%05d.ppm", outdir.c_str(), n);
        FILE* f = fopen(fn, "wb");
        fprintf(f, "P6\n384 240\n255\n");
        fwrite(img.data(), 1, img.size(), f);
        fclose(f);
    };
    FILE* stats = fopen((outdir + "/stats.csv").c_str(), "w");
    fprintf(stats, "frame,cycles,bus_cycles,spr_max_clocks,spr_cut_lines,spr_max_cells,irq_line,owed_max,"
                   "tm_ovr,lost,wait0,wait1,wait2,wait3,wait4,wait5\n");
    int tm_ovr = 0, tm_ovr_all = 0, wait_all[NP] = {0};
    long lost = 0, lost_all = 0;
    int owed_max = 0, owed_all = 0;
    int spr_max = 0, spr_cut = 0, spr_cells = 0, spr_max_all = 0, spr_cut_all = 0, spr_cells_all = 0;
    FILE* audio = audio_path.empty() ? nullptr : fopen(audio_path.c_str(), "wb");
    FILE* wlog = wlog_path.empty() ? nullptr : fopen(wlog_path.c_str(), "w");
    long audio_n = 0;
    uint64_t bus_cycles = 0, bus_cycles_f = 0;
    bool irq_prev = false;

    std::function<void()> let_go;
    const bool getenv_cpu = getenv("TB_CPU") != nullptr;   // the 68000 through a save state, a clock a line
    // ------------------------------------------------------- save states
    const int NW = 0x1B000;       // the file, in words
    std::vector<uint16_t> sbuf(NW, 0);
    enum { W_IDLE, W_ASK, W_ASKWAIT, W_READ, W_GO, W_GOWAIT, W_WRITE, W_LGO, W_LWAIT, W_DONE } wst = W_IDLE;
    int wk = 0, wc = 0;
    bool reading_resave = false;
    if (!load_path.empty()) {
        FILE* f = fopen(load_path.c_str(), "rb");
        if (!f) { perror(load_path.c_str()); return 1; }
        std::vector<uint8_t> b(NW * 2, 0);
        size_t n = fread(b.data(), 1, b.size(), f);
        fclose(f);
        if (n != b.size()) fprintf(stderr, "state: %s is %zu bytes, not %d\n", load_path.c_str(), n, NW * 2);
        for (int k = 0; k < NW; k++) sbuf[k] = (uint16_t)(b[2 * k] << 8 | b[2 * k + 1]);
    }
    auto crc_add = [](uint32_t c, const uint8_t* p, size_t n) {
        c = ~c;
        for (size_t i = 0; i < n; i++) {
            c ^= p[i];
            for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1)));
        }
        return ~c;
    };
    FILE* after = nullptr;
    FILE* after_snd = nullptr;    // TB_AFTER_SND=1: every sample after the let-go, with its clock
    FILE* after_bus = nullptr;    // and the first 20,000 bus cycles
    long after_bus_n = 0;
    uint64_t letgo_bclk = 0;
    int after_k = 0;
    uint32_t snd_crc = 0;
    uint64_t letgo_cyc = 0;
    // --crc's two files
    int pic_n = 0;
    bool pic_spoiled = false, pic_paused = false, board_skip = false;
    uint32_t pic_snd = 0, smp_crc = 0, bus_crc = 0;
    long smp_n = 0, bus_n = 0;
    FILE *fpics = nullptr, *fboard = nullptr;
    auto open_crcs = [&]() {
        if (fpics) fclose(fpics);
        if (fboard) fclose(fboard);
        fpics = fopen((outdir + "/pics.txt").c_str(), "w");
        fboard = fopen((outdir + "/board.txt").c_str(), "w");
        pic_snd = smp_crc = bus_crc = 0; smp_n = bus_n = 0;
    };
    // held.txt: the pictures shown from one frozen vblank to the next
    int held_n = 0, held_k = 0;          // the freeze, its whole pictures so far
    bool held_prev = false, held_from = false;
    FILE* fheld = crc_all && (!save_path.empty() || !resave_path.empty()) ? fopen((outdir + "/held.txt").c_str(), "w") : nullptr;
    if (crc_all) open_crcs();        // a loaded run opens them again at its let-go; a refused one keeps them
    int froze_at = -1, froze_pic = 0;
    if (!load_path.empty()) {
        FILE* f = fopen((load_path + ".frame").c_str(), "r");
        if (f) { if (fscanf(f, "%d %d", &froze_at, &froze_pic) != 2) froze_at = -1; fclose(f); }
    }
    unsigned frz_voices = 0, frz_ipl = 0;
    int ask_frame = 0, ask_line = 0;
    unsigned long long ask_cyc = 0, frz_cyc = 0;
    auto write_state = [&](std::string path) {
        if (save_every && !reading_resave) { char n[32]; snprintf(n, sizeof n, "_%05d.sta", frame); path += n; }
        FILE* f = fopen(path.c_str(), "wb");
        if (!f) { perror(path.c_str()); exit(1); }
        for (int k = 0; k < NW; k++) { uint8_t b2[2] = { (uint8_t)(sbuf[k] >> 8), (uint8_t)sbuf[k] }; fwrite(b2, 1, 2, f); }
        fclose(f);
        unsigned pc = (unsigned)sbuf[0x62] << 16 | sbuf[0x63];
        fprintf(stderr, "state: %s: froze in frame %u, line %u, dot %u, PC %06x%s, CG-1V voices playing %d, "
                "asked in %d at line %d, at %d %llu clocks on, IPL %d sampled %d %d\n",
                path.c_str(), (unsigned)sbuf[0x0f] | (unsigned)sbuf[0x0e] << 16, sbuf[0x20], sbuf[0x21], pc,
                sbuf[0x68] ? " (STOP)" : "", __builtin_popcount(frz_voices), ask_frame, ask_line, frame,
                frz_cyc - ask_cyc, frz_ipl >> 6, (frz_ipl >> 3) & 7, frz_ipl & 7);
        f = fopen((path + ".frame").c_str(), "w");
        fprintf(f, "%d %d\n", frame, pic_n);
        fclose(f);
    };
    let_go = [&]() {
        letgo_cyc = cyc;
        after = fopen((outdir + "/after.txt").c_str(), "w");
        if (getenv("TB_AFTER_SND")) {
            after_snd = fopen((outdir + "/after_snd.txt").c_str(), "w");
            after_bus = fopen((outdir + "/after_bus.txt").c_str(), "w");
            letgo_bclk = bclk;
            fprintf(after_bus, "# owed %d\n", (int)t->diag_owed);
        }
        after_k = 0; snd_crc = 0;
        fprintf(stderr, "state: let go at frame %d, clock %llu\n", frame, (unsigned long long)cyc);
        if (!load_path.empty() && froze_at >= 0) {
            // numbered as the saving run, and its plan on from the frame it froze in
            frame = froze_at; pic_n = froze_pic;
            plan_i = 0; p1v = 0;
            t->p1 = 0; t->coin = 0; t->start = 0; t->service = 0; t->service1 = 0;
            apply_inputs(frame);
        }
        if (!load_path.empty() && crc_all) { open_crcs(); board_skip = true; }
        wst = W_DONE;
        if (save_every && load_path.empty()) { save_frame = frame + save_every; wst = W_IDLE; }
        else if (after_frames > 0) frames = frame + after_frames + 1;   // (a video frame or so more than asked)
    };

    // ---- --pocket: the bridge's side, on clk_74a
    enum { P_IDLE, P_ACK, P_POLL, P_DELAY, P_READ, P_STALL, P_WRITE, P_LRESET, P_LACK, P_LPOLL, P_WAITGO, P_DONE } ps = P_IDLE;
    const long FILE_BYTES = NW * 2, P_CHUNK = 4096, P_STALL_CLKS = 40000;
    long pa = 0, pt = 0, pchunk_end = 0;
    bool pfirst = true, p_resave = false, p_reset_n = true;
    double pphase = 0;
    std::vector<uint8_t> pfile;
    int menu_vb = 0;              // --pocket-menu: video frames with the menu open
    auto p_clock = [&]() {
        br->bridge_rd = 0; br->bridge_wr = 0;
        switch (ps) {
        case P_IDLE:
            if (!save_path.empty() && load_path.empty() && (p_menu ? menu_vb >= 5 : frame >= save_frame)) {
                br->savestate_start = 1; ps = P_ACK; p_resave = false;
                fprintf(stderr, "state: Savestate Start at frame %d\n", frame);
            } else if (!load_path.empty() && frame >= load_frame) {
                pa = 0; pt = 0; pchunk_end = P_CHUNK;
                if (p_reset) { p_reset_n = false; br->reset_n = 0; }
                ps = P_WRITE;
            }
            break;
        case P_ACK:
            if (br->savestate_start_ack) { br->savestate_start = 0; ps = P_POLL; }
            break;
        case P_POLL:
            if (br->savestate_start_err) { fprintf(stderr, "state: Savestate Start answered an error\n"); exit(1); }
            if (br->savestate_start_ok) {
                frz_voices = R.snowboar_board__DOT__dbg_voices;
                pfile.assign(FILE_BYTES, 0); pa = 0; pt = 0; pfirst = true; pchunk_end = P_CHUNK;
                ps = P_DELAY;
            }
            break;
        case P_DELAY:
            if (++pt == 20000) { pt = 0; ps = P_READ; }
            break;
        case P_READ:
            // a pair: its address, the bus's value a few clocks on (what the
            // read before fetched), then this read's strobe
            if (pt == 0) br->bridge_addr = 0x40000000 + pa;
            if (pt == 4 && !pfirst) {
                uint32_t d = br->bridge_rd_data; long o = pa - 4;
                pfile[o] = d >> 24; pfile[o + 1] = d >> 16; pfile[o + 2] = d >> 8; pfile[o + 3] = d;
            }
            if (pt == 5) br->bridge_rd = 1;
            if (++pt == p_period) {
                pt = 0; pfirst = false;
                if (pa >= FILE_BYTES) {
                    for (int k = 0; k < NW; k++) sbuf[k] = (uint16_t)(pfile[2 * k] << 8 | pfile[2 * k + 1]);
                    write_state(p_resave ? resave_path : save_path);
                    ps = P_WAITGO;
                }
                else if (pa == pchunk_end) { ps = P_STALL; pt = 0; }
                else pa += 4;
            }
            break;
        case P_STALL:
            // a chunk gone to the card: the next starts with the pair just read, again
            if (++pt >= P_STALL_CLKS) { pt = 0; pfirst = true; pchunk_end += P_CHUNK; ps = P_READ; }
            break;
        case P_WRITE:
            if (pt == 0) {
                br->bridge_addr = 0x40000000 + pa;
                br->bridge_wr_data = (uint32_t)(sbuf[pa / 2] << 16 | sbuf[pa / 2 + 1]);
            }
            if (pt == 5) br->bridge_wr = 1;
            if (++pt == p_period) {
                pt = 0; pa += 4;
                if (pa == FILE_BYTES) { ps = p_reset ? P_LRESET : P_LACK; br->savestate_load = p_reset ? 0 : 1; }
                else if (pa == pchunk_end) { pchunk_end += P_CHUNK; pt = -P_STALL_CLKS; }
            }
            break;
        case P_LRESET:
            // the Pocket's reset let go before Savestate Load
            if (++pt == 2000) { p_reset_n = true; br->reset_n = 1; }
            if (pt == 4000) { pt = 0; br->savestate_load = 1; ps = P_LACK; }
            break;
        case P_LACK:
            if (br->savestate_load_ack) { br->savestate_load = 0; ps = P_LPOLL; }
            break;
        case P_LPOLL:
            if (br->savestate_load_err) { fprintf(stderr, "state: Savestate Load answered an error; the game goes on\n"); ps = P_DONE; }
            else if (br->savestate_load_ok) {
                if (!resave_path.empty()) { br->savestate_start = 1; ps = P_ACK; p_resave = true; }
                else ps = P_WAITGO;
            }
            break;
        default: break;
        }
        br->clk_74a = 1; br->eval();
        br->clk_74a = 0; br->eval();
    };
    bool p_letgo_seen = false;

    std::map<int, long> cut_lines;      // sprite line -> times cut short
    long spr_cut_work = 0;              // of those, cut with cells still to draw
    auto fold_sprites = [&]() {
        if (spr_max > spr_max_all) spr_max_all = spr_max;
        if (spr_cells > spr_cells_all) spr_cells_all = spr_cells;
        spr_cut_all += spr_cut;
        spr_max = spr_cut = spr_cells = 0;
    };
    while (frame < frames) {
        if (br) {
            for (pphase += 74.25 / 48.0; pphase >= 1; pphase -= 1) p_clock();
            // the board's reset as core_top makes it
            if (p_reset) t->rst = !p_reset_n && !br->hold_reset;
            if (ps == P_WAITGO && t->ss_status == 0 && !p_letgo_seen) { p_letgo_seen = true; let_go(); ps = P_DONE; }
        }
        // ---- the state window, a clock at a time
        if (!br) { t->ss_save = 0; t->ss_go = 0; t->ss_rd = 0; t->ss_wr = 0; }
        if (!br) switch (wst) {
        case W_IDLE:
            if (!save_path.empty() && load_path.empty() && frame >= save_frame &&
                (!save_spread || (int)R.snowboar_board__DOT__u_video__DOT__u_timing__DOT__vcnt == save_k * save_spread % 264)) { wst = W_ASK; reading_resave = false; }
            else if (!load_path.empty() && frame >= load_frame) { wst = W_WRITE; wk = 0; wc = 0; }
            break;
        case W_ASK:
            t->ss_save = 1; wc = 0; wst = W_ASKWAIT;
            ask_frame = frame; ask_line = (int)R.snowboar_board__DOT__u_video__DOT__u_timing__DOT__vcnt; ask_cyc = cyc; save_k++;
            break;
        case W_ASKWAIT:
            if (++wc < 12) break;
            if (t->ss_status == 3) { fprintf(stderr, "state: the save found no point (error)\n"); return 1; }
            if (t->ss_status == 2) {
                frz_voices = R.snowboar_board__DOT__dbg_voices; frz_ipl = R.snowboar_board__DOT__dbg_ipl; frz_cyc = cyc;
                wst = W_READ; wk = 0; wc = 0;
            }
            break;
        case W_READ:
            if (wc == 0) {
                if (wk > 0) sbuf[wk - 1] = t->ss_do;
                if (wk == NW) {
                    write_state(reading_resave ? resave_path : save_path);
                    if (t->ss_status == 3) { fprintf(stderr, "state: error while reading\n"); return 1; }
                    wst = W_GO; break;
                }
                t->ss_addr = wk; t->ss_rd = 1;
            }
            if (++wc == 20) { wc = 0; wk++; }
            break;
        case W_GO:
            t->ss_go = 1; wc = 0; wst = W_GOWAIT; break;
        case W_GOWAIT:
            if (++wc < 4) break;
            if (t->ss_status == 3) { fprintf(stderr, "state: error at the let-go\n"); return 1; }
            if (t->ss_status == 0) let_go();
            break;
        case W_WRITE:
            if (wc == 0) {
                if (wk == 20 && !t->ss_loading) {
                    fprintf(stderr, "state: %s refused%s; the game goes on\n", load_path.c_str(),
                            t->ss_refused ? " (header)" : "");
                    wst = W_DONE; break;
                }
                if (wk == NW) { wst = W_LGO; wc = 0; break; }
                t->ss_addr = wk; t->ss_di = sbuf[wk]; t->ss_wr = 1;
            }
            if (++wc == 20) { wc = 0; wk++; }
            break;
        case W_LGO:
            if (++wc < 20) break;
            t->ss_go = 1; wc = 0; wst = W_LWAIT; break;
        case W_LWAIT:
            if (++wc < 4) break;
            if (t->ss_status == 3) { fprintf(stderr, "state: the load failed (error)\n"); return 1; }
            if (!resave_path.empty() && !reading_resave && t->ss_status == 2) {
                frz_voices = R.snowboar_board__DOT__dbg_voices;
                reading_resave = true; wst = W_ASK; break;
            }
            if (t->ss_status == 0) let_go();
            break;
        default: break;
        }

        serve_rom();
        serve_sram();
        tick();
        if (getenv_cpu && (R.snowboar_board__DOT__dbg_est != 0 || (after && cyc - letgo_cyc < 400))) {
            static int last_est = -1; static uint64_t n_cpu = 0;
            int e = R.snowboar_board__DOT__dbg_est;
            if (e != last_est || (e >= 6) || (after && cyc - letgo_cyc < 400)) {
                if (n_cpu++ < 6000)
                    fprintf(stderr, "cpu %llu est %d ss %02x cpu %02x ua %03x pc %06x clk %04x misc %04x sr %04x w %03x\n",
                            (unsigned long long)cyc, e, R.snowboar_board__DOT__dbg_ss, R.snowboar_board__DOT__dbg_cpu,
                            R.snowboar_board__DOT__dbg_uaddr, R.snowboar_board__DOT__dbg_pc & 0xffffff,
                            R.snowboar_board__DOT__dbg_fxclk, R.snowboar_board__DOT__dbg_fxmisc,
                            R.snowboar_board__DOT__dbg_fxsr, R.snowboar_board__DOT__dbg_wclk);
                last_est = e;
            }
        }
        if (R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_done) {
            int c = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_last;
            int n = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_ncell;
            if (c == 0xffff) {
                spr_cut++;
                int ln = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_line;
                cut_lines[ln]++;
                // Was anything left to draw? Mid-entry, yes; else any enabled
                // entry from the one reached on that covers the line.
                bool left = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_mid;
                int base = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_base;
                for (int e = R.snowboar_board__DOT__u_video__DOT__u_spr_l__DOT__m_entry; !left && e < 512; e++) {
                    int a = (base + 4 * e + 1) & 0x7fff;
                    uint16_t w1 = a % 4 == 0 ? SB(0)
                                : a % 4 == 1 ? SB(1)
                                : a % 4 == 2 ? SB(2)
                                :              SB(3);
                    int rely = (ln - (w1 & 0x1ff)) & 0x1ff;
                    if ((w1 & 0x200) && rely < ((((w1 >> 12) & 15) + 1) << 4)) left = true;
                }
                if (left) spr_cut_work++;
            }
            else if (c > spr_max) spr_max = c;
            if (n > spr_cells) spr_cells = n;
        }
        if (audio && t->snd_sample) {
            int16_t pair[2] = { (int16_t)t->snd_l, (int16_t)t->snd_r };
            fwrite(pair, 2, 2, audio);
            audio_n++;
        }
        const bool frozen = R.snowboar_board__DOT__dbg_ss & 0x80;
        if (frozen) pic_spoiled = true;
        // (frozen or waiting to let go, snowboar_state's E_FROZEN and E_WAIT: not a load's writes)
        const int est = R.snowboar_board__DOT__dbg_est;
        const bool held = frozen && (est == 2 || est == 3);
        if (held && !held_prev) { held_n++; held_k = 0; }
        if (!held) held_from = false;
        held_prev = held;
        if (t->snd_sample && after) {
            uint32_t when = (uint32_t)(cyc - letgo_cyc);
            uint8_t b8[8] = { (uint8_t)t->snd_l, (uint8_t)(t->snd_l >> 8), (uint8_t)t->snd_r, (uint8_t)(t->snd_r >> 8),
                              (uint8_t)when, (uint8_t)(when >> 8), (uint8_t)(when >> 16), (uint8_t)(when >> 24) };
            snd_crc = crc_add(snd_crc, b8, 8);
            if (after_snd) fprintf(after_snd, "%u %d %d\n", when, (int16_t)t->snd_l, (int16_t)t->snd_r);
        }
        if (fpics && !frozen) {
            uint8_t b4[4] = { (uint8_t)t->snd_l, (uint8_t)(t->snd_l >> 8), (uint8_t)t->snd_r, (uint8_t)(t->snd_r >> 8) };
            pic_snd = crc_add(pic_snd, b4, 4);
            if (t->snd_sample) { smp_crc = crc_add(smp_crc, b4, 4); smp_n++; }
        }
        bclk += R.snowboar_board__DOT__dbg_cen;
        if ((int)t->diag_owed > owed_max) owed_max = t->diag_owed;
        tm_ovr += t->diag_tm_ovr;
        lost += R.snowboar_board__DOT__dbg_lost;
        if (ticks && tracing && R.snowboar_board__DOT__dbg_irq) fprintf(ticks, "# irq %llu\n", (unsigned long long)bclk);

        // ---- 68000 bus monitor
        {
            bool as = R.snowboar_board__DOT__dbg_as;
            if (as) {
                c_addr = (uint32_t)R.snowboar_board__DOT__dbg_eab << 1;
                c_rd   = R.snowboar_board__DOT__dbg_rw;
                uint32_t ds = R.snowboar_board__DOT__dbg_ds;
                c_mask = (ds == 3) ? 0xffff : (ds == 2) ? 0xff00 : (ds == 1) ? 0x00ff : 0;
                c_data = c_rd ? R.snowboar_board__DOT__dbg_din : R.snowboar_board__DOT__dbg_dout;
            }
            if (!as && as_prev) {
                bus_cycles++;
                if (fboard && c_mask) {
                    uint8_t b8[8] = { (uint8_t)c_addr, (uint8_t)(c_addr >> 8), (uint8_t)(c_addr >> 16), (uint8_t)c_rd,
                                      (uint8_t)c_data, (uint8_t)(c_data >> 8), (uint8_t)c_mask, (uint8_t)(c_mask >> 8) };
                    bus_crc = crc_add(bus_crc, b8, 8); bus_n++;
                }
                if (after_snd && after_bus_n < 20000) {
                    after_bus_n++;
                    fprintf(after_bus, "%llu %llu %06x %c %04x %04x owed %d\n", (unsigned long long)(cyc - letgo_cyc),
                            (unsigned long long)(bclk - letgo_bclk), c_addr, c_rd ? 'R' : 'W', c_data & c_mask, c_mask,
                            (int)t->diag_owed);
                }
                if (wlog && !c_rd && c_mask && c_addr >= 0x200000 && c_addr < 0x218010)
                    fprintf(wlog, "%d %d %d %06x %04x %04x\n", frame,
                            (int)R.snowboar_board__DOT__u_video__DOT__u_timing__DOT__vcnt,
                            (int)R.snowboar_board__DOT__u_video__DOT__u_timing__DOT__hcnt,
                            c_addr, c_data & c_mask, c_mask);
                if (trace && tracing && c_mask && !(data_only && c_addr < 0x100000)) {
                    fprintf(trace, "%06x %c %04x %04x\n", c_addr, c_rd ? 'R' : 'W', c_data & c_mask, c_mask);
                    traced++;
                    if (ticks) fprintf(ticks, "%llu\n", (unsigned long long)bclk);
                    if (trace_count > 0 && traced >= trace_count) { fclose(trace); trace = nullptr; }
                }
            }
            as_prev = as;
        }

        // ---- frames: MAME marks its frame at the vblank IRQ
        {
            bool irq = R.snowboar_board__DOT__dbg_irq;
            if (irq && !irq_prev) {
                if (fboard) {
                    if (!board_skip) fprintf(fboard, "%d %ld %08x %ld %08x\n", frame, smp_n, smp_crc, bus_n, bus_crc);
                    board_skip = false;
                    smp_crc = bus_crc = 0; smp_n = bus_n = 0;
                }
                if (frame + 1 >= trace_from) tracing = true;
                if (trace && tracing) fprintf(trace, "# frame %d\n", frame + 1);
                fprintf(stats, "%d,%llu,%llu,%d,%d,%d,%d,%d,%d,%ld,%d,%d,%d,%d,%d,%d\n", frame,
                        (unsigned long long)(cyc - cyc0), (unsigned long long)(bus_cycles - bus_cycles_f),
                        spr_max, spr_cut, spr_cells,
                        (int)R.snowboar_board__DOT__u_video__DOT__u_timing__DOT__vcnt, owed_max,
                        tm_ovr, lost, w_max[0], w_max[1], w_max[2], w_max[3], w_max[4], w_max[5]);
                if (owed_max > owed_all) owed_all = owed_max;
                owed_max = 0;
                tm_ovr_all += tm_ovr; tm_ovr = 0; lost_all += lost; lost = 0;
                for (int p = 0; p < NP; p++) { if (w_max[p] > wait_all[p]) wait_all[p] = w_max[p]; w_max[p] = 0; }
                fold_sprites();
                bus_cycles_f = bus_cycles;
                fflush(stats);
                if (frame % 10 == 0)
                    fprintf(stderr, "frame %d of %d  (%ld accesses traced)\n", frame, frames, traced);
                frame++;
                apply_inputs(frame);
                if (pic_pending) save_pic(frame);
            }
            irq_prev = irq;
        }

        // ---- video capture
        if (t->ce_pix) {
            int hb = t->hblank, vb = t->vblank;
            if (!hb && !vb) {
                if (!x && !y) pic_paused = t->pause && p_menu;
                if (x < 384 && y < 240) {
                    uint8_t* px = &img[(y * 384 + x) * 3];
                    px[0] = t->r;
                    px[1] = t->g;
                    px[2] = t->b;
                }
                x++;
            }
            if (hb && !prev_hb && !vb) { y++; x = 0; }
            if (hb && !prev_hb && vb && pic_pending && ++pic_lines >= 8) save_pic(frame);
            if (vb && !prev_vb) {
#ifdef SDR_REAL
                rb_want = true;
#endif
                // --pocket-menu: the menu open from 5 frames before the save
                // until it has let go, the pause taken at a vblank as core_top
                // takes it, and lifted while the bridge is busy
                if (br && p_menu) {
                    bool menu = !save_path.empty() && load_path.empty() && frame >= save_frame - 5 && !p_letgo_seen;
                    if (menu) menu_vb++;
                    t->pause = menu && !br->pause_lift;
                }
                if (after) {
                    fprintf(after, "%d %08x %08x\n", after_k++, crc_add(0, img.data(), img.size()), snd_crc);
                    snd_crc = 0;
                    fflush(after);
                }
                if (fpics && !frozen && !pic_paused) {
                    if (!pic_spoiled) fprintf(fpics, "%d %08x %08x\n", pic_n, crc_add(0, img.data(), img.size()), pic_snd);
                    pic_n++; pic_snd = 0;
                }
                pic_spoiled = frozen;
                if (fheld && held_from) {
                    fprintf(fheld, "%d %d %08x\n", held_n, held_k, crc_add(0, img.data(), img.size()));
                    if (held_dump) {
                        char fn[1024];
                        snprintf(fn, sizeof fn, "%s/held_%02d_%03d.ppm", outdir.c_str(), held_n, held_k);
                        if (FILE* f = fopen(fn, "wb")) {
                            fprintf(f, "P6\n384 240\n255\n");
                            fwrite(img.data(), 1, img.size(), f);
                            fclose(f);
                        }
                    }
                    held_k++;
                }
                held_from = held;
                if (scene) save_pic(frame);
                else { pic_pending = true; pic_lines = 0; }
                if (scene) { if (frame >= 2) fold_sprites(); else spr_max = spr_cut = spr_cells = 0; frame++; }
                y = 0; x = 0;
            }
            prev_hb = hb; prev_vb = vb;
        }
    }

    // the EEPROM as it stands, in MAME's nvram file order
    if (!eep_out.empty()) {
        for (int w = 0; w < 256; w++) {
            t->eep_addr = w;
            tick(); tick();
            uint16_t v = t->eep_dout;
            eep[2 * w] = v & 0xff; eep[2 * w + 1] = v >> 8;
        }
        FILE* f = fopen(eep_out.c_str(), "wb");
        if (!f) { perror(eep_out.c_str()); return 1; }
        fwrite(eep.data(), 1, eep.size(), f);
        fclose(f);
        fprintf(stderr, "EEPROM -> %s (%s since load)\n", eep_out.c_str(), t->eep_changed ? "written" : "not written");
    }

    if (after) fclose(after);
    if (after_snd) fclose(after_snd);
    if (fpics) fclose(fpics);
    if (fboard) fclose(fboard);
    if (fheld) fclose(fheld);
    if (trace) fclose(trace);
    if (ticks) fclose(ticks);
    if (audio) fclose(audio);
    if (wlog) fclose(wlog);
    fclose(stats);
    fprintf(stderr, "sprites: longest line %d clocks, %d lines cut, most cells on a line %d\n",
            spr_max_all, spr_cut_all, spr_cells_all);
    if (!cut_lines.empty()) {
        fprintf(stderr, "sprite lines cut short (line x times):");
        for (auto& kv : cut_lines) fprintf(stderr, " %d x%ld", kv.first, kv.second);
        fprintf(stderr, "\n%ld of them with cells still to draw\n", spr_cut_work);
    }
    fprintf(stderr, "tilemap lines overrun %d, board ticks lost %ld, most owed %d, longest waits (clocks) "
                    "program %d tilemap0 %d tilemap1 %d sprites %d sound %d sprites (right) %d\n",
            tm_ovr_all, lost_all, owed_all, wait_all[0], wait_all[1], wait_all[2], wait_all[3], wait_all[4],
            wait_all[5]);
#ifdef SDR_REAL
    fprintf(stderr, "SDRAM protocol violations: %u\n", sd->violations);
#endif
    if (audio) fprintf(stderr, "audio: %ld samples\n", audio_n);
    fprintf(stderr, "%d frames, %ld 68000 accesses traced, %llu clocks\n",
            frames, traced, (unsigned long long)(cyc - cyc0));
    t->final();
    delete t;
    return 0;
}
