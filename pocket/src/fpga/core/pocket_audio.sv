// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship for Analogue Pocket — the CG-1V's stereo samples,
// evened out to wall time.
//
// WHY A FIFO AND NOT A REGISTER
//
// The board makes one pair of samples (its outputs 0 and 1, left and right)
// every 1,920 ticks of board time (7812.5 Hz at 15 MHz), and board time
// keeps 15 MHz only on average: it stands still for the sprite buffer's copy
// at every IRQ 6 (about 3,200 ticks) and for each ROM line it waits on, then
// catches up at 24 MHz. Held in a plain register and sampled at 48 kHz, the
// samples made during a catch-up would land closer together than one 48 kHz
// period and some would never be heard, once a frame: a 59 Hz buzz under
// the sound. So they go into a FIFO and come out at exactly 7812.5 Hz of
// wall time, one pair every 6,144 clocks at 48 MHz, which is the same rate
// exactly (board time's credit is 15/48 of the 48 MHz clock), so the FIFO
// neither fills nor empties in the long run.
//
// PRIMING. Reading starts once PRIME pairs are in, so the FIFO carries
// about PRIME x 128 us of slack against board time running late (the copy's
// hold is ~3,200 ticks, under two samples; the most board time has owed in
// simulation, 3,968, a little over two). If it runs dry, the last pair is
// held and reading waits for PRIME again; that is what happens under the
// Pocket's menu, when board time stops (`paused`): the sound holds one
// level, silent, and starts again cleanly after.
//
// LEVEL. The board's output is MAME's, sample for sample, and MAME plays this
// game hot: the seven voices' sum, clamped, at -14.3 dBFS RMS over 50 ms
// windows with sound (MAME's -wavwrite of the attract and a race, 120 s), the
// race itself mostly -13 to -16 second by second and at the clamp 3,600
// times; Great 1000 Miles Rally's runs at -18 to -20, World Rally 2's at
// -19.4 after its own cut. Each sample is taken times GAIN_MUL / 2^GAIN_SHIFT
// on its way in, 3/8 (-8.5 dB) by default, as World Rally 2's: the whole run
// at -22.8, the race about -22. Half (-20) was still heard as a little louder
// than World Rally 2 and Great 1000 Miles Rally on the Pocket. The board's
// own output, and every comparison of it with MAME, stay as they were.

`default_nettype none

module pocket_audio #(
    parameter int unsigned PERIOD = 6144,   // 48 MHz / 7812.5 Hz
    parameter int unsigned PRIME  = 4,
    parameter int unsigned DEPTH  = 16,     // a power of two
    parameter int unsigned GAIN_MUL   = 3,  // the level: din x GAIN_MUL / 2^GAIN_SHIFT,
    parameter int unsigned GAIN_SHIFT = 3   // GAIN_MUL <= 2^GAIN_SHIFT
)(
    input  wire               clk,          // 48 MHz
    input  wire               rst,
    input  wire               sample,       // din valid, one clock
    input  wire signed [15:0] din_l,
    input  wire signed [15:0] din_r,
    input  wire               paused,       // board time stopped: running dry is expected
    output reg  signed [15:0] dout_l,
    output reg  signed [15:0] dout_r,
    output reg                under,        // one clock: ran dry while the game ran
    output reg                over          // one clock: a sample arrived with the FIFO full
);

    localparam int unsigned AW = $clog2(DEPTH);

    reg        [31:0] mem [DEPTH];
    reg [AW:0]        wp, rp;
    reg [12:0]        div;
    reg               priming;
    wire [AW:0]       count = wp - rp;

    // At or below unity, so never past the rail: -32768 x 3/8 = -12288.
    wire signed [24:0] scl_l = 25'(din_l) * 25'($signed({1'b0, GAIN_MUL[7:0]}));
    wire signed [24:0] scl_r = 25'(din_r) * 25'($signed({1'b0, GAIN_MUL[7:0]}));
    wire signed [15:0] lvl_l = 16'(scl_l >>> GAIN_SHIFT);
    wire signed [15:0] lvl_r = 16'(scl_r >>> GAIN_SHIFT);

    always @(posedge clk) begin
        under <= 1'b0;
        over  <= 1'b0;
        if (rst) begin
            wp <= '0; rp <= '0; div <= '0; priming <= 1'b1; dout_l <= 16'sd0; dout_r <= 16'sd0;
        end else begin
            if (sample) begin
                if (count == DEPTH[AW:0]) over <= 1'b1;
                else begin
                    mem[wp[AW-1:0]] <= {lvl_l, lvl_r};
                    wp <= wp + 1'b1;
                end
            end
            div <= (div == PERIOD[12:0] - 13'd1) ? 13'd0 : div + 13'd1;
            if (priming) begin
                if (count >= PRIME[AW:0]) priming <= 1'b0;
            end else if (div == 13'd0) begin
                if (count != '0) begin
                    {dout_l, dout_r} <= mem[rp[AW-1:0]];
                    rp   <= rp + 1'b1;
                end else begin
                    priming <= 1'b1;
                    under   <= ~paused;
                end
            end
        end
    end

endmodule

`default_nettype wire
