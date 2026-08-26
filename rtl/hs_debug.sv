//============================================================================
// hs_debug.sv - live high-score diagnostic panel
//
// Author: bazset (MiSTer FPGA Taito cores)
// USED BY (cores in this project):
//   - Volfied                            (Taito C-Chip / bitmap board)
//
// Paints every value the save/restore path depends on, as hex, while the OSD
// option is On. It exists because a high score feature has exactly two visible
// states from the sofa - the scores came back, or they did not - and every
// distinct failure between the .mra, the framework, the menu string and the
// core looks identical from there. This turns "saving doesn't work" into a
// line number.
//
// WHAT EACH LINE ANSWERS, in the order to read them:
//
//   NVRAM BYTES IN    Did the framework send a file at all? 0000 means either
//                     there is no .nvm yet (normal on a first run) or the
//                     .mra's <nvram index="2"> is missing//the wrong index.
//                     0026 is a full 38-byte file.
//   LOADED/READY/RSTD Three bits: a complete file arrived / the game has built
//                     its table / a table was injected this run. Reads 0 1 0
//                     on a first run with no file, and 1 1 1 once a save has
//                     been made and reloaded.
//   GATE 100200/1/25  The three bytes MAME's hiscore.dat names. The first two
//                     gate the restore; the third is observed only. If READY
//                     stays 0, these say why - and say it in the game's own
//                     bytes rather than by inference.
//   SAVE PRESSES      Counts menu presses BEFORE anything is done with them.
//                     0 after pressing "Save High Scores" means the fault is
//                     in the menu string or the status bit and nothing below
//                     it - which is precisely the "R58" vs "T[58]" defect.
//   STATE/UPREQ/UPACT The state machine, then the request the core raised and
//                     whether the framework is answering it. UPREQ stuck at 1
//                     with UPACT 0 means the request was never collected -
//                     open the OSD, that is when the framework looks.
//   UPLOAD ADDR       How far the framework walked while collecting. 0025 is a
//                     complete 38-byte write-back; 0000 means it started and
//                     stopped, which is a framework-side problem.
//
// Laid out and pipelined exactly like rtl/hs_message.sv - see rtl/pause_
// overlay.sv's header for the rotation mapping and why no blanking guard is
// needed. Only the character source differs: each row is a fixed label with a
// four-digit hex field punched into it at a fixed column, so there is no
// string formatting anywhere.
//============================================================================

`include "build_id.v"

module hs_debug #(
	parameter [9:0] H_VISIBLE = 10'd320,
	parameter [9:0] V_VISIBLE = 10'd240,
	parameter [9:0] V_FIRST   = 10'd0,
	parameter [3:0] CELL_W    = 4'd6
)
(
	input             clk_sys,

	input       [8:0] hpos,
	input       [8:0] vpos,

	input             enable,

	input             no_rotate,
	input             rotate_ccw,
	input             flip,

	input      [15:0] dl_bytes,
	input             loaded,
	input             table_ready,
	input             restored,
	input       [7:0] gate0,
	input       [7:0] gate1,
	input       [7:0] gate2,
	input       [7:0] presses,
	input       [3:0] state,
	input             upload_req,
	input             upload_act,
	input      [15:0] up_addr,

	output            overlay_on,
	output     [23:0] overlay_rgb
);

//------------------------------------------------------------------------
// Coordinate pair, same mapping as the pause panel.
//------------------------------------------------------------------------
wire [9:0] hh = {1'b0, hpos};
wire [9:0] vv = {1'b0, vpos} - V_FIRST;

wire [9:0] u = no_rotate  ? (flip ? ((H_VISIBLE - 10'd1) - hh) : hh)
             : rotate_ccw ? vv
                          : ((V_VISIBLE - 10'd1) - vv);

wire [9:0] v = no_rotate  ? (flip ? ((V_VISIBLE - 10'd1) - vv) : vv)
             : rotate_ccw ? ((H_VISIBLE - 10'd1) - hh)
                          : hh;

wire [9:0] u_size = no_rotate ? H_VISIBLE : V_VISIBLE;
wire [9:0] v_size = no_rotate ? V_VISIBLE : H_VISIBLE;

//------------------------------------------------------------------------
// Geometry: 32 columns x 8 rows of 6x8 cells, centred.
//------------------------------------------------------------------------
localparam integer COLS   = 32;
localparam integer ROWS   = 8;
localparam integer TEXT_W = COLS * CELL_W;   // 192
localparam integer TEXT_H = ROWS * 8;        // 64
localparam integer PAD    = 6;
localparam integer BORDER = 2;

wire [9:0] text_x = (u_size - TEXT_W[9:0]) >> 1;
wire [9:0] text_y = (v_size - TEXT_H[9:0]) >> 1;

wire [9:0] box_x0 = text_x - PAD[9:0];
wire [9:0] box_x1 = text_x + TEXT_W[9:0] + PAD[9:0] - 10'd1;
wire [9:0] box_y0 = text_y - PAD[9:0];
wire [9:0] box_y1 = text_y + TEXT_H[9:0] + PAD[9:0] - 10'd1;

//------------------------------------------------------------------------
// Labels. EXACTLY 32 characters each -- a short literal is zero padded on the
// LEFT, which shifts the text right and indexes past the font.
//
// Columns 26..29 of every row except the title are replaced by a four-digit
// hex field, so the labels must not use them.
//                              1         2         3
//                    0123456789012345678901234567890 1
localparam [255:0] T0 = {"HS DEBUG  VF-", `BUILD_DATE, "          "};
localparam [255:0] T1 = "NVRAM BYTES IN            ....  ";
localparam [255:0] T2 = "LOADED / READY / RSTD     ....  ";
localparam [255:0] T3 = "GATE 100200 (WANT 00)     ....  ";
localparam [255:0] T4 = "GATE 100201 (WANT 50)     ....  ";
localparam [255:0] T5 = "GATE 100225 (WANT 50)     ....  ";
localparam [255:0] T6 = "SAVE PRESSES              ....  ";
localparam [255:0] T7 = "STATE / UPREQ / UPACT     ....  ";
// Row 8 would be UPLOAD ADDR, but eight rows is what fits comfortably; the
// upload address is folded into the STATE row's value instead. See val below.

//------------------------------------------------------------------------
// Font ROM.
//------------------------------------------------------------------------
(* ramstyle = "M10K" *) reg [7:0] font_rom [0:767];
initial $readmemh("rtl/font8x8.hex", font_rom);

wire in_box    = enable &&
                 (u >= box_x0) && (u <= box_x1) &&
                 (v >= box_y0) && (v <= box_y1);

wire in_border = in_box &&
                 ((u <  box_x0 + BORDER[9:0]) || (u > box_x1 - BORDER[9:0]) ||
                  (v <  box_y0 + BORDER[9:0]) || (v > box_y1 - BORDER[9:0]));

wire in_text   = in_box &&
                 (u >= text_x) && (u < text_x + TEXT_W[9:0]) &&
                 (v >= text_y) && (v < text_y + TEXT_H[9:0]);

wire [9:0] tx = u - text_x;
wire [9:0] ty = v - text_y;

//------------------------------------------------------------------------
// Same three-stage pipeline as the other overlays.
//------------------------------------------------------------------------
reg [9:0] tx1, ty1;
reg       in_box1, in_border1, in_text1;

always @(posedge clk_sys) begin
	tx1        <= tx;
	ty1        <= ty;
	in_box1    <= in_box;
	in_border1 <= in_border;
	in_text1   <= in_text;
end

localparam integer CW = CELL_W;

(* ramstyle = "M10K" *) reg [7:0] cell_lut [0:255];
integer ci;
initial begin
	for (ci = 0; ci < 256; ci = ci + 1)
		cell_lut[ci] = { 5'((ci / CW) > 31 ? 31 : (ci / CW)), 3'(ci % CW) };
end

wire [7:0] cell_idx = in_text1 ? tx1[7:0] : 8'd0;

reg [7:0] cell_q;
wire [4:0] col_q = cell_q[7:3];
wire [2:0] cx_r  = cell_q[2:0];

reg [2:0] cy_r;
reg [2:0] row_r;
reg       in_box2, in_border2, in_text2;

always @(posedge clk_sys) begin
	cell_q     <= cell_lut[cell_idx];
	row_r      <= ty1[5:3];
	cy_r       <= ty1[2:0];
	in_box2    <= in_box1;
	in_border2 <= in_border1;
	in_text2   <= in_text1;
end

//------------------------------------------------------------------------
// Label character, then the hex field punched over columns 26..29.
//------------------------------------------------------------------------
reg [255:0] line_sel;
reg  [15:0] val;
always @(*) begin
	case (row_r)
		3'd0: begin line_sel = T0; val = 16'd0; end
		3'd1: begin line_sel = T1; val = dl_bytes; end
		3'd2: begin line_sel = T2; val = {4'd0, 3'd0, loaded,
		                                  3'd0, table_ready, 3'd0, restored}; end
		3'd3: begin line_sel = T3; val = {8'd0, gate0}; end
		3'd4: begin line_sel = T4; val = {8'd0, gate2}; end
		3'd5: begin line_sel = T5; val = {8'd0, gate1}; end
		3'd6: begin line_sel = T6; val = {8'd0, presses}; end
		// Four digits: the state machine, then {req,act} as one digit, then
		// how far the framework walked. Together these say exactly where a
		// save stopped -- e.g. state parked with req=1 and act=0 means the
		// request was raised and never collected, which is what happens if
		// the OSD is closed.
		default: begin line_sel = T7;
		         val = {state, 2'd0, upload_req, upload_act, up_addr[7:0]}; end
	endcase
end

// Hex field occupies columns 26..29; the leftmost is the most significant
// nibble. Row 0 is the title and carries no value.
localparam [4:0] VCOL = 5'd26;
wire       in_val = (row_r != 3'd0) && (col_q >= VCOL) && (col_q < VCOL + 5'd4);
wire [1:0] vsel   = 2'(col_q - VCOL);
reg  [3:0] nib;
always @(*) begin
	case (vsel)
		2'd0: nib = val[15:12];
		2'd1: nib = val[11:8];
		2'd2: nib = val[7:4];
		default: nib = val[3:0];
	endcase
end

wire [7:0] hex_ch   = (nib < 4'd10) ? (8'h30 + {4'd0, nib})        // '0'..'9'
                                    : (8'h41 + {4'd0, nib} - 8'd10); // 'A'..'F'
wire [7:0] label_ch = line_sel[255 - {col_q, 3'b000} -: 8];
wire [7:0] ch       = in_val ? hex_ch : label_ch;

wire       ch_valid = (ch >= 8'h20) && (ch <= 8'h7F);
wire [6:0] ch_idx   = ch_valid ? (ch[6:0] - 7'h20) : 7'd0;
wire [9:0] font_a   = {ch_idx, cy_r};

reg [7:0] font_row;
reg [2:0] cx_q;
reg       in_box_q, in_border_q, in_text_q, in_val_q;
reg [2:0] row_q;

always @(posedge clk_sys) begin
	font_row    <= font_rom[font_a];
	cx_q        <= cx_r;
	in_box_q    <= in_box2;
	in_border_q <= in_border2;
	in_text_q   <= in_text2;
	in_val_q    <= in_val;
	row_q       <= row_r;
end

wire pixel_on = in_text_q && font_row[3'd7 - cx_q];

//------------------------------------------------------------------------
// Colours. Deliberately not the message panel's: this is a debug tool and
// should never be mistaken for the notification.
//------------------------------------------------------------------------
localparam [23:0] C_FILL   = 24'h180010;
localparam [23:0] C_BORDER = 24'hFF60C0;
localparam [23:0] C_TITLE  = 24'hFF60C0;
localparam [23:0] C_LABEL  = 24'hC0C0C0;
localparam [23:0] C_VALUE  = 24'hFFFF80;

// HS Debug panel no longer needed; force the overlay off.
assign overlay_on  = 1'b0;
assign overlay_rgb = 24'h000000;

endmodule
