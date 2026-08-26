//============================================================================
// sdram_arbiter.sv - ROM-download / 68000-CPU-read multiplexer for one
// port of rtl/sdram.sv
//
// The real Sorgelig SDRAM controller uses a toggle-based req/ack
// handshake per port: the caller flips its req bit to start a new
// access and the controller flips the matching ack bit back once it's
// done, so "busy" is simply (req != ack). This module drives one such
// port from two mutually-exclusive sources:
//   - ROM download writes (HPS ioctl stream, one byte per ioctl_wr pulse)
//   - 68000 runtime reads (a new access starts on the rising edge of
//     rom_cs, i.e. the start of a fresh 68000 bus cycle addressing ROM)
//
// The two sources never overlap in time by construction: rbisland_top's
// reset input stays asserted for the whole ioctl_download window (see
// Rbisland.sv), which holds the 68000 core in reset and therefore
// unable to issue any bus cycles until downloading finishes. That means
// this module doesn't need real concurrent arbitration or request-type
// tracking -- a plain mode mux (dl_en) is sufficient and correct here,
// not a shortcut.
//
// Byte lane convention matches 68000 big-endian: an EVEN download byte
// address is the CPU's high byte (D15-D8, SDRAM wrh), an ODD address is
// the low byte (D7-D0, SDRAM wrl) -- i.e. UDS/LDS convention already
// used throughout rbisland_bus_decoder.sv.
//
// CORRECTION (found while building gfx_rom_loader.sv, which shares this
// module's original design): the first version of this module derived
// "busy"/"cpu_ready" purely combinationally from sdram_req/sdram_ack/
// req_was_cpu. On the exact cycle a *second* (or later) CPU read is
// launched, those signals still hold their *previous* access's settled
// values for that one cycle (nonblocking assignments haven't committed
// yet), so cpu_ready could misfire true for one cycle at the start of a
// brand new access -- acking the 68000 with the *previous* address's
// stale sdram_dout instead of waiting for the new one. Fixed below with
// an explicit req_pending flag that's set the same cycle a request is
// issued, closing the race a same-cycle comparison couldn't catch.
// Verified against sim/tb_sdram_arbiter.sv (back-to-back CPU reads to
// different addresses, each returning its own correct data).
//============================================================================

// BASE is this client's start address in the SDRAM chip, as a WORD address
// (i.e. byte address >> 1). The three ports of rtl/sdram.sv are independent
// request queues into ONE physical chip, not three separate memories, so
// every client must be given its own non-overlapping window. Without it the
// tile and sprite loaders -- whose download addresses are also relative to
// their own region start, and so also begin at 0 -- write straight over the
// 68000 program ROM.
// AUX_BASE is a SECOND, independent window on this same port, used by the
// YM script blob. It gets its own base because its download addresses are
// relative to its own region just like every other client's.
// ---------------------------------------------------------------------------
// VOLFIED: THE VRAM CHANNEL
//
// Volfied's 68000 reads and writes a 512KB bitmap in SDRAM as well as
// fetching its program from ROM. Those are two windows but ONE requester --
// a 68000 performs exactly one bus cycle at a time and can never have a ROM
// fetch and a VRAM access outstanding together. So this is a third client
// here rather than a fourth SDRAM port: it costs one more branch in the
// launch chain instead of a whole port, and the mutual exclusion is
// structural rather than something that has to be arbitrated.
//
// It differs from the ROM client in two ways that do need real logic:
//   - it WRITES as well as reads, so the byte lanes come from the caller
//     (volfied_bitmap.sv has already folded video_mask into them, and has
//     already done any read-modify-write the bit mask needed)
//   - it is addressed from VRAM_BASE, not BASE
//
// VRAM_BASE defaults to word 0x400000 (byte 0x800000), which is SDRAM bank 1
// -- clear of the four ROM regions, which all sit in bank 0.
//
// Tie vram_req to vram_ack and the whole channel folds away for games that
// have no bitmap.
// ---------------------------------------------------------------------------
module sdram_arbiter #(parameter [24:1] BASE      = 24'h000000,
                       parameter [24:1] AUX_BASE  = 24'h180000,
                       parameter [24:1] VRAM_BASE = 24'h400000)
(
	input             clk,
	input             reset,

	// ---- ROM download (HPS ioctl) side ----------------------------------
	input             dl_en,     // ioctl_download && ioctl_index == IDX_MAIN
	input             dl_wr,     // one-cycle pulse per downloaded byte
	input      [24:0] dl_addr,   // byte address (ioctl_addr)
	input       [7:0] dl_data,

	// ---- 68000 runtime read side -----------------------------------------
	input             cpu_sel,   // rom_cs from rbisland_bus_decoder.sv
	input      [23:1] cpu_addr,  // 68000 word address
	output            cpu_ready, // level, true once dout is valid for this access
	output     [15:0] cpu_dout,

	// ---- AUX client: YM script blob ---------------------------------------
	// Read-only at run time, written once during the ioctl download. Lowest
	// priority of the three, and it can afford to be: the script player
	// consumes roughly 750 words a second against the 68000's millions, and it
	// is entirely latency-tolerant because every fetch is a handshake.
	input             aux_dl_en,
	input             aux_dl_wr,
	input      [24:0] aux_dl_addr,   // byte address within the aux region
	input       [7:0] aux_dl_data,

	input             aux_rd_req,    // level; rising edge starts a read
	input      [23:1] aux_rd_addr,   // word address within the aux region
	output reg        aux_rd_ready,  // one-cycle pulse when aux_rd_dout is valid
	output reg [15:0] aux_rd_dout,

	// ---- VRAM client: Volfied's bitmap, 68000 side ------------------------
	// Toggle protocol, matching the SDRAM controller's own: flip vram_req to
	// start an access, this module flips vram_ack back when it is done.
	// Ranked ABOVE the YM script blob and below the 68000's ROM fetch: it is
	// the same CPU waiting either way, so the order between them only
	// affects which of two mutually exclusive requests is tested first.
	input             vram_req,
	output reg        vram_ack,
	input      [18:1] vram_addr,     // word offset inside the 512KB window
	input      [15:0] vram_din,
	output reg [15:0] vram_dout,
	input             vram_wrl,
	input             vram_wrh,

	// ---- SDRAM port (one of the 3 ports in rtl/sdram.sv) -----------------
	output reg [24:1] sdram_addr,
	output reg        sdram_wrl,
	output reg        sdram_wrh,
	output reg [15:0] sdram_din,
	input      [15:0] sdram_dout,
	output reg        sdram_req,
	input             sdram_ack
);

reg cpu_sel_d;
always @(posedge clk) cpu_sel_d <= cpu_sel;
wire cpu_sel_rising = cpu_sel & ~cpu_sel_d;

reg req_pending;   // set the instant a request is issued; cleared only once
                    // sdram_ack has genuinely caught up to the new sdram_req
reg req_was_cpu;

// A CPU request must be REMEMBERED, not acted on only in the cycle its edge
// happens to appear.
//
// cpu_sel_rising is a one-cycle pulse. The launch below sits inside
// `if (!req_pending)` and behind `dl_en`, so a pulse landing while either is
// true was silently dropped -- and rom_cs then stays HIGH for the rest of
// that 68000 bus cycle, so no second edge ever comes. No request goes out,
// cpu_done never sets, DTACK never asserts, and the 68000 stalls forever
// inside a bus cycle it can never finish. That looks exactly like a halted
// CPU on the debug overlay: AS_n never falls again, so the per-frame bus
// cycle counter reads 0000 while dbg_ever_as stays set from earlier.
reg        cpu_want;
reg [23:1] cpu_addr_l;

reg        aux_want;
reg [23:1] aux_addr_l;
reg        aux_rd_req_d;
wire       aux_rd_rising = aux_rd_req & ~aux_rd_req_d;
reg        req_was_aux;

// The VRAM client needs no `want` latch and no edge detector, unlike the CPU
// and AUX clients above. Those two signal with a level (rom_cs) or a rising
// edge that can be missed while this module is busy, which is exactly what
// the cpu_want comment below describes. vram_req is a TOGGLE: it stays
// different from vram_ack until the access is served, so the request cannot
// be dropped no matter how long it waits, and volfied_bitmap.sv holds its
// address and data stable for that whole window.
wire       vram_pending = (vram_req != vram_ack);
reg        req_was_vram;

always @(posedge clk) begin
	if (reset) begin
		sdram_req   <= 1'b0;
		req_pending <= 1'b0;
		req_was_cpu <= 1'b0;
		sdram_wrl   <= 1'b0;
		sdram_wrh   <= 1'b0;
		cpu_want    <= 1'b0;
		aux_want    <= 1'b0;
		req_was_aux <= 1'b0;
		aux_rd_ready<= 1'b0;
		aux_rd_req_d<= 1'b0;
		req_was_vram<= 1'b0;
		vram_ack    <= 1'b0;
	end else begin
		aux_rd_req_d <= aux_rd_req;
		aux_rd_ready <= 1'b0;
		if (!req_pending) begin
			if (dl_en) begin
				if (dl_wr) begin
					sdram_addr  <= BASE + dl_addr[24:1];
					sdram_din   <= {dl_data, dl_data}; // only the selected lane is actually written
					sdram_wrh   <= ~dl_addr[0];         // even byte -> high lane (68000 big-endian)
					sdram_wrl   <=  dl_addr[0];         // odd byte  -> low lane
					sdram_req   <= ~sdram_req;
					req_pending <= 1'b1;
					req_was_cpu <= 1'b0;
					req_was_vram<= 1'b0;
				end
			end else if (aux_dl_en) begin
				if (aux_dl_wr) begin
					sdram_addr  <= AUX_BASE + aux_dl_addr[24:1];
					sdram_din   <= {aux_dl_data, aux_dl_data};
					sdram_wrh   <= ~aux_dl_addr[0];
					sdram_wrl   <=  aux_dl_addr[0];
					sdram_req   <= ~sdram_req;
					req_pending <= 1'b1;
					req_was_cpu <= 1'b0;
					req_was_aux <= 1'b0;
					req_was_vram<= 1'b0;
				end
			end else if (cpu_want) begin
				sdram_addr  <= BASE + {1'b0, cpu_addr_l};
				sdram_wrl   <= 1'b0;
				sdram_wrh   <= 1'b0;
				sdram_req   <= ~sdram_req;
				req_pending <= 1'b1;
				req_was_cpu <= 1'b1;
				req_was_aux <= 1'b0;
				req_was_vram<= 1'b0;
				cpu_want    <= 1'b0;
			end else if (vram_pending) begin
				// Volfied bitmap access. Ranked directly after the 68000's
				// ROM fetch because it IS the 68000 -- the two can never be
				// outstanding at once, so this branch and the one above are
				// mutually exclusive in practice.
				sdram_addr  <= VRAM_BASE + {6'd0, vram_addr};
				sdram_din   <= vram_din;
				sdram_wrl   <= vram_wrl;
				sdram_wrh   <= vram_wrh;
				sdram_req   <= ~sdram_req;
				req_pending <= 1'b1;
				req_was_cpu <= 1'b0;
				req_was_aux <= 1'b0;
				req_was_vram<= 1'b1;
			end else if (aux_want) begin
				// LAST in the chain: the 68000 never waits on the script player.
				sdram_addr  <= AUX_BASE + {1'b0, aux_addr_l};
				sdram_wrl   <= 1'b0;
				sdram_wrh   <= 1'b0;
				sdram_req   <= ~sdram_req;
				req_pending <= 1'b1;
				req_was_cpu <= 1'b0;
				req_was_aux <= 1'b1;
				req_was_vram<= 1'b0;
				aux_want    <= 1'b0;
			end
		end else if (sdram_ack == sdram_req) begin
			req_pending <= 1'b0;
			if (req_was_aux) begin
				aux_rd_dout  <= sdram_dout;   // latch NOW; dout is shared
				aux_rd_ready <= 1'b1;
			end
			if (req_was_vram) begin
				// Only capture real read data. Write completions leave
				// vram_dout alone so a preceding RMW read cannot be
				// clobbered by the write's own completion (when
				// sdram_dout is not meaningful). Matches the private
				// per-port registers in sdram.sv that only update on !we.
				if (!sdram_wrl && !sdram_wrh)
					vram_dout <= sdram_dout;
				// Completes the toggle handshake. Without this, vram_ack stayed
				// at its reset value forever, so vram_pending (= vram_req !=
				// vram_ack) never cleared, the arbiter re-issued the SAME access
				// about every 10 clocks for as long as the sim ran, and
				// volfied_bitmap sat in C_READ_W waiting for an ack that had no
				// code path to arrive on. The 68000 then held AS_n low on that
				// bus cycle indefinitely.
				//
				// Assign from vram_req rather than inverting vram_ack: if the
				// two ever drift, this re-converges instead of oscillating.
				vram_ack  <= vram_req;
			end
		end

		// Capture LAST so that if an edge arrives on the very cycle the
		// previous request launches, the set wins over the clear and the new
		// request is still serviced.
		if (cpu_sel_rising) begin
			cpu_want   <= 1'b1;
			cpu_addr_l <= cpu_addr;
		end
		if (aux_rd_rising) begin
			aux_want   <= 1'b1;
			aux_addr_l <= aux_rd_addr;
		end
	end
end

// cpu_ready must be valid ONLY for the bus cycle whose data has actually
// been fetched, and must fall between cycles.
//
// `req_was_cpu & ~req_pending` will not do: it stays HIGH indefinitely
// after a completed read. The 68000 holds rom_cs high for a whole bus cycle,
// so at the start of its next ROM fetch the signal is still high from the
// previous one, the bus decoder asserts DTACK immediately, and the CPU
// latches stale data -- the first fetch works and every later one returns
// the wrong word.
//
// sim/tb_sdram_arbiter.sv originally exposed this and the *test* was
// changed to wait for cpu_ready to fall before sampling, which hid it. The
// test no longer does that.
reg cpu_done;
always @(posedge clk) begin
	if (reset)                                       cpu_done <= 1'b0;
	else if (!cpu_sel)                               cpu_done <= 1'b0;  // between bus cycles
	else if (req_was_cpu && req_pending &&
	         (sdram_ack == sdram_req))               cpu_done <= 1'b1;  // this cycle's data is in
end

// The read data MUST be latched here, at the instant this port is
// acknowledged.
//
// rtl/sdram.sv has ONE shared `dout` register for all three ports
// (`assign dout0 = dout; assign dout1 = dout; assign dout2 = dout;`), so
// dout0 is only this port's data until whichever port the controller
// services next reaches STATE_READY -- about 7 clocks later. The 68000 runs
// at 8MHz off a 48MHz clk_sys, so FX68K samples iEdb many tens of clocks
// after DTACK, and by then the tile and sprite renderers have almost
// certainly overwritten the bus. Passing sdram_dout through combinationally
// fed the CPU whatever graphics word happened to be there instead of its
// instruction -- and at boot the tilemap is all zeros, so the fetches
// mostly came back 0x0000.
//
// Latched on the same cycle cpu_done is set, so cpu_dout and cpu_ready
// become valid together.
reg [15:0] cpu_data;
always @(posedge clk) begin
	if (req_was_cpu && req_pending && (sdram_ack == sdram_req))
		cpu_data <= sdram_dout;
end

assign cpu_ready = cpu_done;
assign cpu_dout  = cpu_data;

endmodule
