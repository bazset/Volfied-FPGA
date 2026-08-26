//============================================================================
// z80_bus_decoder.sv - Rainbow Islands Z80 sound CPU address map
//
// Reverse-derived from MAME's rbisland_state::sound_map() (src/mame/taito/
// rbisland.cpp, the "rbisland" driver -- NOT "jumping", whose sound_map and
// sound hardware differ, YM2203 x2 instead of one YM2151).
//
//   0x0000-0x3FFF  ROM (fixed)      16KB, direct-mapped to ROM image offset 0
//   0x4000-0x7FFF  ROM (banked)     16KB window, 4 banks of 16KB sourced from
//                                    ROM image offset 0xC000 onward. Bank
//                                    select is normally the YM2151's own
//                                    CT1/CT2 port output bits (masked to 2
//                                    bits) -- see rom_bank note below.
//   0x8000-0x8FFF  WORK RAM          4KB
//   0x9000         YM2151 register select (write) / status (read)
//   0x9001         YM2151 data (write) / data (read)
//   0xA000         CIU slave_port_w  write-only (PC060HA, Z80 side)
//   0xA001         CIU slave_comm    r/w latch (68000<->Z80 command byte)
//
// Everything else is unmapped; MAME's map even nopr()s 0x9002-0x9100
// explicitly (reads there are harmless/ignored on real hardware, not
// wired to anything) -- reads of unmapped space return 8'hFF here,
// matching the open-bus pull-up behavior typical of these boards.
//============================================================================

`include "game_config.svh"

//============================================================================
// VOLFIED'S MAP IS DIFFERENT IN FOUR PLACES, quoted from
// volfied_state::z80_map() (src/mame/taito/volfied.cpp:279-287):
//
//     map(0x0000, 0x7fff).rom();                     // FLAT 32KB, NO BANK
//     map(0x8000, 0x87ff).ram();                     // 2KB, not 4KB
//     map(0x8800, 0x8800).w(ciu slave_port_w);       // not 0xA000
//     map(0x8801, 0x8801).rw(ciu slave_comm_r/w);    // not 0xA001
//     map(0x9000, 0x9001).rw(ym2203 read/write);     // SAME as the YM2151
//     map(0x9800, 0x9800).nopw();                    // ignored
//
// The YM address is the one thing that does NOT move, which is why the sound
// chip swap needed no decoder change and this does.
//
// The bank window is the important difference: Volfied has no soundbank at
// all, so rom_addr is a straight 15-bit slice and rom_bank is unused. Left
// connected rather than removed so one decoder serves both boards.
//============================================================================
module z80_bus_decoder #(parameter int GAME_ID = `GAME_RAINBOW)
(
	input             clk,
	input             reset,

	input      [15:0] cpu_a,
	input             cpu_mreq_n,
	input             cpu_iorq_n,
	input             cpu_rd_n,
	input             cpu_wr_n,

	input       [7:0] cpu_dout,
	output reg  [7:0] cpu_din,

	// ---- ROM (fixed + banked), byte offset into the 0x1C000 audiocpu image
	output            rom_cs,
	output     [16:0] rom_addr,
	input       [7:0] rom_dout,

	// ---- Work RAM (0x8000-0x8FFF, 4KB) ---------------------------------
	output            ram_cs,
	output            ram_we,
	input       [7:0] ram_dout,

	// ---- YM2151 ----------------------------------------------------------
	output            ym_reg_cs,   // 0x9000
	output            ym_data_cs,  // 0x9001
	input       [7:0] ym_dout,

	// ---- PC060HA CIU, Z80 (slave) side ------------------------------------
	output            ciu_port_cs,  // 0xA000, write-only
	output            ciu_comm_cs,  // 0xA001, r/w
	output            ciu_wr,
	output            ciu_rd,
	input       [7:0] ciu_comm_din,

	// Bank select for the 0x4000-0x7FFF ROM window, driven from the YM2151's
	// CT1/CT2 port-output pins (ym2151_wrapper.sv: `assign rom_bank = {ct2,
	// ct1}`), matching the reference driver's
	//     ymsnd.port_write_handler().set_membank("soundbank").mask(0x03)
	//
	// Bank 0 lands on image offset 0xC000-0xFFFF, which is the ZERO-FILLED
	// gap MAME creates with
	//     ROM_LOAD( "b22-14.43", 0x00000, 0x4000 )
	//     ROM_CONTINUE(          0x10000, 0xc000 )
	// so banks 1-3 hold the real banked code and bank 0 is deliberately
	// empty. The .mra reproduces that gap explicitly; if the banked window
	// ever reads back 0xFF instead of 0x00, the ROM image is wrong, not this.
	input       [1:0] rom_bank
);

wire mem_active = ~cpu_mreq_n;
wire io_active  = ~cpu_iorq_n;
wire rd_active  = ~cpu_rd_n;
wire wr_active  = ~cpu_wr_n;

localparam bit VOLFIED = (GAME_ID == `GAME_VOLFIED);

// Volfied's whole 0x0000-0x7FFF is flat ROM, so "fixed" covers it all and
// "banked" never asserts.
wire sel_rom_fixed  = mem_active && (VOLFIED ? (cpu_a[15]    == 1'b0)
                                             : (cpu_a[15:14] == 2'b00));
wire sel_rom_banked = mem_active && !VOLFIED && (cpu_a[15:14] == 2'b01);

// 2KB on Volfied (0x8000-0x87FF), 4KB on Rainbow (0x8000-0x8FFF). Decoding
// the larger window on Volfied would swallow the CIU at 0x8800.
wire sel_ram        = mem_active && (VOLFIED ? (cpu_a[15:11] == 5'b10000)
                                             : (cpu_a[15:12] == 4'b1000));

wire sel_ym_reg     = mem_active && (cpu_a == 16'h9000);
wire sel_ym_data    = mem_active && (cpu_a == 16'h9001);
wire sel_ciu_port   = mem_active && (cpu_a == (VOLFIED ? 16'h8800 : 16'hA000));
wire sel_ciu_comm   = mem_active && (cpu_a == (VOLFIED ? 16'h8801 : 16'hA001));

assign rom_cs  = sel_rom_fixed | sel_rom_banked;
assign rom_addr = VOLFIED       ? {2'b00, cpu_a[14:0]}                       // flat 32KB
                : sel_rom_fixed ? {3'b000, cpu_a[13:0]}                      // 0x00000-0x03FFF
                                : (17'h0C000 + {3'b000, rom_bank, cpu_a[13:0]}); // banked window

assign ram_cs = sel_ram;
assign ram_we = sel_ram & wr_active;

assign ym_reg_cs  = sel_ym_reg;
assign ym_data_cs = sel_ym_data;

assign ciu_port_cs = sel_ciu_port;
assign ciu_comm_cs = sel_ciu_comm;
assign ciu_wr      = (sel_ciu_port | sel_ciu_comm) & wr_active;
assign ciu_rd      = sel_ciu_comm & rd_active;

always_comb begin
	cpu_din = 8'hFF;   // unmapped / open bus default
	if (sel_rom_fixed || sel_rom_banked) cpu_din = rom_dout;
	else if (sel_ram)      cpu_din = ram_dout;
	else if (sel_ym_reg || sel_ym_data) cpu_din = ym_dout;
	else if (sel_ciu_comm) cpu_din = ciu_comm_din;
	// sel_ciu_port is write-only on real hardware; reads fall through to 0xFF.
end

endmodule
