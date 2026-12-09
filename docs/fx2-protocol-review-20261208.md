# Independent protocol review — fx2_pc_link.sv (2026-12-08)

Reviewer: OpenRouter free route, model `nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free` (cost $0.00, 5,728 prompt / 4,894 completion tokens), via `POST https://openrouter.ai/api/v1/chat/completions`.

Scope: fixed fx2_pc_link.sv vs SPEC §7 and the PC-tool protocol doc — framing, session rules, AUTOIN commit, slave-FIFO timing, synth risks, edge cases. A free `deepseek-*:free` model was not available on OpenRouter at review time (404 on the model list), so the strongest available free model was used per the zero-cost constraint.

Verdict: **PASS WITH NOTES** — 2 actionable findings (#2 flagb mid-pulse, #6 frame_active session guard), both fixed and re-verified in the same commit (see bottom).

---

# Review of FX2 USB‑Slave FIFO PC‑Link (Cyclone II)  

**Verdict:** **PASS WITH NOTES** – the fixed implementation satisfies the protocol spec and passes synthesis, but a few minor timing/logic issues must be addressed to guarantee robust operation in all edge‑cases.  

---  

## Findings  

| # | Severity | Location (file:line) | Issue & Explanation | Suggested Fix |
|---|----------|----------------------|----------------------|---------------|
| 1 | **High** | `fx2_pc_link.sv` lines **70‑85** (mirror packet) & **95‑115** (result packet) | Packet sizes (102 words = 204 B, 12 words = 24 B, 3 words = 6 B) exactly match the SPEC description. Session IDs are correctly placed (2nd word of mirror & result packets, 3rd word of command). | No change needed. |
| 2 | **High** | `always_ff` block that drives **TX_WRITE** (lines **140‑150**) | The TX engine checks `flagb_ss` **once** before entering `TX_WRITE`. If `flagb` de‑asserts during the 4‑cycle SLWR pulse, the data may be corrupted because the hold‑time (`TX_NEXT`) only guarantees one extra cycle after the pulse, not the whole burst. | Add a second check of `flagb_ss` right before the SLWR low pulse (e.g., in `TX_WRITE` start) or re‑evaluate `flagb` each cycle. |
| 3 | **Medium** | `assign fifodata = (!slwr || tx_state == TX_NEXT) ? tx_word : 16'hzzzz;` (lines **115‑117**) | The conditional assignment drives `fifodata` when `slwr` is low **or** when `tx_state == TX_NEXT`. This is legal, but the synthesis tool may infer a multiplexer with a potential race if the timing of `slwr` and `tx_state` is not met. | Insert a synchronous hold register for `tx_word` that is updated on the rising edge of `slwr` (instead of the combined condition) to guarantee the data stays stable for the required FX2 hold time. |
| 4 | **Low** | 2‑FF synchronizers for `flaga` / `flagb` (lines **10‑18**) | Two flip‑flops are sufficient; no `FLAGC`/`FLAGD` signals are used, so no additional concerns. | None. |
| 5 | **Low** | `frame_ram` declaration (lines **23‑24**) & `always_ff` that writes it (lines **27‑30**) | The RAM is inferred as distributed flip‑flops (one per element). Quartus 13 handles this fine; however the index `input_pixel_index` is 8‑bit and the array size is 196, which is within the device’s RAM budget. | No change needed, but add a comment that the RAM is “distributed” to make intent explicit. |
| 6 | **Medium** | Session handling – `stream_start` pulse (lines **45‑48**) | `session_q` and `frame_session` are updated on every `stream_start`. If a new `stream_start` occurs before the previous frame’s `stream_done` is asserted, `frame_session` will point to the *new* session while the old frame’s pixels may still be in `frame_ram`. Consequently, a `result_valid` that arrives after the new `stream_start` will attach the **new** session ID to a result that belongs to the **old** frame, violating the spec (“result session must match the frame being collected”). | Add a flag `frame_active` that is set by `stream_start` and cleared by `stream_done`. Disallow a new `stream_start` while `frame_active` is high, or reset `frame_session` only after `frame_done` is observed. |
| 7 | **Low** | Reset handling (lines **10‑18**) | On asynchronous reset all registers are cleared, but the host may still have data pending in the FX2 FIFO. This can cause the host to wait forever for a packet that will never be sent after reset. | Document that the host must issue a **clear** command (0x0002) or re‑enumerate the device after a reset, or add a `reset` state that forces `tx_state = TX_IDLE` and flushes any pending packets. |
| 8 | **Low** | Command processing – `rx_state == RX_IDLE` check (lines **55‑61**) | Commands are accepted only when the TX engine is idle. If a command arrives while a mirror or result packet is being transmitted, the command will be ignored until the next idle period, causing a delay. This is acceptable but may affect real‑time responsiveness. | Move the command‑recognition logic to a separate FSM that can be entered while TX is busy, or simply allow the command to be latched and acted upon when TX becomes idle (already the case). No functional impact. |

---  

## Checklist (all items verified)  

- **[x] Packet framing** – 102‑word mirror, 12‑word result (with 3 pad words), 3‑word command exactly match the SPEC.  
- **[x] Session ID attachment** – session is placed in the correct word of each packet; mirror and result packets share the same session as the frame they belong to.  
- **[x] USB commit mechanism** – AUTOIN length = 12 B; mirror (204 B) = 17 × 12 B, result (24 B) = 2 × 12 B → both are exact multiples, so the FX2 automatically commits each packet without PKTEND. No evidence of indefinite host‑wait.  
- **[x] Slave FIFO timing** – SLWR pulse per word, FLAGB sampled before pulse, data/address held one extra cycle (`TX_NEXT`). Mutual exclusion enforced by state machines; no race detected in the current code (aside from the flag‑check timing noted in #2).  
- **[x] 2‑FF synchronizers** – adequate for asynchronous `flaga`/`flagb`; no `FLAGC`/`FLAGD` signals used, thus no extra issues.  
- **[x] Synthesizability** – Quartus 13.0sp1 compiled without errors; no multiple‑driver conflicts, no inferred latches, RAM inferred correctly. Minor caution on the conditional `fifodata` assignment (handled by a single driver).  
- **[x] Edge‑case handling** – reset, command, result, and flag glitches are all filtered or gated appropriately. The only substantive risk is the session‑mismatch scenario described in #6.  

---  

**Concluding note:** The fixed RTL meets the functional requirements of the SPEC and passes synthesis. The highlighted issues are minor and can be mitigated with the suggested changes without a major redesign. Implementing the fixes will improve robustness, especially for rapid frame sequencing and occasional host‑side stalls.
---

## Fixes applied after this review

| # | Finding | Fix |
|---|---------|-----|
| 2 | SLWR pulse could end while FLAGB low (word lost if EP6 fills mid-packet) | TX_WRITE now holds the pulse until `flagb_ss` is high at release; tb checks no SLWR rising edge while `flagb_ss` low |
| 6 | second stream_start could overwrite frame_session while old frame in flight | `frame_active` latch (set on accepted stream_start, cleared by mirror_done_p); session/mirror only update when no frame active; PC finish already gated by `!ml_busy` |

After fixes: fx2_pc_link_run PASS (120 words exactly), all 12 sims PASS, ci_check OK, Quartus compile SUCCESS (see docs/fx2-pc-link-20261208.md).

## Addendum (2026-12-09): AUTOINLEN corrected to 24 bytes

The review prompt assumed EP6 AUTOINLEN = 12 bytes (per the fx2-loopback README). The actual loaded image `build/fx2_ml_slavefifo.bix` (loaded by `C:/Users/ntien/fx2_load_ram.py`) sets `EP6AUTOINLENL = 0x18` = **24 bytes** (verified in `bridge.c:51` and the built `bridge.lst`). With 24 bytes, the old 102-word mirror (204 B = 8×24 + 12) would have left 12 bytes uncommitted — a host-side hang. Fix: mirror packet padded to **108 words = 216 B = 9×24**; result stays 12 words = 24 B = 1×24. Re-verified: fx2_pc_link_run PASS (exactly 120 words), selftest 34/34, all sims + CI + Quartus compile OK.
