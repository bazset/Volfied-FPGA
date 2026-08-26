//============================================================================
//  Arcade: Volfied (Taito, 1989) - MiSTer FPGA top-level wrapper
//
//  The Volfied equivalent of Rbisland.sv: the `emu` module sys_top.v
//  instantiates. It owns the PLL, hps_io, the OSD menu, the DIP-switch
//  download, the reset tree, CRT Adjust, screen rotation and the SDRAM
//  controller, and instantiates rtl/volfied_top.sv as the board.
//
//  WHY A SECOND emu RATHER THAN A GAME_ID BRANCH IN Rbisland.sv
//
//  Same reason volfied_top.sv is a separate board file (see its header): the
//  two boards agree about the framework and disagree about the hardware. At
//  THIS level the differences are small but every one of them is a wrong
//  picture, wrong sound or a dead control if it takes the Rainbow Islands
//  value:
//
//      SDRAM        LINEAR_MAP=1, RT_PRIORITY=1 and a live port 3; Rainbow
//                   Islands takes the defaults and tie-offs
//      SDRAM ports  0/2/3 here, 0/1/2 there -- there is no tile ROM
//      DIP defaults fe,7f  (Rainbow Islands: fe,bf)
//      Buttons      six, one of them a game button; Rainbow Islands has seven
//      Rotation     ROT270, so rotation is ON by default
//      Hi-scores    not implemented on this board yet -- see the note below
//
//  Two `emu` modules cannot live in one Quartus project, which is why this
//  ships as its own Volfied.qsf / Volfied.qpf pair producing Volfied.rbf, the
//  name mra/Volfied (World, rev 1) .mra already asks for in its <rbf> tag.
//
//  VERIFIED, NOT ASSUMED: every game-specific constant below is quoted from
//  either volfied.cpp or the .mra, with the source named at the point of use.
//============================================================================

module emu
(
	//Master input clock
	input         CLK_50M,

	//Async reset from top-level module.
	//Can be used as initial reset.
	input         RESET,

	//Must be passed to hps_io module.
	//
	// 46 BITS, NOT 49 -- sys_top.v:1760 concatenates exactly 46 signals into
	// this port and upstream hps_io.sv declares [45:0]. Getting this wrong is
	// a hard elaboration error once MISTER_FB is defined, which Volfied.qsf
	// does define. See the same note in Rbisland.sv.
	inout  [45:0] HPS_BUS,

	//Base video clock. Usually equals to CLK_SYS.
	output        CLK_VIDEO,

	//Multiple resolutions are supported using different CE_PIXEL rates.
	//Must be based on CLK_VIDEO
	output        CE_PIXEL,

	//Video aspect ratio for HDMI. Most retro systems have ratio 4:3.
	output [12:0] VIDEO_ARX,
	output [12:0] VIDEO_ARY,

	// FRAMEBUFFER INTERFACE, for screen rotation. sys_top.v:1790 connects
	// these inside `ifdef MISTER_FB, which Volfied.qsf defines -- the macro
	// and this port list must be added or removed together. All but
	// FB_FORCE_BLANK are driven by screen_rotate.
	output        FB_EN,
	output  [4:0] FB_FORMAT,
	output [11:0] FB_WIDTH,
	output [11:0] FB_HEIGHT,
	output [31:0] FB_BASE,
	output [13:0] FB_STRIDE,
	input         FB_VBL,
	input         FB_LL,
	output        FB_FORCE_BLANK,

	output  [7:0] VGA_R,
	output  [7:0] VGA_G,
	output  [7:0] VGA_B,
	output        VGA_HS,
	output        VGA_VS,
	output        VGA_DE,
	output        VGA_F1,
	output [1:0]  VGA_SL,
	output        VGA_SCALER,
	output        VGA_DISABLE,

	input  [11:0] HDMI_WIDTH,
	input  [11:0] HDMI_HEIGHT,
	output        HDMI_FREEZE,
	output        HDMI_BLACKOUT,
	output        HDMI_BOB_DEINT,

	output        LED_USER,
	output  [1:0] LED_POWER,
	output  [1:0] LED_DISK,
	output  [1:0] BUTTONS,

	input         CLK_AUDIO,
	output [15:0] AUDIO_L,
	output [15:0] AUDIO_R,
	output        AUDIO_S,
	output  [1:0] AUDIO_MIX,

	//ADC
	inout   [3:0] ADC_BUS,

	//SD-SPI
	output        SD_SCK,
	output        SD_MOSI,
	input         SD_MISO,
	output        SD_CS,
	input         SD_CD,

	//SDRAM interface
	output        SDRAM_CLK,
	output        SDRAM_CKE,
	output [12:0] SDRAM_A,
	output  [1:0] SDRAM_BA,
	inout  [15:0] SDRAM_DQ,
	output        SDRAM_DQML,
	output        SDRAM_DQMH,
	output        SDRAM_nCS,
	output        SDRAM_nCAS,
	output        SDRAM_nRAS,
	output        SDRAM_nWE,

	// DDR3 interface (the DE10-nano's own on-board DDR3, via the HPS). Used
	// by screen_rotate below, so every one of these is driven by that
	// instance rather than tied off here.
	output        DDRAM_CLK,
	input         DDRAM_BUSY,
	output  [7:0] DDRAM_BURSTCNT,
	output [28:0] DDRAM_ADDR,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output        DDRAM_RD,
	output [63:0] DDRAM_DIN,
	output  [7:0] DDRAM_BE,
	output        DDRAM_WE,

	input         UART_CTS,
	output        UART_RTS,
	input         UART_RXD,
	output        UART_TXD,
	output        UART_DTR,
	input         UART_DSR,

	input   [6:0] USER_IN,
	output  [6:0] USER_OUT,

	input         OSD_STATUS
);

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
// SDRAM_DQ is a real inout driven by the sdram instance at the bottom of this
// file -- no tie-off here.

assign VGA_F1 = 0;
assign VGA_SCALER = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

// FB_FORCE_BLANK is the one framebuffer output screen_rotate does not drive.
assign FB_FORCE_BLANK = 1'b0;

assign AUDIO_S   = 1;       // signed samples
assign AUDIO_MIX = 0;

// FORWARD DECLARATIONS. Both are driven further down -- ioctl_download by the
// hps_io instance, status by the truncating assign beneath it -- but the
// assigns immediately below reference them, so they must be declared first.
// Leaving them out lets Verilog's implicit-net rule invent a 1-BIT net, which
// silently breaks every status[N] the OSD depends on. Same trap documented at
// length in Rbisland.sv.
wire        ioctl_download;
wire        direct_video;

// 64 bits, NOT 32.
//
// The .mra's <switches default="fe,7f" base="16"> block puts the two DIP
// bytes at status[31:16], so EVERY core menu option must live at bit 32 or
// above or the two silently move each other. hps_io supplies status[127:0],
// so widening costs nothing.
wire [63:0] status;

assign LED_USER  = ioctl_download;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign BUTTONS   = 0;

//------------------------------------------------------------------------
// Aspect ratio / rotation
//------------------------------------------------------------------------
wire [1:0] ar = status[33:32];

//------------------------------------------------------------------------
// DIRECT VIDEO GUARD
//
// Direct Video and the rotation framebuffer are MUTUALLY EXCLUSIVE by
// construction: screen_rotate writes each frame into the DDR3 framebuffer and
// raises FB_EN, at which point sys_top scans out of that buffer instead of
// VGA_*; direct_video exists specifically to BYPASS the scaler and drive the
// DAC straight from the native VGA_* timings. Both cannot be true at once.
// CRT Adjust is included for the same reason -- it retimes the DAC to rd_ce
// and substitutes a constructed de_osd, neither of which the native-timing
// path expects.
//
// FORCED OFF, NOT MERELY HIDDEN, so a user who saves a Rotation setting and
// only then sets direct_video=1 does not boot to a broken screen with the one
// option that could fix it now invisible.
//
// NOTE THIS COSTS MORE HERE THAN IT DOES ON RAINBOW ISLANDS. Volfied is a
// ROT270 game, so forcing rotation off means the picture is displayed on its
// side. That is unavoidable -- rotation fundamentally needs the framebuffer
// Direct Video bypasses -- and it is the correct behaviour for the one case
// Direct Video is actually for, which is a real arcade monitor mounted the
// way the cabinet mounted it.
wire vid_direct_guard = direct_video;

// ROTATION DECODE.
//
// volfied.cpp:648   GAME( 1989, volfied, 0, volfied, volfied, volfied_state,
//                         empty_init, ROT270, "Taito", ... )
//
// ROT270 is a counter-clockwise quarter turn, so CCW is the DEFAULT and the
// menu is ordered CCW / CW / Off rather than Rainbow Islands' Off / CW / CCW.
// That ordering is the whole mechanism: MiSTer has no way to give a status
// field a non-zero default, so the correct setting has to BE index 0. A
// vertical game that boots sideways until the user finds the menu is a bad
// first impression and, worse, reads as a broken core.
//
// Confirmed for the framework side by reading sys/arcade_video.v's address
// generator rather than trusting the parameter name: with rotate_ccw = 0 a
// raster pixel (x,y) lands at framebuffer (239-y, x), i.e. the raster's top
// edge becomes the display's right edge, which is a CLOCKWISE quarter turn.
// So rotate_ccw = 1 is genuinely counter-clockwise.
//
// >>> ONE THING TO CONFIRM ON THE FIRST HARDWARE BOOT <<<
// mra/Volfied (World, rev 1) .mra carries <rotation>vertical (cw)</rotation>,
// which disagrees with this. That tag is a frontend hint and drives nothing in
// the core, but the two should not contradict each other: if the picture comes
// up upside down, the menu's first two entries swap and the .mra tag becomes
// "vertical (ccw)". It is a one-line change at each end and the OSD already
// lets you check it without rebuilding.
wire       no_rotate  = vid_direct_guard ? 1'b1 : (status[54:53] == 2'd2);
wire       rotate_ccw = vid_direct_guard ? 1'b0 : (status[54:53] == 2'd0);
wire       vid_flip   = vid_direct_guard ? 1'b0 : status[55];

// "Original" is 3:4 while rotated and 4:3 while not, because the core's native
// raster is 320x240 either way and rotation is what stands it on end. Explicit
// ratio choices are left alone: naming a ratio means that ratio.
assign VIDEO_ARX = (!ar) ? (no_rotate ? 12'd4 : 12'd3) : (12'(ar) - 1'd1);
assign VIDEO_ARY = (!ar) ? (no_rotate ? 12'd3 : 12'd4) : 12'd0;

`include "build_id.v"
localparam CONF_STR = {
	// OSD title, and also the settings filename under /media/fat/config, so
	// changing it orphans saved settings. Deliberately its own core name
	// rather than Rbisland.sv's shared "A.Taito C-Chip": this is a separate
	// RBF with a different menu, and sharing the settings file would apply
	// one core's saved Rotation and DIP bytes to the other.
	"A.Volfied;;",
	"-;",
	// EVERY option below sits at status bit 32 or above. Bits 31:16 are the
	// .mra's DIP switches and bit 0 is Reset.
	"O[33:32],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	// Refresh rate. A compatibility option, not a debug switch -- see the
	// PIX_INC constants below.
	"O[34],Refresh,59.83Hz Arcade,60Hz CRT;",
	// ROTATION / FLIP. Volfied IS a vertical game, so unlike Rainbow Islands
	// this is not an accommodation for rotated monitors -- it is the normal
	// presentation, and Off is the special case (for a real vertical arcade
	// monitor, or a physically rotated display).
	//
	// Flip is 180 degrees and applies ONLY when Rotation is Off: inside
	// screen_rotate the term is `do_flip <= no_rotate && flip`.
	//
	// H0 hides both while Direct Video is active; they are forced off there
	// too, so the hidden entries cannot leave a stale setting applied.
	"H0O[54:53],Rotation,CCW,CW,Off;",
	"H0O[55],Flip (no rotation),Off,On;",
	"-;",
	"DIP;",
	"-;",
	//------------------------------------------------------------------
	// CRT ADJUST (rmonic79/MiSTer-CRT-Adjust, rtl/crt/crt_adjust.sv)
	//
	// Moves the picture CONTENT through a line buffer and leaves sync
	// native, which is why it does not make a CRT lose hold while you
	// adjust it.
	//
	// NOTE FOR A ROTATED GAME: this sits BEFORE screen_rotate (see the
	// video output section for why), so with Rotation on, "H-Size" and
	// "H-Position" act on what ends up as the DISPLAYED VERTICAL axis.
	// That is inherent to adjusting the raster rather than the display,
	// and it is the same way a real cabinet's monitor controls behave once
	// the tube is on its side.
	//
	// Default OFF, so output is bit-identical to a build without it.
	// H1 hides the three amounts until CRT Adjust is On. H must precede P.
	//------------------------------------------------------------------
	"P1,CRT Adjust;",
	"P1-;",
	"P1O[35],CRT Adjust,Off,On;",
	"P1-;",
	// H-Size: signed 5-bit, -16..+15. Each step changes the DAC read
	// period by ~1.5%; positive reads slower, so pixels get WIDER.
	"H1P1O[40:36],CRT H-Size,",
		"0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,",
		"-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	// H-Position: signed 7-bit. Working range is -48..+48; the field is a
	// plain signed 7-bit value so all three controls share ONE encoding
	// convention. Beyond roughly +-48 the content runs out of the
	// line-buffer window and a black block appears at the screen edge.
	"H1P1O[47:41],CRT H-Position,",
		"0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,",
		"+16,+17,+18,+19,+20,+21,+22,+23,+24,+25,+26,+27,+28,+29,+30,+31,",
		"+32,+33,+34,+35,+36,+37,+38,+39,+40,+41,+42,+43,+44,+45,+46,+47,",
		"+48,+49,+50,+51,+52,+53,+54,+55,+56,+57,+58,+59,+60,+61,+62,+63,",
		"-64,-63,-62,-61,-60,-59,-58,-57,-56,-55,-54,-53,-52,-51,-50,-49,",
		"-48,-47,-46,-45,-44,-43,-42,-41,-40,-39,-38,-37,-36,-35,-34,-33,",
		"-32,-31,-30,-29,-28,-27,-26,-25,-24,-23,-22,-21,-20,-19,-18,-17,",
		"-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	// V-Shift: signed 5-bit, -16..+15 lines.
	"H1P1O[52:48],CRT V-Shift,",
		"0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,",
		"-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	"-;",
	//------------------------------------------------------------------
	// HIGH SCORES.
	//
	// LOADING IS AUTOMATIC AND HAS NO MENU ENTRY. A saved table is restored
	// whenever the framework supplies the file, which it does from the
	// .mra's <nvram index="2" size="38"/>. There is deliberately no
	// "autoload" toggle: restoring the user's own save file is not a thing
	// to opt into, and a toggle defaulting Off is precisely how this feature
	// looked broken on the Rainbow Islands build. With no file on the card
	// the injection gate never opens anyway, because rtl/hiscore_nvram.sv
	// only arms on a genuine completed index-2 download.
	//
	// SAVING IS MANUAL. The momentary entry below is the only thing that
	// ever writes the SD card. No autosave timer: unattended flash wear on a
	// card the user did not choose to spend, on a schedule they cannot see,
	// is not a feature. (This is a deliberate departure from the "OSD
	// autoload + autosave toggles" wording in the project's P0 policy --
	// recorded, with the reasoning, in Documents/Volfied_Schematics.md.)
	//
	// status bit allocation: 33:32 Aspect, 34 Refresh, 35 CRT Adjust,
	// 40:36 CRT H-Size, 47:41 CRT H-Position, 52:48 CRT V-Shift,
	// 54:53 Rotation, 55 Flip, 58 Save High Scores, 59 HS Debug. 56 and 57
	// are left UNUSED rather than allocated, matching the Rainbow Islands
	// build so a config file cannot mean two different things across cores.
	//
	// "T[58]", AND BOTH HALVES OF THAT ARE LOAD-BEARING. This was "R58" and
	// the save button did nothing at all:
	//
	//   BRACKETS. The legacy form takes a SINGLE base-36 character as the bit
	//   index, so "R58" means bit 5 with "8" swallowed into the label -- it
	//   never touched bit 58, hs_save_req never pulsed, and because every
	//   message this core shows is driven off that request, nothing appeared
	//   on screen either. The rest of this menu is bracket syntax; this entry
	//   was the one that was not.
	//
	//   T, NOT R. R additionally CLOSES the OSD. The framework only collects
	//   a save request while its own menu is running (MENU_SAVE_CHECK), so R
	//   shuts the menu at the exact moment the request needs it open. T
	//   leaves it up and the upload is collected immediately.
	//
	// Twin Hawk, whose saving works on hardware, uses exactly this form.
	"T[58],Save High Scores;",
	// Diagnostics for the above. Off by default; when On it paints a live
	// panel of every value the save/restore path depends on, so a failure can
	// be read off the screen instead of guessed at. See rtl/hs_debug.sv.
	"O[59],HS Debug,Off,On;",
	"-;",
	"R0,Reset;",
	// mra/Volfied (World, rev 1) .mra, verbatim:
	//     <buttons names="Shield,Start 1P,Start 2P,Coin,Service,Pause"
	//              default="A,Start,Select,R,L,X" count="6"/>
	// SIX buttons, not Rainbow Islands' seven, and only the first is a game
	// control. INPUT_PORTS_START( volfied ) attaches exactly one:
	//     PORT_BIT( 0x40, IP_ACTIVE_LOW, IPT_BUTTON1 )    -> C-chip PC6
	// on a 4-way stick. There is no second game button to get backwards, which
	// is the one way this is simpler than Rainbow Islands.
	//
	// Bit assignment follows: MiSTer puts directions in bits 3:0 and then the
	// J1 list from bit 4 up, so bit4=Shield, bit5=Start1P, bit6=Start2P,
	// bit7=Coin, bit8=Service, bit9=Pause. volfied_top.sv reads joystick_N[4]
	// as button 1, which matches.
	//
	// Pause is ours, not the game's -- the PCB has no pause.
	"J1,Shield,Start 1P,Start 2P,Coin,Service,Pause;",
	"jn,A,Start,Select,R,L,X;",
	"V,v",`BUILD_DATE
};

////////////////////   CLOCKS   ///////////////////

wire clk_sys;   // 48 MHz system clock -- everything in the core runs from
                // this, with per-chip clock enables derived inside each
                // wrapper.
wire pll_locked;

// Module "pll" is the Quartus IP Catalog-generated PLL (rtl/pll.v +
// rtl/pll/pll_0002.v), NOT rtl/pll.sv. sys_top REQUIRES CLK_VIDEO to come from
// genuine PLL hard-IP -- fabric logic is rejected with "Error (15836): ... must
// be driven by a PLL's output clock". outclk_0 is 48.000 MHz from the 50 MHz
// reference (M=24, N=1, C0=25 -> 1200/25, zero remainder).
//
// Shared verbatim with the Rainbow Islands build: same clock, same IP, and
// Volfied's 68000 (32MHz/4 = 8MHz), Z80 and YM2203 (32MHz/8 = 4MHz) enables
// are all derived from it inside their own wrappers.
pll pll
(
	.refclk(CLK_50M),
	.rst(1'b0),
	.outclk_0(clk_sys),    // 48.000 MHz
	.locked(pll_locked)
);

// PIXEL CLOCK ENABLE.
//
// Identical to the Rainbow Islands build, and that is a derived result rather
// than a copy: rtl/video.sv's horizontal timing and 263-line total are the
// Taito board family's, and volfied.cpp only moves the VERTICAL SPLIT --
//     rbisland.cpp: set_visarea(0, 319, 16, 239)   224 visible
//     volfied.cpp:  set_visarea(0, 319,  8, 247)   240 visible
// with 240+7+8+8 = 263 exactly as before. Same 424 x 263 raster, so the same
// dot clock:
//     9109/65536 * 48 MHz = 6.6714 MHz  ->  59.83 Hz   (arcade original)
//     9135/65536 * 48 MHz = 6.6907 MHz  ->  60.00 Hz   (forced NTSC)
//
// volfied.cpp:414 says set_refresh_hz(60), but that is MAME's abstraction and
// not a raster measurement -- the same claim rbisland.cpp makes, and trusting
// it over real PCB numbers is what produced the "no signal" failure documented
// in rtl/video.sv. 59.83 Hz is what the PCB does; the 60 Hz option exists only
// for consumer CRTs whose vertical hold will not sit still 0.17 Hz low.
localparam [15:0] PIX_INC_NATIVE = 16'd9109;   // 59.83 Hz, matches the PCB
localparam [15:0] PIX_INC_60HZ   = 16'd9135;   // 60.00 Hz, for CRT hold range

reg [16:0] pix_acc;
wire [15:0] pix_inc = status[34] ? PIX_INC_60HZ : PIX_INC_NATIVE;
reg hs_acc_d;
always @(posedge clk_sys) hs_acc_d <= hs;
always @(posedge clk_sys) begin
	if (hs & ~hs_acc_d)
		pix_acc <= 17'd0;
	else
		pix_acc <= {1'b0, pix_acc[15:0]} + pix_inc;
end
wire ce_pix = pix_acc[16];

assign CLK_VIDEO = clk_sys;
// CE_PIXEL is assigned in the VIDEO OUTPUT section, not here: with CRT Adjust
// on, the DAC is clocked by that module's slower read rate. Assigning it here
// as well would be a multiple driver.

////////////////////   HPS I/O   ///////////////////

wire [31:0] joystick_0_w, joystick_1_w;
wire [21:0] gamma_bus;
wire        forced_scandoubler;

wire        ioctl_wr;
wire [26:0] ioctl_addr_w;
wire [7:0]  ioctl_dout;
wire [15:0] ioctl_index_w;
wire        ioctl_wait = 0;

wire [10:0] ps2_key;

wire [127:0] status_w;
wire [1:0]   buttons;

// High score NVRAM save path. ioctl_upload and ioctl_din are hps_io's; the
// core drives ioctl_upload_req to ask for a write-back. These three were
// missing from this file entirely, which is half of why the .mra's
// <nvram index="2" size="38"/> did nothing.
wire        ioctl_upload;
wire  [7:0] ioctl_din;
wire        ioctl_upload_req;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),

	.buttons(buttons),
	.status(status_w),
	// bit 0 (H0) : hide Rotation, Flip and CRT Adjust while Direct Video is
	//              active -- they are forced off in that mode regardless.
	// bit 1 (H1) : hide the three CRT Adjust amounts while it is Off.
	//              H<n> hides when the mask bit is 1, hence the inversion.
	.status_menumask({14'd0, ~status[35], direct_video}),

	.forced_scandoubler(forced_scandoubler),
	.gamma_bus(gamma_bus),
	.direct_video(direct_video),

	.ioctl_download(ioctl_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr_w),
	.ioctl_dout(ioctl_dout),
	.ioctl_index(ioctl_index_w),
	.ioctl_wait(ioctl_wait),

	// ---- high score NVRAM save path -------------------------------------
	// ioctl_upload_index tells the HPS WHICH region is being written back; it
	// must match the .mra's <nvram index="2"/> or the framework writes the
	// bytes over a ROM region instead.
	.ioctl_upload(ioctl_upload),
	.ioctl_upload_req(ioctl_upload_req),
	.ioctl_upload_index(8'd2),
	.ioctl_din(ioctl_din),

	.joystick_0(joystick_0_w),
	.joystick_1(joystick_1_w),

	.ps2_key(ps2_key)
);

// Truncated to this project's internal widths. Safe: the ROM regions end at
// 0x1D3000 (well under 25 bits), ioctl_index values used are 0 and 254, and
// only the low 16 joystick bits are read.
wire [15:0] joystick_0 = joystick_0_w[15:0];
wire [15:0] joystick_1 = joystick_1_w[15:0];
wire [24:0] ioctl_addr = ioctl_addr_w[24:0];
wire [7:0]  ioctl_index = ioctl_index_w[7:0];
assign      status = status_w[63:0];   // declared up top; see forward declarations

//------------------------------------------------------------------------
// MRA DIP switches.
//
// These do NOT arrive in status[]. MiSTer delivers an .mra's <switches> block
// as its own ioctl download with index 254, one byte per bank.
//
// POWER-UP DEFAULTS MATTER, and they are NOT Rainbow Islands'. From
// mra/Volfied (World, rev 1) .mra, which derives them from each PORT_DIPNAME's
// default argument in INPUT_PORTS_START( volfied ):
//
//     <switches default="fe,7f" base="16">
//
//     DSWA  bit0=0 bit1=1 bit2=1 bit3=1 bits5:4=11 bits7:6=11  -> 0xFE
//     DSWB  bits1:0=11 bits3:2=11 bits5:4=11 bit6=1 bit7=0     -> 0x7F
//
// DSWB's 0x7F vs Rainbow Islands' 0xBF is the one that matters: bit 7 is
// Language (English/Japanese) here and a different switch there, so seeding
// this array from the wrong game boots the wrong language on a World set.
//
// Seeded rather than zeroed for the reason recorded in Rbisland.sv: all-zeros
// makes DSWA bit 3 read "Demo Sounds Off", and a game told not to make sounds
// has no reason to send sound commands -- which presents as a dead sound chain
// rather than as a DIP setting.
//
// Volfied reads both banks through the YM2203's SSG ports A and B
// (volfied.cpp:430-433), so these reach the game via ym2203_wrapper.sv, not
// through a 68000 port read.
//------------------------------------------------------------------------
reg [7:0] sw[8];
initial begin
	sw[0] = 8'hFE;   // DSWA
	sw[1] = 8'h7F;   // DSWB
	sw[2] = 8'hFF; sw[3] = 8'hFF; sw[4] = 8'hFF;
	sw[5] = 8'hFF; sw[6] = 8'hFF; sw[7] = 8'hFF;
end
always @(posedge clk_sys) begin
	if (ioctl_wr && (ioctl_index == 8'd254) && !ioctl_addr[24:3])
		sw[ioctl_addr[2:0]] <= ioctl_dout;
end

//------------------------------------------------------------------------
// Cabinet controls.
//
// Bit map from the CONF_STR "J1," list above: bit4=Shield, bit5=Start1P,
// bit6=Start2P, bit7=Coin, bit8=Service, bit9=Pause. NOTE these are one bit
// LOWER than the Rainbow Islands build from Start 1P onward, because Volfied
// has one game button and Rainbow Islands has two.
//
// ACTIVE HIGH here (1 = pressed). volfied_cchip.sv applies the real cabinet
// polarity, which is where it belongs.
//
// Start/Coin are OR'd across both pads so either controller can insert a coin
// or start; player 2's own start is additionally accepted from pad 2.
wire [15:0] joy = joystick_0 | joystick_1;

wire m_start1  = joy[5];
wire m_start2  = joy[6] | joystick_1[5];
wire m_coin1   = joy[7];
wire m_coin2   = 1'b0;      // no second coin slot mapped
wire m_service = joy[8];
wire m_pause   = joy[9];

////////////////////   RESET   ///////////////////

// THREE RESETS. See the port-list comment in rtl/volfied_top.sv for what each
// one is for; both of the extra two exist because of failures diagnosed on
// hardware in the Rainbow Islands build, not out of caution.
//
// status[0] is deliberately NOT in any of these: it is simultaneously DSWA
// bit 0 (Cabinet) via the .mra's <switches> block, so selecting "Cocktail"
// would hold the whole core in permanent reset. RESET and buttons[1] provide
// the real reset paths.
wire reset       = RESET | buttons[1] | ~pll_locked | ioctl_download;

// Video timing free-runs so the display stays locked through the ROM load and
// the loading screen is visible. Deliberately not gated on pll_locked: with no
// lock there is no clock to run on anyway, so gating only adds a failure mode
// where the raster freezes and the display sees no sync at all.
wire reset_video = RESET | buttons[1];

// ROM loaders. MUST NOT include ioctl_download -- they accept bytes in the
// `else` branch of `if (reset)`, so including it holds them off for exactly
// the window they exist to work in.
wire reset_dl    = RESET | buttons[1] | ~pll_locked;

//------------------------------------------------------------------------
// PAUSE
//
// Ours, not the game's. Toggled on the button's RISING EDGE: a level would
// re-toggle every clk_sys cycle the button is held, which at 48 MHz is not a
// toggle at all. Held clear through reset and ROM loading so the core can
// never come up paused with no indication why nothing is happening.
//
// The core freezes by clock-enable gating (the pause inputs on
// cpu68k_wrapper, z80_sound_wrapper, ym2203_wrapper and volfied_cchip). Video
// timing keeps running, so sync is never interrupted.
//
// The supporter panel is drawn by rtl/pause_overlay.sv, instantiated in the
// VIDEO OUTPUT section below rather than inside volfied_top.sv. Rainbow
// Islands draws its panel from inside the board file; this one cannot, because
// it has to be laid out in display space to survive ROT270 and the rotation
// decode lives out here. See the comment at that instance.
//------------------------------------------------------------------------
reg pause_btn_d, paused;
always @(posedge clk_sys) begin
	pause_btn_d <= m_pause;
	if (reset || ioctl_download) paused <= 1'b0;
	else if (m_pause && !pause_btn_d) paused <= ~paused;
end

////////////////////   CORE   ///////////////////

wire [7:0]  r, g, b;
wire        hs, vs, hblank, vblank;
wire [8:0]  core_hpos, core_vpos;
wire signed [15:0] audio_l, audio_r;

// SDRAM port nets. Declared HERE, above the instance that connects to them:
// an undeclared name inside a port connection becomes an implicit 1-BIT net
// silently, and sdram_addr* are [24:1]. Quartus happened to merge these the
// right way in the Rainbow Islands build; a tool resolving it the other way
// truncates the address bus to one bit.
//
// PORT ASSIGNMENT (volfied_top.sv's header, and the sdram parameters below):
//   0  68000 program ROM (1MB) + bitmap VRAM r/w, via sdram_arbiter
//   1  UNUSED -- there is no PC080SN and therefore no tile ROM
//   2  PC090OJ sprite ROM (768KB), via gfx_rom_loader
//   3  bitmap scanout, 8-word page-mode bursts
wire [24:1] sdram_addr0, sdram_addr2;
wire [15:0] sdram_din0, sdram_dout0, sdram_din2, sdram_dout2;
wire        sdram_wrl0, sdram_wrh0, sdram_req0, sdram_ack0;
wire        sdram_wrl2, sdram_wrh2, sdram_req2, sdram_ack2;

wire [24:1] sc_addr;
wire  [3:0] sc_len;
wire        sc_req, sc_ack;
wire [15:0] burst_dout;
wire        burst_dout_valid;

volfied_top core
(
	.clk_sys    (clk_sys),
	.reset      (reset),
	.reset_video(reset_video),
	.reset_dl   (reset_dl),

	.joystick_0 (joystick_0),
	.joystick_1 (joystick_1),

	.coin1   (m_coin1),
	.coin2   (m_coin2),
	.start1  (m_start1),
	.start2  (m_start2),
	.service (m_service),
	.tilt    (1'b0),

	// Read through the YM2203's SSG ports A/B, not by the 68000.
	.dswa (sw[0]),
	.dswb (sw[1]),

	.pause (paused),

	.ioctl_download (ioctl_download),
	.ioctl_wr       (ioctl_wr),
	.ioctl_addr     (ioctl_addr),
	.ioctl_dout     (ioctl_dout),
	.ioctl_index    (ioctl_index),

	// ---- high score NVRAM ------------------------------------------------
	// The .mra supplies the region via <nvram index="2" size="38"/>; hps_io
	// streams it in on ioctl_index 2 like any other download, then answers
	// ioctl_upload_req by raising ioctl_upload and walking ioctl_addr.
	.ioctl_upload     (ioctl_upload),
	.ioctl_din        (ioctl_din),
	.ioctl_upload_req (ioctl_upload_req),
	.hs_save_req      (status[58]),
	.hs_restored      (hs_restored),
	.hs_busy_save     (hs_busy_save),
	.hs_save_done     (hs_save_done),
	.hs_save_refused  (hs_save_refused),
	.hs_no_file       (hs_no_file),

	.hs_dbg_dl_bytes    (hs_dbg_dl_bytes),
	.hs_dbg_loaded      (hs_dbg_loaded),
	.hs_dbg_table_ready (hs_dbg_table_ready),
	.hs_dbg_gate0       (hs_dbg_gate0),
	.hs_dbg_gate1       (hs_dbg_gate1),
	.hs_dbg_gate2       (hs_dbg_gate2),
	.hs_dbg_presses     (hs_dbg_presses),
	.hs_dbg_state       (hs_dbg_state),
	.hs_dbg_up_addr     (hs_dbg_up_addr),

	// ---- SDRAM port 0: 68000 ROM + bitmap VRAM --------------------------
	.sdram_addr  (sdram_addr0),
	.sdram_din   (sdram_din0),
	.sdram_dout  (sdram_dout0),
	.sdram_wrl   (sdram_wrl0),
	.sdram_wrh   (sdram_wrh0),
	.sdram_req   (sdram_req0),
	.sdram_ack   (sdram_ack0),

	// ---- SDRAM port 2: PC090OJ sprite ROM -------------------------------
	.obj_addr  (sdram_addr2),
	.obj_din   (sdram_din2),
	.obj_dout  (sdram_dout2),
	.obj_wrl   (sdram_wrl2),
	.obj_wrh   (sdram_wrh2),
	.obj_req   (sdram_req2),
	.obj_ack   (sdram_ack2),

	// ---- SDRAM port 3: bitmap scanout, burst ----------------------------
	.sc_addr          (sc_addr),
	.sc_len           (sc_len),
	.sc_req           (sc_req),
	.sc_ack           (sc_ack),
	.burst_dout       (burst_dout),
	.burst_dout_valid (burst_dout_valid),

	.HBlank (hblank),
	.VBlank (vblank),
	.HSync  (hs),
	.VSync  (vs),
	.ce_pix (ce_pix),
	.R (r), .G (g), .B (b),
	.hpos (core_hpos),
	.vpos (core_vpos),

	.audio_l (audio_l),
	.audio_r (audio_r)
);

//------------------------------------------------------------------------
// VIDEO OUTPUT
//------------------------------------------------------------------------
// Blue during the ROM load: the standard MiSTer convention, and the only
// feedback that the .mra is being read at all. Video timing free-runs through
// the download (reset_video), so this is a valid picture with valid sync
// rather than a "no signal" gap.
wire [23:0] game_rgb = ioctl_download ? 24'h0000C0 :  // blue = loading ROMs
                                        {r, g, b};

//------------------------------------------------------------------------
// PAUSE SUPPORTER PANEL
//
// Composited HERE rather than inside volfied_top.sv, which is where Rainbow
// Islands puts its equivalent, for one reason: the panel has to be laid out in
// DISPLAY space to survive rotation (see rtl/pause_overlay.sv's header), and
// no_rotate / rotate_ccw / vid_flip are decoded at this level from the OSD.
// Plumbing three more OSD bits down into the board file to draw a wrapper-side
// overlay would put the menu inside the hardware.
//
// BEFORE CRT Adjust and before screen_rotate, which is the same position in
// the pipeline the game pixel occupies. That means H-Size and H-Position move
// the panel along with the picture -- correct, since the panel is meant to sit
// over the game, not over the tube.
//
// The version line is built from `BUILD_DATE, the same string the OSD's "V,v"
// entry carries, so the panel and the menu can never disagree about which
// build is running -- which is the entire point of putting a version on it.
// 14 + 6 + 6 = 26 characters; the widths must add up or the text shifts.
//------------------------------------------------------------------------
wire        hs_restored, hs_busy_save, hs_save_done, hs_save_refused, hs_no_file;
wire [15:0] hs_dbg_dl_bytes, hs_dbg_up_addr;
wire        hs_dbg_loaded, hs_dbg_table_ready;
wire  [7:0] hs_dbg_gate0, hs_dbg_gate1, hs_dbg_gate2, hs_dbg_presses;
wire  [3:0] hs_dbg_state;
wire        pause_on;
wire [23:0] pause_rgb;

// V_FIRST = 0: rtl/video.sv's vpos is already picture-relative on this core.
// Twin Hawk's equivalent needs 16 because its counter starts at the top of the
// frame -- stated rather than inherited.
pause_overlay #(
	.H_VISIBLE  (10'd320),
	.V_VISIBLE  (10'd240),
	.V_FIRST    (10'd0),
	.TITLE_LINE ("            VOLFIED             ")
) u_pause_overlay
(
	.clk_sys (clk_sys),
	.hpos    (core_hpos),
	.vpos    (core_vpos),
	.pause   (paused),

	// The GUARDED values, not the raw status bits: under Direct Video these
	// are forced off and the framebuffer is bypassed, so the panel must be
	// laid out for the unrotated raster or it comes out sideways in exactly
	// the mode that cannot be corrected from the menu.
	.no_rotate  (no_rotate),
	.rotate_ccw (rotate_ccw),
	.flip       (vid_flip),

	.overlay_on  (pause_on),
	.overlay_rgb (pause_rgb)
);

//------------------------------------------------------------------------
// HIGH-SCORE MESSAGE (rtl/hs_message.sv)
//
// Says what the NVRAM path is doing: restored, save requested but not yet
// collected, saved, or refused because the game has not built its table yet.
// Same mux as the pause panel, but GENUINELY NON-BLOCKING: it is driven purely
// by the raster position and the flags out of volfied_hiscore, and has no path
// to any clock enable. The pause panel is drawn while the CPUs are
// deliberately frozen; this one is drawn over a running game.
//
// It is also the only feedback that the feature works at all. A save that
// writes the card silently is indistinguishable from a save that does
// nothing -- which is exactly the state the Rainbow Islands build was left in.
// The "OPEN THE OSD TO COMPLETE IT" message matters most: the framework only
// collects a save while its own menu is running, so a request made with the
// OSD closed genuinely does sit pending, and without the message that is
// indistinguishable from a failure.
//------------------------------------------------------------------------
wire        msg_on;
wire [23:0] msg_rgb;

hs_message #(
	.H_VISIBLE (10'd320),
	.V_VISIBLE (10'd240),
	.V_FIRST   (10'd0)
) u_hs_message
(
	.clk_sys   (clk_sys),
	.hpos      (core_hpos),
	.vpos      (core_vpos),

	.no_rotate  (no_rotate),
	.rotate_ccw (rotate_ccw),
	.flip       (vid_flip),

	.restored     (hs_restored),
	.busy_save    (hs_busy_save),
	.save_done    (hs_save_done),
	.save_refused (hs_save_refused),
	.no_file      (hs_no_file),

	.overlay_on  (msg_on),
	.overlay_rgb (msg_rgb)
);

//------------------------------------------------------------------------
// HIGH-SCORE DIAGNOSTIC PANEL (rtl/hs_debug.sv)
//
// OSD-gated, Off by default. Paints every value the save/restore path depends
// on as live hex, so a report can be a photograph of the panel rather than a
// description of what did not happen. See that file's header for what each
// line answers and the order to read them in.
//
// It sits ABOVE the message panel in the mux and BELOW pause, because it is
// the thing you deliberately turned on to look at.
//------------------------------------------------------------------------
wire        dbg_on;
wire [23:0] dbg_rgb;

hs_debug #(
	.H_VISIBLE (10'd320),
	.V_VISIBLE (10'd240),
	.V_FIRST   (10'd0)
) u_hs_debug
(
	.clk_sys (clk_sys),
	.hpos    (core_hpos),
	.vpos    (core_vpos),
	.enable  (status[59]),

	.no_rotate  (no_rotate),
	.rotate_ccw (rotate_ccw),
	.flip       (vid_flip),

	.dl_bytes    (hs_dbg_dl_bytes),
	.loaded      (hs_dbg_loaded),
	.table_ready (hs_dbg_table_ready),
	.restored    (hs_restored),
	.gate0       (hs_dbg_gate0),
	.gate1       (hs_dbg_gate1),
	.gate2       (hs_dbg_gate2),
	.presses     (hs_dbg_presses),
	.state       (hs_dbg_state),
	.upload_req  (ioctl_upload_req),
	.upload_act  (ioctl_upload),
	.up_addr     (hs_dbg_up_addr),

	.overlay_on  (dbg_on),
	.overlay_rgb (dbg_rgb)
);

// PAUSE WINS. If the game is paused, the full panel is what the user asked to
// see, and a message poking out from under it would just look like a rendering
// fault.
wire        ovl_on  = pause_on | dbg_on | msg_on;
wire [23:0] ovl_rgb = pause_on ? pause_rgb :
                      dbg_on   ? dbg_rgb   : msg_rgb;

wire [23:0] rgb_out = ovl_on ? ovl_rgb : game_rgb;

wire [7:0] av_r = rgb_out[23:16];
wire [7:0] av_g = rgb_out[15:8];
wire [7:0] av_b = rgb_out[7:0];

//============================================================================
// CRT ADJUST  (rmonic79/MiSTer-CRT-Adjust, rtl/crt/crt_adjust.sv)
//
// Core-side integration: the module sits at this core's video output boundary
// and sys/ is not modified at all.
//============================================================================

//---- OSD decode ------------------------------------------------------------
// Registered at ce_pix rather than used combinationally, so an OSD change
// cannot land in the middle of a line.
// NOT masked by vid_direct_guard, deliberately, and this is a CHANGE.
//
// It used to read `status[35] & ~vid_direct_guard`, which force-disabled CRT
// Adjust in exactly the situation the feature exists for. The direct-video
// guard is there to switch OFF the rotation framebuffer, because that and
// Direct Video are mutually exclusive by construction -- screen_rotate raises
// FB_EN and sys_top then scans the framebuffer instead of VGA_*. CRT Adjust
// shares none of that: it emits a self-consistent {hs, vs, de, ce} set on the
// native path and never touches FB_*, so sweeping it into the same guard was
// over-reach.
//
// The cost was not just a missing convenience. Under Direct Video the user had
// NO picture adjustment at all -- H-Size, H-Position and V-Shift were all dead
// -- so a picture sitting off-centre on a tube could not be brought back, and
// the core simply looked broken. Twin Hawk, which is confirmed working on this
// Trinitron + Direct Video setup, has never masked it; its comment says so
// explicitly ("driving a CRT is the case it exists for").
reg crt_on;
always @(posedge clk_sys) if (ce_pix) crt_on <= status[35];

reg signed [4:0] hsize_s;      // -16..+15
always @(posedge clk_sys) if (ce_pix) hsize_s <= $signed(status[40:36]);

reg signed [6:0] hpos_s;       // -64..+63, working range +-48
always @(posedge clk_sys) if (ce_pix) hpos_s <= $signed(status[47:41]);
wire signed [8:0] hpos_off = {{2{hpos_s[6]}}, hpos_s};

reg signed [5:0] vshift_off;   // -16..+15 lines (5-bit field, 6-bit port)
always @(posedge clk_sys) if (ce_pix) vshift_off <= $signed(status[52:48]);

//---- Read clock-enable -----------------------------------------------------
// THE ONE PIECE THAT COULD NOT BE COPIED FROM THE REFERENCE GLUE, for the same
// reason as in the Rainbow Islands build: the reference snippet counts
// quarter-cycles assuming an integer clk/pixel ratio, and this core's pixel
// rate is 6.6714 MHz from 48 MHz -- deliberately not an integer division,
// because the real board runs video from a separate 26.686 MHz crystal.
//
// So the read rate is generated the way ce_pix already is, with the INCREMENT
// varied. Read period = base + hsize means read RATE scales as 1/(base+hsize):
//
//     rd_inc = pix_inc - hsize x 137,   137 = 1.5% of 9109
//
// giving ~1.5% per step at either refresh setting, and hsize > 0 -> slower
// read -> WIDER pixels, which is the module's documented convention.
//
// CRITICAL: the accumulator resets on the rise of the module's hs_ref_out, NOT
// on raw HSync. hs_ref_out is the reference the module's own write side and
// read counter restart on, and sharing that one edge is what keeps all three
// in phase.
wire hs_ref;
reg  hs_ref_d;
always @(posedge clk_sys) hs_ref_d <= hs_ref;
wire hs_ref_rise = hs_ref & ~hs_ref_d;

wire signed [16:0] hsize_ext = {{12{hsize_s[4]}}, hsize_s};
wire signed [16:0] rd_inc_s  = $signed({1'b0, pix_inc}) - hsize_ext * 17'sd137;
wire        [15:0] rd_inc    = rd_inc_s[15:0];

reg [16:0] rd_acc;
always @(posedge clk_sys) begin
	if (hs_ref_rise) rd_acc <= 17'd0;
	else             rd_acc <= {1'b0, rd_acc[15:0]} + {1'b0, rd_inc};
end
wire rd_tick = rd_acc[16];
wire rd_ce   = crt_on ? rd_tick : ce_pix;

//---- The module ------------------------------------------------------------
// HPOS_MODE = 1 (CONTENTSHIFT): shifts the content, HSync stays native.
// Correct here for the same reason as Rainbow Islands -- 320 active pixels on
// a 424-pixel line with 44/28 front/back porch is the "wide / centered" case
// the module documents. SYNCSHIFT (0) is for narrow, side-anchored games.
//
// VTOTAL/HTOTAL track rtl/video.sv, and they are UNCHANGED from the Rainbow
// Islands build: volfied.cpp moves only the vertical visible/blanking split
// (240 lines from line 8, against 224 from line 16), and 240+7+8+8 is still
// 263. VTOTAL sizes the V-Shift line shift register, so it must be the TOTAL,
// not the visible count.
wire [7:0] str_r, str_g, str_b;
wire       str_hs, str_vs, str_hb, str_vb;

crt_adjust #(
	.VTOTAL    (263),
	.HTOTAL    (424),
	.HPOS_MODE (1)
) u_crt_adjust
(
	.clk      (clk_sys),
	.pxl_cen  (ce_pix),      // write rate: the core's native pixel enable
	.pxl2_cen (rd_ce),       // read rate: scaled by H-Size
	.active   (crt_on),

	.hsize    (hsize_s),
	.hoffset  (hpos_off),
	.voffset  (vshift_off),

	.r_in     (av_r), .g_in (av_g), .b_in (av_b),
	// RAW sync in. The module derives its own reference from these; nothing
	// upstream shifts them (see rtl/video.sv).
	.hs_in    (hs),
	.vs_in    (vs),
	.hb_in    (hblank | vblank),
	// TRUE vertical blank, not the combined DE. The module uses this to drop
	// its active window during VBlank so the OSD can find the frame's vertical
	// boundary and stay visible.
	.vb_in    (vblank),

	.r_out    (str_r), .g_out (str_g), .b_out (str_b),
	.hs_out   (str_hs), .vs_out (str_vs),
	.hb_out   (str_hb), .vb_out (str_vb),
	.hs_ref_out (hs_ref)
);

//---- OSD anchoring ---------------------------------------------------------
// The MiSTer OSD centres itself on the RISING edge of VGA_DE. If DE followed
// the module's shifted str_hb, the OSD would slide across the screen with the
// picture whenever H-Position is used. Anchor its rising edge to the NATIVE
// active region and let it fall with the stretched one: the image moves, the
// OSD stays put.
//
// core_hpos is volfied_top's own horizontal counter (video.sv's hc), which is
// exactly the `timing_hpos` the reference glue asks for. 9 bits, H_TOTAL 424.
wire line_tick = ce_pix && (core_hpos == 9'd423);
reg  vblank_1l;
always @(posedge clk_sys) if (line_tick) vblank_1l <= vblank;
wire native_active = ~(hblank | vblank_1l);
reg  native_active_d;
always @(posedge clk_sys) if (ce_pix) native_active_d <= native_active;
wire native_rise = native_active & ~native_active_d;

wire str_active = ~str_hb;
reg  str_active_d;
always @(posedge clk_sys) if (rd_ce) str_active_d <= str_active;
wire str_fall = str_active_d & ~str_active;

reg de_osd;
always @(posedge clk_sys) begin
	if      (native_rise) de_osd <= 1'b1;
	else if (str_fall)    de_osd <= 1'b0;
end

//---- Output ----------------------------------------------------------------
// Off = native passthrough, bit-identical to a build without this module.
// Named wires rather than assigning the output ports and reading them back:
// screen_rotate has to TAP exactly what leaves the core, and a local net makes
// that provable.
wire [7:0] vid_r  = crt_on ? str_r  : av_r;
wire [7:0] vid_g  = crt_on ? str_g  : av_g;
wire [7:0] vid_b  = crt_on ? str_b  : av_b;
wire       vid_hs = crt_on ? str_hs : hs;
wire       vid_vs = crt_on ? str_vs : vs;
wire       vid_de = crt_on ? de_osd : ~(hblank | vblank);
wire       vid_ce = crt_on ? rd_ce  : ce_pix;

assign VGA_R  = vid_r;
assign VGA_G  = vid_g;
assign VGA_B  = vid_b;
assign VGA_HS = vid_hs;
assign VGA_VS = vid_vs;
assign VGA_DE = vid_de;
assign CE_PIXEL = vid_ce;
assign VGA_SL = 0;

//============================================================================
// SCREEN ROTATION / FLIP  (sys/arcade_video.v, module screen_rotate)
//
// NOT in the video path -- it has no RGB outputs. It TAPS the finished video
// above, writes each frame into a DDR3 framebuffer and hands sys_top the FB_*
// descriptor; when FB_EN is high sys_top scans out from that buffer instead of
// from VGA_*.
//
// THIS IS THE NORMAL PATH FOR THIS CORE, not an option most users will leave
// off: Volfied is ROT270. It costs a frame of latency by construction (a
// rotated pixel needs a column not yet drawn), which is why it uses DDR3 and
// not the line-based path everything else uses. The rotated frame cannot live
// in block RAM -- the device has 553 M10K and this core's on-chip memories
// already hold a large share of them.
//
// Fed the POST-CRT-Adjust video deliberately: rotating first would leave
// H-Size and H-Position acting on what is by then the vertical axis of the
// stored frame, which is both the wrong axis and the wrong line length.
//============================================================================
screen_rotate screen_rotate
(
	.CLK_VIDEO (CLK_VIDEO),
	.CE_PIXEL  (vid_ce),

	.VGA_R  (vid_r),  .VGA_G  (vid_g),  .VGA_B  (vid_b),
	.VGA_HS (vid_hs), .VGA_VS (vid_vs), .VGA_DE (vid_de),

	.rotate_ccw (rotate_ccw),
	.no_rotate  (no_rotate),
	// Passed through unmasked: screen_rotate gates it internally against
	// no_rotate, so the behaviour lives in one place instead of two.
	.flip       (vid_flip),
	.video_rotated (),

	.FB_EN     (FB_EN),     .FB_FORMAT (FB_FORMAT),
	.FB_WIDTH  (FB_WIDTH),  .FB_HEIGHT (FB_HEIGHT),
	.FB_BASE   (FB_BASE),   .FB_STRIDE (FB_STRIDE),
	.FB_VBL    (FB_VBL),    .FB_LL     (FB_LL),

	.DDRAM_CLK      (DDRAM_CLK),      .DDRAM_BUSY (DDRAM_BUSY),
	.DDRAM_BURSTCNT (DDRAM_BURSTCNT), .DDRAM_ADDR (DDRAM_ADDR),
	.DDRAM_DIN      (DDRAM_DIN),      .DDRAM_BE   (DDRAM_BE),
	.DDRAM_WE       (DDRAM_WE),       .DDRAM_RD   (DDRAM_RD)
);

assign AUDIO_L = audio_l;
assign AUDIO_R = audio_r;

////////////////////   SDRAM   ///////////////////

// SDRAM init pulse.
//
// rtl/sdram.sv begins its power-up sequence on the FALLING EDGE of `init`.
// Driving that from ~pll_locked is unsafe because clk_sys is itself an output
// of that PLL: until it locks there is no clock, so the controller can never
// sample init while it is HIGH, and by the time clocking starts init is
// already low. The edge is missed, the SDRAM is never initialised, it never
// acknowledges a request, and the 68000 stalls forever on its first ROM fetch
// waiting for DTACK.
//
// Instead hold init high for 256 clocks AFTER lock, then drop it: a clean
// falling edge observed by a running clock, plus the post-power-up settling
// time the part requires.
reg        sdram_init = 1'b1;
reg  [7:0] sdram_init_cnt = 8'd0;
always @(posedge clk_sys) begin
	if (!pll_locked) begin
		sdram_init_cnt <= 8'd0;
		sdram_init     <= 1'b1;
	end else if (sdram_init_cnt != 8'hFF) begin
		sdram_init_cnt <= sdram_init_cnt + 8'd1;
	end else begin
		sdram_init     <= 1'b0;          // falling edge, clock definitely running
	end
end

// BOTH PARAMETERS ARE REQUIRED, AND NEITHER IS A TUNING CHOICE.
//
// LINEAR_MAP = 1  row = a[22:10], col = a[9:1], so 512 consecutive words share
//                 a row. Port 3 issues 8-word page-mode bursts and the legacy
//                 Sorgelig split (row = a[13:1]) puts consecutive words in
//                 DIFFERENT ROWS, which makes a burst meaningless. sdram.sv
//                 asserts on this: `$fatal(1, "sdram: burst requested with
//                 LINEAR_MAP=0 ...")`. It is an address remap only, applied
//                 identically to reads and writes, so ports 0 and 2 do not
//                 care which mapping is in force as long as it does not change
//                 between the download and the read.
//
// RT_PRIORITY = 1 IDLE arbitration becomes port 3, then 2, 1, 0 instead of
//                 3, 0, 1, 2 -- scanout > sprites > CPU. The first two have a
//                 hard scanline deadline they cannot recover from (a late
//                 scanline is a visibly torn line); the 68000 does not, it
//                 just spends longer in DTACK. Measured cost of scanout is
//                 ~19% of the memory system, 2.00 clk/word in bursts against
//                 8.00 single (sim/tb_sdram_burst.sv).
//
// The Rainbow Islands build takes the defaults (0, 0) and is bit-identical to
// the vendored controller; these two parameters are the entire difference
// between the two instances.
sdram #(.LINEAR_MAP(1'b1), .RT_PRIORITY(1'b1)) sdram
(
	.SDRAM_CLK  (SDRAM_CLK),
	.SDRAM_CKE  (SDRAM_CKE),
	.SDRAM_A    (SDRAM_A),
	.SDRAM_BA   (SDRAM_BA),
	.SDRAM_DQ   (SDRAM_DQ),
	.SDRAM_DQML (SDRAM_DQML),
	.SDRAM_DQMH (SDRAM_DQMH),
	.SDRAM_nCS  (SDRAM_nCS),
	.SDRAM_nCAS (SDRAM_nCAS),
	.SDRAM_nRAS (SDRAM_nRAS),
	.SDRAM_nWE  (SDRAM_nWE),

	.init       (sdram_init),
	.clk        (clk_sys),

	// Port 0: 68000 program ROM + the bitmap's CPU-side VRAM traffic, both
	// through volfied_top's sdram_arbiter instance.
	.addr0 (sdram_addr0), .wrl0 (sdram_wrl0), .wrh0 (sdram_wrh0),
	.din0  (sdram_din0),  .dout0 (sdram_dout0),
	.req0  (sdram_req0),  .ack0  (sdram_ack0),

	// ---- port 1: UNUSED on this board -----------------------------------
	// There is no PC080SN in volfied.cpp, so there is no tile ROM and nothing
	// to put here. Tied off EXPLICITLY rather than left unconnected: an
	// unconnected req1 makes `ack1 != req1` evaluate to X forever, and the
	// port then neither runs nor cleanly idles. req1 == ack1's power-up 0 is
	// what "idle" actually means to this controller.
	.addr1 (24'd0), .wrl1 (1'b0), .wrh1 (1'b0),
	.din1  (16'd0), .dout1 (),
	.req1  (1'b0),  .ack1  (),

	// Port 2: PC090OJ sprite ROM, via volfied_top's gfx_rom_loader.
	//
	// len2 = 1, NOT a burst. gfx_rom_loader's rd_burst does its four-word
	// sprite-row fetch as four back-to-back SINGLE accesses -- it removes the
	// handshake latency between them, it does not ask the controller for a
	// burst, and it has no len output to drive this with. Leaving len2 > 1
	// would route port 2's data onto the shared burst_dout stream, where
	// nothing is listening for it.
	.addr2 (sdram_addr2), .wrl2 (sdram_wrl2), .wrh2 (sdram_wrh2),
	.din2  (sdram_din2),  .dout2 (sdram_dout2),
	.req2  (sdram_req2),  .ack2  (sdram_ack2),
	.len2  (4'd1),

	// Port 3: bitmap scanout. Read-only, always bursting, highest priority.
	// addr3 must be aligned to len3 so the column walk cannot leave the row;
	// volfied_bitmap.sv issues 8-word aligned requests (512 columns / 8 = 64
	// exactly), which is why that holds.
	.addr3 (sc_addr), .len3 (sc_len),
	.req3  (sc_req),  .ack3 (sc_ack),
	.burst_dout       (burst_dout),
	.burst_dout_valid (burst_dout_valid)
);

endmodule
