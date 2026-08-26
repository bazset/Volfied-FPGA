// =============================================================================
// volfied_hiscore.sv
// Volfied - high score table restore and save
// =============================================================================
// Author: bazset (MiSTer FPGA Taito cores)
// USED BY (cores in this project):
//   - Volfied                            (Taito C-Chip / bitmap board) - ONLY
//
// Follows rtl/twinhawk_hiscore.sv, which is the current shape for this family.
// It is a separate file rather than a shared one for the reason the update log
// records for every vendored module: Twin Hawk is released and its copy must
// not move when this core needs a change.
//
// The score table lives in main work RAM at $100200, 38 bytes. The game builds
// it during boot; the first byte settles to $00 and the last to $50, and those
// two are the gate - nothing is written into work RAM until both read back
// correctly, so a restore can never land on a half-built table. Address and
// boundary values are MAME's hiscore.dat entry, quoted verbatim:
//
//     volfied / volfiedj / volfiedjo / volfiedo / volfiedu / volfieduo:
//         @:maincpu,program,100200,26,00,50
//
// 0x26 = 38, which is also what mra/Volfied (World, rev 1) .mra declares as
// <nvram index="2" size="38"/>. The three numbers must agree or the framework
// and the core disagree about how long the file is.
//
// ONE BLOCK, unlike the Rainbow Islands sets, which have two discontiguous
// ones. That is why this module has no packed-blob mapping function: the file
// offset IS the offset from TABLE_BASE.
//
// -----------------------------------------------------------------------------
// RESTORE IS AUTOMATIC. The framework streams the .nvm in as an ordinary
// download when the game loads; it is injected as soon as the table is valid.
// A short file, or no file at all, leaves `loaded` clear and nothing is
// injected - correct for a first run.
//
// SAVING IS MANUAL, AND HAS TO BE, because of how the framework services it:
// the request the core raises is only ever polled while the OSD menu is being
// used (MENU_SAVE_CHECK). Anything that raises it repeatedly - an autosave
// timer, say - just makes the menu flash "Saving..." over and over while the
// user is trying to do something else. So: one request, when the user asks.
//
// The 38 bytes are COPIED into this module before the request goes out. The
// framework may not come and collect them until the user next opens the menu,
// and by then work RAM has moved on; the copy is what actually gets written.
//
// Work RAM has one port. The 68000 owns it whenever it is addressing it, and
// this module is granted the port on every other cycle. Reads are registered,
// so a read is: present the address, wait for a GRANTED cycle, then sample on
// the cycle immediately after it. That last part is exact, not approximate -
// the read register is shared, so one cycle later it may already hold a word
// the 68000 asked for.
// =============================================================================

`timescale 1ns / 1ps

module volfied_hiscore #(
    // volfied.cpp: map(0x100000, 0x103fff).ram();
    parameter [23:0] WORK_RAM_BASE = 24'h100000,
    parameter [23:0] TABLE_BASE    = 24'h100200,
    parameter [15:0] TABLE_LEN     = 16'd38,
    parameter [7:0]  FIRST_VAL     = 8'h00,
    parameter [7:0]  LAST_VAL      = 8'h50,
    // MAME's hiscore.dat carries a SECOND line for this game:
    //
    //     @:maincpu,program,100200,26,00,50
    //     @:maincpu,program,100201,1,50,50
    //
    // The second is one byte at $100201 - INSIDE the first block, not extra
    // data - so it is a third readiness gate rather than a second region.
    // (The word at $100200 is then $0050, and the plugin's own comment above
    // the entry is about the top score not appearing until after the first
    // attract game, which is what an extra gate would be guarding.)
    //
    // OBSERVED, NOT ENFORCED, on purpose. Adding a blocking condition can only
    // make the table harder to declare ready, and if this byte turned out not
    // to settle the way the .dat claims it would kill a feature that is
    // otherwise working. Its live value is published on dbg_gate2 and painted
    // by rtl/hs_debug.sv, so it can be confirmed on hardware and promoted to a
    // real gate afterwards if it proves out.
    parameter [23:0] GATE2_ADDR    = 24'h100201,
    parameter [7:0]  GATE2_VAL     = 8'h50,
    parameter [7:0]  NVRAM_INDEX   = 8'd2,
    // Interval between checks for the game's table, as a power of two in
    // clocks. 12 is about 85us at this core's 48MHz.
    //
    // This wants to be SHORT. The game builds its table during boot and then,
    // at some point of its own choosing, copies the top score into whatever it
    // draws the attract screen from; anything restored after that copy will
    // not appear until the game next reads the table, which is when a credit
    // is put in. The restore can only happen once the table exists, so the
    // best that can be done is to lose no time once it does.
    //
    // Polling this often is free: the check reads two bytes, and only ever on
    // a cycle the 68000 is not using work RAM.
    parameter integer POLL_BITS    = 12,
    // Interval between attract-mode refreshes, as a power of two in clocks.
    // 25 is about 0.70s at 48MHz - well inside one cycle of the attract loop,
    // and nothing like often enough to be in the 68000's way.
    parameter integer REFRESH_BITS = 25
)(
    input  logic        clk,
    input  logic        reset,

    // ---- OSD ------------------------------------------------------------
    input  logic        save_req,      // momentary "save now"

    // Level, latched by the caller: a credit has been put in, so the game now
    // owns the table. Until then the core is in attract mode.
    input  logic        game_active,

    output logic        busy_load,     // restoring
    output logic        busy_save,     // asked to save, not collected yet
    output logic        save_done,     // one pulse when the bytes have left
    output logic        save_refused,  // one pulse: asked before the table exists
    output logic        no_file,       // one pulse: table ready, but nothing to restore
    output logic        restored,      // a table was put back this run

    // ---- diagnostics, for rtl/hs_debug.sv --------------------------------
    // Everything the save/restore path depends on, published so a failure can
    // be READ off the screen rather than guessed at. All are free: they are
    // registers this module already had, or counters that cost a handful of
    // flip-flops and sit outside every timing-critical path.
    output logic [15:0] dbg_dl_bytes,  // index-2 download bytes seen
    output logic        dbg_loaded,
    output logic        dbg_table_ready,
    output logic  [7:0] dbg_gate0,     // live value at TABLE_BASE      (want FIRST_VAL)
    output logic  [7:0] dbg_gate1,     // live value at the last byte   (want LAST_VAL)
    output logic  [7:0] dbg_gate2,     // live value at GATE2_ADDR      (want GATE2_VAL)
    output logic  [7:0] dbg_presses,   // save-button presses seen
    output logic  [3:0] dbg_state,
    output logic [15:0] dbg_up_addr,   // furthest ioctl_addr the framework walked

    // ---- HPS ioctl -------------------------------------------------------
    input  logic        ioctl_download,
    input  logic        ioctl_upload,
    input  logic        ioctl_wr,
    input  logic [24:0] ioctl_addr,
    input  logic [7:0]  ioctl_dout,
    output logic [7:0]  ioctl_din,
    input  logic [7:0]  ioctl_index,
    output logic        ioctl_upload_req,

    // ---- work RAM, cycle stolen from the 68000 ---------------------------
    input  logic        wram_grant,
    output logic [12:0] wram_addr,
    output logic [7:0]  wram_wdata,
    output logic        wram_wr_hi,    // even byte address -> high lane
    output logic        wram_wr_lo,
    input  logic [15:0] wram_rdata
);

    // 64 entries for a 38 byte table: ioctl_addr[5:0] addresses it directly
    // and the spare entries cost nothing, being LUT RAM.
    logic [7:0] nvram [0:63];

    // The buffer is written by the download AND by the snapshot, so both live
    // in the one block below - a second always block driving the same array is
    // a multiple-driver error.
    logic loaded = 1'b0;      // not reset - see the capture below
    wire  nv_dl = ioctl_download && (ioctl_index == NVRAM_INDEX) && ioctl_wr;

    // ---- state ------------------------------------------------------------
    typedef enum logic [3:0] {
        H_WAIT, H_CHK_ADDR, H_CHK_WAIT, H_CHK_DATA,
        H_INJ_ADDR, H_INJ_WR,
        H_IDLE,
        H_SNAP_ADDR, H_SNAP_WAIT, H_SNAP_DATA,
        H_REQ, H_WAIT_UP, H_SAVE
    } hstate_t;

    hstate_t     state;
    logic [15:0] idx;
    // THREE gate reads now, not two. All three are taken on EVERY pass, and
    // the verdict is formed only after the third, so the debug panel always
    // shows live values for all of them -- including in the failure case,
    // which is the case worth looking at. Stopping at the first mismatch
    // would leave the very byte you want to see stale on screen.
    logic  [1:0] chk_i;
    logic        table_ready;
    logic        restored_r;
    logic [POLL_BITS-1:0]    poll;
    logic [REFRESH_BITS-1:0] refresh;
    logic        save_pending, save_req_d;

    assign restored        = restored_r;
    assign dbg_loaded      = loaded;
    assign dbg_table_ready = table_ready;
    assign dbg_state       = state;

    wire in_chk = (state == H_CHK_ADDR) || (state == H_CHK_WAIT) ||
                  (state == H_CHK_DATA);

    // Gate 2 is an absolute address rather than an offset, so it is expressed
    // as one and the offset form is used for the other two.
    wire [15:0] chk_off  = (chk_i == 2'd0) ? 16'd0 : (TABLE_LEN - 16'd1);
    wire [23:0] chk_addr = (chk_i == 2'd2) ? GATE2_ADDR
                                           : (TABLE_BASE + 24'(chk_off));

    wire [15:0] cur_off = in_chk ? chk_off : idx;

    wire [23:0] cur_byte_addr = in_chk ? chk_addr : (TABLE_BASE + 24'(cur_off));
    wire [12:0] cur_word_idx  = 13'((cur_byte_addr - WORK_RAM_BASE) >> 1);
    wire        cur_is_even   = ~cur_byte_addr[0];
    // Big-endian: an even byte address selects the high lane.
    wire [7:0]  cur_rd_byte   = cur_is_even ? wram_rdata[15:8] : wram_rdata[7:0];

    assign busy_load = (state == H_CHK_ADDR) || (state == H_CHK_WAIT) ||
                       (state == H_CHK_DATA) || (state == H_INJ_ADDR) ||
                       (state == H_INJ_WR);
    assign busy_save = (state == H_SNAP_ADDR) || (state == H_SNAP_WAIT) ||
                       (state == H_SNAP_DATA) || (state == H_REQ) ||
                       (state == H_WAIT_UP)   || (state == H_SAVE);

    always_ff @(posedge clk) save_req_d <= reset ? 1'b0 : save_req;

    // Serving the framework: one register off ioctl_addr, straight out of the
    // copy. Nothing here waits on the 68000.
    always_ff @(posedge clk) ioctl_din <= nvram[ioctl_addr[5:0]];

    always_ff @(posedge clk) begin
        save_done    <= 1'b0;
        save_refused <= 1'b0;
        no_file      <= 1'b0;

        // Diagnostic counters. Deliberately NOT reset-gated: after a manual
        // reset you still want to know how many bytes the framework sent for
        // this .mra, and the download that delivered them happened while
        // reset was asserted.
        if (nv_dl)        dbg_dl_bytes <= dbg_dl_bytes + 16'd1;
        if (ioctl_upload) dbg_up_addr  <= ioctl_addr[15:0];

        // The incoming .nvm is captured WHATEVER RESET IS DOING, and `loaded`
        // is never cleared by reset.
        //
        // The framework sends the file as an ordinary download while the core
        // is loading, and the core - like every core - holds reset for the
        // whole of any download (Volfied.sv: reset includes ioctl_download).
        // Anything here that waited for reset to be released would therefore
        // never see a single byte of the file, and the table could never be
        // restored. THAT IS EXACTLY WHY THE FEATURE NEVER WORKED ON THE
        // RAINBOW ISLANDS BUILD, where hiscore_nvram.sv sets `loaded` in the
        // else branch of `if (reset)` and is fed the download-inclusive reset:
        // no load, and because the save is gated on having restored, no save
        // either. One reset term, both halves of the feature.
        //
        // The buffer is a mailbox from the framework, not game state, so it is
        // right that a reset leaves it alone: after a manual reset the game
        // rebuilds its table and the same file is put back into it.
        if (nv_dl) begin
            if (ioctl_addr < 25'(TABLE_LEN)) nvram[ioctl_addr[5:0]] <= ioctl_dout;
            if (ioctl_addr == 25'(TABLE_LEN - 16'd1)) loaded <= 1'b1;
        end

        if (reset) begin
            state            <= H_WAIT;
            idx              <= 16'd0;
            chk_i            <= 2'd0;
            table_ready      <= 1'b0;
            restored_r       <= 1'b0;
            save_pending     <= 1'b0;
            wram_wr_hi       <= 1'b0;
            wram_wr_lo       <= 1'b0;
            ioctl_upload_req <= 1'b0;
            poll             <= '0;
            refresh          <= '0;
        end else begin
            // Momentary OSD press. Held off until the table exists so a press
            // during boot cannot put a half-built table over a good file - and
            // say so, rather than silently doing nothing.
            //
            // dbg_presses counts every press REGARDLESS of what is done with
            // it, which is the point: if the panel shows 0 after pressing the
            // menu entry, the fault is in the menu string or the status bit,
            // not in anything below here. That is exactly how the "R58" vs
            // "T[58]" defect would have been spotted in one look.
            if (save_req && !save_req_d) begin
                dbg_presses <= dbg_presses + 8'd1;
                if (table_ready) save_pending <= 1'b1;
                else             save_refused <= 1'b1;
            end

            case (state)
            // Poll slowly for the game to build its table. Checking every
            // clock would contend with the 68000 for no benefit.
            H_WAIT: begin
                poll <= poll + 1'b1;
                if (&poll) begin
                    chk_i <= 2'd0;
                    state <= H_CHK_ADDR;
                end
            end

            H_CHK_ADDR: begin
                wram_addr <= cur_word_idx;
                state     <= H_CHK_WAIT;
            end

            // The address only reaches the RAM on a GRANTED cycle, and the
            // read is registered, so the data is there on the cycle straight
            // after the grant - and only on that cycle. The next cycle the
            // 68000 may have the port back and the register holds ITS word.
            // So: leave on the grant itself, sample in the state after.
            H_CHK_WAIT: if (wram_grant) state <= H_CHK_DATA;

            // Capture all three, THEN judge. dbg_gate0/1 are the two that
            // actually gate; dbg_gate2 is observed only (see GATE2_ADDR).
            H_CHK_DATA: begin
                case (chk_i)
                    2'd0: dbg_gate0 <= cur_rd_byte;
                    2'd1: dbg_gate1 <= cur_rd_byte;
                    default: dbg_gate2 <= cur_rd_byte;
                endcase

                if (chk_i != 2'd2) begin
                    chk_i <= chk_i + 2'd1;
                    state <= H_CHK_ADDR;
                end
                else if ((dbg_gate0 == FIRST_VAL) && (dbg_gate1 == LAST_VAL)) begin
                    table_ready <= 1'b1;
                    idx         <= 16'd0;
                    // Restore only when there is actually a file. Say so when
                    // there is not: "no save file yet" and "the save path is
                    // broken" look identical from the sofa otherwise, and that
                    // ambiguity is most of what made this feature hard to
                    // trust. The pulse is edged on table_ready so it is said
                    // once, not every poll.
                    if (loaded && !restored_r) state <= H_INJ_ADDR;
                    else begin
                        if (!loaded && !table_ready) no_file <= 1'b1;
                        state <= H_IDLE;
                    end
                end
                else state <= H_WAIT;                 // not built yet
            end

            H_INJ_ADDR: begin
                wram_addr  <= cur_word_idx;
                wram_wdata <= nvram[idx[5:0]];
                wram_wr_hi <=  cur_is_even;
                wram_wr_lo <= ~cur_is_even;
                state      <= H_INJ_WR;
            end

            // The strobes are ANDed with the grant outside, so the write lands
            // on the first granted cycle and not before.
            H_INJ_WR: if (wram_grant) begin
                wram_wr_hi <= 1'b0;
                wram_wr_lo <= 1'b0;
                if (idx == (TABLE_LEN - 16'd1)) begin
                    restored_r <= 1'b1;
                    state      <= H_IDLE;
                end else begin
                    idx   <= idx + 16'd1;
                    state <= H_INJ_ADDR;
                end
            end

            // ---- attract mode -------------------------------------------
            // The restore itself can only happen once the game has built its
            // table, and by then the game has already taken its own copy of
            // the top score for the attract screens - so a single injection
            // leaves the attract display showing the default until a credit
            // makes the game read the table again.
            //
            // So while no credit has been put in, put the table back
            // periodically. The attract loop rereads it each time round, and
            // the saved scores appear there instead of only in play.
            //
            // This STOPS the moment a credit is inserted. From then on the
            // table belongs to the game, and writing to it would undo the
            // player's own score as they set it.
            H_IDLE:
                if (save_pending) begin
                    save_pending <= 1'b0;
                    idx          <= 16'd0;
                    state        <= H_SNAP_ADDR;
                end
                else if (!game_active && loaded && restored_r) begin
                    refresh <= refresh + 1'b1;
                    if (&refresh) begin
                        idx   <= 16'd0;
                        state <= H_INJ_ADDR;
                    end
                end

            // ---- copy the live table into the buffer ----------------------
            H_SNAP_ADDR: begin
                wram_addr <= cur_word_idx;
                state     <= H_SNAP_WAIT;
            end

            H_SNAP_WAIT: if (wram_grant) state <= H_SNAP_DATA;

            H_SNAP_DATA: begin
                nvram[idx[5:0]] <= cur_rd_byte;
                if (idx == (TABLE_LEN - 16'd1))
                    state <= H_REQ;
                else begin
                    idx   <= idx + 16'd1;
                    state <= H_SNAP_ADDR;
                end
            end

            // The framework latches the rising edge of this and reports it
            // through its own status word; it is collected the next time the
            // menu runs, which is usually immediately.
            H_REQ: begin
                ioctl_upload_req <= 1'b1;
                state            <= H_WAIT_UP;
            end

            H_WAIT_UP:
                if (ioctl_upload) begin
                    ioctl_upload_req <= 1'b0;
                    state            <= H_SAVE;
                end

            H_SAVE:
                if (!ioctl_upload) begin
                    save_done <= 1'b1;
                    state     <= H_IDLE;
                end

            default: state <= H_WAIT;
            endcase
        end
    end

endmodule
