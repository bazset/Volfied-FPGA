//============================================================================
// taito_cchip.sv - Taito TC0030CMD "C-chip" (Rainbow Islands wiring)
//
// LLE (low-level emulation): runs the real C-chip firmware on a real
// NEC uPD78C11 CPU core (rtl/upd7810/, adapted from jlrh/taito-fpga's
// GPLv3 Operation Wolf core -- see that folder's README), rather than
// re-implementing the protocol in software the way MAME's HLE
// taito_cchip_device does. Memory map and chip internals confirmed
// directly from MAME's actual generic device source
// (src/mame/taito/taitocchip.cpp, shared by every C-chip game, not
// something Operation-Wolf-specific) and from rbisland.cpp's own
// instantiation -- not carried over from the Operation Wolf core on
// assumption alone:
//   - Internal 4KB mask ROM (cchip_upd78c11.bin, CRC 43021521) is the
//     SAME file across every taito_cchip_device game, including this
//     one -- it's part of the generic device's own ROM_START, not
//     per-driver.
//   - External 8KB EPROM is game-specific (rbisland: cchip_b22-15.53 or
//     cchip_b39-05.53 depending on the ROM set -- either loads fine
//     here, the .mra picks which).
//   - 8KB shared SRAM, banked into 1KB windows (8 banks) via a 3-bit
//     register -- separately selectable per side (CPU's own "bank" vs
//     the 68000's "bank68"), confirmed from taito_cchip_device's
//     m_upd4464_bank / m_upd4464_bank68 being independently configured.
//   - 4-byte ASIC "mailbox" RAM, bank-select register at local offset
//     0x200 within the ASIC window -- confirmed from asic_w/asic68_w's
//     shared `if (offset==0x200) ... else m_asic_ram[offset&3]`.
//   - Clock: 12MHz XTAL (`TAITO_CCHIP(config, m_cchip, 12_MHz_XTAL)`),
//     matching the Operation Wolf core's own cen12 exactly.
//   - External interrupt (INTF1): rbisland's own INTERRUPT_GEN_MEMBER
//     asserts it on the SAME VBlank event that drives the 68000's own
//     level-4 IRQ (both in the same handler, cleared on a zero-delay
//     timer -- i.e. a brief pulse), so this wrapper reuses
//     rbisland_top.sv's existing vblank_irq_pulse signal directly
//     rather than re-deriving a separate trigger.
//   - PA/PB/PC/AD ports are where player controls and some DIP-adjacent
//     inputs actually enter the game (`in_pa_callback().set_ioport(
//     "800007")` etc in rbisland.cpp) -- NOT through the 68000 bus at
//     all. The exact bit-to-control mapping for those ioports was not
//     independently re-derived here (out of scope for this pass); PA/
//     PB/PC are wired to the joystick inputs as a reasonable starting
//     point, flagged as needing verification once real ROMs are
//     available to test against, not asserted as correct.
//============================================================================

module taito_cchip
(
	input        clk_sys,     // 48.000 MHz system clock
	input        reset,

	// ---- 68000 side (see rbisland_bus_decoder.sv) ------------------------
	input        mem_cs,       // 0x800000-0x8007FF
	input        asic_cs,      // 0x800800-0x800FFF
	input        wr,           // write strobe, already LDS-qualified by the bus decoder
	input  [9:0] addr,         // cpu_a[9:0], local word offset within whichever window is selected
	input  [7:0] din,          // from the 68000 (low byte lane)
	output [7:0] dout,         // to the 68000 (low byte lane)

	input        ext_irq,      // pulse -> C-chip's own INTF1 (see header note)

	// ---- ROM (16KB: 4KB internal mask ROM + 4KB unused gap + 8KB
	// external EPROM, single contiguous image -- matches the .mra
	// layout convention used by the reference core) ------------------------
	output [13:0] rom_addr,
	input   [7:0] rom_data,

	// ---- player control inputs (see header note on PA/PB/PC mapping) -----
	input  [7:0] pa_in,
	input  [7:0] pb_in,
	input  [7:0] pc_in,
	input  [7:0] ad_in,
	output [7:0] pb_out        // coin counters (rbisland.cpp's counters_w)
);

//------------------------------------------------------------------------
// Clock enable: clk_sys/4 = 12.000 MHz exactly, matching the reference
// driver's 12MHz XTAL and the Operation Wolf core's own cen12 ratio.
//------------------------------------------------------------------------
reg [1:0] div_cnt;
always @(posedge clk_sys) begin
	if (reset) div_cnt <= 2'd0;
	else       div_cnt <= div_cnt + 2'd1;
end
wire cen12 = (div_cnt == 2'd0);

//------------------------------------------------------------------------
// CPU
//------------------------------------------------------------------------
wire [15:0] cpu_addr;
wire  [7:0] cpu_dout;
wire        cpu_we;
reg   [7:0] cpu_din;
wire  [7:0] pb_out_i;

upd7810 u_cpu
(
	.rst   (reset),
	.clk   (clk_sys),
	.cen   (cen12),

	.addr  (cpu_addr),
	.dout  (cpu_dout),
	.we    (cpu_we),
	.din   (cpu_din),

	.pa_in (pa_in),
	.pb_in (pb_in),
	.pc_in (pc_in),
	.pa_out(),
	.pb_out(pb_out_i),
	.pc_out(),

	.intf1 (ext_irq),

	.trace_stb (),
	.trace_pc  (),
	.undef     ()
);

assign pb_out = pb_out_i;

//------------------------------------------------------------------------
// CPU-side address decode
//------------------------------------------------------------------------
wire cpu_rom  = cpu_addr <  16'h1000 || (cpu_addr >= 16'h2000 && cpu_addr < 16'h4000);
wire cpu_sram = cpu_addr >= 16'h1000 && cpu_addr < 16'h1400;
wire cpu_asic = cpu_addr >= 16'h1400 && cpu_addr < 16'h1800;
wire cpu_iram = cpu_addr >= 16'hff00;

wire [9:0] asic_off = cpu_addr[9:0];
wire       cpu_bank_we = cpu_asic & cpu_we & (asic_off == 10'h200);

assign rom_addr = cpu_addr[13:0];

wire [7:0] sram_cpu, sram_68k, iram_dout;

// Declared here, ahead of the cpu_din mux below that reads it. It used to be
// declared with the rest of the mailbox state further down; that made
// asic_ram[cpu_addr[1:0]] on the mux's ASIC line an implicit 1-BIT net with a
// bit-select, rather than an 8-bit read of this 4-entry memory. See the
// mailbox-RAM comment block below for what it is.
reg [7:0] asic_ram [0:3];

always @* begin
	cpu_din = 8'hff;
	if (cpu_rom)  cpu_din = rom_data;
	if (cpu_sram) cpu_din = sram_cpu;
	if (cpu_iram) cpu_din = iram_dout;
	if (cpu_asic) cpu_din = (asic_off < 10'h200) ? asic_ram[cpu_addr[1:0]] : 8'h00;
end

//------------------------------------------------------------------------
// ASIC mailbox RAM (4 bytes) + per-side bank registers. Written by
// EITHER side; the 4 mailbox bytes are shared, the bank registers are
// NOT (mixing them up is the textbook C-chip bring-up bug).
//------------------------------------------------------------------------
reg [2:0] bank, bank68;
// asic_ram is declared above the cpu_din mux, which reads it.

always @(posedge clk_sys) begin
	if (reset) begin
		bank   <= 3'd0;
		bank68 <= 3'd0;
		asic_ram[0] <= 8'd0; asic_ram[1] <= 8'd0;
		asic_ram[2] <= 8'd0; asic_ram[3] <= 8'd0;
	end else begin
		if (cpu_asic && cpu_we) begin
			if (asic_off == 10'h200) bank <= cpu_dout[2:0];
			else                     asic_ram[cpu_addr[1:0]] <= cpu_dout;
		end
		if (asic_cs && wr) begin
			if (addr == 10'h200) bank68 <= din[2:0];
			else                 asic_ram[addr[1:0]] <= din;
		end
	end
end

//------------------------------------------------------------------------
// 68000-side read mux. Combinational, matching the reference core's own
// note: registering this adds a cycle the bus decoder's DTACK timing
// doesn't wait for, handing the 68000 stale data.
//------------------------------------------------------------------------
assign dout = asic_cs ? ((addr < 10'h200) ? asic_ram[addr[1:0]] : 8'h00)
                       : sram_68k;

//------------------------------------------------------------------------
// Shared SRAM (8KB, dual-port): CPU side {bank,cpu_addr[9:0]}, 68000
// side {bank68,addr[9:0]} -- same simple inferred-BRAM pattern used
// throughout this project (see rbisland_top.sv's other RAM blocks).
//------------------------------------------------------------------------
reg [7:0] sram [0:8191];

always @(posedge clk_sys) begin
	if (cpu_sram && cpu_we) sram[{bank, cpu_addr[9:0]}] <= cpu_dout;
end
assign sram_cpu = sram[{bank, cpu_addr[9:0]}];

always @(posedge clk_sys) begin
	if (mem_cs && wr) sram[{bank68, addr}] <= din;
end
assign sram_68k = sram[{bank68, addr}];

//------------------------------------------------------------------------
// Internal RAM (256 bytes, 0xFF00-0xFFFF)
//------------------------------------------------------------------------
reg [7:0] iram [0:255];

always @(posedge clk_sys) begin
	if (cpu_iram && cpu_we) iram[cpu_addr[7:0]] <= cpu_dout;
end
assign iram_dout = iram[cpu_addr[7:0]];

endmodule
