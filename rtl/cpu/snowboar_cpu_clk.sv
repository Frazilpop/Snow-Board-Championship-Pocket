// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship (Pocket) — the 68000's clock: 15 MHz of board time.
//
// The real board has no wait states; here the program comes from SDRAM. So
// the 68000 is never shown one: while a ROM read waits for its line the CPU
// is simply not clocked, and the clocks it missed are owed to it (credit,
// 15 per 48 MHz clocks) and given back at up to 24 MHz once the data is in.
// Seen from the CPU every bus cycle takes four clocks, as in MAME.
//
// `tick` marks each 68000 clock given. Everything that must keep step with
// the program -- the vblank IRQ, the CG-1V, the EEPROM's busy time --
// counts ticks rather than 48 MHz clocks, so they stay in lockstep with it
// however long the SDRAM takes; board time trails wall time by the credit
// owed. The sprite buffer's copy at vblank holds board time for ~3,220
// ticks every frame (`hold`), so that much is owed after each one.
//
// The credit holds 8,191 ticks: 4,095 left ~875 above the copy, and the
// burst of line misses after Start filled it. When the SDRAM's waits
// outrun the catch-up for longer than that, board time drops the clocks it
// cannot give and marks each with `lost`: the CPU runs that much slower, as an overloaded board
// would, and the vblank IRQ counts the lost clocks as given, so it stays on
// the picture's vblank.
//
// Replaces jlrh's wrally2_68kdtack (jtframe's 68000 cen/DTACK with
// recovery), whose catch-up gives back cycles but not the 68000's timing:
// measured against MAME, its CPU fell 3.4% behind and took IRQs on other
// instructions.
//
// Save states (rtl/top/snowboar_state.sv): `take` is the clock a save stops
// at, `freeze` every clock after it until the let-go. In all of them every
// register here holds, the enable decided the clock before with them, and
// none is given; the clock after the let-go is `take`'s own over again, with
// that enable landing. So board time cannot tell the freeze was there.
// `ph1_due` says the 68000's next enable, landing now or still to come, is a
// phi1. Credit, acc, ph and the enable are words of the state (ss_*).

`timescale 1ns/1ps
`default_nettype none

module snowboar_cpu_clk (
    input  wire rst,
    input  wire clk,            // 48 MHz
    input  wire run,            // 0 = paused: no credit, no clocks
    input  wire ASn,
    input  wire rom_wait,       // a read in progress whose data is not ready
    input  wire hold,           // board time stands still, DTACK as it is
    output reg  cpu_cen,        // fx68k enPhi1
    output reg  cpu_cenb,       // fx68k enPhi2
    output reg  tick,           // with cpu_cen: one 68000 clock of board time
    output wire mid,            // between a phi1 and its phi2
    output wire DTACKn,
    output wire [12:0] owed,    // board time behind wall time, in ticks
    output reg  lost,           // a clock dropped with the credit full

    // save states
    input  wire freeze,         // board time held
    input  wire take,           // the clock before freeze, held already
    output wire ph1_due,        // the next enable is a phi1
    input  wire [4:0]  ss_ai,   // the state's board words: 3 {ph, the enable, credit}, 4 acc
    input  wire        ss_awe,
    input  wire [15:0] ss_ad,
    output reg  [15:0] ss_aq
);

reg  [5:0]  acc;
reg  [12:0] credit;
reg         ph;                 // 0: phi1 next, 1: phi2 next
reg         cen_q, tick_q;
reg         cenb_q;
wire        held = freeze || take;
wire        gain = run && (acc >= 6'd33);
// Enables are registered: one may still land in the clock after AS falls,
// which is S3, two phases before the 68000 samples DTACK.
wire        go   = run && !rom_wait && !hold;
assign      ph1_due = (cen_q || !ph) && !cenb_q;
always @(*) begin
    cpu_cen  = cen_q  && !held;
    cpu_cenb = cenb_q && !held;
    tick     = tick_q && !held;
end

always @(posedge clk) begin
    if (rst) begin
        acc <= 6'd0; credit <= 13'd0; ph <= 1'b0;
        cen_q <= 1'b0; cenb_q <= 1'b0; tick_q <= 1'b0; lost <= 1'b0;
    end else if (held) begin
        lost <= 1'b0;
        if (ss_awe && ss_ai == 5'd3) begin
            ph <= ss_ad[15]; cen_q <= ss_ad[14]; tick_q <= ss_ad[14]; credit <= ss_ad[12:0];
        end
        if (ss_awe && ss_ai == 5'd4) acc <= ss_ad[5:0];
    end else begin
        if (run) acc <= gain ? acc + 6'd15 - 6'd48 : acc + 6'd15;
        cen_q <= 1'b0; cenb_q <= 1'b0; tick_q <= 1'b0; lost <= 1'b0;
        if (go && !ph && (credit != 13'd0 || gain)) begin
            cen_q <= 1'b1; tick_q <= 1'b1; ph <= 1'b1;
            credit  <= credit + {12'd0, gain} - 13'd1;
        end else begin
            if (credit != 13'h1fff) credit <= credit + {12'd0, gain};
            else lost <= gain;
            if (go && ph) begin cenb_q <= 1'b1; ph <= 1'b0; end
        end
    end
end
always @(*)
    case (ss_ai)
    5'd3:    ss_aq = {ph, cen_q, 1'b0, credit};
    5'd4:    ss_aq = {10'd0, acc};
    default: ss_aq = 16'd0;
    endcase

// No wait states: DTACK with AS, except for a read still waiting (the
// CPU is held then anyway; this only keeps a stray phase from taking a
// word that is not there). A hold leaves DTACK alone: one may start just as
// the 68000 samples it (a write's data strobes come out then), and a DTACK
// held back there would be a wait state MAME's 68000 never has.
assign DTACKn = ASn | rom_wait;
assign mid    = ph;
assign owed   = credit;

endmodule

`default_nettype wire
