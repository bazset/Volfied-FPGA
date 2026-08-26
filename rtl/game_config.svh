//============================================================================
// game_config.svh - per-game configuration for the multi-game build
//
// One place to answer "where does this game put its RAM, its tilemaps, its
// sprites and its protection chip", so that adding a sister board is a table
// entry plus a .mra rather than an edit to the decoder.
//
// USAGE
//   `include "game_config.svh"
//   module foo #(parameter int GAME_ID = `GAME_RAINBOW) ( ... );
//     localparam [23:0] WORK_RAM_BASE = `CFG_WORK_RAM_BASE(GAME_ID);
//
// Everything here is a compile-time constant, so an unselected game costs
// nothing: the comparisons fold away and Quartus builds only the decode for
// the GAME_ID actually chosen.
//
//----------------------------------------------------------------------------
// STATUS -- READ THIS BEFORE ADDING A GAME
//
// Only GAME_RAINBOW and GAME_RAINBOW_EXTRA are IMPLEMENTED AND USABLE. They
// are the same PCB (Taito B22/B39: 68000 + Z80 + YM2151 + PC080SN + PC090OJ +
// PC060HA + TC0030CMD C-chip), so Extra is a ROM change, not a hardware
// change, and the entries below are identical by derivation rather than by
// coincidence.
//
// GAME_RASTAN's table below is now FULLY POPULATED and verified against
// rastan.cpp, but Rastan STILL DOES NOT RUN: the table is necessary and not
// sufficient. Four pieces of RTL are outstanding, in the order they should be
// done:
//
//   1. INPUT PORTS. Rastan has no C-chip; it reads P1/P2/SPECIAL/SYSTEM/
//      DSWA/DSWB as plain 68000 words in the 0x390000 block. The decoder has
//      no such path -- Rainbow Islands gets all of this through the C-chip.
//      Smallest item, and nothing else can be tested until it exists.
//   2. IRQ LEVEL. cpu68k_wrapper.sv hard-codes IPL 4 in its ipl_n; Rastan
//      needs 5. One line, but it must take CFG_VBL_IRQ_LEVEL, not a literal.
//   3. VIDEO GEOMETRY. Y_OFFSET 16 -> 8 and 224 -> 240 visible lines, applied
//      consistently to video.sv and BOTH renderers.
//   4. MSM5205 ADPCM. The big one, and the only genuinely new chip. Rastan's
//      percussion and voices live there, so without it the game runs and the
//      music plays but it sounds wrong.
//
// GAME_CADASH and GAME_VOLFIED remain PLACEHOLDERS with no table at all:
//
//   Cadash  - different I/O and comms silicon (TC0220IOC, TC0140SYT) and, in
//             the network sets, a second CPU sharing RAM.
//   Volfied - VERIFIED as the hardest of the three, not merely assumed:
//             ym2203_device (not YM2151, and it is also how Volfied reads its
//             DIPs), a BITMAP playfield at 0x400000 plotted by
//             refresh_pixel_layer() with no PC080SN anywhere, ROT270, and an
//             8192-entry palette. See mra/Volfied (World, rev 1) .mra.
//
// Nothing here is a claim that a game runs. The only games that run are
// GAME_RAINBOW and GAME_RAINBOW_EXTRA.
//============================================================================

`ifndef GAME_CONFIG_SVH
`define GAME_CONFIG_SVH

`define GAME_RAINBOW        0
`define GAME_RAINBOW_EXTRA  1
`define GAME_RASTAN         2
`define GAME_CADASH         3
`define GAME_VOLFIED        4

//----------------------------------------------------------------------------
// 68000 memory map.
//
// Rainbow Islands values are VERIFIED verbatim from rbisland_map() in
// src/mame/taito/rbisland.cpp -- see the table in doc/ASSUMPTIONS.md, which
// records that every size here matches the arrays the core actually
// allocates. Do not "tidy" these numbers; they are quoted, not chosen.
//
//     map(0x000000, 0x07ffff).rom();
//     map(0x10c000, 0x10ffff).ram();
//     map(0x200000, 0x200fff).ram().w(palette).share("palette");
//     map(0x201000, 0x203fff).ram();
//     map(0x390000, 0x390003).portr("DSWA");
//     map(0x3a0000, 0x3a0001).w(sprite_ctrl_w);
//     map(0x3b0000, 0x3b0003).portr("DSWB");
//     map(0x3c0000, 0x3c0003).w(watchdog);
//     map(0x3e0001, 0x3e0001).w(ciu master_port_w);
//     map(0x3e0003, 0x3e0003).rw(ciu master_comm_r/w);
//     map(0x800000, 0x800fff).rw(cchip);
//     map(0xc00000, 0xc0ffff).rw(pc080sn);
//     map(0xc20000, 0xc20003).w(pc080sn yscroll);
//     map(0xc40000, 0xc40003).w(pc080sn xscroll);
//     map(0xc50000, 0xc50003).w(pc080sn ctrl);
//     map(0xd00000, 0xd03fff).rw(pc090oj);
//----------------------------------------------------------------------------

// Rainbow Islands and Rainbow Islands Extra share one map. Extra (rbislande)
// uses the same MACHINE_CONFIG and the same address_map in MAME; only the ROM
// set and the C-chip EPROM differ, and both of those are the .mra's business,
// not the decoder's.
//
// RASTAN is folded in below. Its values are VERIFIED verbatim from
// rastan_state::main_map() in src/mame/taito/rastan.cpp, and the striking
// result is how little moves: the whole video and comms block -- tilemaps,
// both scroll registers, the PC080SN control word, sprite RAM, the CIU, work
// RAM, palette and the watchdog -- sits at BYTE-IDENTICAL addresses. Only
// three entries differ, and two of those are inputs.
//
// The ternaries are on GAME_ID, a parameter, so every one of these folds to a
// constant at elaboration. Selecting one game costs nothing for the others.
`define CFG_ROM_BASE(g)        24'h000000
// Rastan populates 384KB, Rainbow Islands 512KB. The decode compares
// cpu_a[23:19] either way, so the short ROM simply leaves its top unaddressed.
`define CFG_ROM_TOP(g)         (((g) == `GAME_RASTAN) ? 24'h05FFFF : 24'h07FFFF)
`define CFG_WORK_RAM_BASE(g)   24'h10C000
`define CFG_WORK_RAM_TOP(g)    24'h10FFFF
`define CFG_PALETTE_BASE(g)    24'h200000
`define CFG_PALETTE_TOP(g)     24'h200FFF
// Rastan has no extension RAM at 0x201000. Pointed at an address it never
// generates rather than given a "disabled" flag, so the decoder needs no
// special case.
`define CFG_EXT_RAM_BASE(g)    (((g) == `GAME_RASTAN) ? 24'hFF0000 : 24'h201000)
`define CFG_EXT_RAM_TOP(g)     (((g) == `GAME_RASTAN) ? 24'hFF0000 : 24'h203FFF)
// Rastan groups every input port in one 0x390000 block, 2 bytes apart:
//   0x390000 P1  0x390002 P2  0x390004 SPECIAL
//   0x390006 SYSTEM          0x390008 DSWA     0x39000A DSWB
// Rainbow Islands has no P1/P2/SYSTEM ports at all -- the C-chip supplies
// them -- and puts its two DIP ports at 0x390000 and 0x3B0000.
`define CFG_DSWA_BASE(g)       (((g) == `GAME_RASTAN) ? 24'h390008 : 24'h390000)
`define CFG_DSWB_BASE(g)       (((g) == `GAME_RASTAN) ? 24'h39000A : 24'h3B0000)
`define CFG_P1_BASE(g)         24'h390000
`define CFG_P2_BASE(g)         24'h390002
`define CFG_SPECIAL_BASE(g)    24'h390004
`define CFG_SYSTEM_BASE(g)     24'h390006
`define CFG_SPRCTRL_BASE(g)    (((g) == `GAME_RASTAN) ? 24'h380000 : 24'h3A0000)
`define CFG_WATCHDOG_BASE(g)   24'h3C0000
`define CFG_CIU_BASE(g)        24'h3E0000
// Rastan has NO C-chip. Same trick as EXT_RAM: parked out of reach.
`define CFG_CCHIP_MEM_BASE(g)  (((g) == `GAME_RASTAN) ? 24'hFE0000 : 24'h800000)
`define CFG_CCHIP_ASIC_BASE(g) (((g) == `GAME_RASTAN) ? 24'hFE0800 : 24'h800800)
`define CFG_TILEMAP_BASE(g)    24'hC00000
`define CFG_YSCROLL_BASE(g)    24'hC20000
`define CFG_XSCROLL_BASE(g)    24'hC40000
`define CFG_VCUCTRL_BASE(g)    24'hC50000
`define CFG_SPRITERAM_BASE(g)  24'hD00000

//----------------------------------------------------------------------------
// Per-game hardware traits that are NOT addresses.
//
// Each is quoted from the driver, and each is a thing that will silently
// produce a plausible-but-wrong picture or a dead CPU if left at the Rainbow
// Islands value.
//----------------------------------------------------------------------------

// VBlank interrupt level.
//   rbisland.cpp: set_input_line(4, HOLD_LINE)
//   rastan.cpp:   m_maincpu->set_vblank_int("screen", irq5_line_hold)
// cpu68k_wrapper.sv currently hard-codes level 4 in its ipl_n.
`define CFG_VBL_IRQ_LEVEL(g)   (((g) == `GAME_RASTAN) ? 3'd5 : 3'd4)

// First VISIBLE raster line, and how many lines are visible.
//   rbisland.cpp: set_visarea(0*8, 40*8-1, 2*8, 30*8-1)  ->  16..239, 224 lines
//   rastan.cpp:   set_visarea(0*8, 40*8-1, 1*8, 31*8-1)  ->   8..247, 240 lines
// Y_OFFSET must match across pc080sn_layer_renderer and pc090oj_renderer or
// the tilemap and sprite layers sit on different rows -- the exact defect
// that hid the Rainbow Islands HUD (doc/DEBUG_JOURNAL.md section 2.2).
`define CFG_Y_OFFSET(g)        (((g) == `GAME_RASTAN) ? 9'd8   : 9'd16)
`define CFG_V_VISIBLE(g)       (((g) == `GAME_RASTAN) ? 10'd240 : 10'd224)

// Graphics ROM byte order.
//   rbisland.cpp: ROM_LOAD16_WORD_SWAP for tiles and the first 512KB of
//                 sprites, so gfx_rom_loader swaps below that boundary
//   rastan.cpp:   ROM_LOAD16_BYTE throughout -- a plain even/odd interleave,
//                 nothing to swap
// Getting this wrong byte-swaps every tile and sprite, which looks like
// corruption rather than like a configuration error.
`define CFG_GFX_SWAP_BELOW(g)  (((g) == `GAME_RASTAN) ? 25'h000000 : 25'h080000)
`define CFG_OBJ_SWAP_BELOW(g)  (((g) == `GAME_RASTAN) ? 25'h000000 : 25'h080000)

// Does this game have a TC0030CMD C-chip at all?
`define CFG_HAS_CCHIP(g)       (((g) == `GAME_RASTAN) ? 1'b0 : 1'b1)

// Does it have an MSM5205 ADPCM channel? Rastan does, on the Z80 side at
// 0xB000 (address), 0xC000 (start) and 0xD000 (stop), clocked at 384kHz
// through an LS157 nibble mux. NOT IMPLEMENTED -- see the STATUS block.
`define CFG_HAS_MSM5205(g)     (((g) == `GAME_RASTAN) ? 1'b1 : 1'b0)

//============================================================================
// VOLFIED
//
// Addresses below are VERIFIED verbatim from volfied_state::main_map() in
// src/mame/taito/volfied.cpp. They are recorded here because they are cheap
// to get right once and expensive to re-derive -- NOT because adding them
// brings Volfied any closer to running. Read section 6 of doc/ARCHITECTURE.md
// before doing anything with them.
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
//     map(0xe00001/3)        .rw(ciu master_port/master_comm);
//     map(0xf00000, 0xf00fff).rw(cchip);
//
// TWO THINGS THE ADDRESS TABLE ALONE DOES NOT CAPTURE, and both bite:
//
//   * The program space is NOT a flat 1MB. It is 0x000000-0x03FFFF (program)
//     and 0x080000-0x0FFFFF (tile data the 68000 reads to plot with), with a
//     genuine unmapped hole between them. More importantly the DECODE WIDTH
//     changes: Rainbow Islands compares cpu_a[23:19] (512KB), Volfied needs
//     cpu_a[23:20] (1MB). rbisland_bus_decoder.sv hard-codes those widths
//     next to each base on purpose -- they describe how much of the address
//     the board decodes, which is a property of the wiring, not of the base.
//     Supporting Volfied means making the WIDTHS per-game too, not just the
//     bases.
//
//   * There is no PC080SN anywhere in the driver, so TILEMAP/YSCROLL/XSCROLL/
//     VCUCTRL have no meaning here. They are parked out of reach rather than
//     given a disable flag, same trick as Rastan's C-chip.
//============================================================================
`define CFG_VOLFIED_ROM_BASE        24'h000000
`define CFG_VOLFIED_ROM_TOP         24'h0FFFFF
`define CFG_VOLFIED_WORK_RAM_BASE   24'h100000
`define CFG_VOLFIED_WORK_RAM_TOP    24'h103FFF
`define CFG_VOLFIED_SPRITERAM_BASE  24'h200000
`define CFG_VOLFIED_BITMAP_BASE     24'h400000
`define CFG_VOLFIED_BITMAP_TOP      24'h47FFFF
`define CFG_VOLFIED_PALETTE_BASE    24'h500000
`define CFG_VOLFIED_PALETTE_TOP     24'h503FFF
`define CFG_VOLFIED_VIDMASK_BASE    24'h600000
`define CFG_VOLFIED_SPRCTRL_BASE    24'h700000
`define CFG_VOLFIED_VIDCTRL_BASE    24'hD00000
`define CFG_VOLFIED_CIU_BASE        24'hE00000
`define CFG_VOLFIED_CCHIP_MEM_BASE  24'hF00000
`define CFG_VOLFIED_CCHIP_ASIC_BASE 24'hF00800

// Palette DEPTH in entries, not an address.
//   rbisland.cpp / rastan.cpp: set_format(xBGR_555, 2048)
//   volfied.cpp:               set_format(xBGR_555, 8192)
// rbisland_top.sv keeps TWO copies of palette RAM (a CPU-side one and a
// video-side one), so going to 8192 costs 2 x 8192 x 16 = 262,144 bits
// against the 65,536 bits the 2048-entry pair uses now. That fits.
`define CFG_PALETTE_ENTRIES(g) (((g) == `GAME_VOLFIED) ? 14'd8192 : 14'd2048)

// The BITMAP playfield: 2 pages x 256 rows x 512 columns x 16 bits, page
// selected by video_ctrl bit 0. 524,288 BYTES = 4,194,304 bits.
//
// THIS IS THE WHOLE PROBLEM. The device has 5,662,720 bits of block RAM in
// total and this core already uses 3,366,376 of them, leaving 2,296,344 free.
// The bitmap needs 4,194,304 -- nearly twice what is free, and 74% of the
// entire device even if the core were empty. It CANNOT live in block RAM, so
// it has to live in SDRAM, and that is a memory-system change rather than a
// video change. See doc/ARCHITECTURE.md section 6.
`define CFG_HAS_BITMAP(g)      (((g) == `GAME_VOLFIED) ? 1'b1 : 1'b0)
`define CFG_HAS_TILEMAP(g)     (((g) == `GAME_VOLFIED) ? 1'b0 : 1'b1)

// Sound chip. Volfied is the only one of the five that is not a YM2151, and
// it also reads its DIP switches THROUGH the chip's port A/B, so the two are
// one problem rather than two.
`define CFG_HAS_YM2203(g)      (((g) == `GAME_VOLFIED) ? 1'b1 : 1'b0)

// Screen orientation. ROT270 per volfied.cpp's GAME() line.
`define CFG_ROT270(g)          (((g) == `GAME_VOLFIED) ? 1'b1 : 1'b0)

//----------------------------------------------------------------------------
// HIGH SCORE RAM WINDOW
//
// The bytes the framework saves to /media/fat/config/NVRAM/<setname>.nvm.
//
// NOW FILLED IN, from route 1 of the two the previous version of this comment
// listed: MAME's own hiscore.dat, quoted verbatim. Its format is documented
// at the top of that file:
//
//   @<cputag>,<addressspace>,<address>,<length>,<value to wait for in the
//   first byte/word>,<value to wait for in the last byte/word>
//
//   rbisland / rbislando:
//       @:maincpu,program,10d0cc,32,00,32
//       @:maincpu,program,10e1f2,04,00,00
//   rbislande:
//       @:maincpu,program,10d0d2,32,00,33
//       @:maincpu,program,10e1b6,04,00,00
//   volfied / volfiedj / volfiedjo / volfiedo / volfiedu / volfieduo:
//       @:maincpu,program,100200,26,00,50
//       @:maincpu,program,100201,1,50,50
//
// RE-VERIFIED against hiscore.dat line 17151 on 2026-08-12. VOLFIED HAS TWO
// LINES, and the second was missed the first time round. It is ONE BYTE at
// 0x100201, which sits INSIDE the first block -- so it is a third readiness
// GATE, not a second data region, and CFG_HS_TOTAL stays 38. (MAME's own
// plugin would write 39 bytes, the last duplicating byte 1.) The gate is
// carried on volfied_hiscore.sv's GATE2_ADDR/GATE2_VAL, where it is READ and
// displayed but deliberately not enforced -- see that file.
//
// THREE THINGS HERE THAT A SINGLE "~0x10C000" WOULD HAVE GOT WRONG:
//
//  1. RAINBOW ISLANDS AND RAINBOW ISLANDS EXTRA DO NOT SHARE A WINDOW.
//     Extra's table is 6 bytes further on (0x10D0D2) and its second block is
//     60 bytes EARLIER (0x10E1B6). This core ships both from one RBF, so a
//     single hard-coded window would restore Rainbow's saved bytes on top of
//     whatever Extra keeps at those addresses -- live work RAM, not a score
//     table. That is the corrupt-on-restore failure the old comment warned
//     about, and it would have been blamed on the save path.
//
//  2. IT IS TWO DISCONTIGUOUS BLOCKS, NOT ONE WINDOW. The gap between them
//     is ~4.3KB of live work RAM. Saving the span would work; RESTORING it
//     would stamp 4.3KB of stale state over a running game. The NVRAM blob
//     is therefore block0 ++ block1, packed, and the restore walks two
//     ranges.
//
//  3. 0x10C000 IS THE BASE OF WORK RAM, NOT THE TABLE. Both blocks sit well
//     inside `map(0x10c000, 0x10ffff).ram()`, which is the only thing that
//     address confirms.
//
// THE START/END BYTES ARE NOT DECORATION. hiscore.dat's 5th and 6th fields
// are the values the plugin waits to see at the first and last byte of a
// block before it considers the game's own table initialised. Restoring
// before that point loses the data, because the game's boot-time table setup
// runs afterwards and overwrites it. rtl/hiscore_nvram.sv polls for exactly
// these values, which is why they are carried here rather than dropped.
`define CFG_HS_BLK0_BASE(g)  (((g) == `GAME_VOLFIED)       ? 24'h100200 : \
                              ((g) == `GAME_RAINBOW_EXTRA) ? 24'h10D0D2 : 24'h10D0CC)
`define CFG_HS_BLK0_LEN(g)   (((g) == `GAME_VOLFIED)       ? 16'h0026   : 16'h0032)
`define CFG_HS_BLK0_FIRST(g)  8'h00
`define CFG_HS_BLK0_LAST(g)  (((g) == `GAME_VOLFIED)       ? 8'h50      : \
                              ((g) == `GAME_RAINBOW_EXTRA) ? 8'h33      : 8'h32)

// Volfied has ONE block; the Rainbow sets have two. Length 0 means "absent".
`define CFG_HS_BLK1_BASE(g)  (((g) == `GAME_VOLFIED)       ? 24'h000000 : \
                              ((g) == `GAME_RAINBOW_EXTRA) ? 24'h10E1B6 : 24'h10E1F2)
`define CFG_HS_BLK1_LEN(g)   (((g) == `GAME_VOLFIED)       ? 16'h0000   : 16'h0004)
`define CFG_HS_BLK1_FIRST(g)  8'h00
`define CFG_HS_BLK1_LAST(g)   8'h00

// Total NVRAM blob size, which MUST equal the .mra's <nvram size="..."/>.
//   Rainbow / Extra : 0x32 + 0x04 = 54 bytes
//   Volfied         : 0x26        = 38 bytes
`define CFG_HS_TOTAL(g)      (((g) == `GAME_VOLFIED) ? 16'd38 : 16'd54)

// Kept as the OLD names so nothing that still refers to them breaks; they now
// describe block 0 rather than a single window.
`define CFG_HS_BASE(g)         `CFG_HS_BLK0_BASE(g)
`define CFG_HS_LEN(g)          `CFG_HS_BLK0_LEN(g)

//----------------------------------------------------------------------------
// VOLFIED TRAITS THAT ARE NEITHER ADDRESSES NOR SIZES
//----------------------------------------------------------------------------

// C-CHIP CLOCK. NOT the same across the family, contrary to the "the /4
// C-chip clock enable" line in ROADMAP.md's abstraction-layer section:
//     rbisland.cpp: TAITO_CCHIP(config, m_cchip, 12_MHz_XTAL);
//     volfied.cpp:  TAITO_CCHIP(config, m_cchip, 20_MHz_XTAL / 2);  // 10 MHz
// 48MHz/12MHz is a clean divide-by-4; 48/10 is 4.8 and needs a fractional
// enable. Expressed as a numerator over 48 so volfied_cchip.sv can build
// either with one accumulator.
`define CFG_CCHIP_CLK_NUM(g)   (((g) == `GAME_VOLFIED) ? 6'd10 : 6'd12)

// SPRITE COLOUR BANK. The two games compute it differently, and using
// Rainbow's on Volfied puts every sprite in the wrong 16-colour group.
//     rbisland.cpp: sprite_colbank = (sprite_ctrl & 0xe0) >> 1;
//     volfied.cpp:  sprite_colbank = 0x100 | ((sprite_ctrl & 0x3c) << 2);
// Volfied's is 9 bits, so with the 4 pixel bits the sprite palette index is
// 13 bits -- entries 0x1000-0x1FFF of the 8192-entry palette. The bitmap
// layer produces a 12-bit index (0x000-0xFFF), so the two never collide.
`define CFG_SPR_COLBANK_W(g)   (((g) == `GAME_VOLFIED) ? 5'd9  : 5'd7)

`endif // GAME_CONFIG_SVH
