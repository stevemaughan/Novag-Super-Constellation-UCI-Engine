# Observations: quirks to preserve

Behaviour of the original Novag Super Constellation that looks odd, accidental or weak, and that the rewrite preserves on purpose (AGENTS.md §2.2, §9.1 class D). Each entry cites the specification and address. A quirk that turns out to be a coding error with clear evidence of intent from the code itself moves to `docs/DEVIATIONS.md` as class C.

Conventions: `$10` = White, `$20` = Black; board row 0 = rank 8, row 7 = rank 1. Knowledge marks follow AGENTS.md §2.7: `[proved]`, `[traced]`, `[read]`.

## Position and make/unmake (`docs/arch/20-position-make-unmake.md`)

- **Stale entry left in 7th-rank pawn list after `UnmakeMove` (`$8EBB`).** `UnmakeMove` decrements `RAM_7TH_CNT[side]` (`$0246+side`) without clearing the slot byte in `RAM_7TH_LIST`.
- **`BOARD` (`$0100–$0177`) is untouched during search.** Only `BOARD_SLOT` (`$0108+sq`) and the Zero-Page piece lists (`$00C0–$00FF`) are updated by `MakeMove`/`UnmakeMove`.
- **The queen-promotion material delta is anomalous** (`$8D47`, `MakeMove` `$8D98`) `[read]`. The deltas `09 04 02 02` (Q, R, B, N) give a promoted queen base material 10 where the native table `$A2B0` gives 9; the other three give the native value. `UnmakeMove` subtracts the same delta (`$8E4B–$8E52`). Preserved, no switch: intent unclear (AGENTS.md §14, decision 16, 2026-11-28). The evidence and the fix that was considered are kept in `docs/DEVIATIONS.md` **DEV-009**.

## Move generation and check detection (`docs/arch/21-movegen-attacks.md`)

- **En passant double-push test relies on Carry=1 from prior `CMP` (`$8AB5`).** `NextMove` checks `((prev_from + prev_to + 1) & $10) == 0` using `ADC $68,X` without `CLC`, relying on `C = 1` left by the equal `CMP $0244,Y` at `$8A02`. Because valid files are `0..7` (`7 + 7 + 1 = 15 < 16`), the extra `+1` never carries into bit 4.
- **Quiescence only generates Queen promotions (`$8C66`).** Underpromotions (R, B, N) are skipped when bit 2 of `ZP_PLY_FLAGS[ply]` is clear.
- **Castling move generation does not check whether the king is in check on `e1/e8` via `IsSquareAttacked`,** relying on `ZP_PLY_FLAGS[ply] & $01` (already computed by `IsSideInCheck` on node entry).
- **The illegal en passant inside the search is preserved.** `IsOwnKingInCheck` (`$8F30–$8F41`) misses a discovered check through the captured pawn's square. The output is fixed (class B, **DEV-007**), but inside the search the move stays, so node counts are unchanged.
- **Off-board pawn-source reads in the capture phase are harmless** (`docs/Architecture Review.md` §10). For a victim on the a- or h-file the pawn source `to − $8631[side]` (`$8A1B`) or that plus 2 (`$8A37`) can be off the board, and `$8A1E` / `$8A39 LDA $0108,Y` then read a game `BOARD` byte, the clock page `$0180–$018C`, the stack page, or `$0200–$0207`.
  - `[read]`: every such path ends without a move. `$8A2D` and `$8A4A` (`AND #$88`) reject an off-board source even when the byte read looks like an own pawn slot.
  - `[read]`: the one byte they leave changed, `ZP_MOVE_FROM[ply]` (`$8A1B`, `$8A3E`), is rewritten at `$8A71` (or at `$8A1B` for the next victim) before anything reads it.
  - `[traced]` by the review: no move was ever produced from such a read.
  - **Port:** these reads need no special case, provided the port's off-board `BOARD_SLOT` bytes give the same "no move" outcome. `docs/OPEN_QUESTIONS.md` Q11.
  - **F:** the byte read is used as a slot number for a type read at `$00D0,Y` before the square is rejected. When that lands in the tree's own stack, F hands the iteration to R. Seen with `$0180` (White's clock on a numbered level) and with `$01FA/$01FC` (the history count, from about ply 224): `docs/ROBUSTNESS.md`, section 4.
- **Castling rights are constant inside the tree** `[read]`. `RAM_CASTLE_RT` (`$0255` White, `$0265` Black) is written only by `RebuildPieceLists` (`$851D`, `$8525`), once per `EngineMain`; neither `MakeMove` nor `UnmakeMove` touches it. `TryCastling` (`$8C96`) checks the king's home square and the rook on its corner, so inside the search a king or rook that moves away and back can castle again.

## Search and root (`docs/arch/30-search-root.md`)

- **At most 78 root moves are recorded (`$90D1–$90D5`).** `RecordRootMove` runs only on the `PreScanRoot` pass (`$90CD LDA $21 / BNE`). It does `LDX $24 / CPX #$4E / BEQ $90F2`, so the 79th and later legal moves, in generation order, are silently not recorded and never searched `[read]`.
  - This is a behaviour, not an overflow: the highest index stored is `$4D` (`$0838 + $4D = $0885`, and likewise for `$08B0`, `$0306`, `$0354`, `$0928`).
  - The port keeps the cap. Enlarging the arrays would make the port search moves the original never considers.
  - The AGENTS.md §9.3 legality net covers the case where every recorded move is illegal but a dropped one is legal.
- **`ZP_MAX_PLY` is clamped to 19 outside mate-solver mode (`$8657–$8661`).** `LDX $1A / BNE $8663` skips the clamp in mate-solver mode. Otherwise the code does `CMP #$13 / BCC / LDA #$13 / STA $20`, with `A = ZP_ITER_DEPTH + 9` (`$81CC–$81D1`) and `ZP_ITER_DEPTH <= $12` (`$81BD`). In mate-solver mode `ZP_MAX_PLY = 2·$BE + 2 <= 16` (`$81B2–$81B9`; see `docs/OPEN_QUESTIONS.md` Q3) `[read]`.
- **`PV_FOLLOW` (`$23`) is one global counter, not a per-line state** `[read]`. It is set at the start of each iteration (`LoadCurPV`, `$8204–$8227`) and from a root move's chain at ply 1 (`$89CD`). It is decremented by each PV play (`$89E8`) and cleared by any stand-pat cutoff or mate-ply return at any ply (`$86DD–$86DF`). Phase 0 of every node at ply ≥ 2 reads it (`$89DA`) and plays `RAM_CUR_PV[ply]` while it is nonzero. So whether an unrelated node plays a PV move depends on how many PV plays and quiescence cutoffs happened before it. The review saw unrelated nodes read it about 60,000 times `[traced]` (`docs/Architecture Review.md` §2.1). The port keeps it a single global.
- **`RecordRootMove` reads deeper plies' leftovers** (`$9102–$911B`). Its walk is not stopped by the `$0B < 7` allocation cap. Where the chain it builds is legal, this only changes the PV-follow order and is preserved; the possible illegal make is **DEV-011**.

## Opening book (`docs/arch/40-opening-book.md`)

- **The book candidate list overruns into `last_score_hi` (`$0B4A`).** `sub_7AE0` appends each candidate with `LDX $0C / STA $0B43,X / INC $0C` (`$7B2D–$7B32`). `$0C` is zeroed at `$7A9B`, and the only bound is the book's fan-out (the `BNE $7B66` at `$7B34` is taken unless `$0C` wraps to 0) `[read]`:
  - Starting at `$0B43`, the list runs over Black's side table `$0B43–$0B4A`. The **8th** candidate lands on `$0B4A`, the carried-over Black search score. Further candidates continue into `$0B4B` and beyond.
  - In the same `EngineMain`, the root evaluation that reads `$0B4A` (`sub_A115` inside `PreScanRoot`, `$8187`) has already run before the probe at `$818A`. So the overwritten byte reaches the **next** root evaluation. The exception is when `SavePVLine` overwrites both `$0B3A` and `$0B4A` first (`$90A3/$90AE`, only when `$21 != 0`). In practice the overrun persists when the book move is played and no search iteration saves a PV `[read]`.
  - Readers of `$0B2A + side` that see the overwritten byte: `$9BAB` (search-time evaluation), `$A03A`/`$A050` (`sub_A020`), `$A2EF` (`sub_A2C2`), `$D943` (`sub_D8F4`).
  - The review traced two cases: the first golden search's `$0B4A = $04` is candidate 8 of the New-Game book ponder, and after `1.e4` the 8th main-path candidate is 13 (`docs/CODE_REVIEW.md` §4.3). Neither has been re-run here.
  - **Port:** the book probe must write through the same aliased bytes. A design that keeps book scratch separate from `last_score_hi` silently removes this side effect.

## Game-move path, set-up and draws (`docs/arch/22-setup-gamemove-levels.md`)

- **The halfmove clock `$07EF` is not standard FEN** `[read]` unless marked otherwise:
  - **Reset and increment.** New Game (`$0100–$0AFF` clear) and Set Up (`$F688`) set it to 0. For every game move, `sub_F144` calls `sub_FF09` at `$F19D`, which may reset it to 0, and then increments it at `$F1F0`.
  - **Standard + 1.** After an irreversible move, `$07EF` = standard FEN halfmove count + 1. Before any irreversible move since New Game or Set Up, it equals the standard count. The golden `state_in` after `1.e4` has `halfmove_clock = 1`.
  - **What `sub_FF09` treats as irreversible.** It resets when the `$05FE` byte has a captured-type field other than 6 (any capture, including en passant `7`), a moved-type field (bits 3–5) of 0, or a moved-type field `>= $30` (`$FF0C–$FF22`).
  - **Castling does not reset the clock.** At `$F19D` the king move's `$05FE` byte has moved-type field `$08` (king). The castle marker `$36 | ($02 & $08)` is written at `$F31F` (inside `sub_F2BA`, called at `$F1A0`) after `sub_FF09` has run. The review traced `4.O-O` taking `$07EF` from 1 to 2 `[traced]`.
  - **The `>= $30` branch cannot fire from `sub_F144`.** At `$F19D` the moved-type field is either `(moving type << 3) <= $28` or, for a promotion, the promotion index bits `<= $18` (`$F147–$F157`, `$F18E–$F197`). `$F19D` is the only `JSR $FF09` in the ROM. The branch may have been meant for the castle marker, but the code gives no clear evidence of intent, so this is recorded here and not as class C.
  - **Promotions.** The promotion index (`$FA90 = 05 03 04 02`: Q, R, B, N) sits in bits 3–4 of `$05FE` at `$F19D`. A **queen** promotion therefore has field 0 and resets the clock, like a pawn move. A non-capturing **under**promotion (field `$08/$10/$18`) does not. Not yet run on the emulator (`docs/OPEN_QUESTIONS.md` Q4).
  - **The 50-move draw test is at `$FED8–$FEDD`** (`LDA $07EF / CMP #$64 / BMI $FF08`), not at `$FE6B` (`$FE68–$FE6D` is a material test on `$0B46`). Because of the +1, the draw fires one ply early after any irreversible move.
  - **The +1 reaches the evaluation.** `sub_D8F4` subtracts `$07EF >> 1` at `$D94A–$D94E` (endgame, and `$0B2A + side >= $81`).
  - **Takeback only decrements.** `$FACA–$FACF` decrements `$07EF` if it is nonzero (and `$07F0` likewise from `$FAD2`); nothing restores the previous value. Taking back an irreversible move leaves the counter at 0, not at its earlier count.
  - **Port:** keep the ROM semantics internally. Golden and UCI fields must not be fed to or from a standard FEN parser unconverted. A UCI FEN with a nonzero halfmove count has no counterpart on the original, where Set Up always gives 0: class E, pending AGENTS.md §14 open question 2.
- **Set Up grants all castling rights** `[read]`. The Set Up exit at `$F67E–$F699` clears the history entry (`$F6A7`, returns `A = 0`) and stores 0 into `$1B`, `$07EF`, `$07F0` and `$022D` (`$F686–$F68E`). It also sets `$02BB = $80` (`$F694`).
  - `TryCastling` (`$8C96`) checks the king's home square and the rook's presence (`docs/arch/21-movegen-attacks.md`), so no illegal castle results. That check has not been re-verified here.
  - The golden FENs print `KQkq` for set-up positions whose kings or rooks are off their home squares. Strict FEN validators reject those FENs.
  - A UCI FEN whose castling field is narrower than `KQkq` sets the corresponding `$022D` bits, wherever the kings and rooks stand (`docs/DEVIATIONS.md` DEV-017; AGENTS.md §14, decision 38).

## Evaluation (`docs/arch/50-evaluation.md`)

- **Slot-1 type tests do not all check that the piece is on the board** `[read]`. `EvalKing`'s middlegame block tests the opponent's slot-1 type and its square (`$995B LDA $00D1,Y / CMP #$05`, then `$9962 LDA $00B1,Y / BMI`). `sub_A5F9` (`$A610 LDA $D1,X / CMP #$05`) and `sub_A7D0` (`$A7EF LDA $E1`, DEV-004) test only the type. Preserve this as found; DEV-004's operand (below) is a separate quirk.
- **Side-independent and wrongly indexed operands, preserved as found** (AGENTS.md §14, decision 16, 2026-11-28: no switch, because the code does not show what was meant, §9.1). Each was a class C candidate; the evidence and the fixes that were considered stay in `docs/DEVIATIONS.md`:
  - **`EvalKing`'s edge penalty reads `$0B28 + ply`** (`$9996 LDA $0B28,Y`, `Y = ZP_PLY`) where a material count is compared, so it reads Black's dynamic piece values, White's side table or `$0B3A` depending on the ply `[read]`. **DEV-002**.
  - **`sub_A7D0`'s fianchetto bonus tests White's slot `$11` type for either side** (`$A7EF LDA $E1 / CMP #$05`): the own queen slot for a White bishop, the opponent's for a Black one `[read]`. **DEV-004**.
  - **`$0B38`, White's root non-pawn material, is read for either side** at `$95BB` (pawn), `$9A35` (knight) and `$9B05` (rook): the own side for White's pieces, the opponent for Black's `[read]`. **DEV-012**.
  - **`sub_9BF2` halves its `$18`/`$A9` knight and bishop penalty in the root set-up only** `[traced]` (2026-12-17). `$9C15 BIT $20` tests bit 7 of `ZP_MAX_PLY`, which `sub_A115` sets by storing `$FF` there (`$A11B`); in the tree the ply ceiling keeps it clear. An earlier reading said the halving never fired (DEV-013, closed).
- **A Black pawn's `sub_9825` walk lands on Black's own king** `[read]`, `[traced]` (`$9825–$9855`). When White has only king and pawns, the walk runs past White's slots to slot `$20`, so the rule-of-the-square tie branch (`$976B`) tests Black's own king against Black's queening square. Kept exactly as the original (AGENTS.md §14, decision 17). The White walk's overrun is a deviation: **DEV-010**.
- **The evaluation is not a function of the position** `[read]`, with `[traced]` effects in `docs/Architecture Review.md` §2.1. The port must keep every one of these inputs:
  - only the piece that moved is re-evaluated (`EvalMoveDelta` `$88BA`); every other piece keeps the value it had when it last moved;
  - ply parity: the queen evaluator adds 8 to its table index on even plies (`$9BBA–$9BC2`), and the castling bonus is `$3E` or `$62` by ply parity (`$8906–$890C`);
  - the move two plies back: the `−$10` reversal penalty (`$A241–$A249`);
  - whether this ply captured: `EvalKing` skips the edge penalty after a capture (`$997E`);
  - `$0B3A/$0B4A` (`last_score_hi`), which `SavePVLine` rewrites during the same search (`$90A3/$90AE`, each time it runs at ply 1 from iteration 1 on) and the queen evaluator reads (`$9BAB`);
  - DEV-002's `$0B28 + ply`.
- **The queen evaluator reads one byte past its table** `[read]`. `$9BC3 LDA $9B7C,X` indexes a 16-byte table with `X` = distance to the enemy king (1 or 2; 3 and more skip at `$9BA6`), `+2` if `$0B2A + side < $80`, `+4` in an endgame, `+8` on an even ply. `X = 16` (distance 2, `$0B2A + side < $80`, endgame, even ply) reads `$9B8C = $20`, the `JSR` opcode at the start of `sub_9B8C`. Index 0 would read `$9B7C = $9B`, the high byte of the `JMP $9BF2` at `$9B7A`, but distance 0 cannot occur. The port must return `$20` for index 16.
- **The knight fork loop** (`$9A8C–$9AD1`) `[read]`:
  - It walks enemy slots `opp + 1 .. opp + 5` in slot order (`$0C = side EOR $31`, counter `$0D = 5`). A captured slot is skipped; the first live slot that is not a rook, bishop or queen (`TBL_PIECE_MASK & $38 = 0`) ends the loop, so a knight or pawn sorted early hides every later piece.
  - Each piece the knight attacks adds 2 to the count `$0F`, or 1 for a bishop.
  - The count indexes `$9AD2` (`00 0B 11 2D A1 FF FF`, seven bytes). Counts 7 to 10 read past it into the code of `sub_9AD9`: `$9AD9 = $A9`, `$9ADA = $00`, `$9ADB = $85`, `$9ADC = $08`.
  - Slot order comes from `SortPieceLists` at the root, so the result depends on the root's value ordering.
- **Bishop alignments add 8 each, besides their bonus** `[read]`. The bishop evaluator's alignment loop (`$9B2C–$9B64`, enemy slots `opp + 0 .. opp + 3`, ending at the first that is not a king, rook or queen) tests each piece with `sub_A2A0` → `CheckDeltaAttack` (`$A2A2`). That routine increments `$0E`, the counter `CountTargetAttacks` left (`$A276`), and `$9B6A–$9B6F` turns `$0E << 3` into the low byte of the result. So every alignment adds 8 on top of the `$24` / `$5C` bonus chosen in `$13`. The queen evaluator does the same with the enemy king (`$9B9A`).
- **The doubled-pawn scan stops at the first non-pawn slot** `[read]`. `$9648–$9667` walks the own slots from `RAM_MAX_SLOT[side]` down and leaves at the first slot whose type is not a pawn. Pawns sit in the highest slots after `SortPieceLists`, but a promoted pawn keeps its slot and its new type, so it hides every pawn in a lower slot from the scan.
- **The pawn evaluator reads a root snapshot of the opponent's pawn files** `[read]`. `$9688–$968E` (`LDX $8084,Y / LDA $0B43,X / AND #$20`) tests `$0B43 + opp`, the file mask built once at the root by `sub_A5D0` (`$A5F5`). It goes stale as pawns move or are captured in the tree.
- **`$0BBD` uses `$30` as its "no passed pawn" value** (`$81A0–$81A9`: `$30` when `$1E == 0`). `$30 & side` is nonzero for both sides, so the `EvalKing` test at `$99B4` (`AND $27 / BNE`) rejects it, while `$99B2 BEQ` tests for 0 separately `[read]`.

## Levels and time allocation (`docs/UCI_TIME.md` §8)

These belong to the reference mode, which keeps the original's allocator and timer. Both are readings of the code `[read]`; nothing in the code shows what was intended, so they are preserved (owner decision 21, D12).

- **An overrun budget gives the longest thinking period, not the shortest** (`sub_9C54`, `$9C54–$9D21`). When a side has used more than its budget for the 20-move block, the remaining time wraps to a large 16-bit value. With two or more moves to the control the period comes out large and is clamped to the level's maximum. Only on the last move before the control does an overrun give the minimum.
- **Black's moves are counted one ahead.** The move counter `$0186` counts White's moves, so Black divides its remaining time by one move fewer than it has left.
- **At level 8 the original repeats iteration 18 until it is stopped** `[traced]` (`$81BB–$81C3`). The port ends the search after iteration 18 instead (owner decision 21, D4).
- **A stop takes effect at the next interrupt, not where it is set** `[traced]`. The search never tests its stop flag; the interrupt handler (`$F084–$F0BF`) freezes the search, and 0 to 4 more makes can run first. The port makes a stop act at once (owner decision 21, D3).

## Found while re-recording the golden files (2026-11-28)

- **`$93` receives the game-flags byte after a non-pawn capture (`$810F–$8115`)** `[traced]`. `EngineMain` computes the last move's captured-piece code in A. For a capture of a knight, bishop, rook or queen it then does `LDA $3A / ORA #$20 / STA $3A` to set the easy-move flag, which overwrites A, and falls into `$8115 STA ZP_CAPT_SLOT`. So `ZP_CAPT_SLOT[0]` holds `$3A | $20`, not the code. Its readers only test it for zero.
- **The easy-move test's subtraction borrows (`$837C`)** `[traced]` for the result, `[read]` for the cause. `PreScanRoot` compares the best and second-best root scores with `SBC $09` and no `SEC`. The carry is the one `CompactPVPool` leaves (`$83E1 CLC / $83E2 ADC ZP_ROOT_COUNT`), which is clear in normal use. The flag is therefore set when the high bytes differ by 5 or more, not 4.
- **An abandoned search keeps running while the move is displayed** `[traced]`. After a stop, the user-interface code clears the stop flag at `$EE9D` and resumes the still-active search coroutine while it shows the move; up to 361 more makes were seen. They change nothing the next search reads beyond what the stop already left, and the port does not reproduce them (owner decision 21: a stop acts at once).
- **The ROM plays on after a draw or mate is recorded** `[traced]`: it appends a null history entry as a marker (`docs/OPEN_QUESTIONS.md` Q13) and accepts further moves.
- **The legality run on the opponent's move runs with the ponder flag set** `[traced]` (`$3A` bit 1 path, `$8121`); nothing on its path tests `$38` bit 5.

## Found while building the reference engine (2026-11-29)

Found by running the lifted code (`tools/port/lift.py`), which stops on any read of a ROM byte the engine is not known to read.

- **A Pre-Scan Heuristic square test reads a code byte as a piece mask (`$C80F`)** `[traced]`. `sub_C800` loads a slot's type (`$C80C LDA ZP_SLOT_TYPE,X / TAX`) and looks up its mask (`$C80F LDA TBL_PIECE_MASK,X`, the 8-byte table at `$EC78`). The type byte of an empty slot is `$FF`, so the read lands on `$ED77`, which is the `STA` opcode (`$85`) of New Game's `$ED77 STA $02`. The routine returns `$85` as the mask. Seen in the golden scenario `underpromotion_depth4`. Preserved: `src/rom_data.zig` holds that byte. Step 3 showed the index can be any value: for a square above rank 8 the slot number is a byte of the user interface's stack (`docs/DEVIATIONS.md` DEV-014), so the read can land anywhere in `$EC78–$ED77`, including the jump vectors and boot code at `$ED00–$ED77` (`$ED68` was seen). `src/rom_data.zig` now holds all of it (`TBL_PIECE_MASK_OVERRUN`).
- **The book tree is 21,556 bytes, not 20 KB** `[traced]`. It runs from `$2000` to `$7433`; the recorded probes read up to `$7431`. The ROM map had it ending at `$6FFF` (`docs/arch/40-opening-book.md` §1).
- **`$7434–$78FF` is a copy of engine code** `[read]`. It equals the code at `$D434–$D8FF` byte for byte (1,228 bytes). Nothing executes or reads it. It is filler, most likely left by the build of the ROM image.
- **`sub_F760` reads its piece-count limits from `$F78C–$F791`** `[traced]` (`$F781 CMP $F78C,X`: 8 pawns, 1 king, 10 each of knights, rooks and bishops, 9 queens). The check-flag routine of the game-move path calls it (`sub_F323` through `sub_F32A`).

## Found by the game campaigns (step 6, 2026-11-29)

Found in self-play under FastChess and Cutechess, where the reference engine stops on any read of a ROM byte it is not known to read, and the shell counts what the search does.

- **Three more places read code as data** `[traced]` (each stopped R in a campaign game; `tools/port/rom_data_ranges.txt` gives the position):
  - `sub_C587`'s loop of 11 entries reads one byte past `TBL_C573` for Black (`$C5B0 LDA $C573,X` with `X` = 20): `$C587` = `$20`, the `JSR` opcode at `sub_C587` itself.
  - `EvalPiece`'s dispatch (`$94A2/$94A7 LDA $948F/$9490,Y`) with the type byte of slot 0 reads its own code `$949B–$94AE` as its jump table. Only DEV-011's stale move from an empty square gives slot 0, so under the baseline this is no longer reached.
  - The pawn evaluator's square test `$9709 AND $94AF,X`, with the square `$FF` of a king captured in the tree, reads `$95AE`, in the code of `sub_959B`.
- **The machine marks the game as over when it judges itself lost, and plays on** `[traced]`. After its own move, a root score with a high byte below `$77` (`sub_FE35`, `$FE5E–$FE60`) makes `sub_FEC7` append an end-of-game marker `00,08,C0` to the move history. The game continues if a move is entered, and every later lost position adds another marker. The marker hid the machine's own double step from the next legality run, which is fixed (DEV-020); the markers themselves are kept.
- **Odd stale PV moves are played and the search completes** `[traced]` (counted by R's observation at `$89DE`, classified by `src/uci/pvstale.zig`). `NextMove` plays a PV move left by an earlier search without checking that it fits the position (DEV-011). Only a move from an empty square is skipped (decision 27). The others are kept as the original plays them. In 4,000 measured games (about 522,000 searches, 38.6 million PV moves played at ply 2 and deeper) there were: 2 moves onto the mover's own man; 3 moves by an enemy man (2 to an empty square, 1 onto another enemy man); 4 captures of the enemy king; 4 moves the man cannot make. All of those searches completed except two of the king captures (DEV-021). In one later search an impossible move was replayed 102 times and the search completed. `MakeMove` and `UnmakeMove` are exact inverses for all of these `[read]`. Three cases are not, and none has been seen: a promotion flag on a man that is not a pawn (unmake leaves a pawn), a castling flag with no rook on its square, and an en passant flag with no pawn behind the to-square (both write through slot 0).
- **A side whose king has been captured goes on generating moves** `[read]`, checked by a fuzz control. With Black's king captured by a stale PV move, Black's capture scan (`$8A68–$8A6F`) runs on through White's slots `$1F…$10`, treats White's men as its own, and stops after White's king. Nothing is read or written outside the two piece lists. Kept. The same scan with White's king captured ran into zero page, which is fixed (DEV-021).

## Found while building the fast engine (step 7, 2026-11-30)

- **`PreScanRoot` writes one of the stack-page bytes the square tests read** `[read]` (`$835C` writes `$018A`). The byte is in the range decision 23 covers; the write is the search's own, so it is reproduced.
- **Off-board reads during the tree reach the stack page too** `[traced]` (in the comparison of F with R): `$8A1E` reads `$0189/$018A`, and a Black capture on g8 reads `$00D0+$EE` = `$01BE`, just below the search's own stack. Both are reproduced exactly. This answers the open point of `docs/OPEN_QUESTIONS.md` Q11 on whether reads made inside the tree reach the stack page: they do, at these addresses.

## Numbered levels and the 6502 clock (step 9, 2026-12-15)

- **The first stage of the countdown is not a deadline.** [traced] After 1.e4 the level 1 recording ran for 26,574,581 cycles. See [DEV-026](DEVIATIONS.md#dev-026) for the separate UCI ceiling.
- **Timing can depend on stack contents.** [traced] `NextMove` at `$8A1E` and `$8A39` probes candidate pawn slots before rejecting off-board squares. Some read the panel stack at `$01F7–$01FE`. The follow-up at `$8A45` can see registers saved by an IRQ. These reads can change the number of cycles. R models the affected reads during paced search without changing the pre-scan stack convention in DEV-014.
- **Budget arithmetic.** [read] `$9C61–$9CF7` counts White moves for both sides. Black therefore sees one fewer move remaining. Subtracting elapsed time from the cumulative budget wraps at 16 bits. With two or more moves remaining a small overrun can result in the maximum period. See the allocator (`docs/UCI_TIME.md` §8).
