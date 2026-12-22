// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship (Pocket) — save states for the board.
//
// The board is saved at a clean point and loaded into a fresh run, and from
// the clock each lets go the two are the same.
//
// THE CLEAN POINT. Board time (snowboar_cpu_clk's ticks) runs apart from the
// raster, so there is no window in the frame to wait for: the 68000 at an
// instruction boundary with its last bus cycle over and a phi1 due, the CG-1V
// between samples and the sprite copy not running (cpu_hold low). The 68000
// is never held to look for it: the clock all of that is so is the one it
// stops at (ss_take), and the freeze holds board time from there, that phi1
// with it, so the saving run's board time is a never-saved run's with
// frames of wall time put in. (Parked first and waited for, the 68000 stood
// while the phi1 that ends its last bus cycle ticked for everything else.)
// The video runs on. An EEPROM sweep in hand runs out, and then the state can
// be read.
//
// LETTING GO. A save's end or a load's, a frame edge after the state was done
// with, so that the first clock let go has the place in the frame (vpos, hpos,
// the clocks since ce_pix) of the one it stopped at, and is that clock over
// again: the place kept is the one before it, and the freeze falls at that
// clock's end. IRQ 6 is then where it was against the picture. Never into a
// pause: that would move it. After a save the program's and the CG-1V's line
// caches stand as they were; after a load they are emptied.
//
// THE WINDOW. ss_addr is a word of the file (its byte offset / 2). ss_rd puts
// that word on ss_do within SS_CLOCKS clocks, ss_wr writes ss_di there; one at
// a time, SS_CLOCKS apart at the fastest. ss_save asks for a clean point;
// ss_status says 0 running, 1 busy, 2 ok (frozen, or a load restored and
// waiting to let go), 3 error. ss_go ends a save's read-out, or a load's
// writes. A load starts by itself: words 0 to 15 written while running are
// the header, and if words 0 to 11 match this board and its ROM the board
// stops at word 15 for the rest (ss_loading); if not, nothing is touched and
// ss_refused says so.
//
// THE FILE (byte offsets; memories in the 68000's byte order):
//   00000 header        00040 the board's words   00080 the 68000
//   00100 the CG-1V's registers, 00170 its flags, phase and last sample
//   00180 video registers 218004-218009            00200 the EEPROM
//   02000 palette       04000 extra RAM           06000 VRAM
//   16000 the sprite buffer                       26000 work RAM
// Through the 68000's bus at its own address, with ordinary word cycles
// (ss_bus): the video registers, palette, extra and work RAM (the SRAM) and
// the VRAM, less the CG-1V's window in it. The CG-1V, the sprite buffer and
// the EEPROM's array by ports of their own; the board's words on one bus
// (aux) that each module answers for its own.
//
// THE 68000 (fx68k with tools/patches/fx68k-state.patch) is put back as on
// the Genesis and Kaneko cores this method comes from: held in extReset with
// its clock run alone a while, its registers through the register file's
// port, let out of reset with the reset vectors answered from the state (the
// saved SSP, and the PC less the prefetch's 2, less 6 in STOP's loop), parked
// at the reset's dispatch where the exception latches and SR are set, let go
// to the boundary and parked again, and there the SR, the latches, inl,
// intPend, prevNmi, Tpend, tState, eCntr and rVma loaded.

`timescale 1ns/1ps
`default_nettype none

module snowboar_state #(
    parameter [15:0] CORE_VER_HI = 16'h0101,   // 1.1.0
    parameter [15:0] CORE_VER_LO = 16'h0000
)(
    input  wire        clk,
    input  wire        rst,             // power-up's, and until the ROM is in
    input  wire [2:0]  game,
    input  wire        board_rst,       // the board's own reset (cpu_rst_real)

    // ---- the window
    input  wire        ss_save,
    input  wire        ss_go,
    output wire [1:0]  ss_status,
    output wire        ss_loading,      // a load: the header matched, until it lets go
    output reg         ss_refused,      // the last header didn't match
    input  wire [17:0] ss_addr,
    input  wire        ss_rd,
    output reg  [15:0] ss_do,
    input  wire        ss_wr,
    input  wire [15:0] ss_di,

    // ---- the ROM image, as it loads (for the header's sum)
    input  wire        dl_wr,
    input  wire [15:0] dl_data,

    // ---- the raster
    input  wire [8:0]  vpos,
    input  wire [9:0]  hpos,
    input  wire        ce_pix,
    input  wire        pause,           // the board's pause (board time stopped)

    // ---- the 68000
    output wire        ss_take,          // (a save) the clock it stops at: ss_freeze from the next
    output reg         ss_park68,        // (a load's)
    output reg         ss_parkdisp68,
    output reg         ss_rst68,
    output reg         ss_run68,
    input  wire        fx_atstart,
    input  wire        fx_atdisp,
    input  wire        fx_busidle,
    input  wire        fx_busdone,       // idle, or its last cycle over
    input  wire        cpu_ph1,          // its next enable is a phi1
    input  wire [9:0]  fx_uaddr,
    input  wire [31:0] fx_regq,
    input  wire [31:0] fx_pc,
    input  wire [15:0] fx_sr,
    input  wire [15:0] fx_misc,
    input  wire [15:0] fx_grpdisp,
    input  wire [15:0] fx_clk,
    output wire [4:0]  fx_rega,
    output wire        fx_regwe,
    output wire [31:0] fx_regd,
    output reg         fx_srwe, fx_miscwe, fx_grpwe, fx_clkwe,
    output reg  [15:0] fx_srd, fx_miscd, fx_grpd, fx_clkd,
    output reg         ss_vec,
    output reg  [31:0] ss_vec_sp,
    output reg  [31:0] ss_vec_pc,
    input  wire        cpu_asn,          // the 68000's AS
    input  wire        cpu_vec3,         // its address is word 3 (the reset PC's low word)
    input  wire [2:0]  cpu_ipl_n,
    input  wire        cpu_hold,         // the CG-1V computing a sample, or the sprite copy (from registers)
    input  wire        ee_sweeping,      // the EEPROM's ERAL or WRAL in hand

    // ---- what is held
    output reg         ss_freeze,        // board time stopped, the EEPROM's machine held
    output reg         ss_sysrst,        // (a load) the board reset before it is written
    output reg         ss_cinval,        // (a load's let-go) the program's and the CG-1V's line caches emptied

    // ---- the bus, as the 68000 drives it (word cycles)
    output wire        ss_bus,
    output reg         ss_as,
    output reg  [23:1] ss_a,
    output reg  [15:0] ss_d,
    output reg         ss_rw,
    input  wire [15:0] bus_q,
    input  wire        bus_rdy,

    // ---- the CG-1V
    output wire [5:0]  snd_a,
    output wire        snd_we,
    output wire [15:0] snd_d,
    input  wire [15:0] snd_q,

    // ---- the sprite buffer
    output wire        sb_en,
    output wire [14:0] sb_a,
    output wire        sb_we,
    output wire [15:0] sb_d,
    input  wire [15:0] sb_q,

    // ---- the EEPROM, the board's side of it
    output wire        ee_en,
    output wire [7:0]  ee_a,
    output wire        ee_we,
    output wire [15:0] ee_d,
    input  wire [15:0] ee_q,

    // ---- the board's words at 0x40-0x7F (0-2 this module's), each module its own
    output wire [4:0]  aux_i,
    output wire        aux_we,
    output wire [15:0] aux_d,
    input  wire [15:0] aux_q
);

    localparam int SS_CLOCKS = 20;
    localparam [17:0] LAST   = 18'h1AFFF;         // the file's last word
    localparam [31:0] SS_START_PC = 32'd2;
    localparam [31:0] SS_STOP_PC  = 32'd6;
    localparam  [9:0] SS_STOP_UA  = 10'h3A2;

    // ================================================================ the ROM's sum
    /* verilator lint_off PROCASSINIT */
    logic [31:0] rom_words = '0, rom_sum = '0;     // from power-up: the ROM loads once
    logic [31:0] frames = '0;
    /* verilator lint_on PROCASSINIT */

    // ================================================================ the raster
    logic [2:0] pix_ph;                 // clocks since ce_pix
    logic [8:0] vpos_d;                 // the clock before's place
    logic [9:0] hpos_d;
    logic [2:0] pix_ph_d;
    wire        frame_edge = vpos == 9'd0 && vpos_d != 9'd0;
    always_ff @(posedge clk) begin
        pix_ph <= ce_pix ? 3'd0 : (pix_ph == 3'd7 ? 3'd7 : pix_ph + 3'd1);
        vpos_d <= vpos; hpos_d <= hpos; pix_ph_d <= pix_ph;
        if (dl_wr) begin
            rom_words <= rom_words + 32'd1;
            rom_sum   <= {rom_sum[30:0], rom_sum[31]} + {16'd0, dl_data};
        end
        if (frame_edge) frames <= frames + 32'd1;
    end

    // ================================================================ regions
    typedef enum logic [3:0] {
        E_RUN, E_SEEK, E_FROZEN, E_WAIT,
        E_LSTOP, E_LOADING, E_R0, E_R1, E_R2, E_R3, E_R4
    } est_t;
    est_t st;

    logic        rd_busy, wr_busy;
    logic [4:0]  e_cnt;
    logic [17:0] e_a;
    logic [15:0] e_wd;

    wire [17:0] ea = e_a;
    wire in_hdr   = ea < 18'h20;
    wire in_aux   = ea >= 18'h20    && ea < 18'h40;
    wire in_68k   = ea >= 18'h40    && ea < 18'h80;
    wire in_snd   = ea >= 18'h80    && ea < 18'hC0;
    wire in_vreg  = ea >= 18'hC0    && ea < 18'hC3;
    wire in_ee    = ea >= 18'h100   && ea < 18'h200;
    wire in_pal   = ea >= 18'h1000  && ea < 18'h2000;
    wire in_xram  = ea >= 18'h2000  && ea < 18'h3000;
    wire in_vram  = ea >= 18'h3000  && ea < 18'hB000;
    wire in_sb    = ea >= 18'hB000  && ea < 18'h13000;
    wire in_wram  = ea >= 18'h13000 && ea <= LAST;
    wire [17:0] o_aux = ea - 18'h20, o_68k = ea - 18'h40, o_vram = ea - 18'h3000;
    // the CG-1V's registers sit at 202890-2028ff in the VRAM's window
    wire in_sndwin = o_vram >= 18'h1448 && o_vram < 18'h1480;

    // The 68000 address of a word reached through the bus
    logic        e_bus;
    logic [23:1] e_bus_a;
    always_comb begin
        e_bus = 1'b1;
        e_bus_a = '0;
        if (in_vreg)                    e_bus_a = 23'h10C002 + 23'(ea - 18'hC0);      // 218004
        else if (in_pal)                e_bus_a = 23'h108000 | 23'(ea - 18'h1000);    // 210000
        else if (in_xram)               e_bus_a = 23'h109000 | 23'(ea - 18'h2000);    // 212000
        else if (in_vram && !in_sndwin) e_bus_a = 23'h100000 | 23'(o_vram);           // 200000
        else if (in_wram)               e_bus_a = 23'h7F0000 | 23'(ea - 18'h13000);   // fe0000
        else e_bus = 1'b0;
    end

    // ================================================================ bus cycles
    typedef enum logic [2:0] { B_IDLE, B_ADDR, B_AS, B_HOLD, B_END } bst_t;
    bst_t        b_st;
    logic [1:0]  b_cnt;
    logic [15:0] b_q;
    assign ss_bus = (b_st != B_IDLE);
    always_ff @(posedge clk) begin
        if (rst) begin
            b_st <= B_IDLE; ss_as <= 1'b0;
        end else case (b_st)
            B_IDLE: ;
            B_ADDR: begin ss_as <= 1'b1; b_st <= B_AS; end
            B_AS:   if (bus_rdy) begin b_cnt <= 2'd0; b_st <= B_HOLD; end
            B_HOLD: begin
                b_cnt <= b_cnt + 2'd1;
                if (b_cnt == 2'd1) begin b_q <= bus_q; ss_as <= 1'b0; b_st <= B_END; end
            end
            B_END:  b_st <= B_IDLE;
            default: b_st <= B_IDLE;
        endcase
        if ((rd_busy | wr_busy) && e_cnt == 5'd0 && e_bus && b_st == B_IDLE) begin
            ss_a  <= e_bus_a;
            ss_rw <= rd_busy;
            ss_d  <= e_wd;
            b_st  <= B_ADDR;
        end
    end

    // ================================================================ the ports
    assign snd_a  = 6'(ea - 18'h80);
    assign snd_we = wr_busy && in_snd && e_cnt == 5'd0;
    assign snd_d  = e_wd;

    assign sb_en  = (rd_busy | wr_busy) && in_sb;
    assign sb_a   = 15'(ea - 18'hB000);
    assign sb_we  = wr_busy && in_sb && e_cnt == 5'd0;
    assign sb_d   = e_wd;

    assign ee_en  = (rd_busy | wr_busy) && in_ee;
    assign ee_a   = 8'(ea - 18'h100);
    assign ee_we  = wr_busy && in_ee && e_cnt == 5'd0;
    assign ee_d   = e_wd;

    logic [15:0] st_reghi;
    assign fx_rega  = o_68k[5:1];
    assign fx_regd  = {st_reghi, e_wd};
    assign fx_regwe = wr_busy && in_68k && e_cnt == 5'd0 && o_68k < 18'h22 && o_68k[0];

    // the engine's own words (0-2) are not the modules'
    assign aux_i  = (rd_busy | wr_busy) && in_aux ? o_aux[4:0] : 5'd31;
    assign aux_we = wr_busy && in_aux && e_cnt == 5'd0 && o_aux >= 18'd3;
    assign aux_d  = e_wd;

    // ================================================================ staging
    logic [8:0]  sv_v;            // the place in the frame to let go at
    logic [9:0]  sv_h;
    logic [2:0]  sv_p;
    logic        sv_stop;         // the 68000 was in STOP's loop
    logic [31:0] st_pc;
    logic [15:0] st_sr, st_misc, st_grpd, st_clk;

    // ================================================================ the header
    logic [15:0] hdr_word;
    always_comb
        case (ea[4:0])
            5'd0:  hdr_word = 16'h5342;                 // "SBCS"
            5'd1:  hdr_word = 16'h4353;
            5'd2:  hdr_word = 16'h0001;                 // the format's version
            5'd3:  hdr_word = {13'd0, game};
            5'd4:  hdr_word = 16'h0003;                 // its size, 0x36000
            5'd5:  hdr_word = 16'h6000;
            5'd6:  hdr_word = rom_words[31:16];
            5'd7:  hdr_word = rom_words[15:0];
            5'd8:  hdr_word = rom_sum[31:16];
            5'd9:  hdr_word = rom_sum[15:0];
            5'd12: hdr_word = CORE_VER_HI;              // the core's version: not checked
            5'd13: hdr_word = CORE_VER_LO;
            5'd14: hdr_word = frames[31:16];            // the frame since power-on: not checked
            5'd15: hdr_word = frames[15:0];
            default: hdr_word = 16'h0000;
        endcase
    wire [15:0] ld_exp = hdr_word;
    logic       ld_bad;

    // ================================================================ the conditions
    wire stopirq = fx_uaddr == SS_STOP_UA &&
                   (fx_misc[1] || (~cpu_ipl_n == 3'd7) || ((~cpu_ipl_n) > fx_sr[10:8]));
    // (in STOP with an interrupt waiting a load would take it going round
    // STOP's loop: such a point is passed over)
    assign ss_take = st == E_SEEK && fx_atstart && fx_busdone && cpu_asn && cpu_ph1 && !cpu_hold && !stopirq;

    logic        err;
    logic [6:0]  tries;
    logic [7:0]  cnt;
    logic        retry, frame_seen, loaded, vec3_seen;
    logic [19:0] wait_t;

    assign ss_status = err ? 2'd3 : st == E_RUN ? 2'd0 :
                       ((st == E_FROZEN && cnt > 8'd6 && !ee_sweeping) || st == E_WAIT) ? 2'd2 : 2'd1;
    assign ss_loading = loaded || (st >= E_LSTOP);

    // ================================================================ the engine
    always_ff @(posedge clk) begin
        // pulses
        fx_srwe <= 1'b0; fx_miscwe <= 1'b0; fx_grpwe <= 1'b0; fx_clkwe <= 1'b0;
        ss_cinval <= 1'b0;

        // ---- a word at a time
        if (ss_rd && (st == E_FROZEN && cnt > 8'd6 && !ee_sweeping)) begin
            rd_busy <= 1'b1; e_a <= ss_addr; e_cnt <= '0;
            if (rd_busy || wr_busy) err <= 1'b1;
        end else if (ss_wr && ((st == E_RUN && ss_addr < 18'd16) || st == E_LSTOP || st == E_LOADING)) begin
            wr_busy <= 1'b1; e_a <= ss_addr; e_wd <= ss_di; e_cnt <= '0;
            if (rd_busy || wr_busy) err <= 1'b1;
        end else if (rd_busy | wr_busy) begin
            e_cnt <= e_cnt + 5'd1;
            if (e_cnt == 5'(SS_CLOCKS - 2)) begin
                rd_busy <= 1'b0; wr_busy <= 1'b0;
                if (b_st != B_IDLE) err <= 1'b1;      // a bus word too slow
            end
        end

        // ---- what a read gives
        if (rd_busy && e_cnt == 5'(SS_CLOCKS - 3)) begin
            ss_do <= 16'h0000;
            if (in_hdr) ss_do <= hdr_word;
            if (in_aux) case (o_aux[4:0])
                5'd0:    ss_do <= {7'd0, sv_v};
                5'd1:    ss_do <= {6'd0, sv_h};
                5'd2:    ss_do <= {13'd0, sv_p};
                default: ss_do <= aux_q;
            endcase
            if (in_68k) begin
                if (o_68k < 18'h22) ss_do <= o_68k[0] ? fx_regq[15:0] : fx_regq[31:16];
                else case (o_68k[5:0])
                    6'h22: ss_do <= fx_pc[31:16];
                    6'h23: ss_do <= fx_pc[15:0];
                    6'h24: ss_do <= fx_sr;
                    6'h25: ss_do <= fx_misc;
                    6'h26: ss_do <= fx_grpdisp;
                    6'h27: ss_do <= fx_clk;
                    6'h28: ss_do <= {15'd0, sv_stop};
                    6'h29: ss_do <= {6'd0, fx_uaddr};      // (to read, not loaded)
                    default: ;
                endcase
            end
            if (in_snd)  ss_do <= snd_q;
            if (e_bus)   ss_do <= b_q;
            if (in_ee)   ss_do <= ee_q;
            if (in_sb)   ss_do <= sb_q;
        end

        // ---- what a write does
        if (wr_busy && e_cnt == 5'd0) begin
            if (in_hdr && st == E_RUN) begin
                if (ea == 18'd0) begin ld_bad <= (e_wd != ld_exp); ss_refused <= 1'b0; err <= 1'b0; end
                else if (ea < 18'd12) begin if (e_wd != ld_exp) ld_bad <= 1'b1; end
                else if (ea == 18'd15) begin
                    if (!ld_bad) begin
                        // the header fits: the board stops for the state
                        ss_freeze <= 1'b1; ss_rst68 <= 1'b1; ss_sysrst <= 1'b1;
                        ss_park68 <= 1'b0; ss_parkdisp68 <= 1'b0; loaded <= 1'b0;
                        cnt <= '0; st <= E_LSTOP;
                    end else ss_refused <= 1'b1;
                end
            end
            if (in_aux) case (o_aux[4:0])
                5'd0: sv_v <= e_wd[8:0];
                5'd1: sv_h <= e_wd[9:0];
                5'd2: sv_p <= e_wd[2:0];
                default: ;
            endcase
            if (in_68k) begin
                if (o_68k < 18'h22 && !o_68k[0]) st_reghi <= e_wd;
                if (o_68k == 18'h21) ss_vec_sp <= {st_reghi, e_wd};
                case (o_68k[5:0])
                    6'h22: st_pc[31:16] <= e_wd;
                    6'h23: st_pc[15:0]  <= e_wd;
                    6'h24: st_sr   <= e_wd;
                    6'h25: st_misc <= e_wd;
                    6'h26: st_grpd <= e_wd;
                    6'h27: st_clk  <= e_wd;
                    6'h28: sv_stop <= e_wd[0];
                    default: ;
                endcase
            end
        end

        // ---- the 68000's reset vectors: done when the read of word 3 ends
        if (ss_vec && !cpu_asn && cpu_vec3) vec3_seen <= 1'b1;
        if (ss_vec && vec3_seen && cpu_asn) begin ss_vec <= 1'b0; vec3_seen <= 1'b0; end

        // ---- where it is
        case (st)
        E_RUN:
            if (ss_save) begin
                err <= 1'b0; tries <= '0; loaded <= 1'b0; retry <= 1'b0;
                st <= E_SEEK;
            end

        E_SEEK: begin
            if (frame_edge) begin
                tries <= tries + 7'd1;
                if (tries == 7'd119) begin err <= 1'b1; st <= E_RUN; end
            end
            if (ss_take) begin
                ss_freeze <= 1'b1; err <= 1'b0;
                sv_v <= vpos_d; sv_h <= hpos_d; sv_p <= pix_ph_d;
                sv_stop <= fx_uaddr == SS_STOP_UA;
                cnt <= '0; st <= E_FROZEN;
            end
        end

        E_FROZEN: begin
            // readable once the EEPROM's sweep, if any, is over
            if (cnt != 8'hff) cnt <= cnt + 8'd1;
            if (ss_go && !rd_busy && cnt > 8'd6 && !ee_sweeping) begin
                frame_seen <= 1'b0; cnt <= '0; st <= E_WAIT;
            end
        end

        E_WAIT:
            if (ss_save) begin
                // a save before a load has let go: the state as it was written
                cnt <= 8'd3; st <= E_FROZEN;
            end else begin
                if (frame_edge) frame_seen <= 1'b1;
                if (frame_seen && !pause && vpos == sv_v && hpos == sv_h && pix_ph == sv_p) begin
                    // let go, all in one clock
                    ss_freeze <= 1'b0; ss_park68 <= 1'b0; ss_cinval <= loaded;
                    loaded <= 1'b0; st <= E_RUN;
                end
            end

        // ---------------------------------------------------------- a load
        E_LSTOP: begin
            // the 68000's clock run in its reset a while before its registers
            // are written: fx68k clears its bus cycle's latches only on its
            // enables, and the nanocode latched for the microword the reset
            // cut short writes a register on the first T3. (The board may
            // still be in its own reset for a few clocks, on a wake.)
            if (!board_rst) cnt <= cnt + 8'd1;
            if (cnt == 8'd2)   ss_run68 <= 1'b1;
            if (cnt == 8'd58)  ss_run68 <= 1'b0;
            if (cnt == 8'd128) ss_sysrst <= 1'b0;
            if (cnt == 8'd130) st <= E_LOADING;
        end

        E_LOADING:
            if (ss_go && !wr_busy) begin
                cnt <= '0; st <= E_R0;
            end

        E_R0: begin
            cnt <= cnt + 8'd1;
            if (cnt == 8'd0) ss_run68 <= 1'b1;
            if (cnt == 8'd4) begin
                // out of its reset, alone, to the dispatch the state was saved after
                ss_rst68 <= 1'b0; ss_parkdisp68 <= 1'b1; ss_vec <= 1'b1; vec3_seen <= 1'b0;
                ss_vec_pc <= st_pc - (sv_stop ? SS_STOP_PC : SS_START_PC);
                wait_t <= '0; st <= E_R1;
            end
        end

        E_R1: begin
            wait_t <= wait_t + 20'd1;
            if (fx_atdisp && !ss_vec) begin ss_run68 <= 1'b0; cnt <= '0; st <= E_R2; end
            else if (&wait_t) begin err <= 1'b1; cnt <= '0; st <= E_R4; end
        end

        E_R2: begin
            // the decision its dispatch takes, and the SR
            cnt <= cnt + 8'd1;
            if (cnt == 8'd3) begin fx_grpwe <= 1'b1; fx_grpd <= st_grpd; fx_srwe <= 1'b1; fx_srd <= st_sr; end
            if (cnt == 8'd5) begin
                ss_parkdisp68 <= 1'b0; ss_park68 <= 1'b1; ss_run68 <= 1'b1; retry <= 1'b0;
                wait_t <= '0; st <= E_R3;
            end
        end

        E_R3: begin
            wait_t <= wait_t + 20'd1;
            // (in STOP, round its loop until the PC is the saved one)
            if (retry) begin
                if (!fx_atstart) begin retry <= 1'b0; ss_park68 <= 1'b1; end
            end else if (fx_atstart && fx_busidle && cpu_asn && ss_park68) begin
                if (fx_pc == st_pc) begin ss_run68 <= 1'b0; cnt <= '0; st <= E_R4; end
                else begin retry <= 1'b1; ss_park68 <= 1'b0; end
            end
            if (&wait_t) begin err <= 1'b1; cnt <= '0; st <= E_R4; end
        end

        E_R4: begin
            // parked at its boundary: what it holds there
            cnt <= cnt + 8'd1;
            if (cnt == 8'd3) begin
                fx_srwe <= 1'b1;   fx_srd <= st_sr;
                fx_miscwe <= 1'b1; fx_miscd <= st_misc;
                fx_grpwe <= 1'b1;  fx_grpd <= {5'd0, st_misc[15:5]};
                fx_clkwe <= 1'b1;  fx_clkd <= st_clk;
            end
            if (cnt == 8'd5) begin loaded <= 1'b1; frame_seen <= 1'b0; st <= E_WAIT; end
        end

        default: st <= E_RUN;
        endcase

        if (rst) begin
            st <= E_RUN; err <= 1'b0; ld_bad <= 1'b1; ss_refused <= 1'b0;
            rd_busy <= 1'b0; wr_busy <= 1'b0;
            ss_freeze <= 1'b0; ss_sysrst <= 1'b0;
            ss_park68 <= 1'b0; ss_parkdisp68 <= 1'b0; ss_rst68 <= 1'b0; ss_run68 <= 1'b0;
            ss_vec <= 1'b0; vec3_seen <= 1'b0; loaded <= 1'b0; retry <= 1'b0;
        end
    end

endmodule

`default_nettype wire
