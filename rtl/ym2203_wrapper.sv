//============================================================================
// ym2203_wrapper.sv - YM2203 (OPN) sound chip wrapper for MiSTer
//
// Wraps jotego's JT03 (Jose Tejada, GPLv3 -- see rtl/jt03, kept verbatim as
// required) as the Volfied YM2203. JT03 is the YM2203 configuration of JT12:
// 3 FM channels + the embedded YM2149-compatible SSG, with LFO, PCM and
// ADPCM all parameterised out.
//
// Every fact below was read out of the reference driver
// (src/mame/taito/volfied.cpp) or the JT12 source itself, not recalled:
//
//   volfied.cpp:391  SOUND_CPU_CLOCK = 32_MHz_XTAL / 8  -> 4.000 MHz
//   volfied.cpp:430  YM2203(config, "ymsnd", SOUND_CPU_CLOCK)
//                    so the YM2203 master clock is 4.000 MHz exactly, the
//                    same rate the Z80 runs at -- identical to the YM2151 in
//                    Rainbow Islands, so the /12 divider below is unchanged
//                    from ym2151_wrapper.sv.
//   volfied.cpp:285  map(0x9000, 0x9001).rw("ymsnd", ...)
//                    the SAME two addresses Rainbow Islands uses for the
//                    YM2151, so z80_bus_decoder.sv's existing ym_reg_cs /
//                    ym_data_cs selects are reused verbatim with no decoder
//                    change at all.
//   volfied.cpp:431  ymsnd.irq_handler().set_inputline(m_audiocpu, 0)
//                    -> irq_req is active-high into the Z80, as for the 2151.
//   volfied.cpp:432  ymsnd.port_a_read_callback().set_ioport("DSWA")
//   volfied.cpp:433  ymsnd.port_b_read_callback().set_ioport("DSWB")
//                    -> the DIP banks are read through the SSG's two I/O
//                    ports, NOT through the 68000 bus. This is the whole
//                    reason the chip needs dswa/dswb wired in.
//
// WHAT THIS WRAPPER DELIBERATELY DOES *NOT* HAVE: A WRITE STRETCHER
//
// ym2151_wrapper.sv carries a 3-cen write stretcher, and the temptation is to
// copy it here. That would be cargo-culting a fix for a defect that does not
// exist in this chip. Traced through both sources:
//
//   jt51.v:271,278 -- JT51 forms `write = !cs_n && !wr_n` and then consumes it
//   inside jt51_mmr, which jt51.v clocks with cen_p1 -- every SECOND cen. A
//   one-cen Z80 strobe against a two-cen sampling grid is decided purely by
//   parity, so roughly half of all register writes vanish. Hence the
//   stretcher over there.
//
//   jt12_top.v:85   wire write = !cs_n && !wr_n;
//   jt12_mmr.v:272  if( write ) begin   <-- inside always @(posedge clk),
//                                           with NO cen qualifier at all.
//
// JT12 samples `write` on EVERY clk edge (48 MHz here), not on cen. There is
// no second grid and therefore no parity to lose to: our Z80 write strobe is
// one cen = 12 clk_sys cycles wide (T80s.vhd:148,180 holds WR_n low for
// exactly one CEN period), so `write` is sampled about twelve times over.
//
// Note also that jt03 takes a SINGLE cen and has no cen_p1 port at all, so
// the JT51 rationale could not transfer even mechanically. cs_n and wr_n are
// therefore wired straight from the decoder and the Z80.
//============================================================================

module ym2203_wrapper
(
	input        clk_sys,     // 48.000 MHz system clock
	input        reset,

	// ---- Z80 bus, matches z80_bus_decoder.sv naming ---------------------
	// Reused unchanged from the YM2151 path: Volfied maps the YM2203 at the
	// same 0x9000/0x9001 pair (volfied.cpp:285).
	input        ym_reg_cs,   // 0x9000 (jt03 addr=0: register select / status)
	input        ym_data_cs,  // 0x9001 (jt03 addr=1: data)
	input        cpu_wr_n,    // from the Z80 core directly (already active-low)
	input  [7:0] din,         // data from the Z80
	output [7:0] dout,        // data to the Z80

	output       irq_req,     // active-high -> z80_sound_wrapper.int_req

	// ---- DIP switches, read through the SSG's I/O ports ------------------
	// volfied.cpp:432-433. The 68000 never sees these directly; it asks the
	// Z80 for them over the CIU mailbox (the driver's own comment notes the
	// values land at 0x10002c/0x10002e in 68000 work RAM).
	input  [7:0] dswa,
	input  [7:0] dswb,

	// ---- PAUSE ------------------------------------------------------------
	// Same treatment as JT51: suppress the chip's clock enable so its timers
	// stop and no envelope advances while paused. This does NOT silence the
	// output on its own -- the last sample holds as a DC level -- the
	// mixer-side fade in rbisland_top.sv is what actually mutes it.
	input        pause,

	output       cen_o,       // the 4MHz enable, exposed for symmetry with
	                          // ym2151_wrapper.sv (the script player uses it
	                          // there; nothing consumes it in a Volfied build)

	// YM2203 is a MONO part -- there is no left/right. Both outputs carry the
	// same combined sample so the downstream stereo mixer needs no special
	// case for this game.
	output signed [15:0] audio_l,
	output signed [15:0] audio_r
);

//------------------------------------------------------------------------
// Clock enable: cen at exactly 4.000MHz (clk_sys/12).
//
// This is the chip's MASTER clock rate, not its FM rate. jt12_div.v takes
// this cen and derives the FM prescaler (/6 at reset) and the SSG prescaler
// (/4 at reset) internally, switching them when the sound program writes
// registers 0x2D/0x2E/0x2F. So the correct thing to feed here is the raw
// 4 MHz the crystal divider produces, and the chip does the rest.
//------------------------------------------------------------------------
// Explicit power-up value, for the reason documented at length in
// ym2151_wrapper.sv: with no reset AND no initialiser this stays X forever in
// a 4-state simulator, since X+1 is X, which silently makes every block
// clocked by it unsimulatable.
reg [3:0] div_cnt = 4'd0;
// FREE-RUNNING -- deliberately not gated by reset. The enable fires on count
// 0, so holding the counter at 0 during reset would assert the enable EVERY
// clk_sys cycle rather than at the intended rate. (See cpu68k_wrapper.sv,
// where exactly that gating stopped FX68K's phi enables and hung the CPU.)
always @(posedge clk_sys) begin
	div_cnt <= (div_cnt == 4'd11) ? 4'd0 : div_cnt + 4'd1;
end
wire cen = (div_cnt == 4'd0);

assign cen_o = cen;

//------------------------------------------------------------------------
// Bus adaptation.
//
// jt12_top.v:85 forms its write as `write = !cs_n && !wr_n`, and
// z80_bus_decoder.sv qualifies both selects with `mem_active = ~cpu_mreq_n`
// (z80_bus_decoder.sv:77) -- so cs_n goes low for reads AND writes, and
// cpu_wr_n alone distinguishes them. That is exactly the form JT12 expects,
// which is why these three lines are the entire adaptation:
//
//   Z80 writing : cs_n=0 wr_n=0  -> jt12 takes the write
//   Z80 reading : cs_n=0 wr_n=1  -> no write, dout follows the status/read
//   idle        : cs_n=1 wr_n=1
//------------------------------------------------------------------------
wire ym_sel = ym_reg_cs | ym_data_cs;

wire cs_n_i = ~ym_sel;
wire wr_n_i = cpu_wr_n;
wire addr_i = ym_data_cs;   // jt03's single-bit `addr` == the 2151's a0

wire irq_n;
wire signed [15:0] snd;

jt03 jt03_inst
(
	.rst     (reset),
	.clk     (clk_sys),
	// Gated at the CHIP, not at the divider, so div_cnt keeps free-running
	// and cen resumes in the right phase when the pause releases.
	.cen     (cen & ~pause),

	.din     (din),
	.addr    (addr_i),
	.cs_n    (cs_n_i),
	.wr_n    (wr_n_i),

	.dout    (dout),
	.irq_n   (irq_n),

	// The DIP banks. IOA_out/IOB_out/IOA_oe/IOB_oe are the SSG's output
	// drivers for these same pins; Volfied only ever reads them, so they are
	// left unconnected.
	.IOA_in  (dswa),
	.IOB_in  (dswb),
	.IOA_out (),
	.IOB_out (),
	.IOA_oe  (),
	.IOB_oe  (),

	// Separated outputs, unused -- see the note on `snd` below.
	.psg_A   (),
	.psg_B   (),
	.psg_C   (),
	.fm_snd  (),
	.psg_snd (),

	// COMBINED output. jt12_top.v:483-484 forms this as
	//     snd = fm_snd + { 1'b0, psg_snd[9:0], 5'd0 }
	// i.e. the FM accumulator plus the SSG scaled up by 32, which is
	// jotego's own hardware-checked balance for the part. It is a single
	// wire, so no mixer is needed here.
	//
	// MAME weights the four routes separately (volfied.cpp:434-437: 0.15 for
	// each of the three SSG channels and 0.60 for FM). If that balance ever
	// needs matching exactly, the psg_A/psg_B/psg_C and fm_snd ports above
	// are already brought out and can be summed with explicit gains instead.
	.snd        (snd),
	.snd_sample (),

	.debug_view ()
);

assign irq_req = ~irq_n;

// Mono part, fanned out to both channels.
assign audio_l = snd;
assign audio_r = snd;

endmodule
