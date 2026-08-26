//============================================================================
// gfx_rom_loader.sv - HPS-download / renderer-read mux for one SDRAM port
//
// Same toggle-based req/ack pattern as sdram_arbiter.sv (including the
// same req_pending fix -- see the CORRECTION comment in that file for
// the same-cycle race this avoids), simplified for a graphics ROM
// client: downloads are write-only (HPS ioctl stream) and gameplay-time
// access is read-only (a future tile-fetch/sprite-fetch consumer reads
// pixel data; nothing ever writes to a gfx ROM at runtime), so there's
// no CPU-side write path to arbitrate here at all.
//
// Byte lane convention matches this module's own download packing: an
// EVEN download byte address goes in the SDRAM word's high byte, an ODD
// address in the low byte, purely so consecutive ROM bytes land in a
// predictable, easy-to-address order for the reader (word N's
// {high,low} = {byte 2N, byte 2N+1}) -- this is an internal packing
// choice for this module, not a hardware convention being matched, since
// unlike CPU-visible ROMs these graphics ROMs are never read by a CPU
// bus with its own endianness expectations.
//
// NOT YET WIRED into rbisland_top.sv / Rbisland.sv -- this module
// is ready to instantiate on SDRAM ports 1 (tile ROM) and 2 (sprite ROM)
// once the tile-fetch/compositing consumer that will drive rd_req exists
// (see doc/rainbow_islands_notes.md's PC080SN/PC090OJ notes for what
// that consumer needs to do).
//============================================================================

// BASE = this ROM's start address in the SDRAM chip as a WORD address
// (byte address >> 1). See the same parameter in sdram_arbiter.sv: the
// controller's three ports share one physical memory, and every client's
// dl_addr arrives already relative to its own region, so each instance must
// be relocated here or they all land on top of each other at address 0.
// SWAP_BELOW: download addresses BELOW this (region relative) get their two
// bytes exchanged as they are packed into a 16 bit SDRAM word; addresses at
// or above it are packed straight. Set to 0 to disable entirely.
//
// This exists because MAME loads rbisland's graphics with a MIXTURE of the
// two, and the boundary falls inside one region:
//     ROM_REGION( 0x80000, "pc080sn", 0 )                 // tiles
//     ROM_LOAD16_WORD_SWAP( "b22-01.2", 0x00000, 0x80000 )   swapped
//     ROM_REGION( 0xa0000, "pc090oj", 0 )                 // sprites
//     ROM_LOAD16_WORD_SWAP( "b22-02.5", 0x00000, 0x80000 )   swapped
//     ROM_LOAD16_BYTE     ( "b22-13.6", 0x80000, 0x10000 )   NOT swapped
//     ROM_LOAD16_BYTE     ( "b22-12.7", 0x80001, 0x10000 )   NOT swapped
// so a single blanket swap over the sprite region would correct the first
// 512KB and corrupt the last 128KB.
//
// It is done here rather than in the .mra because expressing a word swap
// there relies on MiSTer's `map` attribute semantics, which did not take
// effect on hardware when tried and are not clear enough from reading
// Main_MiSTer's mra_loader.cpp to depend on. Here it is explicit and
// covered by sim/tb_rom_path.sv.
module gfx_rom_loader #(parameter [24:1] BASE = 24'h000000,
                        parameter [24:0] SWAP_BELOW = 25'h000000)
(
	input             clk,
	input             reset,

	// ---- HPS download side ------------------------------------------------
	input             dl_en,     // ioctl_download && ioctl_index == <this ROM's index>
	input             dl_wr,     // one-cycle pulse per downloaded byte
	input      [24:0] dl_addr,   // byte address (ioctl_addr)
	input       [7:0] dl_data,

	// ---- Renderer read side ------------------------------------------------
	input             rd_req,    // toggle to request a new word
	input      [23:1] rd_addr,   // word address
	output            rd_ready,  // level, true once rd_dout is valid for this access
	output     [15:0] rd_dout,

	// ---- BURST READ (optional; tie rd_burst low for single-word behaviour) --
	//
	// When rd_burst is high at the moment a request is latched, this module
	// fetches FOUR CONSECUTIVE words starting at rd_addr and raises rd_ready
	// once, at the end, with all four available on rd_dout4. rd_dout still
	// carries the first word, so a consumer that ignores both new ports is
	// completely unaffected -- which is how the tile-ROM instance uses it.
	//
	// WHY. A PC090OJ sprite tile row is 8 bytes = four consecutive 16-bit
	// words. Fetching them as four independent handshakes costs roughly:
	//
	//     ~3 clk_sys   renderer toggle -> edge detect -> SDRAM launch
	//     ~7 clk_sys   the access itself inside rtl/sdram.sv
	//     ~3 clk_sys   ack -> req_pending clear -> rd_ready -> edge detect
	//     ----------
	//     ~13 clk_sys, of which only 7 is actually memory
	//
	// Four of those is ~52 cycles per drawn sprite, ~24 of it pure handshake.
	// Paying the handshake ONCE and letting the four accesses run back to back
	// costs ~3 + 4x8 + ~3 = ~38, which lifts the per-line sprite budget from
	// roughly 21 to roughly 26 sprites. That is the "single biggest remaining
	// win" recorded in doc/DEBUG_JOURNAL.md section 2.1.
	//
	// NOTE WHAT THIS IS NOT. It is not an SDRAM burst and it does not make the
	// controller hold more than one request in flight. rtl/sdram.sv is the
	// stock Sorgelig 3-port controller with BURST_LENGTH = 0 and a strictly
	// sequential IDLE->START->CONT->READY machine shared by all three ports;
	// it can only ever service one access at a time, and it is clocked at
	// clk_sys (48MHz), not a faster SDRAM clock. Multiple outstanding requests
	// would mean rewriting a vendored file that ports 0 and 1 also depend on.
	// What this removes is the HANDSHAKE latency between accesses, which is
	// where the avoidable time actually was.
	input             rd_burst,
	output     [63:0] rd_dout4,  // {word0, word1, word2, word3}

	// ---- SDRAM port (one of the 3 ports in rtl/sdram.sv) -----------------
	output reg [24:1] sdram_addr,
	output reg        sdram_wrl,
	output reg        sdram_wrh,
	output reg [15:0] sdram_din,
	input      [15:0] sdram_dout,
	output reg        sdram_req,
	input             sdram_ack
);

// Region-relative: SWAP_BELOW == 0 disables swapping altogether.
wire swap_byte = (SWAP_BELOW != 25'd0) && (dl_addr < SWAP_BELOW);

reg rd_req_d;
always @(posedge clk) rd_req_d <= rd_req;
wire rd_req_edge = (rd_req != rd_req_d);

// Same non-overlapping-in-time argument as sdram_arbiter.sv: downloads
// only happen while the CPUs are held in reset. NOTE: the reset wired
// to THIS module must exclude ioctl_download (see reset_dl in
// Rbisland.sv) -- this module has to be RUNNING during the
// download in order to write it.
reg req_pending;   // set the instant a request is issued; cleared only once
                    // sdram_ack has genuinely caught up to the new sdram_req
reg req_was_read;

// Remember the read request rather than acting only on its edge -- same
// dropped-pulse hazard fixed in sdram_arbiter.sv, with the same consequence:
// the consumer waits on rd_ready for a request that was never issued and
// never recovers.
reg        rd_want;
reg [23:1] rd_addr_l;

// Burst state. `beat` is both the address offset of the access in flight and
// the selector for where its result is filed, which is safe because it is
// updated with a nonblocking assignment on the same edge the result is
// captured -- the capture block below therefore still sees the OLD value,
// i.e. the beat that just completed.
reg [1:0]  beat;
reg        burst_l;
reg        rd_done;

always @(posedge clk) begin
	if (reset) begin
		sdram_req    <= 1'b0;
		req_pending  <= 1'b0;
		req_was_read <= 1'b0;
		sdram_wrl    <= 1'b0;
		sdram_wrh    <= 1'b0;
		rd_want      <= 1'b0;
		beat         <= 2'd0;
		burst_l      <= 1'b0;
		rd_done      <= 1'b0;
	end else begin
		if (!req_pending) begin
			if (dl_en) begin
				if (dl_wr) begin
					sdram_addr   <= BASE + dl_addr[24:1];
					sdram_din    <= {dl_data, dl_data}; // only the selected lane is actually written
					// Which lane this byte lands in. Unswapped, an EVEN byte is
					// the high half of the word, so a word reads back as
					// {rom[2N], rom[2N+1]} and the renderers take pixels off it
					// MSB nibble first. Swapped (see SWAP_BELOW above), the two
					// are exchanged.
					//
					// The nibble ORDER within a byte is not in question here and
					// is not swapped: rbisland.cpp decodes tiles with
					//     GFXDECODE_ENTRY( "pc080sn", 0, gfx_8x8x4_packed_msb, ... )
					// and src/emu/video/generic.cpp defines that layout with
					// x offsets { STEP8(0,4) } = 0,4,8,12,16,20,24,28, which is
					// strictly sequential. Sprites use gfx_16x16x4_packed_msb,
					// likewise { STEP16(0,4) }. So pixel 0 really is the high
					// nibble of the first byte in the region.
					sdram_wrh    <= swap_byte ?  dl_addr[0] : ~dl_addr[0];
					sdram_wrl    <= swap_byte ? ~dl_addr[0] :  dl_addr[0];
					sdram_req    <= ~sdram_req;
					req_pending  <= 1'b1;
					req_was_read <= 1'b0;
				end
			end else if (rd_want) begin
				sdram_addr   <= BASE + {1'b0, rd_addr_l} + {22'd0, beat};
				sdram_wrl    <= 1'b0;
				sdram_wrh    <= 1'b0;
				sdram_req    <= ~sdram_req;
				req_pending  <= 1'b1;
				req_was_read <= 1'b1;
				rd_want      <= 1'b0;
			end
		end else if (sdram_ack == sdram_req) begin
			req_pending <= 1'b0;
			if (req_was_read) begin
				if (burst_l && beat != 2'd3) begin
					// Queue the next beat immediately. rd_want is picked up on
					// the very next cycle (req_pending is clearing now), so the
					// four accesses run back to back through the controller
					// with no consumer handshake between them.
					beat    <= beat + 2'd1;
					rd_want <= 1'b1;
				end else begin
					rd_done <= 1'b1;
				end
			end
		end

		// Capture LAST so a set on the same cycle as a launch wins.
		if (rd_req_edge) begin
			rd_want   <= 1'b1;
			rd_addr_l <= rd_addr;
			burst_l   <= rd_burst;
			beat      <= 2'd0;
			// Drop ready at the REQUEST, not at the launch. The old level
			// (req_was_read & ~req_pending) stayed high until req_pending set
			// two cycles later, which is harmless for a rising-edge consumer
			// but leaves a window where ready describes the previous access.
			rd_done   <= 1'b0;
		end
	end
end

// Latched for the same reason as cpu_data in sdram_arbiter.sv: rtl/sdram.sv
// shares ONE `dout` register across all three ports, so this port's data is
// on the bus only until whichever port is serviced next reaches STATE_READY.
reg [15:0] rd_w0, rd_w1, rd_w2, rd_w3;
always @(posedge clk) begin
	if (req_was_read && req_pending && (sdram_ack == sdram_req)) begin
		case (beat)
			2'd0: rd_w0 <= sdram_dout;
			2'd1: rd_w1 <= sdram_dout;
			2'd2: rd_w2 <= sdram_dout;
			2'd3: rd_w3 <= sdram_dout;
		endcase
	end
end

// rd_ready is now an explicit completion flag rather than the derived
// `req_was_read & ~req_pending`, because a burst must NOT report ready after
// its first beat. Semantics for a single-word read are unchanged: a level
// that rises when the data is valid and falls when the next request is
// latched, which is what the rising-edge detectors in the renderers expect.
assign rd_ready = rd_done;
assign rd_dout  = rd_w0;
assign rd_dout4 = {rd_w0, rd_w1, rd_w2, rd_w3};

endmodule
