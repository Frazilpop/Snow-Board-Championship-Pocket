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
// Save states (rtl/top/snowboar_state.sv): `freeze` stops board time as
// `run` low does. `veto` is high while the 68000 is parked at an
// instruction boundary for one: an enable decided the clock before it got
// there would land on a CPU that cannot use it, so that clock's phi1 and tick
// are masked and the tick given back, as if it had never been decided. Its
// credit, acc and ph are words of the state (ss_*).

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
    input  wire freeze,         // board time stopped: no credit, no clocks
    input  wire veto,           // the 68000 parked: this clock's phi1 taken back
    input  wire [4:0]  ss_ai,   // the state's board words: 3 {ph, credit}, 4 acc
    input  wire        ss_awe,
    input  wire [15:0] ss_ad,
    output reg  [15:0] ss_aq
);

reg  [5:0]  acc;
reg  [12:0] credit;
reg         ph;                 // 0: phi1 next, 1: phi2 next
reg         cen_q, tick_q;
wire        run_s = run && !freeze;
wire        gain = run_s && (acc >= 6'd33);
// Enables are registered: one may still land in the clock after AS falls,
// which is S3, two phases before the 68000 samples DTACK.
wire        go   = run_s && !rom_wait && !hold && !veto;
// a phi1 this clock that the parked 68000 would waste: taken back
wire        back = cen_q && veto;
wire [13:0] refund = {1'b0, credit} + {13'd0, gain} + 14'd1;
always @(*) begin
    cpu_cen = cen_q && !veto;
    tick    = tick_q && !veto;
end

always @(posedge clk) begin
    if (rst) begin
        acc <= 6'd0; credit <= 13'd0; ph <= 1'b0;
        cen_q <= 1'b0; cpu_cenb <= 1'b0; tick_q <= 1'b0; lost <= 1'b0;
    end else begin
        if (run_s) acc <= gain ? acc + 6'd15 - 6'd48 : acc + 6'd15;
        cen_q <= 1'b0; cpu_cenb <= 1'b0; tick_q <= 1'b0; lost <= 1'b0;
        if (go && !ph && (credit != 13'd0 || gain)) begin
            cen_q <= 1'b1; tick_q <= 1'b1; ph <= 1'b1;
            credit  <= credit + {12'd0, gain} - 13'd1;
        end else begin
            if (back) begin
                // (veto holds go low; at the credit's top a tick is dropped, as ever)
                credit <= refund[13] ? 13'h1fff : refund[12:0];
                lost   <= refund[13];
                ph     <= 1'b0;
            end else if (credit != 13'h1fff) credit <= credit + {12'd0, gain};
            else lost <= gain;
            if (go && ph) begin cpu_cenb <= 1'b1; ph <= 1'b0; end
        end
        if (ss_awe && ss_ai == 5'd3) begin ph <= ss_ad[15]; credit <= ss_ad[12:0]; end
        if (ss_awe && ss_ai == 5'd4) acc <= ss_ad[5:0];
    end
end
always @(*)
    case (ss_ai)
    5'd3:    ss_aq = {ph, 2'b00, credit};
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
