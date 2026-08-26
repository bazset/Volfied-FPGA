//============================================================================
// volfied_top.sv - Volfied / Ultimate Qix board level.
//
// Taito 1989: 68000 @ 8MHz + Z80 @ 4MHz + YM2203 @ 4MHz + TC0030CMD C-chip,
// PC090OJ sprites, and a 512KB BITMAP playfield. Verified against
// src/mame/taito/volfied.cpp throughout.
//
//----------------------------------------------------------------------------
// WHY THIS IS A SEPARATE TOP AND NOT A GAME_ID BRANCH IN rbisland_top.sv
//
// THERE IS NO TILEMAP. volfied.cpp instantiates no PC080SN at all; the
// playfield IS the bitmap. So the two boards share the 68000, the Z80, the
// PC090OJ and the C-chip, and disagree about everything else: video, palette
// size, sound chip, memory map, decode width, screen orientation.
//
// (A planning brief for this file asked for "volfied_bitmap.sv alongside the
// PC090OJ sprite layer and dual-plane tilemap system". There is no tilemap
// system here to put it alongside. The "dual plane" is the BITMAP's two
// 256x512 pages, selected by video_ctrl bit 0 -- volfied_bitmap.sv handles
// that internally and it is not a second layer.)
//
// Folding this into rbisland_top would have meant a 2,400-line file where
// most of both games' logic is dead in the other's build, and would have put
// the shipping Rainbow Islands baseline at risk on every Volfied edit.
// Everything genuinely shared is a module both instantiate.
//
//----------------------------------------------------------------------------
// LAYER ORDER
//
//     m_pc090oj->set_colpri_callback(FUNC(volfied_state::colpri_cb));
//     void colpri_cb(...) { sprite_colbank = 0x100 | ((sprite_ctrl & 0x3c) << 2);
//                           pri_mask = 0; /* sprites over everything */ }
//
// pri_mask = 0 means there is no priority arbitration to implement: a sprite
// pixel always wins. The bitmap is the only other layer.
//
// The two never collide in the palette either. The bitmap produces a 12-bit
// index (0x000-0xFFF) and sprites a 13-bit one whose top bit is always set
// (0x1000-0x1FFF), which is why an 8192-entry palette is required and 4096
// would silently alias sprites onto playfield colours.
//
//----------------------------------------------------------------------------
// MEMORY SYSTEM
//
// SDRAM at 48MHz, LINEAR_MAP = 1 and RT_PRIORITY = 1 (set where sdram is
// instantiated, one level up). Port assignment:
//
//   port 0  68000 program ROM (1MB) + bitmap VRAM r/w, via sdram_arbiter
//   port 2  PC090OJ sprite ROM (768KB), via gfx_rom_loader
//   port 3  bitmap scanout, 8-word page-mode bursts -- HIGHEST priority
//
// Priority is scanout > sprites > CPU: the first two have a hard scanline
// deadline and the 68000 does not, it just waits on DTACK. Measured cost of
// scanout is ~19% of the memory system (2.00 clk/word in bursts against 8.00
// single -- sim/tb_sdram_burst.sv).
//============================================================================

`include "game_config.svh"

module volfied_top
(
	input         clk_sys,          // 48.000 MHz
	input         reset,

	// THREE RESETS, NOT ONE. This board needs the same split rbisland_top.sv
	// carries, and for the same two reasons -- both of which are failures that
	// were diagnosed on hardware, not hypotheticals (see Rbisland.sv):
	//
	//   reset_video  excludes ioctl_download. The video timing generator must
	//                keep producing sync through the whole ROM load or the
	//                display has nothing to lock to and shows "no signal"
	//                instead of a loading screen.
	//   reset_dl     excludes ioctl_download. sdram_arbiter and gfx_rom_loader
	//                accept downloaded bytes in the `else` branch of their
	//                `if (reset)`, so holding them in the main reset holds them
	//                off for exactly the window they exist to work in -- not
	//                one ROM byte would reach SDRAM.
	//
	// Everything else -- both CPUs, the decoders, the C-chip, the bitmap, the
	// sprite renderer, the CIU -- takes the plain `reset` and IS held for the
	// download, which is what we want. The two on-chip ROM download paths in
	// this file (z80_rom below, and the pair inside volfied_cchip.sv) are
	// deliberately not reset-gated at all, so they are unaffected either way.
	input         reset_video,
	input         reset_dl,

	// ---- controls, ACTIVE HIGH -------------------------------------------
	input  [15:0] joystick_0,
	input  [15:0] joystick_1,
	input         coin1, coin2,
	input         start1, start2,
	input         service, tilt,
	input   [7:0] dswa,             // read through the YM2203's SSG port A
	input   [7:0] dswb,             //   "        "        "        port B
	input         pause,

	// ---- DEBUG MENU (special build) ---------------------------------------
	// Wire these to the sdram instance one level up:
	//   .dbg_force_cpu(dbg_force_cpu),
	//   .dbg_starve(dbg_starve)
	output        dbg_force_cpu,
	output  [2:0] dbg_starve,
	// Already connected inside this top to the bitmap.
	output        dbg_force_page0,

	// ---- ROM download -----------------------------------------------------
	input         ioctl_download,
	input         ioctl_wr,
	input  [24:0] ioctl_addr,
	input   [7:0] ioctl_dout,
	input   [7:0] ioctl_index,

	// ---- high score NVRAM -------------------------------------------------
	// The framework streams the .nv in as an ordinary download on index 2 (the
	// .mra's <nvram index="2" size="38"/>) and answers ioctl_upload_req by
	// raising ioctl_upload and walking ioctl_addr while the core answers on
	// ioctl_din. See rtl/hiscore_nvram.sv.
	input         ioctl_upload,
	output  [7:0] ioctl_din,
	output        ioctl_upload_req,
	input         hs_save_req,      // momentary OSD "SAVE HIGHSCORE"
	// For the wrapper's message overlay, which lives out there because it has
	// to be laid out in display space to survive ROT270.
	output        hs_restored,     // level: a table was put back this run
	output        hs_busy_save,    // level: asked to save, not collected yet
	output        hs_save_done,    // pulse: the bytes have left the core
	output        hs_save_refused, // pulse: asked before the table existed
	output        hs_no_file,      // pulse: table ready, but nothing to restore
	// Live diagnostics for rtl/hs_debug.sv -- see that file's header for what
	// each one answers and the order to read them in.
	output [15:0] hs_dbg_dl_bytes,
	output        hs_dbg_loaded,
	output        hs_dbg_table_ready,
	output  [7:0] hs_dbg_gate0,
	output  [7:0] hs_dbg_gate1,
	output  [7:0] hs_dbg_gate2,
	output  [7:0] hs_dbg_presses,
	output  [3:0] hs_dbg_state,
	output [15:0] hs_dbg_up_addr,

	// ---- SDRAM port 0: 68000 ROM + bitmap VRAM ---------------------------
	output [24:1] sdram_addr,
	output [15:0] sdram_din,
	input  [15:0] sdram_dout,
	output        sdram_wrl,
	output        sdram_wrh,
	output        sdram_req,
	input         sdram_ack,

	// ---- SDRAM port 2: PC090OJ sprite ROM --------------------------------
	output [24:1] obj_addr,
	output [15:0] obj_din,
	input  [15:0] obj_dout,
	output        obj_wrl,
	output        obj_wrh,
	output        obj_req,
	input         obj_ack,

	// ---- SDRAM port 3: bitmap scanout (burst) ----------------------------
	output [24:1] sc_addr,
	output  [3:0] sc_len,
	output        sc_req,
	input         sc_ack,
	input  [15:0] burst_dout,
	input         burst_dout_valid,

	// ---- video -------------------------------------------------------------
	output        HBlank,
	output        VBlank,
	output        HSync,
	output        VSync,
	input         ce_pix,
	output  [7:0] R,
	output  [7:0] G,
	output  [7:0] B,

	// Raster position, for the wrapper's CRT Adjust glue. crt_adjust.sv's
	// integration notes ask for the core's own horizontal counter (its
	// `timing_hpos`) to anchor the OSD's DE window to the NATIVE active
	// region rather than the shifted one -- without it the OSD slides across
	// the screen with the picture whenever H-Position is used. 9 bits covers
	// H_TOTAL = 424 and V_TOTAL = 263 without truncation.
	output  [8:0] hpos,
	output  [8:0] vpos,

	// ---- audio -------------------------------------------------------------
	output signed [15:0] audio_l,
	output signed [15:0] audio_r
);

localparam int GAME_ID = `GAME_VOLFIED;

//============================================================================
// ROM download regions.
//
// MUST match the part order in mra/Volfied (World, rev 1) .mra. These are
// VOLFIED's, not the RGN_* constants in rbisland_top.sv, which are Rainbow
// Islands' and describe a different set of regions in a different order.
//============================================================================
localparam [24:0] RGN_MAIN  = 25'h000000;  // 68000 program + tile data 1024KB
localparam [24:0] RGN_SND   = 25'h100000;  // Z80 program                 64KB
localparam [24:0] RGN_OBJ   = 25'h110000;  // PC090OJ sprites            768KB
localparam [24:0] RGN_CCHIP = 25'h1D0000;  // C-chip mask ROM + EPROM     12KB
localparam [24:0] RGN_END   = 25'h1D3000;

// Word bases in the SDRAM chip. The bitmap gets BANK 1 (word 0x400000 =
// byte 0x800000), clear of the two ROM regions which both sit in bank 0.
localparam [24:1] SDR_MAIN = 24'h000000;   // byte 0x000000, 1MB
localparam [24:1] SDR_OBJ  = 24'h080000;   // byte 0x100000, 768KB
localparam [24:1] SDR_VRAM = 24'h400000;   // byte 0x800000, 512KB, bank 1

wire dl_rom = ioctl_download && (ioctl_index == 8'd0);
wire dl_main  = dl_rom && (ioctl_addr >= RGN_MAIN ) && (ioctl_addr < RGN_SND  );
wire dl_snd   = dl_rom && (ioctl_addr >= RGN_SND  ) && (ioctl_addr < RGN_OBJ  );
wire dl_obj   = dl_rom && (ioctl_addr >= RGN_OBJ  ) && (ioctl_addr < RGN_CCHIP);
wire dl_cchip = dl_rom && (ioctl_addr >= RGN_CCHIP) && (ioctl_addr < RGN_END  );

wire [24:0] dl_a_main  = ioctl_addr - RGN_MAIN;
wire [24:0] dl_a_snd   = ioctl_addr - RGN_SND;
wire [24:0] dl_a_obj   = ioctl_addr - RGN_OBJ;
wire [24:0] dl_a_cchip = ioctl_addr - RGN_CCHIP;

//============================================================================
// 68000
//============================================================================
wire [23:1] cpu_a;
wire [15:0] cpu_din, cpu_dout;
wire        cpu_as_n, cpu_rw, cpu_uds_n, cpu_lds_n, cpu_dtack_n;

// volfied.cpp: m_maincpu->set_vblank_int("screen", FUNC(...::interrupt));
//              interrupt() { set_input_line(4, HOLD_LINE); ... }
// Level 4, which is what cpu68k_wrapper already drives.
//
//----------------------------------------------------------------------------
// THIS MUST BE A ONE-CYCLE PULSE, NOT THE RAW VBlank LEVEL.
//
// It was the raw level, and that is what hung the core on hardware: a brief
// blue loading screen, then a permanent black screen with a live OSD.
//
// cpu68k_wrapper.sv's request latch is
//
//     if (vblank_irq)          irq4_pending <= 1'b1;
//     else if (int_ack_cycle)  irq4_pending <= 1'b0;
//
// and the ASSERT branch has priority over the ACKNOWLEDGE branch. Held high
// for the whole 23-line vblank, vblank_irq wins that race every cycle, so
// int_ack_cycle can never clear the request: the 68000 acknowledges, RTEs,
// immediately sees IPL still at level 4, and re-enters the vblank handler --
// over and over, for the entire vblank, every frame. The main loop never runs
// and nothing is ever drawn.
//
// A pulse is also what MAME actually does. HOLD_LINE means "assert until the
// CPU acknowledges, then release", which is precisely what the latch above
// implements when it is fed an edge; feeding it a level breaks the release
// half. rbisland_top.sv has always done this correctly
// (vblank_irq_pulse = VBlank & ~vblank_d, line 395) which is why the Rainbow
// Islands core does not have this fault.
//
// The C-chip takes the same pulse. jttc0030cmd.v's int1 is edge-conditioned
// internally (it arms on the rising edge and holds for INT1_HOLD), so level or
// pulse both work there -- but MAME pulses it too:
//     m_cchip->ext_interrupt(ASSERT_LINE);
//     m_cchip_irq_clear->adjust(attotime::zero);   // cleared immediately
// so one shared pulse matches the driver on both ends.
//----------------------------------------------------------------------------
reg vblank_d;
always @(posedge clk_sys) vblank_d <= VBlank;
wire vblank_irq_pulse = VBlank & ~vblank_d;

cpu68k_wrapper cpu
(
	.clk_sys(clk_sys), .reset(reset),
	.cpu_a(cpu_a), .cpu_din(cpu_din), .cpu_dout(cpu_dout),
	.cpu_as_n(cpu_as_n), .cpu_rw(cpu_rw),
	.cpu_uds_n(cpu_uds_n), .cpu_lds_n(cpu_lds_n),
	.cpu_dtack_n(cpu_dtack_n),
	.vblank_irq(vblank_irq_pulse), .pause(pause),
	.cpu_ce_r(), .cpu_ce_f()
);

//============================================================================
// Bus decode
//============================================================================
wire        rom_cs, rom_ready;
wire [15:0] rom_dout;
wire        work_ram_cs, work_ram_we;
wire [15:0] work_ram_dout;
wire        sprite_ram_cs, sprite_ram_we;
wire [15:0] sprite_ram_dout;
wire        vram_cs, vram_ready;
wire [15:0] vram_cpu_dout;
wire        palette_cs, palette_we;
wire [15:0] palette_dout;
wire        vmask_cs, sprite_ctrl_cs, vctrl_cs;
wire [15:0] vctrl_dout;
wire        ciu_cs, ciu_port_cs, ciu_comm_cs;
wire  [7:0] ciu_comm_din;
wire        cchip_mem_cs, cchip_asic_cs;
wire  [7:0] cchip_dout;
wire        cpu_wr_hi, cpu_wr_lo;

volfied_bus_decoder bus_decoder
(
	.clk(clk_sys), .reset(reset),
	.cpu_a(cpu_a), .cpu_as_n(cpu_as_n), .cpu_rw(cpu_rw),
	.cpu_uds_n(cpu_uds_n), .cpu_lds_n(cpu_lds_n), .cpu_dtack_n(cpu_dtack_n),
	.cpu_dout(cpu_dout), .cpu_din(cpu_din),

	.rom_cs(rom_cs), .rom_dout(rom_dout), .rom_ready(rom_ready),
	.work_ram_cs(work_ram_cs), .work_ram_we(work_ram_we), .work_ram_dout(work_ram_dout),
	.sprite_ram_cs(sprite_ram_cs), .sprite_ram_we(sprite_ram_we),
	.sprite_ram_dout(sprite_ram_dout),
	.vram_cs(vram_cs), .vram_dout(vram_cpu_dout), .vram_ready(vram_ready),
	.palette_cs(palette_cs), .palette_we(palette_we), .palette_dout(palette_dout),
	.vmask_cs(vmask_cs), .sprite_ctrl_cs(sprite_ctrl_cs),
	.vctrl_cs(vctrl_cs), .vctrl_dout(vctrl_dout),
	.ciu_cs(ciu_cs), .ciu_port_cs(ciu_port_cs), .ciu_comm_cs(ciu_comm_cs),
	.ciu_comm_din(ciu_comm_din),
	.cchip_mem_cs(cchip_mem_cs), .cchip_asic_cs(cchip_asic_cs),
	.cchip_dout(cchip_dout),
	.cpu_wr_hi(cpu_wr_hi), .cpu_wr_lo(cpu_wr_lo)
);

//============================================================================
// On-chip RAM
//
// Packed byte lanes (`reg [1:0][7:0]`) with registered reads -- the ONLY
// shape that infers byte-enabled M10K here. See the RAM-inference note in
// rbisland_top.sv; a plain [15:0] array with bit-slice writes, or an async
// read, silently builds the whole thing out of flip-flops.
//============================================================================
reg [1:0][7:0] work_ram_mem   [0:8191];    // 16KB / 2
reg [1:0][7:0] sprite_mem     [0:8191];    // 16KB / 2, CPU side
reg [1:0][7:0] sprite_mem_spr [0:8191];    // second copy, renderer side
reg [1:0][7:0] palette_mem    [0:8191];    // 8192 entries, CPU side
reg [1:0][7:0] palette_mem_vid[0:8191];    // second copy, video side

reg [15:0] work_ram_dout_r, sprite_ram_dout_r, palette_dout_r;

//========================================================================
// WORK RAM -- SINGLE PORT, CYCLE-STOLEN BY THE HIGH SCORE MODULE.
//
// DO NOT give this array a second read/write port to serve hiscore_nvram.
// That was tried on the Rainbow Islands build, in the exact shape Quartus
// documents for true dual port, and MEASURED with quartus_map: the array
// VANISHED from the Analysis & Synthesis RAM Summary and came back as
// individual flip-flops -- 8192 x 16 = 131,072 registers. The cause is byte
// enables on BOTH ports; port A needs them (the 68000's UDS/LDS) and giving
// port B its own pair defeats altsyncram inference. Quartus emits no warning,
// it just silently builds logic.
//
// So the NVRAM side steals cycles on the ONE port instead. The 68000 runs at
// clk_sys/6 and only a fraction of its cycles touch this region, so grants are
// abundant, and the NVRAM side is rare (38 bytes once, then nothing until the
// user presses SAVE) and entirely latency-tolerant. Only the INPUTS are muxed;
// the array's shape is untouched, which is what inference actually keys on.
//
// ~work_ram_cs is the whole grant condition, and it is conservative by
// construction: work_ram_cs is held high for the entire 68000 bus cycle, so a
// stolen cycle is one on which the CPU provably has no access in flight.
//========================================================================
wire        hs_grant = ~work_ram_cs;

wire [12:0] hs_wram_addr;
wire  [7:0] hs_wram_wdata;
wire        hs_wram_wr_hi, hs_wram_wr_lo;

wire [12:0] wram_a     = hs_grant ? hs_wram_addr  : cpu_a[13:1];
wire        wram_we_hi = hs_grant ? hs_wram_wr_hi : (work_ram_cs & work_ram_we & cpu_wr_hi);
wire        wram_we_lo = hs_grant ? hs_wram_wr_lo : (work_ram_cs & work_ram_we & cpu_wr_lo);
wire  [7:0] wram_d_hi  = hs_grant ? hs_wram_wdata : cpu_dout[15:8];
wire  [7:0] wram_d_lo  = hs_grant ? hs_wram_wdata : cpu_dout[7:0];

reg [15:0] wram_q;
always @(posedge clk_sys) begin
	if (wram_we_hi) work_ram_mem[wram_a][1] <= wram_d_hi;
	if (wram_we_lo) work_ram_mem[wram_a][0] <= wram_d_lo;
	wram_q <= work_ram_mem[wram_a];
end

// THE CPU MUST NEVER LATCH A READ THE NVRAM SIDE ISSUED.
//
// wram_q is shared, so on a stolen cycle it holds the high score module's
// word, not the 68000's. Feeding that straight to work_ram_dout would hand the
// CPU someone else's data on any cycle it sampled early. hs_grant_d says who
// owned the port when the read now appearing on wram_q was ISSUED (one cycle
// earlier), so the CPU's copy simply HOLDS across stolen cycles and only ever
// updates from its own reads.
reg hs_grant_d;
always @(posedge clk_sys) hs_grant_d <= hs_grant;
always @(posedge clk_sys) if (!hs_grant_d) work_ram_dout_r <= wram_q;

always @(posedge clk_sys) begin
	if (sprite_ram_cs && sprite_ram_we) begin
		if (cpu_wr_hi) sprite_mem[cpu_a[13:1]][1] <= cpu_dout[15:8];
		if (cpu_wr_lo) sprite_mem[cpu_a[13:1]][0] <= cpu_dout[7:0];
	end
	sprite_ram_dout_r <= sprite_mem[cpu_a[13:1]];
end

// 0x500000-0x503FFF = 16KB = 8192 entries. cpu_a[13:1] again.
always @(posedge clk_sys) begin
	if (palette_cs && palette_we) begin
		if (cpu_wr_hi) palette_mem[cpu_a[13:1]][1] <= cpu_dout[15:8];
		if (cpu_wr_lo) palette_mem[cpu_a[13:1]][0] <= cpu_dout[7:0];
	end
	palette_dout_r <= palette_mem[cpu_a[13:1]];
end

assign work_ram_dout   = work_ram_dout_r;
assign sprite_ram_dout = sprite_ram_dout_r;
assign palette_dout    = palette_dout_r;

//------------------------------------------------------------------------
// HIGH SCORE NVRAM (rtl/volfied_hiscore.sv)
//
// Window quoted verbatim from MAME's hiscore.dat, and the same numbers
// game_config.svh's CFG_HS_BLK0_* carry:
//
//     volfied / volfiedj / volfiedjo / volfiedo / volfiedu / volfieduo:
//         @:maincpu,program,100200,26,00,50
//
// i.e. ONE block, 0x26 = 38 bytes at 0x100200, gated on the first byte
// reading 0x00 and the last 0x50 so a restore cannot land on a table the game
// has not finished building.
//
// PLAIN `reset` IS CORRECT HERE, unlike everywhere else that touches a
// download. The module captures the incoming .nvm OUTSIDE its reset branch
// precisely because the core holds reset for the whole of any download -- see
// the long comment at that capture. It is the fix for the defect that left
// the Rainbow Islands version of this feature dead, and it is why this file
// does not need the reset_dl treatment the ROM loaders get.
//
// game_active stops the attract-mode refresh the moment a credit goes in; see
// the H_IDLE state.
//
// It reads wram_q directly: on the cycle its state machine samples, wram_q
// holds the word from the granted cycle it waited for.
//------------------------------------------------------------------------
// A credit or a start press ends attract mode. Until that happens the score
// module keeps the restored table in place so the attract screens show it;
// afterwards the table belongs to the game.
reg game_active;
always @(posedge clk_sys) begin
	if (reset)                                     game_active <= 1'b0;
	else if (coin1 | coin2 | start1 | start2)      game_active <= 1'b1;
end

volfied_hiscore #(
	.WORK_RAM_BASE (`CFG_VOLFIED_WORK_RAM_BASE),
	.TABLE_BASE    (`CFG_HS_BLK0_BASE(GAME_ID)),
	.TABLE_LEN     (`CFG_HS_BLK0_LEN(GAME_ID)),
	.FIRST_VAL     (`CFG_HS_BLK0_FIRST(GAME_ID)),
	.LAST_VAL      (`CFG_HS_BLK0_LAST(GAME_ID)),
	.NVRAM_INDEX   (8'd2)
) u_hiscore (
	.clk   (clk_sys),
	.reset (reset),

	.save_req    (hs_save_req),
	.game_active (game_active),

	.busy_load    (),
	.busy_save    (hs_busy_save),
	.save_done    (hs_save_done),
	.save_refused (hs_save_refused),
	.no_file      (hs_no_file),
	.restored     (hs_restored),

	.dbg_dl_bytes    (hs_dbg_dl_bytes),
	.dbg_loaded      (hs_dbg_loaded),
	.dbg_table_ready (hs_dbg_table_ready),
	.dbg_gate0       (hs_dbg_gate0),
	.dbg_gate1       (hs_dbg_gate1),
	.dbg_gate2       (hs_dbg_gate2),
	.dbg_presses     (hs_dbg_presses),
	.dbg_state       (hs_dbg_state),
	.dbg_up_addr     (hs_dbg_up_addr),

	.ioctl_download   (ioctl_download),
	.ioctl_upload     (ioctl_upload),
	.ioctl_wr         (ioctl_wr),
	.ioctl_addr       (ioctl_addr),
	.ioctl_dout       (ioctl_dout),
	.ioctl_din        (ioctl_din),
	.ioctl_index      (ioctl_index),
	.ioctl_upload_req (ioctl_upload_req),

	.wram_grant (hs_grant),
	.wram_addr  (hs_wram_addr),
	.wram_wdata (hs_wram_wdata),
	.wram_wr_hi (hs_wram_wr_hi),
	.wram_wr_lo (hs_wram_wr_lo),
	.wram_rdata (wram_q)
);

//============================================================================
// Video timing. volfied.cpp: set_size(320,256), set_visarea(0,319,8,247)
// -> 320x240 visible starting at line 8. Horizontal timing and the 263-line
// total are the family's, as for Rainbow Islands (see rtl/video.sv).
//============================================================================
// hpos/vpos are OUTPUT PORTS now (see the port list) -- the local wire
// declaration that used to be here would shadow them.
//
// reset_video, not reset: this generator has to keep running through the ROM
// download so the display stays locked.
// V_SYNC_P was 8 and V_BACK_P was 8. jotego's jtframe_vtimer defaults give a
// 3-line vsync (VS_END = VS_START+3) and meathax's System 32 core uses 3 as
// well; 8 is 2.7x the standard and is the suspected cause of the Direct Video
// CRT failures. The 5 lines move to V_BACK so V_TOTAL stays 263 (240+7+3+13)
// and the frame rate does not change. Same correction as rtl/video.sv's
// defaults, which is what Rainbow uses. NOTE: not present in the shipped
// Volfied_20260806sprfix.rbf -- needs a rebuild to take effect.
// HORIZONTAL SPLIT, for Direct Video. H_TOTAL is still 424 (40+31+33+320) so
// the line rate is UNCHANGED at 15.735 kHz -- only where the sync pulse sits
// inside the line has moved:
//
//     was  front 44, sync 27, back 33   sync = 4.05 us
//     now  front 40, sync 31, back 33   sync = 4.65 us   (NTSC: 4.7)
//
// Through the scaler this is invisible; it recovers timing from the leading
// edge. Direct Video is the case that cares, because the pulse goes to the
// tube's sync separator unmodified, and Twin Hawk -- the core that is CONFIRMED
// working on the same Trinitron and Direct Video setup -- emits 5.0 us. A short
// pulse is the classic cause of a set that will not hold horizontal lock.
//
// The picture shifts 4 pixels because HS_START moves from 364 to 360; that is
// what CRT Adjust's H-Position is for, and it is now available under Direct
// Video (see Volfied.sv's crt_on).
video #(.V_VISIBLE_P(240), .V_FRONT_P(7), .V_SYNC_P(3), .V_BACK_P(13),
        .H_FRONT_P(20), .H_SYNC_P(33), .H_BACK_P(51)) u_video
(
	.clk_sys(clk_sys), .ce_pix(ce_pix), .reset(reset_video),
	.HBlank(HBlank), .VBlank(VBlank), .HSync(HSync), .VSync(VSync),
	.hpos(hpos), .vpos(vpos)
);

//============================================================================
// Bitmap playfield
//============================================================================
wire [24:1] bm_vram_addr;
wire [15:0] bm_vram_din;
wire        bm_vram_wrl, bm_vram_wrh, bm_vram_req, bm_vram_ack;
wire [15:0] bm_vram_dout;
wire [11:0] pix_idx;

volfied_bitmap #(
	.VRAM_BASE(SDR_VRAM), .H_VISIBLE(320), .V_VISIBLE(240),
	.V_TOTAL(263), .Y_OFFSET(9'd8), .FETCH_WORDS(328)
) u_bitmap (
	.clk_sys(clk_sys), .reset(reset),
	.dbg_force_page0(dbg_force_page0),
	.vram_cs(vram_cs), .vmask_cs(vmask_cs), .vctrl_cs(vctrl_cs),
	.cpu_addr(cpu_a[18:1]), .cpu_din(cpu_dout), .cpu_dout(vram_cpu_dout),
	.cpu_uds(~cpu_uds_n), .cpu_lds(~cpu_lds_n), .cpu_wr(~cpu_rw),
	.cpu_ready(vram_ready),

	.vram_addr(bm_vram_addr), .vram_din(bm_vram_din), .vram_dout(bm_vram_dout),
	.vram_wrl(bm_vram_wrl), .vram_wrh(bm_vram_wrh),
	.vram_req(bm_vram_req), .vram_ack(bm_vram_ack),

	.sc_addr(sc_addr), .sc_len(sc_len), .sc_req(sc_req), .sc_ack(sc_ack),
	.burst_dout(burst_dout), .burst_dout_valid(burst_dout_valid),

	.ce_pix(ce_pix), .hpos(hpos), .vpos(vpos),
	.pix_idx(pix_idx), .vctrl_dout(vctrl_dout)
);

//============================================================================
// SDRAM port 0: 68000 ROM + the bitmap's CPU-side VRAM traffic.
//
// One requester, two windows -- a 68000 never has a ROM fetch and a VRAM
// access outstanding at once. The arbiter adds VRAM_BASE itself, so it takes
// the OFFSET; bm_vram_addr[18:1] is exactly that, because SDR_VRAM has no
// bits set below bit 22 and the offset is under 0x40000.
//============================================================================
sdram_arbiter #(.BASE(SDR_MAIN), .AUX_BASE(SDR_MAIN), .VRAM_BASE(SDR_VRAM))
rom_arbiter
(
	// reset_dl: this instance is the 68000 ROM's download path. See the
	// reset_dl comment in the port list.
	.clk(clk_sys), .reset(reset_dl),
	.dl_en(dl_main), .dl_wr(ioctl_wr), .dl_addr(dl_a_main), .dl_data(ioctl_dout),
	.cpu_sel(rom_cs), .cpu_addr(cpu_a), .cpu_ready(rom_ready), .cpu_dout(rom_dout),

	// No YM script blob on this board -- the Z80 and YM2203 are real.
	.aux_dl_en(1'b0), .aux_dl_wr(1'b0), .aux_dl_addr(25'd0), .aux_dl_data(8'd0),
	.aux_rd_req(1'b0), .aux_rd_addr(23'd0), .aux_rd_ready(), .aux_rd_dout(),

	.vram_req(bm_vram_req), .vram_ack(bm_vram_ack),
	.vram_addr(bm_vram_addr[18:1]), .vram_din(bm_vram_din),
	.vram_dout(bm_vram_dout), .vram_wrl(bm_vram_wrl), .vram_wrh(bm_vram_wrh),

	.sdram_addr(sdram_addr), .sdram_wrl(sdram_wrl), .sdram_wrh(sdram_wrh),
	.sdram_din(sdram_din), .sdram_dout(sdram_dout),
	.sdram_req(sdram_req), .sdram_ack(sdram_ack)
);

//============================================================================
// PC090OJ sprites
//============================================================================
wire        gfx_rd_req, gfx_rd_ready, gfx_rd_burst;
wire [23:1] gfx_rd_addr;
wire [15:0] gfx_rd_dout;
wire [63:0] gfx_rd_dout4;

// SWAP_BELOW = 0: volfied.cpp loads every sprite part with ROM_LOAD16_BYTE,
// a plain even/odd interleave with nothing to word-swap. (Rainbow Islands
// mixes ROM_LOAD16_WORD_SWAP and ROM_LOAD16_BYTE, which is why its loader
// carries a boundary.)
gfx_rom_loader #(.BASE(SDR_OBJ), .SWAP_BELOW(25'h0)) obj_loader
(
	// reset_dl, same reason as rom_arbiter above.
	.clk(clk_sys), .reset(reset_dl),
	.dl_en(dl_obj), .dl_wr(ioctl_wr), .dl_addr(dl_a_obj), .dl_data(ioctl_dout),
	.rd_req(gfx_rd_req), .rd_addr(gfx_rd_addr),
	.rd_ready(gfx_rd_ready), .rd_dout(gfx_rd_dout),
	.rd_burst(gfx_rd_burst), .rd_dout4(gfx_rd_dout4),
	.sdram_addr(obj_addr), .sdram_wrl(obj_wrl), .sdram_wrh(obj_wrh),
	.sdram_din(obj_din), .sdram_dout(obj_dout),
	.sdram_req(obj_req), .sdram_ack(obj_ack)
);

// 0x700000, write-only.
reg [15:0] sprite_ctrl;
always @(posedge clk_sys) begin
	if (reset) sprite_ctrl <= 16'd0;
	else if (sprite_ctrl_cs && cpu_wr_lo) sprite_ctrl <= cpu_dout;
end

wire [12:0] sp_rd_addr;
reg  [15:0] sp_rd_dout;
always @(posedge clk_sys) begin
	if (sprite_ram_cs && sprite_ram_we) begin
		if (cpu_wr_hi) sprite_mem_spr[cpu_a[13:1]][1] <= cpu_dout[15:8];
		if (cpu_wr_lo) sprite_mem_spr[cpu_a[13:1]][0] <= cpu_dout[7:0];
	end
	sp_rd_dout <= sprite_mem_spr[sp_rd_addr];
end

// PC090OJ flip-screen: word offset 0xDFF bit 0 within sprite RAM, separate
// from any sprite's own data (pc090oj_device::word_w special-cases it).
//
// LATCHED ON WRITE, NOT READ FROM THE ARRAY. Reading it as
// sprite_mem_spr[13'h0dff][0][0] is an ASYNCHRONOUS array read, and one of
// those anywhere on a memory defeats altsyncram inference for the whole
// thing. Measured: sprite_mem_spr came back as 4,855 per-bit registers and
// was the only array missing from the Volfied RAM Summary. Same class of
// mistake as the work RAM dual-port attempt, caught the same way.
//
// cpu_wr_lo because bit 0 lives in the ODD byte of the word, so a UDS-only
// (even-address) byte write must not touch it.
reg pc090oj_ctrl_flip;
always @(posedge clk_sys) begin
	if (reset) pc090oj_ctrl_flip <= 1'b0;
	else if (sprite_ram_cs && sprite_ram_we && cpu_wr_lo && cpu_a[13:1] == 13'h0dff)
		pc090oj_ctrl_flip <= cpu_dout[0];
end

wire        sp_pixel_valid;
wire [12:0] sp_pixel_pal_addr;

//----------------------------------------------------------------------------
// PC090OJ CONTROL REGISTERS ARE SAMPLED ONCE PER FRAME.
//
// Both of these are read exactly once per picture in MAME, inside
// pc090oj_device::draw_sprites -- the colour bank through the colpri callback
// and the flip bit from m_ctrl -- and then held for all 256 sprites:
//
//     m_colpri_cb(sprite_colbank, pri_mask, m_sprite_ctrl);
//
// This core is a raster renderer, so left live they are re-read on every
// scanline. A write landing mid-picture then recolours or re-flips the sprite
// layer from that line downward, which under ROT270 is a vertical split. Same
// class of defect as the bitmap page in volfied_bitmap.sv, and the same
// sequence provokes it: KNOWN_ISSUES V-8, the level-end score tally.
//
// Latched on the frame's LAST line (vpos == V_TOTAL-1 == 262), which is the
// line on which the renderer prepares display line 0, so a VBlank-handler
// write still takes effect on the very next frame -- no added latency.
//----------------------------------------------------------------------------
wire hpos_zero = (hpos == 9'd0);
reg  hpos_zero_d;
always @(posedge clk_sys) hpos_zero_d <= hpos_zero;
wire vid_line_start  = hpos_zero & ~hpos_zero_d;
wire vid_frame_start = vid_line_start & (vpos == 9'd262);

reg [15:0] sprite_ctrl_f;
reg        ctrl_flip_f;
always @(posedge clk_sys) begin
	if (reset) begin
		sprite_ctrl_f <= 16'd0;
		ctrl_flip_f   <= 1'b0;
	end else if (vid_frame_start) begin
		sprite_ctrl_f <= sprite_ctrl;
		ctrl_flip_f   <= pc090oj_ctrl_flip;
	end
end

// COLBANK_W = 9 and Y_OFFSET = 8, both per volfied.cpp. Y_OFFSET must match
// the bitmap's or the two layers sit on different rows -- the exact defect
// that hid the Rainbow Islands HUD.
//
// V_LAST = 262 = V_TOTAL-1, and it MUST be the frame total, not the visible
// count: it names the blanking line on which the renderer prepares display
// line 0, so it is the one line whose sprite row wraps back to Y_OFFSET. The
// module used to hardcode Rainbow Islands' 223 here, which on a 240-line game
// put the wrong sprite row on display line 224 -- V-9's vertical stripe.
pc090oj_renderer #(
	.COLBANK_W(`CFG_SPR_COLBANK_W(GAME_ID)),
	.Y_OFFSET (9'd8),
	.V_LAST   (9'd262)
)
sprite_renderer
(
	.clk_sys(clk_sys), .reset(reset),
	.hc(10'(hpos)), .vc(10'(vpos)),
	// The frame-latched copies, not the live registers -- see above.
	.sprite_ctrl(sprite_ctrl_f),
	.ctrl_flip(ctrl_flip_f),
	.sp_rd_addr(sp_rd_addr), .sp_rd_dout(sp_rd_dout),
	.gfx_rd_req(gfx_rd_req), .gfx_rd_addr(gfx_rd_addr),
	.gfx_rd_ready(gfx_rd_ready), .gfx_rd_dout(gfx_rd_dout),
	.gfx_rd_burst(gfx_rd_burst), .gfx_rd_dout4(gfx_rd_dout4),
	.pixel_valid(sp_pixel_valid), .pixel_pal_addr(sp_pixel_pal_addr)
);

//============================================================================
// Composite + palette lookup.
//
// pri_mask = 0: a sprite pixel always wins. Bitmap index is 12 bits, sprite
// index 13 with bit 12 always set, so they never alias.
//============================================================================
wire [12:0] final_pal_addr = sp_pixel_valid ? sp_pixel_pal_addr
                                            : {1'b0, pix_idx};

reg [15:0] final_pal_word;
always @(posedge clk_sys) begin
	if (palette_cs && palette_we) begin
		if (cpu_wr_hi) palette_mem_vid[cpu_a[13:1]][1] <= cpu_dout[15:8];
		if (cpu_wr_lo) palette_mem_vid[cpu_a[13:1]][0] <= cpu_dout[7:0];
	end
	final_pal_word <= palette_mem_vid[final_pal_addr];
end

// BLANKED OUTSIDE THE ACTIVE WINDOW.
//
// Nothing stops the pipeline during blanking: the bitmap line buffer is still
// read at linebuf[hpos+1], and beyond column 320 that is either never-fetched
// memory or the tail of some earlier line, so the palette lookup produces a
// real colour for every one of the 104 blanked pixels on a line. The scaler
// crops to VGA_DE and hides it, which is exactly why it survived -- but
// DirectVideo and the analog DAC do not crop, and drive whatever arrives
// during the porches and the sync pulse straight at the monitor.
//
// Gated on the same HBlank/VBlank the wrapper builds VGA_DE from, so RGB and
// DE cannot disagree about where the picture is. rbisland_top.sv has always
// done this; this file did not.
wire active_pix = ~(HBlank | VBlank);

// PALETTE(config, "palette").set_format(palette_device::xBGR_555, 8192);
// xBGR_555: bit 15 unused, blue in 14:10, green 9:5, red 4:0.
assign R = active_pix ? {final_pal_word[4:0],   final_pal_word[4:2]}   : 8'd0;
assign G = active_pix ? {final_pal_word[9:5],   final_pal_word[9:7]}   : 8'd0;
assign B = active_pix ? {final_pal_word[14:10], final_pal_word[14:12]} : 8'd0;

//============================================================================
// TC0030CMD C-chip
//============================================================================
// joystick bit order in this project: {..., btn1, up, down, left, right}
// remapped to the C-chip glue's {button1, right, left, down, up, unused}.
wire [5:0] p1_ctl = {joystick_0[4], joystick_0[0], joystick_0[1],
                     joystick_0[2], joystick_0[3], 1'b0};
wire [5:0] p2_ctl = {joystick_1[4], joystick_1[0], joystick_1[1],
                     joystick_1[2], joystick_1[3], 1'b0};

volfied_cchip u_cchip
(
	.clk_sys(clk_sys), .reset(reset),
	.mem_cs(cchip_mem_cs), .asic_cs(cchip_asic_cs),
	.wr(~cpu_rw & ~cpu_lds_n),        // byte-wide device on D7-D0
	.addr(cpu_a[10:1]), .din(cpu_dout[7:0]), .dout(cchip_dout),
	// Same pulse as the 68000 -- see the note at the cpu68k_wrapper instance.
	.ext_irq(vblank_irq_pulse),
	.ioctl_wr(ioctl_wr), .ioctl_dout(ioctl_dout),
	.dl_en(dl_cchip), .dl_addr(dl_a_cchip),
	.service(service), .cab_1p({start2, start1}), .coin({coin2, coin1}),
	.tilt(tilt), .p1(p1_ctl), .p2(p2_ctl),
	.coin_counter(), .coin_lockout(),
	.pause(pause)
);

//============================================================================
// Z80 + YM2203 + PC060HA
//============================================================================
wire [15:0] z80_a;
wire  [7:0] z80_din, z80_dout;
wire        z80_mreq_n, z80_iorq_n, z80_rd_n, z80_wr_n;
wire        z80_int, z80_nmi, z80_rst;

z80_sound_wrapper z80_cpu
(
	.clk_sys(clk_sys), .reset(reset),
	.cpu_a(z80_a), .cpu_din(z80_din), .cpu_dout(z80_dout),
	.cpu_mreq_n(z80_mreq_n), .cpu_iorq_n(z80_iorq_n),
	.cpu_rd_n(z80_rd_n), .cpu_wr_n(z80_wr_n),
	.int_req(z80_int), .nmi_req(z80_nmi), .cpu_reset_req(z80_rst),
	.pause(pause), .cpu_ce()
);

// Declared ahead of the memories below, which read z80_rom_addr.
wire        z80_rom_cs;
wire [16:0] z80_rom_addr;
wire        ym_reg_cs, ym_data_cs;
wire  [7:0] ym_dout;
wire        s_ciu_port_cs, s_ciu_comm_cs, s_ciu_wr, s_ciu_rd;
wire  [7:0] s_ciu_dout;

// Flat 32KB, no bank window.
//
// THE !dl_a_snd[15] GUARD IS LOad-BEARING. The .mra's sound region is 64KB
// wide -- c04-06.71 is only 32KB, so it is followed by
// <part repeat="0x8000">FF</part> -- but the array behind it is 32KB. Without
// this guard dl_a_snd[14:0] WRAPS, and because the download runs in ascending
// address order the 0xFF padding lands directly on top of the program that
// was just written. z80_rom[0] ends up 0xFF instead of 0xF3.
//
// A Z80 executing 0xFF runs RST 38h forever. It never reads the PC060HA, so
// CIU status bit 0 never clears, so the 68000 spins at 0x7452 waiting for a
// sound-CPU reply that cannot arrive -- and since that wait happens BEFORE any
// video initialisation, the screen stays black while the OSD (which is
// framework-side, not core-side) carries on working normally. That was the
// exact hardware symptom, and sim/verilator/volfied_main.cpp's preload check
// now asserts on it so it cannot come back silently.
reg [7:0] z80_rom [0:32767];
always @(posedge clk_sys)
	if (dl_snd && ioctl_wr && !dl_a_snd[15]) z80_rom[dl_a_snd[14:0]] <= ioctl_dout;
reg [7:0] z80_rom_dout;
always @(posedge clk_sys) z80_rom_dout <= z80_rom[z80_rom_addr[14:0]];

// 2KB, not Rainbow's 4KB.
reg [7:0] z80_ram [0:2047];
reg [7:0] z80_ram_dout;
wire      z80_ram_cs, z80_ram_we;
always @(posedge clk_sys) begin
	if (z80_ram_cs && z80_ram_we) z80_ram[z80_a[10:0]] <= z80_dout;
	z80_ram_dout <= z80_ram[z80_a[10:0]];
end

z80_bus_decoder #(.GAME_ID(GAME_ID)) z80_decoder
(
	.clk(clk_sys), .reset(reset),
	.cpu_a(z80_a), .cpu_mreq_n(z80_mreq_n), .cpu_iorq_n(z80_iorq_n),
	.cpu_rd_n(z80_rd_n), .cpu_wr_n(z80_wr_n),
	.cpu_dout(z80_dout), .cpu_din(z80_din),
	.rom_cs(z80_rom_cs), .rom_addr(z80_rom_addr), .rom_dout(z80_rom_dout),
	.ram_cs(z80_ram_cs), .ram_we(z80_ram_we), .ram_dout(z80_ram_dout),
	.ym_reg_cs(ym_reg_cs), .ym_data_cs(ym_data_cs), .ym_dout(ym_dout),
	.ciu_port_cs(s_ciu_port_cs), .ciu_comm_cs(s_ciu_comm_cs),
	.ciu_wr(s_ciu_wr), .ciu_rd(s_ciu_rd), .ciu_comm_din(s_ciu_dout),
	.rom_bank(2'd0)                  // no bank window on this board
);

// YM2203 at 0x9000/0x9001, clocked 32MHz/8 = 4MHz, DIPs on SSG ports A/B,
// IRQ to the Z80's INT line. All four verified in volfied.cpp:430-433.
ym2203_wrapper ym2203
(
	.clk_sys(clk_sys), .reset(reset),
	.ym_reg_cs(ym_reg_cs), .ym_data_cs(ym_data_cs),
	.cpu_wr_n(z80_wr_n), .din(z80_dout), .dout(ym_dout),
	.irq_req(z80_int),
	.dswa(dswa), .dswb(dswb),
	.pause(pause), .cen_o(),
	.audio_l(audio_l), .audio_r(audio_r)
);

pc060ha_ciu u_ciu
(
	.clk(clk_sys), .reset(reset),
	.m_port_cs(ciu_port_cs), .m_comm_cs(ciu_comm_cs),
	.m_wr(~cpu_rw & ~cpu_lds_n), .m_rd(cpu_rw & ~cpu_as_n),
	.m_din(cpu_dout[7:0]), .m_dout(ciu_comm_din),
	.s_port_cs(s_ciu_port_cs), .s_comm_cs(s_ciu_comm_cs),
	.s_wr(s_ciu_wr), .s_rd(s_ciu_rd),
	.s_din(z80_dout), .s_dout(s_ciu_dout),
	.slave_nmi(z80_nmi), .slave_reset(z80_rst),
	.cmd_stb(), .cmd_byte()
);

//============================================================================
// DEBUG MENU (special build) -- pause + joystick toggles
//   btn1 (joystick_0[4]) = Force CPU priority
//   btn2 (joystick_0[5]) = High starve limit (7)
//   btn3 (joystick_0[6]) = Force display page 0
// Wire dbg_force_cpu / dbg_starve to the sdram instance one level up.
//============================================================================
wire dbg_ovl_on;
wire [23:0] dbg_ovl_rgb;

debug_menu u_debug_menu (
	.clk_sys(clk_sys),
	.pause(pause),
	.hpos(hpos), .vpos(vpos),
	.btn_a(joystick_0[4]),
	.btn_b(joystick_0[5]),
	.btn_c(joystick_0[6]),
	.dbg_force_cpu(dbg_force_cpu),
	.dbg_starve(dbg_starve),
	.dbg_force_page0(dbg_force_page0),
	.overlay_on(dbg_ovl_on),
	.overlay_rgb(dbg_ovl_rgb)
);

endmodule
