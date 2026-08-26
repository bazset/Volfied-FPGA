//============================================================================
// pause_overlay.sv - paused panel
//
// Author: bazset (MiSTer FPGA Taito cores)
// USED BY (cores in this project):
//   - Volfied                            (Taito C-Chip / bitmap board)
//
// Paints a bordered panel with the core name, the build version and the
// support link while the core is paused. The PCB has no pause; this is
// entirely a core feature, drawn over the game's picture at the video
// boundary so nothing about the game's own rendering changes. The freeze
// itself is clock-enable gating in Volfied.sv -- see the `pause` inputs on
// cpu68k_wrapper, z80_sound_wrapper, ym2203_wrapper and volfied_cchip.
// Pausing is "stop the machine, keep the picture": the video timing, ce_pix
// and the renderers all keep running, so the display never loses lock.
//
//----------------------------------------------------------------------------
// VERTICAL CABINETS -- AND WHY ROTATION IS RUNTIME HERE
//
// Volfied is ROT270, so text laid out along the raster's X axis reads sideways
// to the player. The panel is therefore laid out in a rotated coordinate pair,
// the same treatment Twin Hawk's panel gets.
//
// The difference is that Twin Hawk fixes ROTATE at elaboration and this core
// cannot: Volfied's Rotation is an OSD setting with three positions, and the
// Direct Video guard in Volfied.sv FORCES it off, because Direct Video
// bypasses the very framebuffer that does the rotating. A panel hardwired to
// the rotated layout would come out sideways in exactly the mode that has no
// menu entry left to fix it. So the mapping is selected at runtime:
//
//     Rotation CCW   u = vpos                v = (H_VISIBLE-1) - hpos
//     Rotation CW    u = (V_VISIBLE-1)-vpos  v = hpos
//     Rotation Off   u = hpos                v = vpos        (+ Flip)
//
// Each is the inverse of what screen_rotate then does to the frame, read off
// its own address generator in sys/arcade_video.v rather than from the
// parameter names. The two cancel and the text comes out level.
//
// The geometry is consequently made of wires rather than localparams, since
// the usable width is V_VISIBLE rotated and H_VISIBLE not. That costs a
// handful of adders and nothing else -- and the box tests are all inside the
// pipeline below.
//
// NO EXPLICIT "in active area" GUARD IS NEEDED, and its absence is deliberate
// rather than an oversight. Every mapping above is a subtraction that
// UNDERFLOWS during blanking -- 319 - 400 wraps to 1007 in ten bits -- so a
// blanked position always lands far outside the box and fails the range test
// on its own. Adding a guard would be dead logic.
//
//----------------------------------------------------------------------------
// CELL PITCH
//
// Every glyph in the font occupies the leftmost 5 columns -- bits 2:0 of every
// row are zero -- so cells can be packed at a 6 pixel pitch and still keep one
// column of gap. 32 characters then need 192 pixels and fit the 240 pixel
// width of the rotated display, which an 8 pixel pitch would not.
//
// That is what lets the support link sit on ONE line at its exact 32
// characters. At an 8 pixel pitch it would have to be wrapped or shortened,
// and the project's rule is that the Patreon string is reproduced exactly.
//
//----------------------------------------------------------------------------
// PIPELINE
//
// Position -> divide by a non-power-of-two cell pitch -> 32:1 mux across a
// 256-bit line constant -> font ROM address does not want to be one
// combinational reach; on Twin Hawk that exact path was the critical path of
// the whole core. Split across three stages it is nothing. The cost is three
// clk_sys of latency, which against this core's 7.2 clk_sys pixel period is
// under half a pixel, and downstream samples on CE_PIXEL in any case -- so the
// panel does not move.
//============================================================================

`include "build_id.v"

module pause_overlay #(
	// RASTER active area. The module works out which way round they end up.
	parameter [9:0] H_VISIBLE = 10'd320,
	parameter [9:0] V_VISIBLE = 10'd240,

	// First VISIBLE line, in the same counter vpos uses. ZERO on this core:
	// rtl/video.sv's vpos is already picture-relative (0..239 visible, then
	// blanking), unlike Twin Hawk's, which counts from the top of the frame
	// and needs 16 here. Kept as a parameter so the difference is stated
	// rather than assumed.
	parameter [9:0] V_FIRST   = 10'd0,

	parameter [3:0] CELL_W    = 4'd6,

	// The one line that is not the same on every core. Passed in so the build
	// id reaches the panel without this file needing to know the core's name
	// prefix. EXACTLY 32 CHARACTERS -- see the note on the strings below.
	parameter [255:0] TITLE_LINE = "            VOLFIED             "
)
(
	input             clk_sys,

	input       [8:0] hpos,
	input       [8:0] vpos,

	input             pause,

	// Straight from the OSD decode in Volfied.sv, already through the Direct
	// Video guard.
	input             no_rotate,
	input             rotate_ccw,
	input             flip,

	// 1 = paint overlay_rgb instead of the game pixel at this position.
	output            overlay_on,
	output     [23:0] overlay_rgb
);

//------------------------------------------------------------------------
// Coordinate pair. Everything below works in (u,v).
//------------------------------------------------------------------------
wire [9:0] hh = {1'b0, hpos};
wire [9:0] vv = {1'b0, vpos} - V_FIRST;

wire [9:0] u = no_rotate  ? (flip ? ((H_VISIBLE - 10'd1) - hh) : hh)
             : rotate_ccw ? vv
                          : ((V_VISIBLE - 10'd1) - vv);

wire [9:0] v = no_rotate  ? (flip ? ((V_VISIBLE - 10'd1) - vv) : vv)
             : rotate_ccw ? ((H_VISIBLE - 10'd1) - hh)
                          : hh;

wire [9:0] u_size = no_rotate ? H_VISIBLE : V_VISIBLE;   // 320 or 240
wire [9:0] v_size = no_rotate ? V_VISIBLE : H_VISIBLE;   // 240 or 320

//------------------------------------------------------------------------
// Geometry: 32 columns x 8 rows of 6x8 cells, centred, with padding and a
// 2 pixel border.
//------------------------------------------------------------------------
localparam integer COLS   = 32;
localparam integer ROWS   = 8;
localparam integer TEXT_W = COLS * CELL_W;   // 192
localparam integer TEXT_H = ROWS * 8;        // 64
localparam integer PAD    = 8;
localparam integer BORDER = 2;

wire [9:0] text_x = (u_size - TEXT_W[9:0]) >> 1;   // 24 rotated, 64 not
wire [9:0] text_y = (v_size - TEXT_H[9:0]) >> 1;   // 128 rotated, 88 not

wire [9:0] box_x0 = text_x - PAD[9:0];
wire [9:0] box_x1 = text_x + TEXT_W[9:0] + PAD[9:0] - 10'd1;
wire [9:0] box_y0 = text_y - PAD[9:0];
wire [9:0] box_y1 = text_y + TEXT_H[9:0] + PAD[9:0] - 10'd1;

//------------------------------------------------------------------------
// The message. Each line is EXACTLY 32 characters.
//
// A Verilog string literal packs MSB-first, so a short string is zero padded
// on the LEFT - the text would shift right and the leading cells would index
// past the end of the font. Pad with spaces to the full width instead.
//
// BUILD_DATE is written by sys/build_id.tcl at compile time, so the panel
// always names the exact RBF that is running.
//                              1         2         3
//                    0123456789012345678901234567890 1
localparam [255:0] L0 = "             PAUSED             ";
localparam [255:0] L1 = "                                ";
// L2 = TITLE_LINE -- see the parameter.
localparam [255:0] L3 = "       MiSTer FPGA CORE         ";
// BUILD_DATE is YYMMDD.NN and is exactly nine characters, so this line is
// exactly 32: 6 + 11 + 9 + 6. If the id ever changed length the line would
// too, and a short one is zero padded on the LEFT, which shifts the text.
localparam [255:0] L4 = {"      VERSION VF-", `BUILD_DATE, "      "};
localparam [255:0] L5 = "                                ";
localparam [255:0] L6 = "https://www.patreon.com/c/bazset";
localparam [255:0] L7 = " https://x.com/bazset_          ";

//------------------------------------------------------------------------
// Font ROM. The $readmemh path is relative to the Quartus project directory.
//------------------------------------------------------------------------
(* ramstyle = "M10K" *) reg [7:0] font_rom [0:767];
initial $readmemh("rtl/font8x8.hex", font_rom);

//------------------------------------------------------------------------
// Position decode, all combinational off (u,v).
//------------------------------------------------------------------------
wire in_box    = pause &&
                 (u >= box_x0) && (u <= box_x1) &&
                 (v >= box_y0) && (v <= box_y1);

wire in_border = in_box &&
                 ((u <  box_x0 + BORDER[9:0]) || (u > box_x1 - BORDER[9:0]) ||
                  (v <  box_y0 + BORDER[9:0]) || (v > box_y1 - BORDER[9:0]));

wire in_text   = in_box &&
                 (u >= text_x) && (u < text_x + TEXT_W[9:0]) &&
                 (v >= text_y) && (v < text_y + TEXT_H[9:0]);

wire [9:0] tx = u - text_x;    // 0..191 while in_text
wire [9:0] ty = v - text_y;    // 0..63  while in_text

// ---- stage 1: window flags and text-relative position ----
reg [9:0] tx1, ty1;
reg       in_box1, in_border1, in_text1;

always @(posedge clk_sys) begin
	tx1        <= tx;
	ty1        <= ty;
	in_box1    <= in_box;
	in_border1 <= in_border;
	in_text1   <= in_text;
end

// ---- stage 2: cell coordinates ----
// The cell pitch is not a power of two, so splitting tx into a column and an
// offset within that column is a divide plus a multiply-back - the slowest
// reach in the module even after the stage boundary was added. The text is
// only TEXT_W pixels wide, so the whole mapping is a 256 entry table instead.
// The table read IS the stage boundary, so no latency is added.
localparam integer CW = CELL_W;

(* ramstyle = "M10K" *) reg [7:0] cell_lut [0:255];
integer ci;
initial begin
	for (ci = 0; ci < 256; ci = ci + 1)
		cell_lut[ci] = { 5'((ci / CW) > 31 ? 31 : (ci / CW)), 3'(ci % CW) };
end

// tx1 underflows outside the text window, so the index is forced to zero
// there rather than allowed to alias somewhere in the table.
wire [7:0] cell_idx = in_text1 ? tx1[7:0] : 8'd0;

reg [7:0] cell_q;
wire [4:0] col_q = cell_q[7:3];
wire [2:0] cx_r  = cell_q[2:0];

reg [2:0] row_r, cy_r;
reg       in_box2, in_border2, in_text2;

always @(posedge clk_sys) begin
	cell_q     <= cell_lut[cell_idx];
	row_r      <= ty1[5:3];
	cy_r       <= ty1[2:0];
	in_box2    <= in_box1;
	in_border2 <= in_border1;
	in_text2   <= in_text1;
end

// ---- stage 3: character lookup and font ROM ----
// The first character of a line is its MOST significant byte, so column c
// starts at bit 255 - c*8.
reg [7:0] ch;
always @(*) begin
	case (row_r)
		3'd0:    ch = L0        [255 - {col_q, 3'b000} -: 8];
		3'd1:    ch = L1        [255 - {col_q, 3'b000} -: 8];
		3'd2:    ch = TITLE_LINE[255 - {col_q, 3'b000} -: 8];
		3'd3:    ch = L3        [255 - {col_q, 3'b000} -: 8];
		3'd4:    ch = L4        [255 - {col_q, 3'b000} -: 8];
		3'd5:    ch = L5        [255 - {col_q, 3'b000} -: 8];
		3'd6:    ch = L6        [255 - {col_q, 3'b000} -: 8];
		default: ch = L7        [255 - {col_q, 3'b000} -: 8];
	endcase
end

// Font ROM address: (char - 0x20) * 8 + cy. Anything outside the stored
// 0x20..0x7F range is forced to a space rather than allowed to wrap into
// another glyph.
wire       ch_valid = (ch >= 8'h20) && (ch <= 8'h7F);
wire [6:0] ch_idx   = ch_valid ? (ch[6:0] - 7'h20) : 7'd0;
wire [9:0] font_a   = {ch_idx, cy_r};

// Font row and every flag that travels with it are captured on the SAME edge
// so they stay aligned.
reg [7:0] font_row;
reg [2:0] cx_q;
reg       in_box_q, in_border_q, in_text_q;
reg [2:0] row_q;

always @(posedge clk_sys) begin
	font_row    <= font_rom[font_a];
	cx_q        <= cx_r;
	in_box_q    <= in_box2;
	in_border_q <= in_border2;
	in_text_q   <= in_text2;
	row_q       <= row_r;
end

// bit7 of a font row is the LEFTMOST pixel (tools/build_font.py packs it that
// way), so column cx selects bit 7-cx. Cells are 6 wide against 8-wide glyph
// data, but every glyph's rightmost 3 columns are blank, so nothing is lost.
wire pixel_on = in_text_q && font_row[3'd7 - cx_q];

//------------------------------------------------------------------------
// Colours.
//------------------------------------------------------------------------
localparam [23:0] C_FILL   = 24'h101028;  // near-black blue panel
localparam [23:0] C_BORDER = 24'hF0F0F0;  // bright edge, reads as a panel
localparam [23:0] C_TITLE  = 24'hFFE060;  // "PAUSED"
localparam [23:0] C_TEXT   = 24'hFFFFFF;  // game / core name
localparam [23:0] C_VER    = 24'hA0A0A0;  // build version, deliberately quiet
localparam [23:0] C_LINK   = 24'h80D0FF;  // the support link

assign overlay_on  = in_box_q;
assign overlay_rgb = in_border_q     ? C_BORDER :
                     !pixel_on       ? C_FILL   :
                     (row_q == 3'd0) ? C_TITLE  :
                     (row_q == 3'd4) ? C_VER    :
                     (row_q == 3'd6) ? C_LINK   :
                                       C_TEXT;

endmodule
