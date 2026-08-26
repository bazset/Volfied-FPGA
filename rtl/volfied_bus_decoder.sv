//============================================================================
// volfied_bus_decoder.sv - Volfied's 68000 address map.
//
// VERIFIED verbatim from volfied_state::main_map(), src/mame/taito/
// volfied.cpp:262-277:
//
//     map(0x000000, 0x03ffff).rom();                      // program
//     map(0x080000, 0x0fffff).rom();                      // tile data
//     map(0x100000, 0x103fff).ram();                      // work RAM
//     map(0x200000, 0x203fff).rw(pc090oj word_r/word_w);
//     map(0x400000, 0x47ffff).ram().w(video_ram_w);       // BITMAP, 512KB
//     map(0x500000, 0x503fff).ram().w(palette write16);   // 8192 entries
//     map(0x600000, 0x600001).w(video_mask_w);
//     map(0x700000, 0x700001).w(pc090oj sprite_ctrl_w);
//     map(0xd00000, 0xd00001).rw(video_ctrl_r, video_ctrl_w);
//     map(0xe00001, 0xe00001).w(ciu master_port_w);
//     map(0xe00003, 0xe00003).rw(ciu master_comm_r/w);
//     map(0xf00000, 0xf007ff).rw(cchip mem68_r/w).umask16(0x00ff);
//     map(0xf00800, 0xf00fff).rw(cchip asic_r/asic68_w).umask16(0x00ff);
//
//----------------------------------------------------------------------------
// WHY THIS IS A SEPARATE FILE AND NOT A GAME_ID BRANCH IN
// rbisland_bus_decoder.sv
//
// THE DECODE WIDTH DIFFERS. Rainbow Islands compares cpu_a[23:19] because its
// board decodes 512KB granularity; Volfied's regions are 1MB apart and it
// decodes cpu_a[23:20]. That is a property of the board's wiring, not of the
// base addresses, so it cannot be expressed by swapping constants in a table
// -- which is exactly the caveat game_config.svh records against the
// CFG_VOLFIED_* block.
//
// Beyond that the two boards share almost nothing: no tilemap, no scroll
// registers, no watchdog, no DIP ports on the 68000 bus at all (Volfied reads
// its DIPs through the YM2203's SSG ports, and its player inputs through the
// C-chip). Folding both into one decoder would be a file of mutually
// exclusive branches.
//
//----------------------------------------------------------------------------
// THREE THINGS THAT ARE EASY TO GET WRONG HERE
//
// 1. PROGRAM SPACE IS NOT FLAT. 0x000000-0x03FFFF is code and
//    0x080000-0x0FFFFF is tile data the 68000 READS in order to plot into the
//    bitmap, with a genuine unmapped hole between them. Both are ROM, so one
//    rom_cs covers the whole 1MB and the hole reads whatever the ROM image
//    holds there -- the .mra fills it with 0xFF, which is what unpopulated
//    ROM space reads as on the real board.
//
// 2. THE C-CHIP IS BYTE-WIDE. Both of its windows are umask16(0x00ff), i.e.
//    the chip only sits on D7-D0. Reads must return it in the LOW byte and
//    writes must be qualified with LDS, or every protection handshake sees
//    and returns garbage in the wrong lane.
//
// 3. video_ctrl_r IS A CONSTANT, NOT A READBACK. It returns 0x60 regardless
//    of what was written to 0xD00000. volfied_bitmap.sv supplies that on
//    vctrl_dout; do not wire the register back.
//============================================================================

`include "game_config.svh"

module volfied_bus_decoder
(
	input             clk,
	input             reset,

	input      [23:1] cpu_a,
	input             cpu_as_n,
	input             cpu_rw,        // 1 = read, 0 = write
	input             cpu_uds_n,
	input             cpu_lds_n,
	output reg        cpu_dtack_n,

	input      [15:0] cpu_dout,      // data from CPU (writes)
	output reg [15:0] cpu_din,       // data to CPU (reads)

	// ---- ROM, 1MB (program + tile data), served from SDRAM --------------
	output            rom_cs,
	input      [15:0] rom_dout,
	input             rom_ready,

	// ---- work RAM, 16KB --------------------------------------------------
	output            work_ram_cs,
	output            work_ram_we,
	input      [15:0] work_ram_dout,

	// ---- PC090OJ sprite RAM, 16KB ---------------------------------------
	output            sprite_ram_cs,
	output            sprite_ram_we,
	input      [15:0] sprite_ram_dout,

	// ---- bitmap VRAM, 512KB in SDRAM (see volfied_bitmap.sv) ------------
	output            vram_cs,
	input      [15:0] vram_dout,
	input             vram_ready,

	// ---- palette, 8192 entries = 16KB -----------------------------------
	output            palette_cs,
	output            palette_we,
	input      [15:0] palette_dout,

	// ---- write-only video/sprite control --------------------------------
	output            vmask_cs,       // 0x600000, video_mask_w
	output            sprite_ctrl_cs, // 0x700000, pc090oj sprite_ctrl_w
	output            vctrl_cs,       // 0xD00000, r/w
	input      [15:0] vctrl_dout,     // the constant 0x60

	// ---- PC060HA CIU, 68000 (master) side -------------------------------
	output            ciu_cs,
	output            ciu_port_cs,    // 0xE00001, write-only
	output            ciu_comm_cs,    // 0xE00003, r/w
	input       [7:0] ciu_comm_din,

	// ---- TC0030CMD C-chip, byte-wide on D7-D0 ---------------------------
	output            cchip_mem_cs,   // 0xF00000-0xF007FF
	output            cchip_asic_cs,  // 0xF00800-0xF00FFF
	input       [7:0] cchip_dout,

	// Common write strobes, already byte-lane qualified.
	output            cpu_wr_hi,
	output            cpu_wr_lo
);

wire as     = ~cpu_as_n;
wire wr     = as & ~cpu_rw;
wire rd     = as &  cpu_rw;
wire uds    = ~cpu_uds_n;
wire lds    = ~cpu_lds_n;

assign cpu_wr_hi = wr & uds;
assign cpu_wr_lo = wr & lds;

//----------------------------------------------------------------------------
// Region decode. cpu_a[23:20] -- 1MB granularity, per the header.
//----------------------------------------------------------------------------
wire [3:0] region = cpu_a[23:20];

// 0x000000-0x0FFFFF. One select for program AND tile data; see note 1.
assign rom_cs        = as && (region == 4'h0);

// 0x100000-0x103FFF. 16KB, so the useful index is cpu_a[13:1]; the rest of
// the megabyte mirrors, which is what an incompletely-decoded RAM does.
assign work_ram_cs   = as && (region == 4'h1);
assign work_ram_we   = work_ram_cs & wr;

assign sprite_ram_cs = as && (region == 4'h2);
assign sprite_ram_we = sprite_ram_cs & wr;

// 0x400000-0x47FFFF, 512KB = 18 bits of word address (cpu_a[18:1]).
assign vram_cs       = as && (region == 4'h4);

assign palette_cs    = as && (region == 4'h5);
assign palette_we    = palette_cs & wr;

// Write-only in the driver; decoded on the region so the A1 mirror behaves
// the way an incompletely-decoded register does on the board.
assign vmask_cs       = as && (region == 4'h6);
assign sprite_ctrl_cs = as && (region == 4'h7);
assign vctrl_cs       = as && (region == 4'hD);

// 0xE00001 / 0xE00003. Both are ODD byte addresses, i.e. the CIU sits on the
// LOW byte, and cpu_a[1] picks port vs comm.
assign ciu_cs        = as && (region == 4'hE);
assign ciu_port_cs   = ciu_cs && !cpu_a[1];
assign ciu_comm_cs   = ciu_cs &&  cpu_a[1];

// 0xF00000-0xF00FFF, split at 0x800 by cpu_a[11]. See note 2 -- byte-wide.
wire cchip_cs        = as && (region == 4'hF);
assign cchip_mem_cs  = cchip_cs && !cpu_a[11];
assign cchip_asic_cs = cchip_cs &&  cpu_a[11];

//----------------------------------------------------------------------------
// Read mux.
//
// The C-chip and the CIU are BYTE devices on D7-D0. Returning them in the
// high lane, or duplicating them across both, would corrupt every protection
// exchange -- the 68000 reads these with LDS and takes the low byte.
//----------------------------------------------------------------------------
always @(*) begin
	cpu_din = 16'hFFFF;                     // unmapped reads: open bus
	if      (rom_cs)        cpu_din = rom_dout;
	else if (work_ram_cs)   cpu_din = work_ram_dout;
	else if (sprite_ram_cs) cpu_din = sprite_ram_dout;
	else if (vram_cs)       cpu_din = vram_dout;
	else if (palette_cs)    cpu_din = palette_dout;
	else if (vctrl_cs)      cpu_din = vctrl_dout;         // constant 0x60
	else if (ciu_comm_cs)   cpu_din = {8'hFF, ciu_comm_din};
	else if (cchip_cs)      cpu_din = {8'hFF, cchip_dout};
end

//----------------------------------------------------------------------------
// DTACK.
//
// Everything on this board answers in one cycle EXCEPT the two SDRAM-backed
// regions: the 1MB ROM and the 512KB bitmap. Those wait for their ready
// signal, exactly as the Rainbow decoder waits on rom_ready.
//
// Asserted combinationally from `as` for the fast regions. The 68000 samples
// DTACK on a falling clock edge mid-cycle, so a level that is already valid
// when AS asserts inserts no wait states, which is what the real board does.
//----------------------------------------------------------------------------
wire slow_region = rom_cs | vram_cs;
wire slow_ready  = (rom_cs  & rom_ready)
                 | (vram_cs & vram_ready);

always @(*) begin
	if (!as)              cpu_dtack_n = 1'b1;
	else if (slow_region) cpu_dtack_n = ~slow_ready;
	else                  cpu_dtack_n = 1'b0;
end

endmodule
