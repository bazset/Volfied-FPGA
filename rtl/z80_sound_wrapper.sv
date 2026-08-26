//============================================================================
// z80_sound_wrapper.sv - Z80 sound CPU wrapper for MiSTer
//
// Wraps the mist-devel/T80 core (Daniel Wallner / MikeJ / Sorgelig et al.,
// permissive BSD-style license -- see rtl/t80/README, kept verbatim as
// required) as the Rainbow Islands sound CPU. T80 is VHDL; Quartus mixes
// VHDL and (System)Verilog in one project without issue, so this wrapper
// stays in SystemVerilog and instantiates the VHDL T80s entity directly.
//
// This wrapper:
//   - generates a single CEN clock-enable pulse train from clk_sys, giving
//     an exact 4.000 MHz Z80 clock when clk_sys = 48.000 MHz (mod-12
//     divider: 48/12 = 4), matching the reference driver's
//     XTAL(16MHz)/4
//   - adapts T80s's bus signals to the naming used by z80_bus_decoder.sv
//   - ties off interrupt/NMI/reset inputs that depend on cores not yet
//     built (YM2151 IRQ, PC060HA CIU NMI/reset) with clearly marked stubs
//   - supplies 8'hFF on the data bus during an interrupt-acknowledge cycle
//     (M1_n & IORQ_n both low), which is the passive pull-up value real
//     boards without an external vector PROM present; this is opcode 0xFF
//     (RST 38h) if the CPU happens to be in interrupt mode 0, and is
//     simply ignored if it's in mode 1 (the common case for this class of
//     Taito sound board, though not confirmed against the actual Z80
//     program ROM)
//============================================================================

module z80_sound_wrapper
(
	input        clk_sys,        // 48.000 MHz system clock
	input        reset,          // synchronous, active high

	// ---- external bus, matches z80_bus_decoder.sv naming ----------------
	output [15:0] cpu_a,
	input   [7:0] cpu_din,        // data INTO the CPU (read data)
	output  [7:0] cpu_dout,       // data OUT of the CPU (write data)
	output        cpu_mreq_n,
	output        cpu_iorq_n,
	output        cpu_rd_n,
	output        cpu_wr_n,

	// ---- interrupt inputs ------------------------------------------------
	// All three are driven, matching the reference driver's wiring:
	//   int_req       <- YM2151 timer IRQ   ymsnd.irq_handler().set_inputline(m_audiocpu, 0)
	//   nmi_req       <- PC060HA CIU        ciu.nmi_callback().set_inputline(..., INPUT_LINE_NMI)
	//   cpu_reset_req <- PC060HA CIU        ciu.reset_callback().set_inputline(..., INPUT_LINE_RESET)
	// See rbisland_top.sv, where z80_int_req comes from ym2151_wrapper and
	// the other two from pc060ha_ciu.
	input        int_req,
	input        nmi_req,
	input        cpu_reset_req,

	// ---- PAUSE ------------------------------------------------------------
	// Suppresses CEN, which freezes T80s between T-states. Gates the ENABLE,
	// not the divider -- see the free-running note below.
	input        pause,

	output       cpu_ce           // clock-enable pulse, useful for anything
	                                // else that needs to stay in lockstep
);

//------------------------------------------------------------------------
// Clock enable: clk_sys / 12 = 4.000 MHz exactly (matches XTAL(16MHz)/4 on
// real hardware).
//------------------------------------------------------------------------
// Explicit power-up value. This counter is deliberately free-running (see
// the note below), but with no reset AND no initialiser it stays X forever
// in a 4-state simulator, since X+1 is X -- which silently makes every
// block clocked by it unsimulatable. On Altera devices an initialiser like
// this synthesises to a genuine power-up value, so it costs nothing and
// keeps simulation and hardware in agreement.
reg [3:0] div_cnt = 4'd0;
// FREE-RUNNING -- deliberately not gated by reset. The enable below fires
// on count 0, so holding the counter at 0 during reset asserted the enable
// EVERY clk_sys cycle rather than at the intended rate. Free-running keeps
// the divided rate correct at all times and guarantees the core sees a
// clean, properly-spaced enable the instant reset releases. (See
// cpu68k_wrapper.sv, where the equivalent gating stopped FX68K's phi
// enables entirely and hung the CPU.)
always @(posedge clk_sys) begin
	div_cnt <= (div_cnt == 4'd11) ? 4'd0 : div_cnt + 4'd1;
end
wire cen = (div_cnt == 4'd0) & ~pause;
assign cpu_ce = cen;

//------------------------------------------------------------------------
// Reset: combine the system reset with the CIU-driven soft reset request.
//------------------------------------------------------------------------
wire reset_n = ~(reset | cpu_reset_req);

//------------------------------------------------------------------------
// Interrupt-acknowledge data bus tie-off (see module header comment).
//------------------------------------------------------------------------
wire m1_n, iorq_n_i, rd_n_i;
wire int_ack_cycle = ~m1_n & ~iorq_n_i;
wire [7:0] di_to_core = int_ack_cycle ? 8'hFF : cpu_din;

assign cpu_iorq_n = iorq_n_i;
assign cpu_rd_n   = rd_n_i;

T80s t80_inst
(
	.RESET_n (reset_n),
	.CLK     (clk_sys),
	.CEN     (cen),
	.WAIT_n  (1'b1),          // bus decoder is single-cycle; no wait states needed
	.INT_n   (~int_req),
	.NMI_n   (~nmi_req),
	.BUSRQ_n (1'b1),          // no external bus master

	.M1_n    (m1_n),
	.MREQ_n  (cpu_mreq_n),
	.IORQ_n  (iorq_n_i),
	.RD_n    (rd_n_i),
	.WR_n    (cpu_wr_n),
	.RFSH_n  (),
	.HALT_n  (),
	.BUSAK_n (),

	.OUT0    (1'b0),

	.A       (cpu_a),
	.DI      (di_to_core),
	.DO      (cpu_dout)
);

endmodule
