//============================================================================
// debug_menu.sv - pause-time debug switches for residual highscore glitch
//
// Special Volfied debug build. When the core is paused, this draws a small
// panel listing three runtime switches that test the remaining theories:
//
//   A  Force CPU priority   (dbg_force_cpu)   -- Theory 1: late RMW writes
//   B  High starve limit    (dbg_starve=7)    -- Theory 1 variant
//   C  Force display page 0 (dbg_force_page0) -- Theory 2: double-buffer
//
// Toggle with joystick buttons while paused:
//   btn 1 / A  → toggle Force CPU
//   btn 2 / B  → toggle High Starve
//   btn 3 / C  → toggle Force Page 0
//
// Wire the three output bits into sdram.dbg_force_cpu / sdram.dbg_starve
// and volfied_bitmap.dbg_force_page0. Leave them unconnected (or 0) for a
// normal build -- the defaults keep behaviour identical.
//============================================================================

module debug_menu #(
	parameter [9:0] H_VISIBLE = 10'd320,
	parameter [9:0] V_VISIBLE = 10'd240
)
(
	input             clk_sys,
	input             pause,

	input       [8:0] hpos,
	input       [8:0] vpos,

	// Joystick / button edges while paused (active high, one-cycle pulses ok)
	input             btn_a,   // toggle Force CPU
	input             btn_b,   // toggle High Starve
	input             btn_c,   // toggle Force Page 0

	output reg        dbg_force_cpu   = 1'b0,
	output reg  [2:0] dbg_starve      = 3'd0,   // 0 = use parameter, 7 = force high
	output reg        dbg_force_page0 = 1'b0,

	output            overlay_on,
	output     [23:0] overlay_rgb
);

//------------------------------------------------------------------------
// Toggle state on rising edges while paused
//------------------------------------------------------------------------
reg btn_a_d, btn_b_d, btn_c_d;
wire a_rise = btn_a & ~btn_a_d;
wire b_rise = btn_b & ~btn_b_d;
wire c_rise = btn_c & ~btn_c_d;

always @(posedge clk_sys) begin
	btn_a_d <= btn_a;
	btn_b_d <= btn_b;
	btn_c_d <= btn_c;

	if (pause) begin
		if (a_rise) dbg_force_cpu   <= ~dbg_force_cpu;
		if (b_rise) dbg_starve      <= (dbg_starve == 3'd0) ? 3'd7 : 3'd0;
		if (c_rise) dbg_force_page0 <= ~dbg_force_page0;
	end
end

//------------------------------------------------------------------------
// Simple text panel (fixed position, no rotation for debug clarity)
//------------------------------------------------------------------------
wire [9:0] u = {1'b0, hpos};
wire [9:0] v = {1'b0, vpos};

localparam [9:0] BOX_X0 = 10'd20;
localparam [9:0] BOX_Y0 = 10'd40;
localparam [9:0] BOX_X1 = 10'd300;
localparam [9:0] BOX_Y1 = 10'd140;

wire in_box = pause &&
              (u >= BOX_X0) && (u <= BOX_X1) &&
              (v >= BOX_Y0) && (v <= BOX_Y1);

// Very simple colour blocks for each switch state (no full font needed)
// Row 0: title
// Row 1: A Force CPU     [ON/OFF]
// Row 2: B High Starve   [ON/OFF]
// Row 3: C Force Page0   [ON/OFF]
// Row 4: help text

wire [9:0] rel_y = v - BOX_Y0;
wire [2:0] row   = rel_y[6:4];   // 16-pixel rows

wire title_row  = (row == 3'd0);
wire row_a      = (row == 3'd1);
wire row_b      = (row == 3'd2);
wire row_c      = (row == 3'd3);
wire help_row   = (row == 3'd4);

wire on_a = dbg_force_cpu;
wire on_b = (dbg_starve != 3'd0);
wire on_c = dbg_force_page0;

// Colour coding
localparam [23:0] C_BG     = 24'h101828;
localparam [23:0] C_TITLE  = 24'hFFE060;
localparam [23:0] C_ON     = 24'h40FF80;
localparam [23:0] C_OFF    = 24'hFF6060;
localparam [23:0] C_LABEL  = 24'hC0D0E0;
localparam [23:0] C_HELP   = 24'h808890;

wire [23:0] pix =
	!in_box                    ? 24'h000000 :
	title_row                  ? C_TITLE  :
	row_a && on_a              ? C_ON     :
	row_a                      ? C_OFF    :
	row_b && on_b              ? C_ON     :
	row_b                      ? C_OFF    :
	row_c && on_c              ? C_ON     :
	row_c                      ? C_OFF    :
	help_row                   ? C_HELP   :
	                             C_BG;

assign overlay_on  = in_box;
assign overlay_rgb = pix;

endmodule
