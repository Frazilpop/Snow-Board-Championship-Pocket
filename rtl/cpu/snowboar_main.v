// SPDX-License-Identifier: GPL-3.0-or-later
// Snow Board Championship (Pocket) — the 68000 and its bus: fx68k, the map
// (snowboar_addr_decode), the video registers, IRQ 6, the protection, the
// LS259 and the EEPROM, work and extra RAM on the platform's SRAM.
//
// Save states (rtl/top/snowboar_state.sv, docs in its header): fx68k with
// tools/patches/fx68k-state.patch, parked at an instruction boundary and put
// back through its register port; the engine's own bus cycles through the
// same decode (ss_bus: its address, strobes, R/W and data in place of the
// 68000's); the reset vectors answered from the state; the load's runs of the
// 68000 alone (ss_run68) on enables of their own; and the board words of the
// modules here on one bus (ss_ai).

`default_nettype none

module snowboar_main (
    input  wire        clk,
    input  wire        rst,            // the board's reset, a save state's load's too
    input  wire        rst_real,       // the board's reset alone (fx68k's power-up)
    input  wire        game_run,
    input  wire        vblank_irq,

    output wire [19:1] prog_addr,
    output wire        prog_cs,
    input  wire [15:0] prog_data,
    input  wire        prog_data_ok,

    // active high; p = {b3, b2, b1, up, down, left, right}
    input  wire [6:0]  p1, p2,
    input  wire [1:0]  coin, start,
    input  wire        service, service1,

    output wire [15:0] vmem_addr,
    output wire        vmem_uds, vmem_lds,
    output wire        vmem_we,
    output wire        vmem_cs_vram,
    output wire        vmem_cs_pal,
    output wire [15:0] vmem_wdata,
    input  wire [15:0] vmem_vram_rdata,
    input  wire [15:0] vmem_pal_rdata,

    output wire [15:0] vreg0, vreg1, vreg2,

    output wire        sndreg_cs,
    output wire        sndreg_we,
    input  wire [15:0] snd_rdata,

    output wire        cpu_tick,       // one 68000 clock of board time (snowboar_cpu_clk)
    input  wire        cpu_hold,       // board time stands still (the CG-1V computing a sample, the copy)
    output wire [12:0] cpu_owed,       // board time behind wall time, in ticks
    output wire        cpu_lost,       // a tick dropped with the credit full (snowboar_cpu_clk)

    // Work RAM (fe0000-feffff, SRAM words 0-7fff) and extra RAM (212000-
    // 213fff, words 8000-8fff) on the platform's SRAM: req held until a
    // one-clock ack, dout valid with it. Board time waits for it.
    output reg         sram_req,
    output reg         sram_we,
    output reg  [16:0] sram_addr,
    output reg  [15:0] sram_din,
    output reg  [1:0]  sram_be,
    input  wire        sram_ack,
    input  wire [15:0] sram_dout,

    // the EEPROM's second port (snowboar_eeprom)
    input  wire [7:0]  eep_addr,
    input  wire        eep_we,
    input  wire [15:0] eep_din,
    output wire [15:0] eep_dout,
    input  wire        eep_changed_clr,
    output wire        eep_changed,

    // ---- save states
    input  wire        ss_freeze,      // board time stopped
    input  wire        ss_rst68,       // the 68000 in reset (a load)
    input  wire        ss_run68,       // the 68000 clocked alone (a load)
    input  wire        ss_take,        // (a save) the clock it stops at: ss_freeze from the next
    input  wire        ss_park68, ss_parkdisp68,    // (a load's)
    output wire        cpu_ph1,        // the 68000's next enable is a phi1
    output wire        fx_atstart, fx_atdisp, fx_busidle, fx_busdone,
    output wire [9:0]  fx_uaddr,
    output wire [31:0] fx_regq, fx_pc,
    output wire [15:0] fx_sr, fx_misc, fx_grpdisp, fx_clk,
    input  wire [4:0]  fx_rega,
    input  wire        fx_regwe,
    input  wire [31:0] fx_regd,
    input  wire        fx_srwe, fx_miscwe, fx_grpwe, fx_clkwe,
    input  wire [15:0] fx_srd, fx_miscd, fx_grpd, fx_clkd,
    input  wire        ss_vec,
    input  wire [31:0] ss_vec_sp, ss_vec_pc,
    output wire        cpu_asn,        // the 68000's own AS
    output wire        cpu_vec3,       // its address is word 3 (the reset PC's low word)
    output wire [2:0]  cpu_ipl_n,
    // the engine's bus cycles (word cycles)
    input  wire        ss_bus,
    input  wire        ss_as,
    input  wire [23:1] ss_a,
    input  wire [15:0] ss_d,
    input  wire        ss_rw,
    output wire [15:0] bus_q,
    output wire        ss_rdy,         // the cycle's data in (the SRAM's waited for)
    // the EEPROM's array, the board's side
    input  wire        ss_ee,
    input  wire [7:0]  ss_ee_a,
    input  wire        ss_ee_we,
    input  wire [15:0] ss_ee_d,
    output wire [15:0] ss_ee_q,
    output wire        ee_sweeping,
    // board words 3, 4 (the clock), 10 (irq_pending, bit 0, and IPL, bit 2), 11-19
    input  wire [4:0]  ss_ai,
    input  wire        ss_awe,
    input  wire [15:0] ss_ad,
    output wire [15:0] ss_aq
);

    wire [23:1] c_eab;
    wire        c_ASn, c_LDSn, c_UDSn, c_eRWn;
    wire [15:0] c_oEdb;
    reg  [15:0] iEdb;
    wire        DTACKn;
    reg         VPAn;
    wire        FC0, FC1, FC2;
    reg         IPL_n;
    wire [2:0]  c_fc = {FC2, FC1, FC0};
    wire        cpu_cen, cpu_cenb, cpu_mid;

    // A load's runs of the 68000 alone: a phi1 and a phi2 on alternate
    // clocks, no board time. They stop in the very clock it reaches the
    // point it is parked for (the dispatch, or with its bus idle the
    // boundary), as board time's do: one more phi1 there would put its
    // sequencer in a wait state while a bus cycle in flight went on, and on
    // the way out that cycle would end before the dispatch's T1, which then
    // waits for a bus cycle that never comes.
    reg  solo_ph;
    wire solo_stop = (ss_parkdisp68 & fx_atdisp & ~ss_vec) | (ss_park68 & fx_atstart & fx_busidle);
    wire solo_go   = ss_run68 & ~solo_stop;
    always @(posedge clk) solo_ph <= !ss_run68 ? 1'b0 : solo_go ? ~solo_ph : solo_ph;
    wire enPhi1 = cpu_cen  | (solo_go & ~solo_ph);
    wire enPhi2 = cpu_cenb | (solo_go &  solo_ph);

    // the reset vectors from the state, in a load's restore
    wire [15:0] vec_word = (c_eab[2:1] == 2'd0) ? ss_vec_sp[31:16] : (c_eab[2:1] == 2'd1) ? ss_vec_sp[15:0]
                         : (c_eab[2:1] == 2'd2) ? ss_vec_pc[31:16] : ss_vec_pc[15:0];
    wire [15:0] cpu_iEdb = (ss_vec && c_eab[23:3] == 21'd0) ? vec_word : iEdb;

    fx68k u_cpu (
        .clk(clk), .HALTn(1'b1),
        .extReset(rst_real | ss_rst68), .pwrUp(rst_real),
        .enPhi1(enPhi1), .enPhi2(enPhi2),
        .eRWn(c_eRWn), .ASn(c_ASn), .LDSn(c_LDSn), .UDSn(c_UDSn),
        .E(), .VMAn(), .FC0(FC0), .FC1(FC1), .FC2(FC2),
        .BGn(), .oRESETn(), .oHALTEDn(),
        .DTACKn(DTACKn), .VPAn(VPAn), .BERRn(1'b1),
        .BRn(1'b1), .BGACKn(1'b1),

        .IPL0n(1'b1), .IPL1n(IPL_n), .IPL2n(IPL_n),
        .iEdb(cpu_iEdb), .oEdb(c_oEdb), .eab(c_eab),

        .ssPark(ss_park68), .ssParkDisp(ss_parkdisp68),
        .ssAtStart(fx_atstart), .ssAtDisp(fx_atdisp), .ssBusIdle(fx_busidle), .ssBusDone(fx_busdone),
        .ssUaddr(fx_uaddr),
        .ssRegA(fx_rega), .ssRegQ(fx_regq), .ssRegWe(fx_regwe), .ssRegD(fx_regd),
        .ssPc(fx_pc), .ssSr(fx_sr),
        .ssMisc(fx_misc), .ssGrpDisp(fx_grpdisp), .ssClk(fx_clk),
        .ssSrWe(fx_srwe), .ssSrD(fx_srd),
        .ssMiscWe(fx_miscwe), .ssMiscD(fx_miscd),
        .ssGrpWe(fx_grpwe), .ssGrpD(fx_grpd),
        .ssClkWe(fx_clkwe), .ssClkD(fx_clkd)
    );
    assign cpu_asn   = c_ASn;
    assign cpu_vec3  = c_eab[23:1] == 23'd3;
    assign cpu_ipl_n = {IPL_n, IPL_n, 1'b1};

    // The bus as the 68000 drives it, or as a save state does (word cycles,
    // with the 68000 parked or in reset): everything that takes the 68000's
    // address, strobes or data takes these.
    wire [23:1] eab  = ss_bus ? ss_a   : c_eab;
    wire        ASn  = ss_bus ? ~ss_as : c_ASn;
    wire        UDSn = ss_bus ? ~ss_as : c_UDSn;
    wire        LDSn = ss_bus ? ~ss_as : c_LDSn;
    wire        eRWn = ss_bus ? ss_rw  : c_eRWn;
    wire [15:0] oEdb = ss_bus ? ss_d   : c_oEdb;
    wire [2:0]  fc   = ss_bus ? 3'd5   : c_fc;
    assign bus_q = iEdb;

    wire [23:0] addr  = {eab, 1'b0};
    wire        uds   = ~UDSn;
    wire        lds   = ~LDSn;
    wire        rw_rd = eRWn;

    wire cs_rom, cs_vram, cs_sound, cs_pal, cs_xram, cs_vregs, cs_p1, cs_p2, cs_coin,
         cs_latch, cs_prot, cs_wram;
    snowboar_addr_decode u_dec (
        .addr(addr), .as(~ASn),
        .cs_rom(cs_rom), .cs_vram(cs_vram), .cs_sound(cs_sound), .cs_pal(cs_pal), .cs_xram(cs_xram),
        .cs_vregs(cs_vregs), .cs_p1(cs_p1), .cs_p2(cs_p2), .cs_coin(cs_coin),
        .cs_latch(cs_latch), .cs_prot(cs_prot), .cs_wram(cs_wram)
    );

    // wr_ack: every clock of a bus cycle after its first (writes repeat, which
    // the registers do not mind)
    reg  asn_d;
    wire wr_ack     = (~ASn) & (~asn_d);

    // ---------------------------------------------------------- inputs, LS259, EEPROM
    wire [15:0] port_p1, port_p2, port_coin;
    wire [7:0]  lq;
    wire        eep_do;
    wire [15:0] in_aq, ee_aq, prot_aq, clk_aq;
    snowboar_inputs u_in (
        .clk(clk), .rst(rst),
        .p1(p1), .p2(p2), .coin(coin), .start(start),
        .service(service), .service1(service1), .eep_do(eep_do),
        .port_p1(port_p1), .port_p2(port_p2), .port_coin(port_coin),
        .latch_we(wr_ack & ~rw_rd & cs_latch & lds), .latch_sel(addr[3:1]), .latch_d(oEdb[0]),
        .q(lq),
        .ss_ai(ss_ai), .ss_awe(ss_awe), .ss_ad(ss_ad), .ss_aq(in_aq)
    );
    snowboar_eeprom u_eep (
        .clk(clk), .rst(rst), .tick(cpu_tick),
        .cs(lq[6]), .sclk(lq[5]), .di(lq[4]), .dout(eep_do),
        .dump_addr(eep_addr), .dump_we(eep_we), .dump_din(eep_din), .dump_dout(eep_dout),
        .changed_clr(eep_changed_clr), .changed(eep_changed),
        .hold(ss_freeze), .sweeping(ee_sweeping),
        .ss_ee(ss_ee), .ss_ee_a(ss_ee_a), .ss_ee_we(ss_ee_we), .ss_ee_d(ss_ee_d), .ss_ee_q(ss_ee_q),
        .ss_ai(ss_ai), .ss_awe(ss_awe), .ss_ad(ss_ad), .ss_aq(ee_aq)
    );

    // ---------------------------------------------------------- protection
    // shifts once a write cycle, on the first clock its data strobes are out
    wire [15:0] prot_q;
    reg         prot_done;
    wire        prot_we = ~ASn & ~rw_rd & cs_prot & (uds | lds) & ~prot_done;
    always @(posedge clk) prot_done <= rst ? 1'b0 : ASn ? 1'b0 : prot_done | prot_we;
    snowboar_prot u_prot (
        .clk(clk), .rst(rst), .we(prot_we), .din(oEdb), .dout(prot_q),
        .ss_ai(ss_ai), .ss_awe(ss_awe), .ss_ad(ss_ad), .ss_aq(prot_aq)
    );

    // ---------------------------------------------------------- board time
    assign prog_addr = eab[19:1];
    assign prog_cs   = cs_rom & rw_rd;

    wire bus_busy  = cs_rom & rw_rd & ~prog_data_ok;
    wire sram_wait;
    wire dtack_raw;
    snowboar_cpu_clk u_clk (
        .rst(rst), .clk(clk), .run(game_run),
        .ASn(c_ASn), .rom_wait(bus_busy | (sram_wait & rw_rd)), .hold((sram_wait & ~rw_rd) | cpu_hold),
        .cpu_cen(cpu_cen), .cpu_cenb(cpu_cenb), .tick(cpu_tick), .mid(cpu_mid),
        .DTACKn(dtack_raw), .owed(cpu_owed), .lost(cpu_lost),
        .freeze(ss_freeze), .take(ss_take), .ph1_due(cpu_ph1),
        .ss_ai(ss_ai), .ss_awe(ss_awe), .ss_ad(ss_ad), .ss_aq(clk_aq)
    );

    assign DTACKn = (c_fc == 3'd7) ? 1'b1 : dtack_raw;
    assign ss_rdy = ~sram_wait;

    // ---------------------------------------------------------- video registers
    reg [15:0] vregs[0:7];
`ifdef VERILATOR
    // the harness's scene mode: vreg sc_vsel = sc_vdata
    reg        sc_vwe   /*verilator public_flat_rw*/ = 1'b0;
    reg [2:0]  sc_vsel  /*verilator public_flat_rw*/ = 3'd0;
    reg [15:0] sc_vdata /*verilator public_flat_rw*/ = 16'd0;
`endif
    assign vreg0 = vregs[2]; assign vreg1 = vregs[3]; assign vreg2 = vregs[4];

    assign vmem_addr    = addr[15:0];
    assign vmem_uds     = uds;
    assign vmem_lds     = lds;
    assign vmem_cs_vram = cs_vram;
    assign vmem_cs_pal  = cs_pal;
    assign vmem_we      = wr_ack & ~rw_rd & (cs_vram | cs_pal);
    assign vmem_wdata   = oEdb;

    assign sndreg_cs    = cs_sound;
    assign sndreg_we    = wr_ack & ~rw_rd & cs_sound;

    // MAME's unmapped reads are 0
    always @(*) begin
        case (1'b1)
            cs_rom:   iEdb = prog_data;
            cs_vram:  iEdb = vmem_vram_rdata;
            cs_pal:   iEdb = vmem_pal_rdata;
            cs_xram:  iEdb = sram_q;
            cs_vregs: iEdb = vregs[addr[3:1]];
            cs_p1:    iEdb = port_p1;
            cs_p2:    iEdb = port_p2;
            cs_coin:  iEdb = port_coin;
            cs_prot:  iEdb = prot_q;
            cs_wram:  iEdb = sram_q;
            cs_sound: iEdb = snd_rdata;
            default:  iEdb = 16'h0000;
        endcase
    end

    reg irq_pending;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            asn_d       <= 1'b1;
            VPAn        <= 1'b1;
            irq_pending <= 1'b0;
            IPL_n       <= 1'b1;
        end else begin
            asn_d <= ASn;

            if (vblank_irq) irq_pending <= 1'b1;
            // IPL moves with phi2's clock or after it, never between phi1 and
            // phi2: where it lands against the phases decides which instruction
            // takes the IRQ, and a hold of board time (a ROM miss, the SRAM,
            // the sprite copy, the CG-1V) can come between them
            if (!cpu_mid) IPL_n <= ~irq_pending;
`ifdef VERILATOR
            if (sc_vwe) vregs[sc_vsel] <= sc_vdata;
`endif

            if (~c_ASn) VPAn <= (c_fc == 3'd7) ? 1'b0 : 1'b1;
            else        VPAn <= 1'b1;
            if (ss_awe && ss_ai == 5'd10) begin
                irq_pending <= ss_ad[0];
                IPL_n       <= ~ss_ad[2];      // (saved with a phi1 landing, it does not follow)
            end

            if (wr_ack) begin
                if (fc == 3'd7) begin
                    irq_pending <= 1'b0;
                end else if (~rw_rd) begin
                    if (cs_vregs) begin
                        if (uds) vregs[addr[3:1]][15:8] <= oEdb[15:8];
                        if (lds) vregs[addr[3:1]][7:0]  <= oEdb[7:0];
                    end
                end
            end
        end
    end

    assign ss_aq = in_aq | ee_aq | prot_aq | clk_aq | (ss_ai == 5'd10 ? {13'd0, ~IPL_n, 1'b0, irq_pending} : 16'd0);

    // One request a bus cycle, once its data strobes are out (a write's come
    // a phase after AS); `sram_done` until they fall, so a read-modify-write
    // cycle makes two. The CPU is not clocked meanwhile, as for a ROM miss;
    // a read's DTACK waits for the data, a write's does not.
    wire        cs_sram   = cs_wram | cs_xram;
    wire        sram_need = cs_sram & ~ASn & (uds | lds);
    reg         sram_done;
    reg  [15:0] sram_q;
    assign      sram_wait = sram_need & ~sram_done;
    always @(posedge clk) begin
        if (rst) begin
            sram_req <= 1'b0; sram_done <= 1'b0;
        end else begin
            if (ASn || !(uds || lds)) sram_done <= 1'b0;
            if (!sram_req && sram_wait) begin
                sram_req  <= 1'b1;
                sram_we   <= ~rw_rd;
                sram_addr <= cs_wram ? {2'b00, addr[15:1]} : {5'b01000, addr[12:1]};
                sram_din  <= oEdb;
                sram_be   <= {uds, lds};
            end
            if (sram_req && sram_ack) begin
                sram_req  <= 1'b0;
                sram_done <= 1'b1;
                sram_q    <= sram_dout;
            end
        end
    end
endmodule

`default_nettype wire
