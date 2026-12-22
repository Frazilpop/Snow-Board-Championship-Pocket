// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship (Pocket) — the CG-1V's video memories, one screen.
// World Rally 2's, with a second tilemap's tile pairs on the video port.
//
// jlrh's board kept six copies of the 64 KB video RAM (one per reader) and
// two of the palette; the Pocket has room for two. So:
//
//   VRAM           64 KB, written and read by the 68000 on one port; the
//                  other port is the video's: the tilemap's tile pairs, the
//                  scroll words, and the copy below. Four banks of words
//                  (bank = word address [1:0]), so that port reads a row of
//                  four words at once.
//   sprite buffer  64 KB, the VRAM as it stood at vblank (`snap`, the
//                  tick of IRQ 6): what MAME's BUFFERED_SPRITERAM16 draws
//                  from, picture N's sprites from vblank N - 1's VRAM. The
//                  copy takes 8,192 rows; `copying` holds board time
//                  meanwhile, so the 68000 sees it done in an instant, as
//                  MAME's is. As it passes the sprite list it also finds
//                  each half's length (spr_n0 / spr_n1, below).
//   palette        8 KB, the 68000 on one port, the pixel on the other.
//
// The video port goes first to tilemap 0 (tp0_rd, a tile's two words for
// the next clock), then to tilemap 1 (tp1_gnt says it was taken), then to
// the scroll reader when its address has moved (or always while no copy
// runs), then to the copy. A tilemap asks once per eight pixels at most, so
// the scroll reader, which needs one clock in six, always gets its turn.

`timescale 1ns/1ps
`default_nettype none

module snowboar_vmem (
    input  wire        clk,             // 48 MHz
    input  wire        rst,

    // the 68000
    input  wire [15:0] cpu_addr,        // byte address within the window
    input  wire        cpu_uds, cpu_lds,
    input  wire        cpu_we,
    input  wire        cs_vram,
    input  wire        cs_pal,
    input  wire [15:0] cpu_wdata,
    output wire [15:0] cpu_vram_rdata,
    output reg  [15:0] cpu_pal_rdata,

    // the tilemaps: words 2i and 2i+1 for the clock the read is taken, in
    // tp_q the next (tilemap 0's always, tilemap 1's with tp1_gnt)
    input  wire        tp0_rd,
    input  wire [13:0] tp0_idx,
    input  wire        tp1_rd,
    input  wire [13:0] tp1_idx,
    output wire        tp1_gnt,
    output wire [31:0] tp_q,
    // the scroll reader: wrd_q holds the last word read at wrd_a
    input  wire [14:0] wrd_a,
    output reg  [15:0] wrd_q,

    // the sprite buffer
    input  wire        snap,
    output wire        copying,
    output wire        cp_busy,          // copying, but for the clock of snap itself
    input  wire [14:0] spr_a,
    output wire [15:0] spr_q,
    output reg  [9:0]  spr_n0, spr_n1,  // each half of the list: its last enabled entry + 1

    // the palette, for the pixel
    input  wire [11:0] pal_a,
    output reg  [15:0] pal_q,

    // Save states (rtl/top/snowboar_state.sv): the sprite buffer through the
    // copy's port, which takes the state's address on ss_sb (the word in
    // ss_sb_q two clocks on); spr_n0 and spr_n1 are board words 20 and 21.
    // Taken with the copy not running. The sprite engine's port is never
    // borrowed: the picture stands still on the screen while a state is read
    // out, and an engine given the state's words draws them as white lines.
    input  wire        ss_sb,
    input  wire [14:0] ss_sb_a,
    input  wire        ss_sb_we,
    input  wire [15:0] ss_sb_d,
    output wire [15:0] ss_sb_q,
    input  wire [4:0]  ss_ai,
    input  wire        ss_awe,
    input  wire [15:0] ss_ad,
    output wire [15:0] ss_aq
);

`ifdef VERILATOR
// The harness's scene mode (tb_snowboar --scene) writes a MAME dump in here:
// sc_sel 0 the VRAM, 1 the sprite buffer, 2 the palette.
reg        sc_we   /*verilator public_flat_rw*/ = 1'b0;
reg [1:0]  sc_sel  /*verilator public_flat_rw*/ = 2'd0;
reg [14:0] sc_addr /*verilator public_flat_rw*/ = 15'd0;
reg [15:0] sc_data /*verilator public_flat_rw*/ = 16'd0;
`endif

// ================================================================ VRAM
wire [12:0] a_row  = cpu_addr[15:3];
wire [1:0]  a_bank = cpu_addr[2:1];

reg  [12:0] cp_row;
reg         cp_run;
reg  [14:0] wrd_last;
reg         wrd_seen;

localparam [1:0] K_NONE = 2'd0, K_TILE = 2'd1, K_SCROLL = 2'd2, K_COPY = 2'd3;
wire        tp_rd   = tp0_rd | tp1_rd;
wire [13:0] tp_idx  = tp0_rd ? tp0_idx : tp1_idx;
assign      tp1_gnt = tp1_rd & ~tp0_rd;
wire        scroll_due = !wrd_seen || wrd_a != wrd_last || !cp_run;
wire [1:0]  b_kind = tp_rd ? K_TILE : scroll_due ? K_SCROLL : cp_run ? K_COPY : K_NONE;
wire [12:0] b_row  = tp_rd ? tp_idx[13:1] : (b_kind == K_SCROLL) ? wrd_a[14:2] : cp_row;

reg  [1:0]  b_kind_q;
reg         tp_half_q;
reg  [1:0]  wrd_bank_q;
reg  [12:0] b_row_q;
reg  [1:0]  a_bank_q;

// bank k's word at [16k +: 16], registered in snowboar_vram8
wire [63:0] a_qv, b_qv;

// Each bank's byte lane is a module of its own (snowboar_vram8): written as
// arrays in this generate loop, Quartus split every one into two simple
// dual-port copies, one a reader, 128 M10K for 64 KB.
genvar k;
generate for (k = 0; k < 4; k = k + 1) begin : g_vram
    wire        we  = cpu_we & cs_vram & (a_bank == k);
    wire [12:0] aa  = a_row;
    wire [15:0] ad  = cpu_wdata;
    wire        awh = we & cpu_uds, awl = we & cpu_lds;
`ifdef VERILATOR
    wire        scw = sc_we && sc_sel == 2'd0 && sc_addr[1:0] == k;
    wire [12:0] aa_r = scw ? sc_addr[14:2] : aa;
    wire [15:0] ad_r = scw ? sc_data : ad;
    wire        awh_r = scw | awh, awl_r = scw | awl;
`else
    wire [12:0] aa_r = aa;
    wire [15:0] ad_r = ad;
    wire        awh_r = awh, awl_r = awl;
`endif
    wire [7:0]  aqh, aql, bqh, bql;
    snowboar_vram8 u_hi (.clk(clk), .a_addr(aa_r), .a_we(awh_r), .a_d(ad_r[15:8]), .a_q(aqh), .b_addr(b_row), .b_q(bqh));
    snowboar_vram8 u_lo (.clk(clk), .a_addr(aa_r), .a_we(awl_r), .a_d(ad_r[7:0]),  .a_q(aql), .b_addr(b_row), .b_q(bql));
    assign a_qv[16*k +: 16] = {aqh, aql};
    assign b_qv[16*k +: 16] = {bqh, bql};
end endgenerate

assign cpu_vram_rdata = a_qv[16*a_bank_q +: 16];
assign tp_q = tp_half_q ? {b_qv[47:32], b_qv[63:48]} : {b_qv[15:0], b_qv[31:16]};

always @(posedge clk) begin
    a_bank_q   <= a_bank;
    b_kind_q   <= b_kind;
    b_row_q    <= b_row;
    tp_half_q  <= tp_idx[0];
    wrd_bank_q <= wrd_a[1:0];
    if (b_kind == K_SCROLL) begin wrd_last <= wrd_a; wrd_seen <= 1'b1; end
    if (b_kind_q == K_SCROLL) wrd_q <= b_qv[16*wrd_bank_q +: 16];
end

// ================================================================ the copy
reg cp_wr;
always @(posedge clk) begin
    cp_wr <= b_kind == K_COPY;
    if (rst) begin
        cp_run <= 1'b0; cp_wr <= 1'b0;
    end else if (snap && !cp_run) begin
        cp_run <= 1'b1; cp_row <= 13'd0;
    end else if (b_kind == K_COPY) begin
        cp_row <= cp_row + 13'd1;
        if (cp_row == 13'h1fff) cp_run <= 1'b0;
    end
end
assign cp_busy = cp_run | cp_wr;
assign copying = snap | cp_busy;

// The list's length in each half, one past its last enabled entry: entry e
// of half h is row 512h + e, enabled by bit 9 of its word 1. The sprite
// engine stops looking down the list there rather than at entry 511. The
// game fills its list from entry 0 (at most 70 of 512 enabled in MAME's
// dumps), and every entry costs the engine a clock on every line: in the
// line-up before GO that was ~470 of the 3,072 clocks a line has.
always @(posedge clk) begin
`ifdef VERILATOR
    // the harness's scene mode writes the buffer itself, in any order and
    // perhaps in reset
    if (sc_we && sc_sel == 2'd1) begin
        if (sc_addr[1:0] == 2'd1 && sc_addr[14:12] == 3'd0 && sc_data[9]) begin
            if (sc_addr[11] && {1'b0, sc_addr[10:2]} >= spr_n1) spr_n1 <= {1'b0, sc_addr[10:2]} + 10'd1;
            if (!sc_addr[11] && {1'b0, sc_addr[10:2]} >= spr_n0) spr_n0 <= {1'b0, sc_addr[10:2]} + 10'd1;
        end
    end else
`endif
    if (rst || (snap && !cp_run)) begin
        spr_n0 <= 10'd0; spr_n1 <= 10'd0;
    end else if (cp_wr && b_row_q[12:10] == 3'd0 && b_qv[25]) begin
        if (b_row_q[9]) spr_n1 <= {1'b0, b_row_q[8:0]} + 10'd1;
        else            spr_n0 <= {1'b0, b_row_q[8:0]} + 10'd1;
    end else if (ss_awe && ss_ai == 5'd20) spr_n0 <= ss_ad[9:0];
    else if (ss_awe && ss_ai == 5'd21) spr_n1 <= ss_ad[9:0];
end
assign ss_aq = ss_ai == 5'd20 ? {6'd0, spr_n0} : ss_ai == 5'd21 ? {6'd0, spr_n1} : 16'd0;

// The buffer: port A the copy's (and the state's), port B the sprite
// engine's, in the VRAM's own byte lanes.
reg  [1:0]  spr_bank_q, ss_bank_q;
wire [63:0] sa_qv, sb_qv;
generate for (k = 0; k < 4; k = k + 1) begin : g_sbuf
    wire        swe = ss_sb ? (ss_sb_we && ss_sb_a[1:0] == k) : cp_wr;
    wire [12:0] swa = ss_sb ? ss_sb_a[14:2] : b_row_q;
    wire [15:0] swd = ss_sb ? ss_sb_d : b_qv[16*k +: 16];
`ifdef VERILATOR
    wire        scs = sc_we && sc_sel == 2'd1 && sc_addr[1:0] == k;
    wire        swe_r = scs | swe;
    wire [12:0] swa_r = scs ? sc_addr[14:2] : swa;
    wire [15:0] swd_r = scs ? sc_data : swd;
`else
    wire        swe_r = swe;
    wire [12:0] swa_r = swa;
    wire [15:0] swd_r = swd;
`endif
    snowboar_vram8 u_hi (.clk(clk), .a_addr(swa_r), .a_we(swe_r), .a_d(swd_r[15:8]), .a_q(sa_qv[16*k+8 +: 8]),
                         .b_addr(spr_a[14:2]), .b_q(sb_qv[16*k+8 +: 8]));
    snowboar_vram8 u_lo (.clk(clk), .a_addr(swa_r), .a_we(swe_r), .a_d(swd_r[7:0]),  .a_q(sa_qv[16*k +: 8]),
                         .b_addr(spr_a[14:2]), .b_q(sb_qv[16*k +: 8]));
end endgenerate
always @(posedge clk) begin
    spr_bank_q <= spr_a[1:0];
    ss_bank_q  <= ss_sb_a[1:0];
end
assign spr_q   = sb_qv[16*spr_bank_q +: 16];
assign ss_sb_q = sa_qv[16*ss_bank_q +: 16];

// ================================================================ palette
(* ramstyle = "no_rw_check" *) reg [7:0] pal_hi [0:4095];
(* ramstyle = "no_rw_check" *) reg [7:0] pal_lo [0:4095];
wire [11:0] pwo = cpu_addr[12:1];
wire        pwe = cpu_we & cs_pal;
always @(posedge clk) begin
    if (pwe & cpu_uds) pal_hi[pwo] <= cpu_wdata[15:8];
    if (pwe & cpu_lds) pal_lo[pwo] <= cpu_wdata[7:0];
    cpu_pal_rdata <= {pal_hi[pwo], pal_lo[pwo]};
`ifdef VERILATOR
    if (sc_we && sc_sel == 2'd2) begin pal_hi[sc_addr[11:0]] <= sc_data[15:8]; pal_lo[sc_addr[11:0]] <= sc_data[7:0]; end
`endif
end
always @(posedge clk) pal_q <= {pal_hi[pal_a], pal_lo[pal_a]};

// synthesis translate_off
initial begin cp_run = 1'b0; cp_wr = 1'b0; wrd_seen = 1'b0; b_kind_q = K_NONE; end
// synthesis translate_on

endmodule

// One byte lane of a bank of the VRAM or the sprite buffer: 8K x 8, port A
// the 68000's or the copy's (read and write), port B the video's (read), both
// registered: one true dual-port M10K group.
module snowboar_vram8 (
    input  wire        clk,
    input  wire [12:0] a_addr,
    input  wire        a_we,
    input  wire [7:0]  a_d,
    output reg  [7:0]  a_q,
    input  wire [12:0] b_addr,
    output reg  [7:0]  b_q
);
(* ramstyle = "no_rw_check" *) reg [7:0] m [0:8191];
always @(posedge clk) begin
    if (a_we) m[a_addr] <= a_d;
    a_q <= m[a_addr];
end
always @(posedge clk) b_q <= m[b_addr];
endmodule

`default_nettype wire
