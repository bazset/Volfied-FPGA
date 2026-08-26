//============================================================================
// cpu68k_wrapper.sv - MC68000-compatible CPU wrapper for MiSTer
//
// Wraps the open-source FX68K core (Jorge Cwik, GPLv3 -- see
// rtl/fx68k/LICENSE, kept verbatim as required by that license) as the
// Rainbow Islands main CPU. FX68K is a cycle-accurate synchronous 68000
// implementation; this wrapper does none of the instruction-level work
// itself, it only:
//   - generates the enPhi1/enPhi2 two-phase clock enables FX68K expects
//     from clk_sys, producing an exact 8.000 MHz two-phase 68000 clock
//     when clk_sys = 48.000 MHz (mod-6 divider: 48/6 = 8)
//   - adapts FX68K's bus signals to the naming used by
//     rbisland_bus_decoder.sv
//   - implements interrupt handling: the single level-4 autovectored
//     VBlank interrupt this game's 68000 program actually uses
//     (INTERRUPT_GEN_MEMBER in the reference driver requests IPL 4,
//     HOLD_LINE, once per frame; there is no external vector table for
//     it, so the CPU is answered with VPA-driven autovectoring rather
//     than a vectored interrupt-acknowledge bus cycle)
//
// NOT implemented here: the C-chip's own separate ext_interrupt input
// (that's an interrupt *into* the C-chip's internal MCU model, not onto
// the 68000's IPL lines -- it belongs in the C-chip module, not here).
//============================================================================

module cpu68k_wrapper
(
	input             clk_sys,       // 48.000 MHz system clock
	input             reset,         // synchronous, active high

	// ---- external bus, matches rbisland_bus_decoder.sv naming ----------
	output     [23:1] cpu_a,
	input      [15:0] cpu_din,       // data INTO the CPU (read data)
	output     [15:0] cpu_dout,      // data OUT of the CPU (write data)
	output            cpu_as_n,
	output            cpu_rw,        // 1 = read, 0 = write
	output            cpu_uds_n,
	output            cpu_lds_n,
	input             cpu_dtack_n,   // from the bus decoder / peripherals

	// ---- interrupt request input --------------------------------------
	// MUST BE A PULSE. One clk_sys cycle at the START of VBlank. It is
	// latched internally and held until the CPU acknowledges, which is what
	// the reference driver's HOLD_LINE level 4 means.
	//
	// THIS COMMENT USED TO SAY "pulse (or level, either works)". IT IS NOT
	// TRUE, and it cost a hardware debug cycle on the Volfied core, which
	// wired the raw VBlank level here and hung with a black screen.
	//
	// Look at the latch below: the ASSERT branch has priority over the
	// ACKNOWLEDGE branch, so while this input is high, int_ack_cycle can
	// never clear irq4_pending. Feed it a level that outlasts the interrupt
	// acknowledge cycle -- a 23-line VBlank certainly does -- and the CPU
	// acknowledges, returns, immediately sees IPL still at level 4 and
	// re-enters the handler, for as long as the level is asserted.
	//
	// Callers: rbisland_top.sv:395 and volfied_top.sv both build
	//     wire vblank_irq_pulse = VBlank & ~vblank_d;
	input             vblank_irq,

	// ---- PAUSE ----------------------------------------------------------
	// Freezes the CPU by suppressing BOTH phase enables. FX68K is a fully
	// synchronous design driven entirely by enPhi1/enPhi2, so with neither
	// pulsing it simply stops between micro-cycles and resumes exactly where
	// it left off -- no reset, no state loss, and no clock gating (which on
	// an FPGA would need a real clock buffer and would not close timing).
	//
	// NOTE this gates the ENABLE, not the counter. phase_cnt below stays
	// free-running on purpose: gating it once stopped FX68K's phi enables
	// entirely and hung the CPU permanently (see the comment there), and
	// keeping it running also means the two phases resume in the correct
	// order with the correct spacing.
	input             pause,

	// ---- clock-enable outputs, useful for anything else that needs to
	// stay in lockstep with the CPU's bus cycle (e.g. wait-state logic) --
	output            cpu_ce_r,      // pulses one clk_sys cycle before phi1 (rising)
	output            cpu_ce_f       // pulses one clk_sys cycle before phi2 (falling)
);

//------------------------------------------------------------------------
// Two-phase clock enable generation.
// clk_sys / 6 = 8.000 MHz exactly (matches XTAL(16MHz)/2 on real hardware,
// verified against the reference driver's M68000(config, m_maincpu,
// XTAL(16'000'000) / 2)). enPhi1 fires one cycle before the notional
// rising edge, enPhi2 one cycle before the notional falling edge, per
// FX68K's documented usage (fx68k/fx68k.txt).
//------------------------------------------------------------------------
// Explicit power-up value. This counter is deliberately free-running (see
// the note below), but with no reset AND no initialiser it stays X forever
// in a 4-state simulator, since X+1 is X -- which silently makes every
// block clocked by it unsimulatable. On Altera devices an initialiser like
// this synthesises to a genuine power-up value, so it costs nothing and
// keeps simulation and hardware in agreement.
reg [2:0] phase_cnt = 3'd0;

// FREE-RUNNING -- deliberately not gated by reset.
//
// enPhi1 fires at count 5 and enPhi2 at count 2, so holding phase_cnt at 0
// during reset would mean NEITHER enable ever pulses while reset is
// asserted. FX68K needs its clock enables running during reset to clock its
// internal reset sequence; with no phi pulses it never registers the reset,
// comes out in an undefined state, and issues no bus cycles at all.
always @(posedge clk_sys) begin
	phase_cnt <= (phase_cnt == 3'd5) ? 3'd0 : phase_cnt + 3'd1;
end

wire enPhi1 = (phase_cnt == 3'd5) & ~pause; // one cycle before phase wraps to "high" half
wire enPhi2 = (phase_cnt == 3'd2) & ~pause; // one cycle before the "low" half begins

assign cpu_ce_r = enPhi1;
assign cpu_ce_f = enPhi2;

//------------------------------------------------------------------------
// Interrupt handling.
//
// The reference driver services VBlank as an autovectored level-4
// interrupt held until acknowledged. FX68K signals an interrupt-
// acknowledge bus cycle with function code FC2:0 = 3'b111; the address
// bus during that cycle carries the requested level on eab[3:1]. We
// answer every such cycle with VPAn asserted (autovector request) --
// this hardware has no external vectored-interrupt logic to emulate, so
// there's nothing to gain by decoding eab[3:1] beyond the pending flag.
//------------------------------------------------------------------------
// Declared here rather than next to the fx68k instance below: these are used
// a few lines down, and SystemVerilog requires declaration before use even
// though Quartus is happy either way. Simulating this file matters more than
// keeping the declaration next to its instance.
wire fc0, fc1, fc2;
wire bg_n, oresetn, ohaltedn;

reg irq4_pending;
wire fc_is_iack = (fc2 & fc1 & fc0);
wire int_ack_cycle = fc_is_iack & ~cpu_as_n;

always @(posedge clk_sys) begin
	if (reset) begin
		irq4_pending <= 1'b0;
	end else begin
		if (vblank_irq)          irq4_pending <= 1'b1;   // HOLD_LINE: latch until acked
		else if (int_ack_cycle)  irq4_pending <= 1'b0;   // cleared once the CPU acks it
	end
end

// IPLn is the active-low complement of the requested level. Level 4
// (100b) => IPL2n=0, IPL1n=1, IPL0n=1. No interrupt => all 1s (level 0).
wire [2:0] ipl_n = irq4_pending ? 3'b011 : 3'b111;

// VPAn is asserted (autovector requested) for the duration of any
// interrupt-acknowledge cycle; DTACKn is intentionally never asserted
// for that cycle since FX68K completes it via the VPA/E-clock path
// instead, per the 68000 bus specification.
wire vpa_n_i = ~int_ack_cycle;
wire dtack_n_to_core = int_ack_cycle ? 1'b1 : cpu_dtack_n;

//------------------------------------------------------------------------
// FX68K instance
//------------------------------------------------------------------------
fx68k fx68k_inst
(
	.clk       (clk_sys),
	.HALTn     (1'b1),          // no single-step support in this skeleton
	.extReset  (reset),
	.pwrUp     (reset),         // no cold/warm distinction needed here
	.enPhi1    (enPhi1),
	.enPhi2    (enPhi2),

	.eRWn      (cpu_rw),
	.ASn       (cpu_as_n),
	.LDSn      (cpu_lds_n),
	.UDSn      (cpu_uds_n),
	.E         (),              // unused: no 6800-style peripherals wired up
	.VMAn      (),              // unused for the same reason

	.FC0       (fc0),
	.FC1       (fc1),
	.FC2       (fc2),
	.BGn       (bg_n),
	.oRESETn   (oresetn),
	.oHALTEDn  (ohaltedn),

	.DTACKn    (dtack_n_to_core),
	.VPAn      (vpa_n_i),
	.BERRn     (1'b1),          // no bus error support
	.BRn       (1'b1),          // no external bus master ever requests the bus
	.BGACKn    (1'b1),

	.IPL0n     (ipl_n[0]),
	.IPL1n     (ipl_n[1]),
	.IPL2n     (ipl_n[2]),

	.iEdb      (cpu_din),
	.oEdb      (cpu_dout),
	.eab       (cpu_a)
);

endmodule
