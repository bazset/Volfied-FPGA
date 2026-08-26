//============================================================================
// volfied_cchip.sv - Volfied glue for the ika87ad/jttc0030cmd C-chip.
//
// Same silicon as Rainbow Islands (see rtl/rbisland_cchip.sv and
// rtl/ika87ad/README.md); three things differ, all quoted from
// volfied_state::volfied(), src/mame/taito/volfied.cpp:401-406.
//
//----------------------------------------------------------------------------
// 1. THE CLOCK IS 10 MHz, NOT 12
//
//     rbisland.cpp: TAITO_CCHIP(config, m_cchip, 12_MHz_XTAL);
//     volfied.cpp:  TAITO_CCHIP(config, m_cchip, 20_MHz_XTAL / 2);
//
// ROADMAP.md lists "the /4 C-chip clock enable" among the things that stay
// FIXED across the family. That is wrong: 48MHz/12MHz is a clean divide by
// four, but 48/10 is 4.8 and needs a fractional enable. A divide by 5 would
// give 9.6MHz -- 4% slow, which for a protection MCU that the 68000
// handshakes with is the kind of error that produces intermittent,
// game-specific misbehaviour rather than an obvious failure. The accumulator
// below averages exactly 10MHz.
//
//----------------------------------------------------------------------------
// 2. THE INPUT PORTS CARRY DIFFERENT SIGNALS
//
//     m_cchip->in_pa_callback().set_ioport("F00007");
//     m_cchip->in_pb_callback().set_ioport("F00009");
//     m_cchip->in_pc_callback().set_ioport("F0000B");
//     m_cchip->in_ad_callback().set_ioport("F0000D");
//     m_cchip->out_pb_callback().set(FUNC(volfied_state::counters_w));
//
// Note in_ad_callback: Volfied routes the COCKTAIL PLAYER 2 controls through
// the MCU's ANALOG port, which Rainbow Islands leaves tied to 0xFF. Without
// it player 2 has no controls in a cocktail cabinet. MAME's own comment on
// that port wonders why P2 LEFT sits on bit 0x80 when P1's is 0x10 -- "just a
// Taito workaround for reading through ADC" -- so the odd bit order below is
// transcribed, not tidied.
//
// Every bit is IP_ACTIVE_LOW except the two coin inputs, which are
// IP_ACTIVE_HIGH. This project's controls are active high (1 = pressed), so
// everything is inverted here except the coins.
//
//----------------------------------------------------------------------------
// 3. out_pb DRIVES THE COIN COUNTERS AND LOCKOUTS
//
//     coin_lockout_w(1, data & 0x80);  coin_lockout_w(0, data & 0x40);
//     coin_counter_w(1, data & 0x20);  coin_counter_w(0, data & 0x10);
//
// Exposed rather than dropped: a coin lockout that never releases is a
// plausible cause of "coins do nothing" on hardware, and having the bits
// visible makes that one probe rather than one rebuild.
//============================================================================

`include "game_config.svh"

module volfied_cchip
(
	input        clk_sys,     // 48.000 MHz
	input        reset,

	// ---- 68000 side (see volfied_bus_decoder.sv) -------------------------
	input        mem_cs,       // 0xF00000-0xF007FF
	input        asic_cs,      // 0xF00800-0xF00FFF
	input        wr,           // write strobe, already LDS-qualified
	input  [9:0] addr,         // cpu_a[10:1]
	input  [7:0] din,
	output [7:0] dout,

	input        ext_irq,      // vblank

	// ---- ROM download ----------------------------------------------------
	input        ioctl_wr,
	input  [7:0] ioctl_dout,
	input        dl_en,
	input [24:0] dl_addr,

	// ---- controls, ACTIVE HIGH (1 = pressed) -----------------------------
	input        service,
	input  [1:0] cab_1p,       // {start2, start1}
	input  [1:0] coin,         // {coin2, coin1}
	input        tilt,
	input  [5:0] p1,           // {button1, right, left, down, up, unused}
	input  [5:0] p2,           // same order, cocktail player 2

	// ---- coin counters / lockouts from out_pb ----------------------------
	output [1:0] coin_counter,
	output [1:0] coin_lockout,

	input        pause
);

//----------------------------------------------------------------------------
// 10 MHz clock enable from 48 MHz, by fractional accumulator.
//
// Adds 10 every clock and fires whenever it passes 48, so exactly 10 pulses
// land in every 48 -- an average of 10.000 MHz with at most one clock of
// jitter. The MCU is cen-gated internally, so jitter at this scale is
// invisible to it; a wrong AVERAGE rate would not be.
//----------------------------------------------------------------------------
localparam int CEN_NUM = `CFG_CCHIP_CLK_NUM(`GAME_VOLFIED);   // 10
localparam int CEN_DEN = 48;

reg [5:0] cen_acc = 6'd0;
reg       cen_r   = 1'b0;
always @(posedge clk_sys) begin
	if (reset) begin
		cen_acc <= 6'd0;
		cen_r   <= 1'b0;
	end else if (cen_acc + CEN_NUM[5:0] >= CEN_DEN[5:0]) begin
		cen_acc <= cen_acc + CEN_NUM[5:0] - CEN_DEN[5:0];
		cen_r   <= 1'b1;
	end else begin
		cen_acc <= cen_acc + CEN_NUM[5:0];
		cen_r   <= 1'b0;
	end
end
// Frozen with the 68000: the MCU runs its own program, and letting it run on
// while the CPU is stopped leaves the two disagreeing about protection state
// on resume. That is the classic way pause breaks a C-chip game.
wire cen10 = cen_r & ~pause;

//----------------------------------------------------------------------------
// ROM images. The 4KB INTERNAL mask ROM is the same silicon in every C-chip
// board; only the 8KB EXTERNAL EPROM (cchip_c04-23 here) is per game. The
// .mra streams them in that order.
//----------------------------------------------------------------------------
wire [11:0] mrom_addr;
wire [12:0] eprom_addr;

reg [7:0] mask_rom [0:4095];
reg [7:0] eprom    [0:8191];

always @(posedge clk_sys) begin
	if (dl_en && ioctl_wr) begin
		if (dl_addr < 25'h1000)      mask_rom[dl_addr[11:0]]        <= ioctl_dout;
		else if (dl_addr < 25'h3000) eprom[dl_addr[12:0] - 13'h1000] <= ioctl_dout;
	end
end

// REGISTERED reads. A combinational read prevents block-RAM inference and
// Quartus builds these two ROMs from ~98,000 flip-flops instead -- and
// jttc0030cmd.v documents that it EXPECTS the 1-cycle latency to hide inside
// its slower cen-gated cycle. Same reasoning as rbisland_cchip.sv.
reg [7:0] mrom_data_r, eprom_data_r;
always @(posedge clk_sys) begin
	mrom_data_r  <= mask_rom[mrom_addr];
	eprom_data_r <= eprom[eprom_addr];
end

//----------------------------------------------------------------------------
// Port assembly. Bit positions transcribed from INPUT_PORTS_START(volfied).
//----------------------------------------------------------------------------
// F00007: 0x80 SERVICE1, 0x40 START1, 0x20 START2, 0x1F unknown (all AL)
wire [7:0] pa_in = {~service, ~cab_1p[0], ~cab_1p[1], 5'h1F};

// F00009: 0x01 COIN1, 0x02 COIN2 -- both IP_ACTIVE_HIGH, so NOT inverted.
// 0xFC unknown, active low.
wire [7:0] pb_in = {6'h3F, coin[1], coin[0]};

// F0000B: 0x01 TILT, 0x04 UP, 0x08 DOWN, 0x10 LEFT, 0x20 RIGHT,
//         0x40 BUTTON1, 0x02/0x80 unknown. All active low.
wire [7:0] pc_in = {1'b1, ~p1[5], ~p1[4], ~p1[3], ~p1[2], ~p1[1], 1'b1, ~tilt};

// F0000D, through the ANALOG port: 0x02 UP, 0x04 DOWN, 0x10 RIGHT,
// 0x20 BUTTON1, 0x80 LEFT, 0x01/0x08/0x40 unknown. All active low.
// The scattered bit order is MAME's, and its own comment flags it as odd.
wire [7:0] an_in = {~p2[4], 1'b1, ~p2[5], ~p2[3], 1'b1, ~p2[2], ~p2[1], 1'b1};

wire [7:0] pb_out;
assign coin_lockout = pb_out[7:6];
assign coin_counter = pb_out[5:4];

reg [7:0] pa_r, pb_r, pc_r, an_r;
always @(posedge clk_sys) begin
	pa_r <= pa_in;
	pb_r <= pb_in;
	pc_r <= pc_in;
	an_r <= an_in;
end

wire        cs     = mem_cs | asic_cs;
wire [10:0] addr11 = {asic_cs, addr};

jttc0030cmd u_cchip
(
	.rst (reset),
	.clk (clk_sys),
	.cen (cen10),

	.cs   (cs),
	.addr (addr11),
	.din  (din),
	.dout (dout),
	.rnw  (~wr),
	.dtack_n (),

	.int1  (ext_irq),
	.nmi_n (1'b1),

	.pa_in (pa_r), .pb_in (pb_r), .pc_in (pc_r),
	.pa_out (), .pb_out (pb_out), .pc_out (),

	.an (an_r),

	.mrom_addr  (mrom_addr),
	.mrom_data  (mrom_data_r),
	.eprom_addr (eprom_addr),
	.eprom_data (eprom_data_r),

	.dbg_pc    (),
	.dbg_fetch ()
);

endmodule
