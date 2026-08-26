//============================================================================
// pc090oj_renderer.sv - PC090OJ sprite pixel renderer
//
// Format confirmed directly from src/mame/taito/pc090oj.cpp's executable
// code (draw_sprites()), not the RAINE-derived ASCII comment table at
// the top of that file, which disagrees with the code on which bit is
// X-flip vs Y-flip -- the code is what real hardware behavior traces
// to, so it's the source of truth here:
//   word0: bit15=Yflip, bit14=Xflip, bits3:0=color (4-bit, ORed with
//          sprite_colbank from sprite_ctrl to form the 7-bit palette bank)
//   word1: bits8:0 = Y position (signed: >0x140 means negative, wraps by 0x200)
//   word2: bits12:0 = tile code
//   word3: bits8:0 = X position (same signed wrap)
//   4 words/sprite, 256 sprites, word offset 0xdff = flip-screen control
//   (bit0) -- separate from any single sprite's own data.
// Confirmed from rbisland_state::colpri_cb (src/mame/taito/rbisland.cpp):
// sprite_colbank = (sprite_ctrl & 0xe0) >> 1; pri_mask is a fixed 0xfc,
// which (see doc/rainbow_islands_notes.md) works out to sprites always
// drawing over both BG and FG for this game -- so this renderer doesn't
// need a priority buffer, just "sprite pixel present" OR "show BG/FG".
//
// Double-buffered per-line renderer. All 256 sprites are scanned every line
// using single-cycle sprite-RAM reads (all 4 words read unconditionally
// before the overlap test); only sprites crossing the target line pay for a
// gfx ROM fetch.
//
// PER-LINE BUDGET. A line is ~3051 clk_sys cycles (424 pixels at 48/6.6716).
// ~1024 go on the sprite scan (256 sprites x 4 cycles for the Y-first early
// reject). Each drawn sprite then costs ~22 cycles plus its tile-row fetch,
// which is issued as one burst request (gfx_rd_burst): the loader runs the
// four consecutive accesses back to back and reports once, ~38 cycles when
// SDRAM is quiet. That leaves ~2027 cycles, or ~33 sprites a line. See
// rtl/gfx_rom_loader.sv -- this is a handshake optimisation, not an SDRAM
// burst; rtl/sdram.sv holds only one access in flight.
//
// The fixed overhead used to be 1344, not 1024: a 320-cycle sweep cleared the
// line buffer's valid flags. Those flags are now flip-flops (valid0/valid1)
// and clear in ONE cycle, which is worth ~5 more sprites a line -- see
// KNOWN_ISSUES V-11 in Documents/Volfied_Schematics.md.
//
// THE FETCH IS THE VARIABLE, AND IT IS NOT UNDER THIS MODULE'S CONTROL. The
// ~38-cycle figure holds only while SDRAM is uncontended. Volfied's playfield
// is a bitmap the 68000 read-modify-writes, so a level-end score tally or a
// screenful of explosions floods the same memory; scanout has strict priority
// and the CPU has a starvation promotion, so the port that gets squeezed is
// this one. If the fetch doubles to ~76 the budget halves and the renderer
// starts dropping the highest sprite indices mid-scene. Reducing the fixed
// overhead widens the margin; it does not remove that dependency.
//
// There is no explicit sprite cap. The fetch restarts every line, so
// exceeding the budget costs only the sprites that did not fit, and since
// the scan runs 0..255 in priority order those are the lowest priority.
// That is how the real PC090OJ degrades.
//============================================================================

module pc090oj_renderer #(
	parameter [9:0] H_LAST = 10'd423,  // = video.sv H_TOTAL-1 (424)

	// COLOUR BANK WIDTH. The two boards in this family compute the sprite
	// colour bank differently, and using Rainbow's on Volfied puts every
	// sprite in the wrong 16-colour group:
	//
	//   rbisland.cpp: sprite_colbank = (sprite_ctrl & 0xe0) >> 1;        7 bits
	//   volfied.cpp:  sprite_colbank = 0x100 | ((sprite_ctrl & 0x3c)<<2) 9 bits
	//
	// With the 4 pixel bits that makes the palette index 11 bits for Rainbow
	// and 13 for Volfied. pixel_pal_addr is always 13 bits wide; a Rainbow
	// build simply leaves the top two at zero, so the port does not change
	// shape per game and the caller slices what it needs.
	parameter int COLBANK_W = 7,

	// First visible raster line, in the same space sprite Y coordinates use.
	// MUST match pc080sn_layer_renderer.sv's Y_OFFSET or the sprite layer and
	// the tilemap layers will not sit on the same rows. MAME's visarea for this
	// game is 16..239.
	parameter [8:0] Y_OFFSET = 9'd16,

	// LAST raster line of the FRAME -- video.sv's V_TOTAL-1, NOT the last
	// VISIBLE line. This is the line during which the buffer for display line 0
	// is prepared, so it is the one line whose target must wrap back to
	// Y_OFFSET instead of advancing. See the target_line assignment below for
	// what using the wrong constant does.
	parameter [8:0] V_LAST = 9'd262
)
(
	input         clk_sys,
	input         reset,

	input   [9:0] hc,
	input   [9:0] vc,

	input  [15:0] sprite_ctrl,   // pc090oj_sprite_ctrl (rbisland_top.sv)
	input         ctrl_flip,     // word 0xdff bit0

	output reg [12:0] sp_rd_addr,
	input      [15:0] sp_rd_dout,

	output reg        gfx_rd_req,
	output reg [23:1] gfx_rd_addr,
	input             gfx_rd_ready,
	input      [15:0] gfx_rd_dout,
	// BURST fetch of the tile row. One request, four consecutive words back.
	// See the header note and rtl/gfx_rom_loader.sv.
	output            gfx_rd_burst,
	input      [63:0] gfx_rd_dout4,

	output            pixel_valid,
	output     [12:0] pixel_pal_addr
);

localparam H_VISIBLE = 320;

// Line buffers as BLOCK RAM -- see pc080sn_layer_renderer.sv's
// equivalent comment for the full rationale. One write port, registered read.
// Width follows COLBANK_W: 7 + 4 = 11 for Rainbow, 9 + 4 = 13 for Volfied.
//
// THE VALID FLAG IS NOT IN HERE. It used to be packed in as an MSB, which
// meant starting a line required walking all 320 locations to zero it -- 320
// of the line's 3051 cycles, better than 10%, spent before the first sprite
// was even looked at. See the `valid0/valid1` vectors below: the flags are
// flip-flops so the whole set clears in a single cycle, and the pixel data
// left behind is simply never read while its flag is low.
localparam int PAL_W = COLBANK_W + 4;
localparam int LB_W  = PAL_W;
reg [LB_W-1:0] linebuf0 [0:319];
reg [LB_W-1:0] linebuf1 [0:319];
reg [LB_W-1:0] q0, q1;
reg        disp_buf;

reg        lb_we;
reg [8:0]  lb_addr;
reg [LB_W-1:0] lb_data;

// hc runs to H_LAST (423) but the buffers are 320 deep. The old code indexed
// them with the raw hc during blanking, which is out of range; harmless only
// because the result was blanked downstream. The valid vectors below are
// PACKED, where an out-of-range index is a hard 'x in simulation, so clamp
// once here and use it for all four reads.
wire [8:0] rd_x = (hc < 10'd320) ? hc[8:0] : 9'd0;

always @(posedge clk_sys) begin
	if (lb_we &&  disp_buf) linebuf0[lb_addr] <= lb_data;
	q0 <= linebuf0[rd_x];
end
always @(posedge clk_sys) begin
	if (lb_we && !disp_buf) linebuf1[lb_addr] <= lb_data;
	q1 <= linebuf1[rd_x];
end

// Zero-extended to the fixed 13-bit port. For COLBANK_W = 7 the top two
// bits are constant 0 and Quartus folds them away.
assign pixel_pal_addr = disp_buf ? {{(13-PAL_W){1'b0}}, q1[PAL_W-1:0]}
                                 : {{(13-PAL_W){1'b0}}, q0[PAL_W-1:0]};

// Colour bank, from each game's colpri callback. The concatenations below
// already place the bits correctly -- no further shift is needed.
//   Rainbow: (ctrl & 0xe0) >> 1             == ctrl[7:5] at positions 6,5,4
//   Volfied: 0x100 | ((ctrl & 0x3c) << 2)   == bit 8 set, ctrl[5:2] at 7..4
wire [COLBANK_W-1:0] sprite_colbank = (COLBANK_W == 9)
        ? {1'b1, sprite_ctrl[5:2], 4'd0}
        : {sprite_ctrl[7:5], 4'd0};

reg gfx_rd_ready_d;
always @(posedge clk_sys) gfx_rd_ready_d <= gfx_rd_ready;
wire gfx_rd_ready_re = gfx_rd_ready & ~gfx_rd_ready_d;

// H_LAST must track video.sv's H_TOTAL-1; it is a parameter so the coupling
// stays explicit.
reg hc_was_last;
always @(posedge clk_sys) hc_was_last <= (hc == H_LAST);
wire swap_now = (hc == H_LAST) && !hc_was_last;

// Fetch starts at line_start (hc==0, the cycle after the swap) so it gets
// nearly the whole line's budget before the next swap displays its result.
// Triggering it from swap_now instead would leave almost no time.
reg hc_was_zero;
always @(posedge clk_sys) hc_was_zero <= (hc == 10'd0);
wire line_start = (hc == 10'd0) && !hc_was_zero;

// --------------------------------------------------------------------
// PARTIAL-TILE GUARD (Volfied tally vertical black lines through text)
//
// FS_WRITE emits one pixel per clock for 16 clocks. If the line ends
// (swap_now) mid-sprite, the back buffer keeps only the left part of the
// tile. Under ROT270 those missing columns become vertical black streaks
// through score/UI glyphs (KNOWN_ISSUES V-8).
//
// Rule: never ENTER FS_WRITE unless all 16 write cycles fit before H_LAST.
// If already writing and time runs out, stop and do not leave a half tile
// (we only enter when there is room, so this is belt-and-suspenders).
// Skipping a sprite entirely is correct: low-priority sprites are the ones
// that run late; first-wins already prefers low indices.
// --------------------------------------------------------------------
wire [9:0] clocks_to_swap = (hc < H_LAST) ? (H_LAST - hc) : 10'd0;
wire       can_finish_16  = (clocks_to_swap >= 10'd16);

reg [8:0] sp_i;

//------------------------------------------------------------------------
// SPRITE PRIORITY: LOW INDEX WINS
//
// pc090oj.cpp's header states the chip's rule -- "First sprite has *highest*
// priority" -- so sprite 0 draws in front of sprite 255. MAME's priority
// path (the one this game takes, via rbisland.cpp's colpri callback)
// iterates forward with an overwriting blit, which makes the highest index
// win instead; its non-priority path iterates backwards and gets it right.
//
// Hardware settles it: the lives counter and crystal inventory are sprites 0
// and 1 (Y=224, X=0 and 16) and belong in front of everything.
//
// Implemented by scanning 0..255 and keeping the FIRST sprite to claim each
// pixel. That also gives the right degradation -- when the per-line budget
// runs out the sprites lost are the highest indices, i.e. the ones furthest
// back.
//
// valid0/valid1 are 320 flip-flops each rather than block RAM, and they carry
// BOTH jobs: "a sprite already claimed this pixel this line" (the first-wins
// priority rule) and "this pixel is a sprite pixel at all" (what the display
// side needs). They were always the same fact; keeping the second copy in the
// line buffer's MSB is what forced the 320-cycle clear.
//
// A read-modify-write against the line buffer would need another read port and
// a wait state per pixel, so the claim bits could never have lived there
// anyway -- the display copy is the one that moved.
//
// Indexed by disp_buf exactly as the line buffers are: writes go to the buffer
// NOT being displayed. The clear at line_start happens one cycle after the
// swap at hc == H_LAST, so disp_buf is already settled and the vector being
// zeroed is the back one.
reg [H_VISIBLE-1:0] valid0, valid1;
wire [H_VISIBLE-1:0] valid_bk = disp_buf ? valid0 : valid1;

reg v0_q, v1_q;
always @(posedge clk_sys) begin
	v0_q <= valid0[rd_x];
	v1_q <= valid1[rd_x];
end
// Same one-cycle latency as q0/q1, so flag and pixel stay in step.
assign pixel_valid = disp_buf ? v1_q : v0_q;

reg [4:0] fstate;
// Is a gfx read in flight? Needed only because a line may now be abandoned
// mid-fetch -- see the restart logic in the state machine.
reg       req_outstanding = 1'b0;
localparam FS_IDLE      = 5'd0;
localparam FS_DRAIN     = 5'd20;
// State 13 was FS_CLEAR, the 320-cycle line-buffer sweep. Retired, not
// renumbered, so anything still referring to it fails loudly.
// Sprite-RAM reads are now REGISTERED (see rbisland_top.sv: the
// combinational version forced 256 LABs of LUT-RAM). That costs a
// wait state per read, so rather than blindly reading all 4 words of
// every sprite, the scan now reads the Y word FIRST and skips the
// other three entirely for sprites that don't intersect this line.
// Non-overlapping sprites cost 3 cycles instead of the old 5, so the
// per-line sprite budget actually IMPROVES despite the added latency.
localparam FS_Y_ADDR    = 5'd1;   // Y address issued, wait for BRAM
localparam FS_Y_CAP     = 5'd2;   // capture Y, test overlap
localparam FS_W0        = 5'd3;
localparam FS_W1        = 5'd4;
localparam FS_W2        = 5'd14;
localparam FS_W3        = 5'd15;
localparam FS_W0_W      = 5'd16;
localparam FS_W2_W      = 5'd17;
localparam FS_W3_W      = 5'd18;
localparam FS_DECIDE    = 5'd5;
localparam FS_GFX_START = 5'd6;
// One wait state now, not four: the loader does the four consecutive reads
// internally and reports once. States 8/9/10 (the old FS_GFX1/2/3_WAIT) are
// retired rather than renumbered, so a stale waveform or an old .do script
// referring to them fails loudly instead of landing on a live state.
localparam FS_GFX_WAIT  = 5'd7;
localparam FS_WRITE     = 5'd11;
localparam FS_NEXT      = 5'd12;

// Every gfx request this module makes is a 4-word tile row, so the burst
// input is simply tied on. It is a port on the loader rather than a
// parameter because the TILE loader instance shares that module and must
// keep single-word behaviour.
assign gfx_rd_burst = 1'b1;

reg        fetching;
reg [8:0]  target_line;
reg [15:0] raw_w0, raw_w1, raw_w2, raw_w3;

// final_sx/final_xflip are consumed by FS_WRITE (a later state), so they
// must be registered. There is deliberately no final_sy/final_yflip: the
// row calculation below uses the local combinational `sy`/`yfl` in the same
// cycle they are computed, and registering them would be a cycle too late.
reg signed [9:0] final_sx;
reg        final_xflip;
reg [3:0]  row_in_sprite;
// gfx_w0/gfx_w1/gfx_w2 are gone with the four-state fetch: the loader now
// returns the whole row at once, so there is nothing to accumulate between
// wait states. Removed rather than left dangling -- Quartus flags
// assigned-but-never-read, and in this file it has been right every time.
reg [3:0]  px [0:15];

// wr_k serializes the per-sprite pixel writes: ONE line-buffer write
// per cycle instead of all 16 at once. See pc080sn_layer_renderer.sv's
// equivalent comment -- the parallel form was the single biggest
// contributor to Quartus reporting 428,346 logic cells (~4x the
// DE10-nano's capacity), and it's worse here than in the tilemap
// renderer because 16 simultaneous variable-index writes need 16
// comparators + a 16:1 input mux per buffer location.
reg [4:0] wr_k;
reg [3:0] wr_px;
reg signed [9:0] dest_index;
reg signed [9:0] ry, rx, sy, sx;
reg yfl, xfl;
reg signed [9:0] line_off;
reg signed [9:0] ry_e, sy_e, loff_e;   // early-reject temporaries

// ---- pure functions on already-stable registers (used only in FS_DECIDE) ----
// Sign-unwrap a 9-bit sprite coordinate.
//
// The threshold is 0x140, NOT 0x100. Verified verbatim from
// pc090oj_device::draw_sprites:
//
//     if (x > 0x140) x -= 0x200;
//     if (y > 0x140) y -= 0x200;
//
// A 0x100 threshold -- the natural "top bit set means negative" reading --
// is wrong: positions 0x100-0x140 (256-320) are on-screen, and wrapping them
// negative pushes those sprites off-screen where the clip discards them.
//
// 0x140 is 320, the screen width: anything beyond one screen width really is
// a wrapped negative, anything below it is just a position near the far edge.
function signed [9:0] unwrap9(input [8:0] v);
	unwrap9 = (v > 9'h140) ? ($signed({1'b0,v}) - $signed(11'sd512))
	                       : $signed({1'b0,v});
endfunction

always @(posedge clk_sys) begin
	if (reset) begin
		fstate      <= FS_IDLE;
		fetching    <= 1'b0;
		disp_buf    <= 1'b0;
		gfx_rd_req  <= 1'b0;
		req_outstanding <= 1'b0;
		sp_rd_addr  <= 13'd0;
		gfx_rd_addr <= 23'd0;
		wr_k        <= 5'd0;
		lb_we       <= 1'b0;
		// Both vectors, not just the back one: out of reset these gate every
		// pixel the display side reads, and undefined flags over undefined
		// line-buffer contents is a screen of confetti on the first frame.
		valid0      <= {H_VISIBLE{1'b0}};
		valid1      <= {H_VISIBLE{1'b0}};
	end else begin
		lb_we <= 1'b0;   // default; FS_WRITE re-asserts it for one cycle
		if (swap_now) disp_buf <= ~disp_buf;
		if (gfx_rd_ready_re) req_outstanding <= 1'b0;

		// Every line restarts the fetch even if the previous one had not
		// finished, so an overrun costs only the sprites that did not fit --
		// the lowest priority, since the scan runs 0..255 in order. Gating on
		// !fetching instead displays a half-filled buffer and leaves the next
		// line showing content from two lines earlier, which is the horizontal
		// banding seen when the screen is busy.
		//
		// The drain matters: if a gfx read is still in flight its ready pulse
		// would otherwise arrive during the NEXT line's first read and be
		// mistaken for that read's response, fetching every word one late.
		if (line_start) begin
			// +Y_OFFSET. Sprite Y coordinates are in MAME's raster space, whose
			// visible area starts at line 16 (visarea 16..239) -- the same
			// reason pc080sn_layer_renderer.sv carries Y_OFFSET = 16. Without
			// it the sprite layer sits 16 lines off the tilemaps and anything
			// at sprite Y >= 224 (the lives counter and crystal inventory,
			// sprites 0 and 1) never draws at all.
				//
				// THE WRAP IS ON THE FRAME'S LAST LINE, NOT THE LAST VISIBLE
				// ONE. This scan fills the BACK buffer, which the swap at
				// hc == H_LAST hands to display line vc+1, so the line that
				// prepares display line 0 is vc == V_TOTAL-1 (262) -- deep
				// inside vertical blanking, not the bottom of the picture.
				//
				// This was a hardcoded 9'd223, which is Rainbow Islands' last
				// VISIBLE line (224 lines, visarea 16..239). Volfied has 240
				// visible lines, so on this board 223 is an ordinary picture
				// line and the constant broke two lines at once:
				//
				//   vc == 223  ->  target 8 instead of 232, so DISPLAY LINE 224
				//                  drew the sprites belonging to display line 0
				//   vc == 262  ->  target 271, which no sprite can occupy, so
				//                  DISPLAY LINE 0 drew no sprites at all
				//
				// ROT270 turns raster lines into display COLUMNS, so a single
				// wrong line is a full-height vertical stripe: display line 224
				// of 240 lands 16 columns in from the right-hand edge. That is
				// KNOWN_ISSUES V-9, "weird vertical line on the far right".
				//
				// Rainbow Islands has the same defect in the milder form --
				// only the vc == 262 half, costing sprites on its first visible
				// line -- because there 223 IS the last visible line.
			target_line <= (vc[8:0] == V_LAST) ? Y_OFFSET
			                                   : (vc[8:0] + 9'd1 + Y_OFFSET);
			fetching    <= 1'b1;
			wr_k        <= 5'd0;

			// The whole of the old FS_CLEAR, in one cycle. Clearing the flags
			// is enough -- stale pixel VALUES stay in the line buffer and are
			// never read, because every read is gated on its flag. (The bug
			// FS_CLEAR was added for, in sim/tb_pc090oj_renderer.sv, was
			// leftover pixels showing THROUGH; that cannot recur while the
			// flag and the value clear together, and now they are the same
			// bit.)
			if (disp_buf) valid0 <= {H_VISIBLE{1'b0}};
			else          valid1 <= {H_VISIBLE{1'b0}};

			// Scan starts immediately: low index to high, Y word first.
			sp_i       <= 9'd0;
			sp_rd_addr <= {9'd0, 2'd1};
			fstate     <= req_outstanding ? FS_DRAIN : FS_Y_ADDR;
		end else
		case (fstate)
			FS_IDLE: begin
			end

			// Swallow the abandoned read's response, then start the line. The
			// clear and the scan address were already set at line_start, so
			// there is nothing to redo here -- sp_rd_addr has simply been
			// sitting on sprite 0's Y word while we waited.
			FS_DRAIN: if (gfx_rd_ready_re) fstate <= FS_Y_ADDR;

			// --- Y-first early-reject scan ---
			FS_Y_ADDR: fstate <= FS_Y_CAP;      // BRAM latency

			FS_Y_CAP: begin
				raw_w1 <= sp_rd_dout;           // Y word
				sp_rd_addr <= {sp_i, 2'd0};     // speculatively queue word0
				fstate <= FS_W0_W;
			end

			FS_W0_W: begin
				// raw_w1 is stable now; decide whether this sprite
				// touches target_line before paying for the rest.
				ry_e = unwrap9(raw_w1[8:0]);
				sy_e = ctrl_flip ? ry_e : ($signed(10'sd256) - ry_e - 10'sd16);
				loff_e = $signed({1'b0,target_line}) - sy_e;
				if (loff_e >= 0 && loff_e < 10'sd16) begin
					fstate <= FS_W0;            // overlaps: read the rest
				end else begin
					fstate <= FS_NEXT;          // skip -- 3 cycles total
				end
			end

			FS_W0: begin
				raw_w0     <= sp_rd_dout;       // word0 (flip/colour)
				sp_rd_addr <= {sp_i, 2'd2};
				fstate     <= FS_W2_W;
			end
			FS_W2_W: fstate <= FS_W2;
			FS_W2: begin
				raw_w2     <= sp_rd_dout;       // tile code
				sp_rd_addr <= {sp_i, 2'd3};
				fstate     <= FS_W3_W;
			end
			FS_W3_W: fstate <= FS_W3;
			FS_W3: begin
				raw_w3 <= sp_rd_dout;           // X
				fstate <= FS_DECIDE;
			end

			FS_DECIDE: begin
				// All four raw words are stable registers by now (captured
				// on prior cycles) -- safe to combine freely here.
				ry = unwrap9(raw_w1[8:0]);
				rx = unwrap9(raw_w3[8:0]);
				yfl = ctrl_flip ? raw_w0[15] : ~raw_w0[15];
				xfl = ctrl_flip ? raw_w0[14] : ~raw_w0[14];
				sy = ctrl_flip ? ry : ($signed(10'sd256) - ry - 10'sd16);
				sx = ctrl_flip ? rx : ($signed(10'sd320) - rx - 10'sd16);
				final_xflip <= xfl;
				final_sx    <= sx;
				line_off = $signed({1'b0,target_line}) - sy;
				if (line_off >= 0 && line_off < 10'sd16) begin
					row_in_sprite <= yfl ? (4'd15 - line_off[3:0]) : line_off[3:0];
					fstate <= FS_GFX_START;
				end else begin
					fstate <= FS_NEXT;
				end
			end

			FS_GFX_START: begin
				// word address into sprite ROM: code*64 + row*4
				// (16x16x4bpp packed_msb = 128 bytes/tile = 64 words;
				// 8 bytes/row = 4 words)
				//
				// ONE request covers all four words of the row -- see
				// gfx_rd_burst, tied high below. Four separate requests would
				// pay the renderer/loader handshake four times over, which
				// dominates the per-line sprite budget.
				//
				// Need headroom for SDRAM latency + 16 write cycles. If the
				// line is almost over, skip this sprite rather than risk a
				// partial tile (tally text vertical bars under ROT270).
				if (clocks_to_swap < 10'd40) begin
					fstate <= FS_NEXT;
				end else begin
					gfx_rd_addr <= {raw_w2[12:0], 6'd0} + {19'd0, row_in_sprite} * 24'd4;
					gfx_rd_req  <= ~gfx_rd_req; req_outstanding <= 1'b1;
					fstate      <= FS_GFX_WAIT;
				end
			end

			// The loader raises ready ONCE, when all four words are in.
			//
			// The four consecutive words come back as {w0,w1,w2,w3} in
			// gfx_rd_dout4, MSB word first, so the pixel unpack below is the
			// same nibble order the four-state version used -- pixel 0 is the
			// high nibble of the first word. (gfx_8x8x4_packed_msb /
			// gfx_16x16x4_packed_msb, x offsets STEP16(0,4), strictly
			// sequential -- see the note in gfx_rom_loader.sv.)
			FS_GFX_WAIT: if (gfx_rd_ready_re) begin
				px[0] =gfx_rd_dout4[63:60]; px[1] =gfx_rd_dout4[59:56];
				px[2] =gfx_rd_dout4[55:52]; px[3] =gfx_rd_dout4[51:48];
				px[4] =gfx_rd_dout4[47:44]; px[5] =gfx_rd_dout4[43:40];
				px[6] =gfx_rd_dout4[39:36]; px[7] =gfx_rd_dout4[35:32];
				px[8] =gfx_rd_dout4[31:28]; px[9] =gfx_rd_dout4[27:24];
				px[10]=gfx_rd_dout4[23:20]; px[11]=gfx_rd_dout4[19:16];
				px[12]=gfx_rd_dout4[15:12]; px[13]=gfx_rd_dout4[11:8];
				px[14]=gfx_rd_dout4[7:4];   px[15]=gfx_rd_dout4[3:0];
				// Refuse a partial tile: ROT270 turns missing horizontal
				// pixels into vertical black cuts through score text.
				if (can_finish_16)
					fstate <= FS_WRITE;
				else
					fstate <= FS_NEXT;
			end

			FS_WRITE: begin
				// Entered only when can_finish_16 was true, so all 16
				// pixels fit before swap_now. Always complete the tile.
				wr_px = final_xflip ? px[4'd15 - wr_k[3:0]] : px[wr_k[3:0]];
				dest_index = final_sx + $signed({6'd0, wr_k[3:0]});
				if (dest_index >= 0 && dest_index < H_VISIBLE && wr_px != 4'd0
				    && !valid_bk[dest_index[8:0]]) begin
					lb_we   <= 1'b1;
					lb_addr <= dest_index[8:0];
					lb_data <= {sprite_colbank | {{(COLBANK_W-4){1'b0}}, raw_w0[3:0]},
					            wr_px};
					if (disp_buf) valid0[dest_index[8:0]] <= 1'b1;
					else          valid1[dest_index[8:0]] <= 1'b1;
				end
				if (wr_k != 5'd15) begin
					wr_k <= wr_k + 5'd1;
				end else begin
					wr_k   <= 5'd0;
					fstate <= FS_NEXT;
				end
			end

			FS_NEXT: begin
				if (sp_i == 9'd255) begin
					fetching <= 1'b0;
					fstate   <= FS_IDLE;
				end else begin
					sp_i       <= sp_i + 9'd1;
					sp_rd_addr <= {sp_i + 9'd1, 2'd1};  // next sprite's Y
					fstate     <= FS_Y_ADDR;
				end
			end

			default: fstate <= FS_IDLE;
		endcase
	end
end

endmodule
