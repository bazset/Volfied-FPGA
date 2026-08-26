//============================================================================
// volfied_bitmap.sv - Volfied's bitmap playfield: SDRAM-backed VRAM, the
// video_mask / video_ctrl registers, and real-time scanout.
//
// EVERYTHING HERE IS QUOTED FROM src/mame/taito/volfied.cpp. Where the
// planning brief and the driver disagree, the driver wins and the
// disagreement is recorded, because two of them change what gets built.
//
//----------------------------------------------------------------------------
// CORRECTION 1 -- THE BITMAP IS 16 BITS PER PIXEL, NOT 8
//
// The brief specifies "dual 512x256 8-bit bitmap planes". The driver:
//
//     VIDEO RAM has 2 screens x 256 rows x 512 columns x 16 bits
//         (volfied.cpp, refresh_pixel_layer)
//     map(0x400000, 0x47ffff).ram().w(video_ram_w).share(m_video_ram);
//
// 0x80000 bytes / (2 x 256 x 512) = 2 bytes per pixel. The brief's own bit
// count (4,194,304 bits) agrees with 16bpp and contradicts its "8-bit"
// wording -- 2*256*512*8 would be 2,097,152. Built as 16bpp.
//
// It matters beyond arithmetic: at 8bpp the pixel decode below is
// impossible, because the format uses bits 15, 13, 12:9 and 8:6.
//
//----------------------------------------------------------------------------
// CORRECTION 2 -- THERE IS NO LINE-DRAWING OR AREA-FILL HARDWARE
//
// The brief asks for "hardware support for the 68000 line-drawing vector
// math and enclosed area fill calculation registers". No such hardware
// exists on this board. The COMPLETE set of video registers in the driver
// is three:
//
//     0x400000-0x47ffff  video_ram      plain RAM, write-masked
//     0x600000           video_mask_w   write mask, see below
//     0xd00000           video_ctrl_r/w page select on write, CONSTANT on read
//
// Lines are plotted by the 68000 writing pixels; the enclosed-area
// percentage is computed by the C-chip MCU, not by video hardware. There is
// nowhere to put a line engine and nothing that would drive it. Building
// one would add logic the game never addresses.
//
// video_ctrl_r is worth quoting in full, because it is the only thing that
// looks like the brief's "boss collision vector overlays":
//
//     /* Could this be some kind of hardware collision detection? If bit 6
//        is set the game will check for collisions with the large enemy,
//        whereas bit 5 does the same for small enemies. ... */
//     return 0x60;
//
// MAME returns a CONSTANT 0x60 -- both bits always set -- and the game is
// correct with it. Implemented as that constant. A speculative collision
// engine here would be inventing hardware nobody has observed.
//
//----------------------------------------------------------------------------
// video_mask IS A BIT MASK, NOT A BYTE MASK, and that is the one piece of
// real hardware behaviour in this file:
//
//     void volfied_state::video_ram_w(offs_t offset, u16 data, u16 mem_mask)
//     {
//         mem_mask &= m_video_mask;
//         COMBINE_DATA(&m_video_ram[offset]);
//     }
//
// mem_mask arrives from the 68000 as byte lanes (UDS/LDS) and is then ANDed
// with a 16-bit register the game writes at 0x600000. SDRAM can only mask
// whole bytes via DQM, so a mask that splits a byte needs READ-MODIFY-WRITE.
// This module tests the effective mask and takes the cheap path when it can:
//
//     mask byte is 0x00      -> lane not written, no access needed
//     mask byte is 0xFF      -> plain masked write via DQM
//     anything else          -> read the word, merge, write it back
//
// The all-zero case is skipped entirely rather than issued as a no-op write,
// which matters because the 68000 hammers this region -- it is how the game
// draws.
//
//----------------------------------------------------------------------------
// WHY THE PIXELS LIVE IN SDRAM AND HOW SCANOUT AFFORDS IT
//
// 4,194,304 bits against 2,296,344 free on the device. It cannot be block
// RAM. Scanning it out is 320 words x 240 lines x 60Hz = 4.61M reads/s
// against 6.86M/s total for a single-access controller at 48MHz -- 67% of
// the whole memory system for the playfield alone.
//
// rtl/sdram.sv now does page-mode bursts, MEASURED at 2.00 clocks/word
// against 8.00 for single accesses (sim/tb_sdram_burst.sv, test 4). A line
// is 41 bursts of 8 = 656 clocks out of the 3051 clk_sys a 424-pixel line
// takes, i.e. ~21%, leaving the rest for the 68000 and the sprite fetch.
//
// The bitmap sits in SDRAM BANK 1 (word base 0x400000 = byte 0x800000),
// clear of the four ROM regions which all live in bank 0. With
// LINEAR_MAP = 1 the controller maps col = addr[9:1], so ONE bitmap row of
// 512 pixels is exactly ONE SDRAM row -- a whole scanline is fetched
// without a single row change. That is not a coincidence to be tidied
// away; it is why the burst is cheap.
//============================================================================

module volfied_bitmap #(
	// Word base of the bitmap in the SDRAM chip. Must be 512-word aligned so
	// that a bitmap row maps onto exactly one SDRAM row (see header).
	parameter [24:1] VRAM_BASE = 24'h400000,

	// Raster geometry. Volfied's visible area is MAME's
	//     set_size(320, 256); set_visarea(0, 319, 8, 247)
	// i.e. 320x240 visible starting at bitmap row 8.
	parameter int    H_VISIBLE = 320,
	parameter int    V_VISIBLE = 240,
	parameter int    V_TOTAL   = 263,
	parameter [8:0]  Y_OFFSET  = 9'd8,

	// Words prefetched per line. 328 = 41 bursts of 8, which covers screen
	// columns 0..319 AFTER the +1 offset below, rounded up to a burst
	// boundary. Bursts must start 8-aligned or the controller's column walk
	// can leave the row.
	parameter int    FETCH_WORDS = 328
)
(
	input             clk_sys,
	input             reset,

	// DEBUG: force display to page 0 regardless of video_ctrl[0]
	// Quartus 17 rejects defaults on input ports — parent must drive this.
	input             dbg_force_page0,

	//---- 68000 side ------------------------------------------------------
	input             vram_cs,     // 0x400000-0x47FFFF
	input             vmask_cs,    // 0x600000
	input             vctrl_cs,    // 0xD00000
	input      [18:1] cpu_addr,    // word offset inside the 512KB window
	input      [15:0] cpu_din,
	output     [15:0] cpu_dout,
	input             cpu_uds,     // byte lane strobes, already qualified
	input             cpu_lds,
	input             cpu_wr,
	// Level, and it covers the VRAM WINDOW ONLY. Rises when the access is
	// complete; the bus decoder turns it into DTACK. A read is complete when
	// data is latched, a write when the last SDRAM access of it has been
	// acknowledged (two, for a read-modify-write). Accesses to vmask_cs /
	// vctrl_cs need no wait state and must not be gated on this.
	output            cpu_ready,

	//---- SDRAM: 68000 VRAM channel (single accesses, read AND write) ------
	output reg [24:1] vram_addr,
	output reg [15:0] vram_din,
	input      [15:0] vram_dout,
	output reg        vram_wrl,
	output reg        vram_wrh,
	output reg        vram_req,
	input             vram_ack,

	//---- SDRAM: scanout channel (burst reads, port 3) ---------------------
	output reg [24:1] sc_addr,
	output reg  [3:0] sc_len,
	output reg        sc_req,
	input             sc_ack,
	input      [15:0] burst_dout,
	input             burst_dout_valid,

	//---- video -----------------------------------------------------------
	input             ce_pix,
	input       [8:0] hpos,        // raw counter, 0..H_TOTAL-1
	input       [8:0] vpos,        // raw counter, 0..V_TOTAL-1
	output     [11:0] pix_idx,     // palette index, 0x000-0xFFF

	// 0xD00000 read data. Separate from cpu_dout because it is a register
	// read that completes with no memory access at all -- the bus decoder
	// muxes it and DTACKs immediately, without waiting on cpu_ready.
	output     [15:0] vctrl_dout
);

//============================================================================
// Registers
//============================================================================

// 0x600000. Power-up value is not specified by the driver; MAME's
// video_start() clears it, so a boot before the game writes the register
// masks every write. Matching MAME exactly rather than guessing 0xFFFF.
reg [15:0] video_mask;

// 0xD00000 bit 0 selects which of the two 256x512 pages is DISPLAYED.
//     if (m_video_ctrl & 1) p += 0x20000;      // 0x20000 WORDS
reg [15:0] video_ctrl;

always @(posedge clk_sys) begin
	if (reset) begin
		video_mask <= 16'h0000;
		video_ctrl <= 16'h0000;
	end else begin
		// Both are 16-bit registers written with COMBINE_DATA in MAME, so
		// they honour the byte lanes.
		if (vmask_cs && cpu_wr) begin
			if (cpu_uds) video_mask[15:8] <= cpu_din[15:8];
			if (cpu_lds) video_mask[7:0]  <= cpu_din[7:0];
		end
		if (vctrl_cs && cpu_wr) begin
			if (cpu_uds) video_ctrl[15:8] <= cpu_din[15:8];
			if (cpu_lds) video_ctrl[7:0]  <= cpu_din[7:0];
		end
	end
end

wire disp_page = video_ctrl[0];

//============================================================================
// 68000 read/write path
//============================================================================

// mem_mask as the 68000 presents it, then ANDed with the game's mask,
// exactly as video_ram_w does.
wire [15:0] mem_mask = {{8{cpu_uds}}, {8{cpu_lds}}};
wire [15:0] eff_mask = mem_mask & video_mask;

wire hi_full = (eff_mask[15:8] == 8'hFF);
wire hi_none = (eff_mask[15:8] == 8'h00);
wire lo_full = (eff_mask[7:0]  == 8'hFF);
wire lo_none = (eff_mask[7:0]  == 8'h00);

wire mask_none = hi_none & lo_none;                       // write does nothing
wire need_rmw  = ~mask_none & ~((hi_full | hi_none) & (lo_full | lo_none));

// A CPU access starts on the RISING edge of its chip select and is
// remembered, for the same reason sdram_arbiter.sv remembers one: the
// select stays high for the whole 68000 bus cycle, so a request dropped
// because the engine was busy would never see a second edge and the CPU
// would stall inside a bus cycle it can never finish.
// Qualified with the DATA STROBES, not just the select. On a 68000 write,
// UDS/LDS assert in S4 -- one clock AFTER AS and the address decode -- so an
// edge taken from vram_cs alone latches eff_mask while mem_mask is still 0.
// Every write then looked fully masked, retired to C_DONE with no SDRAM
// access, and stored nothing; reads were unaffected because the read path
// never consults the mask. That asymmetry is what failed the boot RAM test:
// 178,046 write starts, 178,046 of them mask_none, uds/lds high on exactly
// none of them.
//
// Using (uds|lds) makes the edge mark the start of the DATA phase, which is
// when the mask is actually valid, and is a no-op for reads because there
// UDS/LDS assert together with AS.
wire vram_active  = vram_cs & (cpu_uds | cpu_lds);
reg  vram_cs_d;
wire vram_cs_rise = vram_active & ~vram_cs_d;
always @(posedge clk_sys) vram_cs_d <= vram_active;

localparam C_IDLE     = 3'd0;
localparam C_READ     = 3'd1;   // plain read, or the R of a read-modify-write
localparam C_READ_W   = 3'd2;
localparam C_WRITE    = 3'd3;
localparam C_WRITE_W  = 3'd4;
localparam C_DONE     = 3'd5;

reg  [2:0] cstate;
reg        c_is_write;
reg        c_rmw;
reg [18:1] c_addr;
reg [15:0] c_wdata;
reg [15:0] c_rdata;
reg [15:0] c_effmask;
reg        c_hi_full, c_lo_full;

assign cpu_dout  = c_rdata;
assign cpu_ready = (cstate == C_DONE);

// The page the CPU addresses is part of cpu_addr (bit 18 selects the second
// 0x20000-word page), so no page substitution happens here -- the 68000 sees
// the whole 512KB flat, and video_ctrl only affects what is DISPLAYED.
wire [24:1] cpu_sdram_addr = VRAM_BASE + {6'd0, c_addr};

always @(posedge clk_sys) begin
	if (reset) begin
		cstate   <= C_IDLE;
		vram_req <= 1'b0;
		vram_wrl <= 1'b0;
		vram_wrh <= 1'b0;
	end else begin
		case (cstate)
		C_IDLE: begin
			if (vram_cs_rise) begin
				c_addr    <= cpu_addr;
				c_wdata   <= cpu_din;
				c_effmask <= eff_mask;
				c_hi_full <= hi_full;
				c_lo_full <= lo_full;
				c_is_write<= cpu_wr;
				c_rmw     <= cpu_wr & need_rmw;
				if (cpu_wr && mask_none) begin
					// Fully masked write: the driver's COMBINE_DATA changes
					// nothing, so neither do we. Costs no SDRAM access at
					// all, which is worth having on the region the game
					// writes hardest.
					cstate <= C_DONE;
				end else if (cpu_wr && !need_rmw) begin
					cstate <= C_WRITE;
				end else begin
					// A read, or the read half of a read-modify-write.
					cstate <= C_READ;
				end
			end
		end

		C_READ: begin
			vram_addr <= cpu_sdram_addr;
			vram_wrl  <= 1'b0;
			vram_wrh  <= 1'b0;
			vram_req  <= ~vram_req;
			cstate    <= C_READ_W;
		end

		C_READ_W: begin
			if (vram_ack == vram_req) begin
				// Latch HERE. rtl/sdram.sv has one shared dout register for
				// ports 0-2, so vram_dout stops being ours the moment the
				// controller services any other port -- about 7 clocks
				// later. The same trap sdram_arbiter.sv documents.
				c_rdata <= vram_dout;
				cstate  <= c_rmw ? C_WRITE : C_DONE;
			end
		end

		C_WRITE: begin
			vram_addr <= cpu_sdram_addr;
			if (c_rmw) begin
				// Merge under the BIT mask: bits the mask clears keep their
				// old value. Both lanes are written back because the merged
				// word differs from memory in at most the masked bits.
				vram_din <= (c_rdata & ~c_effmask) | (c_wdata & c_effmask);
				vram_wrh <= 1'b1;
				vram_wrl <= 1'b1;
			end else begin
				vram_din <= c_wdata;
				vram_wrh <= c_hi_full;
				vram_wrl <= c_lo_full;
			end
			vram_req <= ~vram_req;
			cstate   <= C_WRITE_W;
		end

		C_WRITE_W: begin
			if (vram_ack == vram_req) begin
				vram_wrl <= 1'b0;
				vram_wrh <= 1'b0;
				cstate   <= C_DONE;
			end
		end

		C_DONE: begin
			// Hold ready until the 68000 ends its bus cycle, then release.
			// Falling with cs is what keeps the NEXT bus cycle from seeing a
			// stale ready and latching this cycle's data -- the defect
			// sdram_arbiter.sv's cpu_done comment describes at length.
			if (!vram_cs) cstate <= C_IDLE;
		end

		default: cstate <= C_IDLE;
		endcase
	end
end

//============================================================================
// Scanout
//============================================================================
//
// One line buffer pair. 512 words each so the write index needs no compare,
// 2 x 512 x 16 = 16,384 bits = 2 M10K blocks.
//
// Written by the prefetch, read by the display, and the two sides use
// OPPOSITE halves selected by buf_sel, swapping once per line.
(* ramstyle = "M10K" *) reg [15:0] linebuf [0:1023];

reg        buf_sel;        // half currently being DISPLAYED
reg [15:0] lb_q;
reg        fetching;
reg  [8:0] fetch_row;      // bitmap row being fetched

// THE DISPLAYED PAGE IS LATCHED ONCE PER FRAME, NOT ONCE PER LINE.
//
// MAME reads it exactly once for the whole picture:
//
//     void volfied_state::refresh_pixel_layer(bitmap_ind16 &bitmap)
//     {
//         uint16_t *p = m_video_ram.target();
//         if (m_video_ctrl & 1) p += 0x20000;      // ONCE, before the y loop
//         for (int y = 0; ...)
//     }
//
// This used to sample video_ctrl[0] at every line_start. That is not a
// harmless difference: the bitmap is DOUBLE-BUFFERED and the game flips the
// page while drawing, so a flip landing mid-frame switched the source page
// part-way down the picture and the rest of that frame came from the other
// buffer. On screen that is a tear, and because the level-end sequence draws
// and flips continuously it tears on nearly every frame -- KNOWN_ISSUES V-8,
// "level-end score tally: vertical glitching across the screen".
//
// Latched on the frame's LAST line rather than at the start of VBlank, because
// that is the line on which the prefetch for display line 0 is issued. Doing
// it there means anything the VBlank handler writes (lines 240..261) is still
// picked up for the very next frame, so the correction costs no latency.
reg        frame_page;

// TWO separate counters, deliberately.
//
// issue_idx is the offset of the NEXT burst to request; capture_idx is where
// the NEXT streamed beat is stored. They cannot be one counter: the
// controller toggles its ack ON the last beat of a burst, so the cycle that
// says "burst finished, issue the next one" is the SAME cycle that carries
// the final beat. A single counter is still one short at that instant, and
// every burst after the first would be issued one word too low -- a
// one-pixel horizontal smear that repeats every 8 pixels and looks like a
// gfx-ROM problem rather than an address one.
reg  [8:0] issue_idx;
reg  [8:0] capture_idx;

// Start of line. hpos returns to 0 once per line; a rising edge on
// (hpos == 0) is one pulse per line regardless of ce_pix's fractional rate.
reg  at_line_start_d;
wire at_line_start = (hpos == 9'd0);
wire line_start    = at_line_start & ~at_line_start_d;
always @(posedge clk_sys) at_line_start_d <= at_line_start;

// The line whose data must be ready NEXT.
wire [8:0] next_vpos = (vpos == V_TOTAL[8:0] - 9'd1) ? 9'd0 : (vpos + 9'd1);
wire       next_is_visible = (next_vpos < V_VISIBLE[8:0]);
wire [8:0] next_row  = next_vpos + Y_OFFSET;

// The line_start on which the prefetch for display line 0 is issued -- see the
// frame_page comment above.
wire frame_start = line_start & (vpos == V_TOTAL[8:0] - 9'd1);

// Word address of the first word of a bitmap row:
//     page * 0x20000 + row * 512
// (page stride is 0x20000 WORDS -- MAME's `p += 0x20000` is pointer
// arithmetic on a uint16_t*, not a byte offset.)
//
// frame_page, not a per-line sample. frame_page is written on the frame_start
// cycle and bursts only ever issue in the `else if` branch below -- i.e. never
// on a line_start cycle -- so the new value is always in place before the
// first burst of the frame is addressed.
wire [24:1] row_base = VRAM_BASE + {6'd0, frame_page, fetch_row[7:0], 9'd0};

// ABANDONED-BURST DRAIN.
//
// line_start resets capture_idx to 0 and starts a new line unconditionally --
// deliberately, so an overrunning line costs only the pixels that did not fit
// rather than stalling the raster. But the controller streams a burst's beats
// for as long as it takes, and it toggles sc_ack on the LAST beat, so if the
// previous line's final burst is still in flight at line_start its remaining
// beats arrive AFTER capture_idx has been zeroed.
//
// Without a guard those stale beats land at indices 0..k of the new line's
// buffer and the line's own first burst then captures from k+1 -- so the whole
// scanline shifts by up to 8 pixels AND its left edge holds the previous
// line's right edge. A shifted line is far worse than a truncated one: it is
// visible on every pixel of the line instead of the tail few.
//
// Draining discards exactly the beats belonging to the burst that was already
// in flight, then starts the new line cleanly from index 0.
wire burst_inflight = (sc_ack != sc_req);
reg  drain;
// Combinational so the guard is live on the line_start cycle itself, one clock
// before the `drain` register catches up.
wire drain_now = drain | (line_start & burst_inflight);

always @(posedge clk_sys) begin
	if (reset) begin
		fetching    <= 1'b0;
		issue_idx   <= 9'd0;
		capture_idx <= 9'd0;
		buf_sel     <= 1'b0;
		sc_req      <= 1'b0;
		sc_len      <= 4'd8;
		drain       <= 1'b0;
		frame_page  <= 1'b0;
	end else begin
		if (line_start) begin
			// Swap: whatever was just fetched becomes the displayed half.
			buf_sel     <= ~buf_sel;
			issue_idx   <= 9'd0;
			capture_idx <= 9'd0;
			// Only fetch for lines that will actually be shown. Blanking
			// lines would otherwise burn ~656 clocks of memory bandwidth
			// each on pixels nobody sees.
			fetching   <= next_is_visible;
			fetch_row  <= next_row;
			// Hold off issuing until any burst left over from the previous
			// line has finished streaming -- see the drain comment above.
			drain      <= burst_inflight;
			// Once per frame, matching refresh_pixel_layer's single read of
			// video_ctrl. See the frame_page declaration.
			if (frame_start) frame_page <= dbg_force_page0 ? 1'b0 : disp_page;
		end
		else if (drain) begin
			// sc_ack toggles ON the abandoned burst's last beat, so this
			// clears on the same cycle that beat is discarded below.
			if (!burst_inflight) drain <= 1'b0;
		end
		else if (fetching && (sc_ack == sc_req)) begin
			// Previous burst retired (or none issued yet): issue the next.
			if (issue_idx >= FETCH_WORDS[8:0]) begin
				fetching <= 1'b0;
			end else begin
				sc_addr   <= row_base + {15'd0, issue_idx};
				sc_len    <= 4'd8;
				sc_req    <= ~sc_req;
				issue_idx <= issue_idx + 9'd8;
			end
		end

		// Capture every beat as it streams past, independently of issue.
		if (burst_dout_valid && !drain_now) capture_idx <= capture_idx + 9'd1;
	end
end

// Line buffer, written by the prefetch into the half NOT being displayed and
// read by the display from the half that is.
//
// BOTH PORTS IN ONE always BLOCK. That is the template Quartus recognises as
// a simple dual-port M10K; split across two blocks it can fall back to
// registers, which for 16,384 bits is ~16k flip-flops and would not fit
// alongside the rest of the core. (Same lesson as the C-chip ROMs in
// rbisland_cchip.sv, which cost ~98,000 flip-flops before they were
// registered.)
//
// The read is addressed one pixel to the right, which is MAME's
//     for (x = 1; x < width + 1; x++)  bitmap.pix(y, x - 1) = colour(p[x]);
//     // "Hmm, 1 pixel offset is needed to align properly with sprites"
// so screen column c shows VRAM word c+1. hpos only changes on ce_pix and
// there are ~7 clk_sys per pixel, so this registered read settles long
// before the pixel is consumed.
always @(posedge clk_sys) begin
	// !drain_now: beats belonging to a burst abandoned by the previous line
	// must not be stored, or the line shifts. See the drain comment above.
	if (burst_dout_valid && !drain_now) linebuf[{~buf_sel, capture_idx}] <= burst_dout;
	lb_q <= linebuf[{buf_sel, hpos + 9'd1}];
end

//============================================================================
// Pixel decode -- transcribed from refresh_pixel_layer()
//
//     int color = (p[x] << 2) & 0x700;
//     if (p[x] & 0x8000) {
//         color |= 0x800 | ((p[x] >> 9) & 0xf);
//         if (p[x] & 0x2000) color &= ~0xf;    // hack
//     } else
//         color |= p[x] & 0xf;
//
// (p << 2) & 0x700 takes result bits 10:8 from source bits 8:6, which is the
// "palette index bits #8 to #A" line of the driver's own format comment.
// Bits 7:4 of the index are never set by any path.
//============================================================================
wire [15:0] px = lb_q;

assign pix_idx[11]   = px[15];                 // 0x800, the "image B" select
assign pix_idx[10:8] = px[8:6];                // (p << 2) & 0x700
assign pix_idx[7:4]  = 4'd0;
assign pix_idx[3:0]  = px[15] ? (px[13] ? 4'd0     // the &= ~0xf "hack"
                                        : px[12:9])  // image B
                              : px[3:0];             // image A

//============================================================================
// video_ctrl READ. Constant 0x60 -- see CORRECTION 2 in the header.
//
//     uint16_t volfied_state::video_ctrl_r()  { ... return 0x60; }
//
// The game reads this during VBI and stores it for later use. It is NOT a
// readback of what was written to 0xD00000, and it is not the page bit.
//============================================================================
assign vctrl_dout = 16'h0060;

endmodule
