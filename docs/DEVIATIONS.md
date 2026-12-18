# Deviations from the original

Every behavioural difference between the rewrite and the original Novag Super Constellation is listed here (AGENTS.md §2.5, §9). **An unlogged deviation is a bug.**

Status is one of:

- **candidate**: found while reading the original; class and fix not yet agreed;
- **planned**: agreed, not yet implemented;
- **implemented**: in the code, with a test;
- **pending decision**: needs the project owner;
- **decided: preserved (class D)**: the owner has ruled that the behaviour stays as it is, with no switch. The entry stays here as the record of what was considered, and `docs/OBSERVATIONS.md` lists the quirk.

A class C candidate whose fix direction the code does not establish is marked **candidate, intent unclear**. Its candidate fixes are listed side by side for owner triage (AGENTS.md §9.2, `docs/BUG_TRIAGE.md` when created); none is chosen here.

Conventions: `$10` = White, `$20` = Black; board row 0 = rank 8, row 7 = rank 1. Knowledge marks follow AGENTS.md §2.7: `[proved]`, `[traced]`, `[read]`.

Entry format (AGENTS.md §9.4):

```text
## DEV-NNN: Title
- Class / Status
- Original: address(es) and behaviour
- Evidence of intent (class C only)
- Trigger
- Fix (source location; switch name for class C)
- Behaviour change where the original worked
- Test
```

| ID | Class | Status | Summary |
| --- | --- | --- | --- |
| DEV-001 | C | implemented, `Fix Bugs` on by default (decision 35) | `VerifyKillerMove` missing `CLC` breaks White double-push killers |
| DEV-002 | C candidate → D | decided: preserved (class D) (decision 16) | `EvalKing` edge penalty reads `$0B28+ply` |
| DEV-003 | C | implemented, `Fix Bugs` on by default (decision 35) | `EvalKing` interception loop `BMI` never taken |
| DEV-004 | C candidate → D | decided: preserved (class D) (decision 16) | `sub_A7D0` reads White's slot `$11` type regardless of side |
| DEV-005 | Stale RAM (§9.1) | implemented (decision 17), baseline intervention `DEV005`: test skipped during `sub_A5F9` | `EvalMovedPiece` reads stale `$54–$57/$69–$6C` during `sub_A5F9` |
| DEV-006 | Stale, timing-dependent state (§9.1) | implemented (decision 14), baseline interventions `PONDER` and `HIT`: not reproduced | Ponder searches rewrite the carried-over state |
| DEV-007 | B | implemented (steps 5 and 6): the root filter, the guarded `bestmove` and the PV cut | Illegal en passant: discovered check through the captured pawn's square |
| DEV-008 | Uninitialised CMOS RAM (§9.1) | implemented (decision 17): factory-fresh machine | `$0BBD` and `$0AF3–$0B32` read before New Game or the engine writes them |
| DEV-009 | C candidate → D | decided: preserved (class D) (decision 16) | Queen promotion adds 9 to base material (result 10) where the other deltas give the native value |
| DEV-010 | Stale, timing-dependent read (§9.1) | implemented (decision 17), baseline intervention `DEV010`: White overrun returns "not found"; Black unchanged | `sub_9825` slot walk runs past the opponent's slots: UI scratch `$00–$02` for White, Black's own king for Black |
| DEV-011 | A | implemented (decision 27): baseline intervention `DEV011` | `RecordRootMove` appends moves left by earlier searches to a root move's chain; a stale PV move from an empty square is played without a check and the original jumps into data |
| DEV-012 | C candidate → D | decided: preserved (class D) (decision 16) | `$0B38` (White's non-pawn material) read for either side at `$95BB`, `$9A35`, `$9B05` |
| DEV-013 | none (entry was mistaken) | closed 2026-12-17: works as designed | `sub_9BF2` halves its penalty when `$20` has bit 7 set, which is how the root set-up marks itself |
| DEV-014 | Stale, timing-dependent read (§9.1) | decided 2026-11-29 (decision 23): the values at the start of the search; implemented in R | The square tests `sub_C7F8`/`sub_C800` read the top of the user interface's stack (`$01F9–$01FF`) for squares above rank 8; the interrupt lets the user interface rewrite it during a search |
| DEV-015 | F | implemented (decisions 20, 21, 30) | `go depth N`, `go nodes N`, `go mate N`, `go movetime N` and the end of the search after iteration 18 (T2 of `docs/UCI_TIME.md` §12) |
| DEV-016 | F | implemented (decision 21) | A stop abandons the search at a legal make (T3 of `docs/UCI_TIME.md` §12) |
| DEV-017 | F | implemented (decisions 22, 25, 30) | FEN entry: Set Up plus castling rights, en passant, the halfmove clock; short FENs; what is rejected |
| DEV-018 | F | implemented (decision 26) | A move list is entered with the original's Multi Move key; take-backs restore a state checkpoint |
| DEV-019 | F | implemented (AGENTS.md §8.2) | A seeded generator stands in for the entropy byte `$0251` at its two reads |
| DEV-020 | B | implemented (decision 28): baseline intervention `EPMARK` | An end-of-game marker in the move history hides the machine's own double step, so the opponent's en passant capture is refused |
| DEV-021 | A | implemented (decision 31): baseline intervention `SCANKING` | With White's king captured in the tree, the capture generator's scan runs below the piece list into zero page and the original jumps into data |
| DEV-022 | F | implemented (decisions 12, 21) | UCI time management is Juggernaut's (T1 of `docs/UCI_TIME.md` §12) |
| DEV-023 | F | implemented (decision 14) | Pondering the UCI way (T4 of `docs/UCI_TIME.md` §12) |
| DEV-024 | F (a net, AGENTS.md §9.3) | implemented; not reached in the campaigns after the fixes | A machine that stops in a search, or refuses a legal move, still answers and is rebuilt |
| DEV-025 | F (decisions 13, 15, 21, 36) | implemented, on by default | Optional 32-ply search in F |
| DEV-026 | F | implemented (decision 34) | Numbered levels and real-time 4 MHz play |
| DEV-027 | B | implemented (decision 37) | Invalid book indices fall through to normal search |

Decision numbers refer to AGENTS.md §14.

---

## DEV-001: Missing `CLC` in `VerifyKillerMove` breaks White double-pawn-push killers

- **Class:** C (logic bug). **Status:** implemented under `Fix Bugs`, on by default (found 2026-11-26 while modeling `docs/arch/21-movegen-attacks.md`; bytes re-checked 2026-11-27; decided 2026-11-28).
- **Decision (owner, 2026-12-15).** Decision 35 combines DEV-001 and DEV-003 in the UCI option `Fix Bugs`. The UCI golden tests explicitly disable it. Both fixes remain independently testable (§9.2).
- **Original:** `VerifyKillerMove` (`$8CE8–$8D42`), at `$8D08–$8D19` `[read]`:
  ```6502
  $8D08  LDA $0E        ; from_sq
  $8D0A  CLC
  $8D0B  ADC $8632,Y    ; one = from_sq + pawn_step ($F0 White, +$10 Black)
  $8D0E  CMP $0F        ; compare one with to_sq (sets Carry iff one >= to_sq)
  $8D10  BEQ loc_8D29   ; single push valid
  $8D12  STA $08
  $8D14  ADC $8632,Y    ; BUG: no CLC! Carry is 0 for Black (one < to), 1 for White (one > to)
  $8D17  CMP $0F        ; for White, one + $F0 + 1 = to + 1 != to -> always fails
  $8D19  BNE $8D3F
  ```
- **Evidence of intent:** The routine is colour-symmetric using `$8632,Y` (pawn step: `$F0` for White `$10`, `+$10` for Black `$20`) and `$8619,Y` (double-push target rank: `$40` [rank 4] for White `$10`, `$30` [rank 5] for Black `$20`). Both entries exist in the `$8619,Y` table, so White double pawn pushes were intended to pass; `$8D14` simply omitted `CLC` after `CMP $0F`.
- **Trigger:** Any search node where White (`$10`) has a 2-square pawn push stored in Killer 1 (`$0A20/$0A35`) or Killer 2 (`$0A4A/$0A5F`).
- **Fix:** With `Fix Bugs` enabled, `fix_killer_double_push` clears carry before the second `ADC` at `$8D14`. See `tools/port/ref_patches.py` for R and `src/fast/movegen.zig` for F.
- **Behaviour change where the original worked:** None for Black; for White, double-pawn-push killer moves will be tried in the killer phase instead of waiting for quiet-move generation.
- **Test:** `src/ref/ref.zig`, "DEV-001: VerifyKillerMove and a White double pawn push, original and fixed": a White pawn on e2 with the killer e2-e4; the original rejects the killer (C = 0) and the fix accepts it (C = 1). **Measured impact** (`src/ref_golden_test.zig`, the 501 recorded runs with the switch on, 2026-11-29): 20 runs make a different sequence of moves; no run chooses a different best move.

---

## DEV-002: `EvalKing` endgame edge penalty indexes `$0B28,Y` (`Y = ZP_PLY`)

- **Class:** C candidate, treated as D. **Status:** decided: preserved (class D) (found 2026-11-26; corrected 2026-11-27 after `docs/CODE_REVIEW.md` §4.6; decided 2026-11-28). The code shows that the index register is wrong. It does not show which side's material the routine meant to read.
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 16: preserved as it is, with no switch, because the intent is unclear (AGENTS.md §9.1, "if unclear, treat as D"). The candidate fixes below are kept for the record and are not planned. Listed in `docs/OBSERVATIONS.md` (Evaluation).
- **Original:** `EvalKing` (`$9920–$99DC`), at `$997C–$99A7` `[read]`:
  ```6502
  ; reached only in an endgame: $9945 LDA $3C / $9947 BMI $997C
  $997C  LDY $22             ; Y = ZP_PLY
  $997E  LDA $0093,Y         ; ZP_CAPT_SLOT[ply]
  $9981  BNE $99A8           ; the move at this ply captured -> skip the penalty
  $9983  LDA $B0,X           ; king square (X = $27, the side being evaluated)
  $9985  AND #$07
  $9987  BEQ $9996           ; a-file
  $9989  CMP #$07
  $998B  BEQ $9996           ; h-file
  $998D  LDA $B0,X
  $998F  AND #$70
  $9991  CMP $85E1,X         ; own back rank ($70 White, $00 Black)
  $9994  BNE $99A8
  $9996  LDA $0B28,Y         ; BUG: Y = ZP_PLY, not a side
  $9999  CMP #$27
  $999B  BCS $99A3           ; >= $27         -> $21
  $999D  CMP #$23
  $999F  LDA #$60
  $99A1  BCS $99A5           ; $23..$26       -> $60
  $99A3  LDA #$21            ; <  $23         -> $21
  $99A5  JSR $9BE4           ; subtract A from the 16-bit score at $08:$09
  ```
- **What `$0B28 + ply` actually reads** `[read]` (RAM layout from `docs/arch/50-evaluation.md`: `RAM_DYN_VAL_L` = `$0B03 + slot`; side table `$0B23–$0B2F + side`):

  | `ZP_PLY` | Address read | What it holds |
  | --- | --- | --- |
  | 1–10 | `$0B29–$0B32` | `RAM_DYN_VAL_L` (low byte of the dynamic piece value) of Black slots `$26–$2F`, updated during search |
  | 11–15 | `$0B33–$0B37` | White side-table bytes `$0B23–$0B27 + $10` (including the material difference `$0B37`) |
  | 16 | `$0B38` | White non-pawn material, whichever side is being evaluated |
  | 17 | `$0B39` | White king-wing / shelter mask (`$0B29 + $10`) |
  | 18 | `$0B3A` | White `last_score_hi` (carried over; see DEV-006) |
  | 19 | `$0B3B` | `$0B2B + $10` |

  `ZP_MAX_PLY` is clamped to 19 outside mate-solver mode (`$865B–$8661`) and is at most 16 in mate-solver mode (`$81B2–$81B9`, see `docs/OPEN_QUESTIONS.md` Q3), so no other bytes are reachable. The review traced the byte values `$23, $23, $88, $2D, $FF, $FF, $F3, $FF` in a depth-5 king-and-pawn search (`docs/CODE_REVIEW.md` §4.5); I have not re-run that trace.
- **Evidence of intent:** The thresholds are non-pawn material values from the `$A2B0` table (K = `$1E`, so K+R = `$23`, K+Q = `$27`, K+N or K+B = `$21`). Every byte in the table above is something other than a material count at most plies. That establishes that `Y` is the wrong register. It does not establish the intended operand:
  - The next block, `$99A8 LDA $0B28,X`, reads the **own** side's non-pawn material, but it tests a different condition (own material `== $1E`, for DEV-003's interception loop). It is not evidence for `$9996`.
  - Other `EvalKing` code reads the **opponent** through `$8084,X` (for example `$9957 LDY $8084,X`). A penalty of `$60` for a king on the edge when the material is exactly a rook's worth reads naturally as "the opponent has K+R", but that is an interpretation, not evidence.
- **Trigger:** `EvalKing` runs in an endgame (`$3C` bit 7 set), the move at the current ply is not a capture (`$93 + ply == 0`), and the king being evaluated stands on the a-file, the h-file or its own back rank.
- **Fix:** None (decision 16). The two candidate fixes that were considered, neither adopted:
  1. **Own side:** read `$0B28 + side` (`LDA $0B28,X`).
  2. **Opponent:** read `$0B28 + opp(side)` (`$0B28` indexed by `$8084,X`).
- **Behaviour change where the original worked:** None: the original's read is kept. (Either candidate fix would have changed the penalty, `$21` or `$60`, at every triggering node, because the original never reads a material count here.)
- **Port note:** The port must return the same bytes for every ply, including the live `RAM_DYN_VAL_L` bytes and White's side table. Under AGENTS.md §14 decision 15 the canonical state is the 4 KB RAM image at the ROM's addresses (this replaces the earlier "memory model is an open design decision").
- **Test:** `src/fast/eval_test.zig`, "DEV-002 kept": with the king on the a-file in an endgame, changing only the byte at `$0B28 + ply` to `$24` raises the penalty from `$21` to `$60`, at plies 1 to 19 and for both colours, in R and F.

---

## DEV-003: `EvalKing` passed-pawn interception loop falls through on `BMI` when counter reaches 0

- **Class:** C (logic bug). **Status:** implemented under `Fix Bugs`, on by default (found & confirmed via live differential test 2026-11-26 in `tools/research/eval/check.py`; trigger corrected 2026-11-27; decided 2026-11-28).
- **Decision (owner, 2026-12-15).** Decision 35 combines DEV-001 and DEV-003 in the UCI option `Fix Bugs`. The UCI golden tests explicitly disable it. Both fixes remain independently testable (§9.2).
- **Original:** `EvalKing` (`$9920–$99DC`), at `$99A8–$99DC` `[read]`:
  ```6502
  $99A8  LDA $0B28,X         ; own non-pawn material (X = side)
  $99AB  CMP #$1E
  $99AD  BNE loc_99DC        ; only when the own side has no pieces besides the king
  $99AF  LDA $0BBD           ; passed-pawn slot
  $99B2  BEQ loc_99DC
  $99B4  AND $27
  $99B6  BNE loc_99DC        ; must be an opponent slot
  $99B8  LDY $B0,X           ; king square
  $99BA  LDA #$60
  loc_99BC:
  $99BC  STA $13             ; bonus = $60, $40, $20
  $99BE  TYA
  $99BF  CLC
  $99C0  ADC $8632,X         ; step 1, 2, 3 squares forward
  $99C3  BMI loc_99DC        ; off board -> exit without bonus
  $99C5  TAY
  $99C6  LDA $0BBD
  $99C9  CMP BOARD_SLOT,Y
  $99CC  BEQ loc_99D7        ; found enemy passed pawn -> add $13
  $99CE  LDA $13
  $99D0  SEC
  $99D1  SBC #$20            ; $60->$40, $40->$20, $20->$00
  $99D3  BNE loc_99BC
  $99D5  BMI loc_99DC        ; BUG: A == $00 has N=0, so BMI is NEVER taken!
  loc_99D7:
  $99D7  LDA $13             ; falls through and adds $13 ($20) even when pawn NOT found!
  $99D9  JSR sub_9BDA
  loc_99DC:
  $99DC  RTS
  ```
- **Evidence of intent:** `$99D5` was clearly intended to exit to `loc_99DC` once all 3 squares ahead had been checked without finding the enemy passed pawn `$0BBD` (e.g. `BEQ loc_99DC` instead of `BMI loc_99DC`). Because `BMI` never branches on `A == $00`, the king receives a spurious `+$20` bonus even on an unrelated file.
- **Trigger:** All of:
  - `EvalKing` runs in an endgame (`$3C` bit 7 set; the block is reached only through `$9947 BMI $997C`);
  - the evaluated side's non-pawn material is exactly `$1E` (`$0B28 + side`), i.e. it has a king and possibly pawns, but no pieces. **The opponent's material is not tested**: the opponent may still have pieces, so "pure K+P endgame" is too narrow;
  - `$0BBD` holds an opponent slot (nonzero and `$0BBD & side == 0`);
  - the three squares ahead of the king (in its own pawn direction) are all on the board, and none of them holds slot `$0BBD`.
- **Fix:** With `Fix Bugs` enabled, `fix_king_passed_pawn_branch` changes the branch at `$99D5` to exit to `$99DC` on zero. See `tools/port/ref_patches.py` for R and `src/fast/eval.zig` for F.
- **Behaviour change where the original worked:** Removes the spurious `+$20` bonus for kings not on the enemy passed pawn's file (kings on the passed pawn's file within 3 squares still get `+$60 / +$40 / +$20`).
- **Test:** `src/ref/ref.zig`, "DEV-003: EvalKing's passed-pawn interception loop, original and fixed": a lone White king on e3 in an endgame, with the passed-pawn slot a Black slot that stands on none of e4, e5 and e6; the original adds `$20` to the score and the fix does not. **Measured impact** (`src/ref_golden_test.zig`, the 501 recorded runs with the switch on, 2026-11-29): no recorded run triggers it (0 runs change), which is why the test uses a constructed state. The UCI promotion test (`docs/PORT_STATUS.md`, "UCI bug fixes") also demonstrates a changed move in a position outside that corpus.

---

## DEV-004: `sub_A7D0` fianchetto bishop bonus reads White's slot `$11` type (`$E1`) for both sides

- **Class:** C candidate, treated as D. **Status:** decided: preserved (class D) (found 2026-11-26; corrected 2026-11-27 after `docs/CODE_REVIEW.md` §4.6; decided 2026-11-28). The code shows the operand is not side-indexed. It does not show whether the own or the opponent's queen was meant, and the evidence that was cited for the direction points the other way.
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 16: preserved as it is, with no switch, because the intent is unclear (AGENTS.md §9.1, "if unclear, treat as D"). The candidate fixes below are kept for the record and are not planned. Listed in `docs/OBSERVATIONS.md` (Evaluation).
- **Original** `[read]`:
  - At `$A71E–$A721` (`LDA $27 / PHA / STY $27`) the caller saves `$27` and sets it to the side whose pieces are being evaluated, so `$27` is the **owner** of the bishop.
  - `sub_A7D0` (`$A7D0–$A7FC`):
  ```6502
  $A7D0  LDY $27             ; Y = owner of the bishop
  $A7D2  BIT $3C
  $A7D4  BMI $A7FF           ; endgame -> skip
  $A7D6  LDA $85EF,Y         ; g2 ($66) for White, g7 ($16) for Black
  $A7D9  TAX
  $A7DA  JSR $A1C6           ; square colour of g2/g7
  $A7DD  CMP $0C             ; same colour as the bishop?
  $A7DF  BEQ loc_A7EA
  ...
  loc_A7EA:
  $A7EA  JSR $C759           ; Z=1 iff own pawn still on g2/g7
  $A7ED  BEQ loc_A7FC
  $A7EF  LDA $E1             ; $D0 + $11: type of White's slot $11, for either owner
  $A7F1  CMP #$05            ; queen?
  $A7F3  BNE loc_A7FC
  $A7F5  LDA #$38            ; +$38 to the bishop's base material
  $A7F7  LDX $0A
  $A7F9  JSR $A108
  loc_A7FC:
  $A7FC  JMP $A84F
  ```
  So `$E1` is the **own** queen slot when White's bishop is evaluated and the **opponent's** when Black's is.
- **Evidence of intent:** The routine is otherwise colour-symmetric (`Y = $27`, `$85EF,Y`). A hard-coded `$E1` is out of pattern, so a side-indexed read was probably intended. The direction is not established:
  - The analogy cited earlier, `sub_A5F9` `$A610 LDA $D1,X`, uses `X = $8084,Y` (`$A606`), which is the **opponent**.
  - `EvalKing`'s middlegame block also tests the **opponent's** slot-1 type (`$9957 LDY $8084,X / $995B LDA $00D1,Y / CMP #$05`).
  - If the opponent's queen was intended, Black is evaluated correctly and **White** is the buggy side. That would reverse the earlier "no behaviour change for White".
- **Slot `$11/$21` as "the queen":** The test assumes the queen occupies slot 1. `$9962 LDA $00B1,Y / BMI` in `EvalKing` also checks that the slot-1 piece is still on the board; `$A7EF` and `$A610` do not. The review reports that a captured queen keeps its type with square `$FF`, and that the slot-1 assumption holds only after `RebuildPieceLists` runs with a queen on the board (relevant on the ponder path, where `MakePonderMove` `$8228` can capture before the root evaluation). `[read]`, from `docs/CODE_REVIEW.md` §4.6; not re-verified here.
- **Trigger:** Middlegame (`$3C` bit 7 clear); a bishop on the same square colour as its own g2/g7; the own g-pawn gone from g2/g7; and the type in White's slot `$11` differs from the type in the slot the chosen fix would read.
- **Fix:** None (decision 16). The two candidate fixes that were considered, neither adopted:
  1. **Own queen:** `LDA $D1,Y` (`Y = $27`). Black's evaluation changes; White's is unchanged.
  2. **Opponent's queen:** `$D1` indexed by `$8084,Y`, as at `$A610`. White's evaluation changes; Black's is unchanged.
- **Behaviour change where the original worked:** None: the original's read of `$E1` is kept. (Under either candidate fix the `+$38` would have been awarded or withheld differently for one colour whenever the two queen slots differ.)
- **Test:** `src/fast/eval_test.zig`, "DEV-004 kept": `sub_A7D0` gives a White or a Black bishop the `+$38` when White's slot `$11` holds a queen, and Black's slot `$21` never matters (R; root code).

---

## DEV-005: Stale `ZP_MOVE_FROM/TO[0..3]` read by `EvalMovedPiece` during `sub_A5F9` root setup

- **Class:** Uninitialised/stale RAM read (AGENTS.md §9.1). **Status:** implemented in the oracle, R and F's root code, with a test (2026-12-16) (found 2026-11-26 during Phase 2 semantic golden verification; corrected 2026-11-27; decided 2026-11-28).
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 17: the oscillation test in `EvalMovedPiece` (`$A23F–$A251`) is skipped during root set-up (`sub_A5F9`). In ROM terms `[read]` from the listing:
  - `EvalMovedPiece` has two callers: `$88BA` in `EvalMoveDelta` (the search) and `$A6F6` in `sub_A5F9`'s loop (`$A6B4–$A70B`, synthetic plies 2 and 3).
  - For every call made while inside `sub_A5F9`, the branch to `loc_A252` is always taken: `$A23F LDX ZP_PLY` still runs (`X` is used at `$A252`), the comparisons at `$A241–$A24B` are not acted on, and the `−$10` at `$A24D–$A24F` is never applied.
  - Nothing at `$A252–$A275` depends on the skipped instructions: `$A254` reloads `A` and `$A260 CLC` sets the carry before the first add.
  - The bytes `$54–$57/$69–$6C` are not written; they keep whatever they held, for any other reader.
  - Calls from the search (`$88BA`) are unchanged, including the ply-1 test described below.

  This is option 1 below. Option 2 (initialise the move registers before `sub_A5F9`) and the earlier "decide with DEV-006" are no longer open.
- **Original** `[read]`: `sub_A5F9` (`$A6B4–$A70B`) loops over all pieces on the board at synthetic plies `ZP_PLY = 2` (side 1) and `ZP_PLY = 3` (side 2), setting only `ZP_MOVE_SLOT[ply]` (`$A8+ply`) and calling `EvalMovedPiece` (`$A238–$A275`). Inside `EvalMovedPiece` at `$A23F–$A251`:
  ```6502
  $A23F  LDX ZP_PLY          ; X = 2 or 3 during sub_A5F9
  $A241  LDA ZP_MOVE_FROM,X  ; $56 (X=2) or $57 (X=3) — NOT written by sub_A5F9
  $A243  CMP $67,X           ; to[ply-2]:   $69 (X=2) or $6A (X=3)
  $A245  BNE loc_A252
  $A247  LDA ZP_MOVE_TO,X    ; $6B (X=2) or $6C (X=3) — NOT written by sub_A5F9
  $A249  CMP $52,X           ; from[ply-2]: $54 (X=2) or $55 (X=3)
  $A24B  BNE loc_A252
  $A24D  LDA #$10            ; -$10 anti-oscillation penalty on every piece of that side
  $A24F  JSR sub_9BE4
  ```
  `PreScanRoot` copies `ZP_LAST_FROM/TO` (`$2A/$2B`) into `$54/$69` only at `$82F4–$82FA` (`LDA $2A / STA $54 / LDA $2B / STA $69`), after `JSR $A115` at `$82E4` has returned. The bytes read at `$A241–$A249` are therefore whatever the previous search, ponder search or `MakePonderMove` (`$822E–$8234`, which writes the ponder move into `$54/$69`) left behind.
- **Relation to DEV-006:** DEV-005 is one instance of the ponder-dependent state described in DEV-006. Which bytes `$54–$57/$69–$6C` hold at this point depends on whether, and for how long, a ponder search ran. It was to be decided with DEV-006; decision 17 now settles it on its own terms, so the test's result no longer depends on those bytes at all.
- **Trigger:** Every call to `sub_A5F9` (via `sub_A115`) at the start of `PreScanRoot`. The test fires when `from[2] == to[0] && to[2] == from[0]` (or the ply-3 equivalent, `from[3] == to[1] && to[3] == from[1]`) in the stale bytes.
  - **Power-on state** (corrected 2026-11-28; the earlier text assumed `$FF` in zero page). When the battery-RAM board checksum fails (`sub_FB42` at `$ED4D`, compared at `$ED50–$ED5E`), the cold boot clears the whole zero page (`$ED60–$ED66`) before New Game, whatever the RAM fill `[read]`. On the emulator's `$FF` fill this clear runs `[traced]` (2026-11-28, two runs on `tools/oracle/sconst_emu.py`: an opening game at Training level 3 and `endgame_kp_square` at level 4). So `$54–$7D` start at 0, not `$FF`. Whether the comparison holds at the first `sub_A5F9` then depends on what the pre-think and ponder searches after New Game wrote (DEV-006).
  - **Ply 1 reads bytes nothing writes.** In the search, `EvalMovedPiece` at ply 1 compares `from[1]` with `$68` and `to[1]` with `$53` (`$67,X` and `$52,X` with `X = 1`), which are `ZP_MOVE_FROM[20]` and `ZP_PLY_FLAGS[20]`. In both runs above the only write to `$53` or `$68` was the boot clear at `$ED63`, and every ply-1 call saw `$68 = $53 = 0` `[traced]`. No node reaches ply 20 (`ZP_MAX_PLY ≤ 19`), so nothing in the search writes them `[read]`. With both 0 the ply-1 test needs a move from a8 to a8, so it never fires.
  - The golden checker pre-fills `$54–$68` with `$FF` (Test, below), which is not the machine's power-on value.
- **Fix:** Option 1, decided (decision 17). Source location: the baseline intervention `DEV005` at `$A241` (`tools/oracle/interventions.py`; R's `Options.dev005` in `src/ref/gen_root.zig`). `sub_A5F9` is root code, so F runs R's version of it; the test inside the tree is unchanged. The two fixes that were proposed, which are **not** equivalent:
  1. **Skip the check during `sub_A5F9`** *(adopted)*: guard `$A23F–$A251` so that it never fires at the synthetic plies. The bytes `$54–$57/$69–$6C` keep their stale values for any other reader.
  2. **Initialise before `sub_A5F9`** *(not adopted)*: set `from[0..4] = $FF` and `to[0..4] = $00` so that the comparison is always false. This changes the RAM contents that later code sees until the search overwrites them. Note that `to = $00` is a real square (a8); only `from = $FF` makes the test impossible.
- **Behaviour change where the original worked:** None on positions where the stale bytes do not happen to match. Where they do match, the original subtracts `$10` from every piece of that side at root set-up and the rewrite does not. Removes the dependence on whatever ran before the search.
- **Test:** `src/ref/ref.zig`, "DEV-005: EvalMovedPiece's oscillation test on stale moves, original and baseline": a crafted state whose stale registers hold a move and its reversal. The original subtracts `$10` (value `$0330` against a base of `$0340`); the baseline does not for `sub_A5F9`'s call, still does for the search's call, and leaves the stale bytes as they were. The notes below describe the earlier position, as of commit `ee75f0f`:
  - `tools/oracle/oracle.py` asserts that the **ply-2** comparison does not hold on a snapshot taken at `EngineMain` entry (`$80C9`), not at `$A23F`, and aborts if it does;
  - `tools/oracle/check_golden_with_model.py` pre-fills `$54–$68` with `$FF`.

  The golden corpus therefore contains no case where the original and the fixed behaviour differ, and the fix cannot fail a test (`docs/CODE_REVIEW.md` §4.7). That gap is closed by the crafted test above.
  - The golden files were re-recorded under this rule on 2026-11-28. The oracle applies it as the `DEV005` intervention: at `$A241`, when the call came from `sub_A5F9` (return address `$A6F8`), execution continues at `$A252` (`tools/oracle/README.md`). It acted 318 times in the regeneration run and changed the path 32 times. Without it, the first legality run after power-on would fire the test on all 32 calls, because the boot clears zero page `[traced]`.

---

## DEV-006: Ponder searches rewrite the carried-over state as a function of opponent think time

- **Class:** Stale, non-repeatable state (AGENTS.md §9.1, "uninitialised memory": state that makes runs non-repeatable). **Status:** decided 2026-11-28 (AGENTS.md §14, decision 14; §8.4); implemented. The original's pondering is not reproduced. Found by `docs/CODE_REVIEW.md` §3.1, 2026-11-26; addresses re-checked 2026-11-27.
- **Original:**
  - **The ponder flag is `$38` bit 5** `[read]`. It is set at `$F46C` (`ORA #$20`, reached after the computer's move) and at `$FC82` (subroutine `$FC80`, called from `$EDFD`, `$F4B3`, `$F604`, `$F666`, `$F91E`, `$FDDF`). It is cleared at `$F41C` (`EOR $38` after `AND #$20`) and `$FCE1` (`AND #$DF`, on the ponder-hit path that starts at `$FCAD`).
  - **`EngineMain` (`$80C9`) has a ponder path** `[read]`. `$8137–$817C` runs when `$38 & $20`: `PreScanRoot` with `A = 4` (`$8152`), a ponder-move pick if none is set (`$84F6`), `$7903`, and `MakePonderMove` (`$8228–$823D`, which writes the predicted move into `$54/$69` and makes it at ply 0). It then joins the normal path at `$8182`, so a ponder search runs the whole normal sequence: `PreScanRoot`, the book probe (`$818A`), `sub_A086`, the PSH (`$8190`), `$81A9 STA $0BBD`, and the iterations, including `SavePVLine`.
  - **A separate legality-list run** `[read]`: `$3A & $02` at `$8121–$8134` runs `PreScanRoot`, sets the stop flag (`$829D`), and spins at `$8134`.
  - **Ponder searches rewrite the carried-over state** `[read]` for the write sites; `[traced]` for the effect, by the review:
    - killer tables `$0A20–$0A73`;
    - `$0B3A/$0B4A` (`SavePVLine` `$90A3/$90AE`, when `$21 != 0`);
    - `$0BBD` (`$81A9`);
    - `$54–$57/$69–$6C` (`MakePonderMove` and the search plies), the source of DEV-005;
    - plus anything else a search writes.

    When the user's move interrupts the ponder search, these are left mid-search.
  - **How much is rewritten depends on how long the opponent takes** `[traced]`. Two golden scenarios reach the same first position, after `1.e4`, with different state (`tests/golden/searches.json`, checked 2026-11-27):

    | Scenario | `$0B4A` | Killers | `$0BBD` |
    | --- | --- | --- | --- |
    | `opening_depth2_game` | `$04` | all zero | `$FF` |
    | `opening_depth3_e2e4` | `$80` | 10 nonzero bytes | `$30` |

    The review attributes the difference to a ponder run of about 0.95 s during the longer level-setting button sequence. I have not re-run that trace.
  - **Ponder hit** `[traced]` by the review, not re-run here. When the user plays the predicted move, the ROM takes `$FCAD–$FCE1` and replies from the ponder tree. No fresh search runs. That tree was rooted one ply earlier, with a different `PreScanRoot` and root evaluation. `oracle.py` records nothing for such a reply. In `scholars_mate_tactics`, `2…Bc5` was such a reply (`docs/CODE_REVIEW.md` §4.11).
  - **Recording** `[traced]` by the review: the oracle records only searches with `$38 & $20` and `$3A & $02` clear (5 of 19 `EngineMain` entries in `opening_depth2_game`). `check_golden_with_model.py` seeds each search from its own recorded `state_in`. The transition from one search to the next is never tested.
- **Why this is a deviation:** AGENTS.md §1 promises "same state carried from one move to the next, exactly as the original carries it". On the real machine that state is a function of the opponent's thinking time. A UCI engine given `position … moves …` cannot reproduce it. Some deterministic baseline must be chosen, and every choice differs from at least some runs of the original.
- **Trigger:** Every search after the first in a game, and every search after Set Up, whenever a ponder or legality-list run executed in between (always, on the real machine).
- **Investigation (2026-11-27,** `docs/OPEN_QUESTIONS.md` Q1**):**
  - **The original has no ponder-off setting** `[read]`. Every path that sets `$38` bit 5 is unconditional, and no key clears it.
  - **The ponder starts before the ROM accepts any input** `[traced]`, about 2 ms after the computer's own search ends. Even a user who replies at the first possible cycle leaves 1.11–1.15 s of pondering, which always rewrites `$54–$57/$69–$6C` and some killer bytes, and stops at a point that depends on cycles and position.
  - **At Training (fixed-depth) levels the ponder search is bounded** `[read]`: `CheckIterStop` `$8257` ends it at the fixed depth, as it ends a normal search.
  - **New Game, Set Up and level changes start a pre-think for the side to move** `[traced]`, which changes the state the first search sees.
- **Decision (owner, 2026-11-28):** pondering is implemented the UCI way and need not be faithful to the original's. A search from a defined position must be faithful; pondering is by its nature not deterministic and is not copied, as long as the underlying search and evaluation are the original's. In terms of the options below this is **option 3, no ponder**:
  - The state a search starts from is defined by the game alone: what the engine's own previous search left, plus the original's own handling of the moves played, including the legality run on the opponent's move (`$8121`).
  - Nothing the original's pondering would have left is reproduced. That includes the pre-think after New Game, Set Up and a level change, which is the same mechanism.
  - UCI `go ponder` is an ordinary search held until `ponderhit` or `stop`; a ponder miss restores the saved state.
  - The ponder-hit path of the original (a reply played from a tree rooted one ply earlier) is not reproduced.
  - **Settled since** (AGENTS.md §14, decisions 17 and 20, 2026-11-28):
    - The stale move registers at a game's first search no longer matter to the root set-up: the `sub_A5F9` oscillation test is skipped (DEV-005), and a game starts from a factory-fresh machine (DEV-008).
    - The golden files are recorded the way `go depth N` runs: `N − 1` completed iterations at level-8 behaviour, with none of the original's time tests or early stops (decision 20; `docs/OPEN_QUESTIONS.md` Q7).
  - **Done (2026-11-28):** the oracle keeps the original's pondering out of the recorded state with two interventions on the unmodified ROM (`tools/oracle/README.md`):
    - `PONDER`: an `EngineMain` entered with `$38` bit 5 set goes straight from `$8137` to `$8131`, before `PreScanRoot`, so a ponder or pre-think run makes no move and writes no search state;
    - `HIT`: at `$FCB3` execution continues at `$FCCD`, so every user move takes the miss path (legality run, then a fresh search).
  - The simpler idea of never setting the ponder flag does not work `[traced]`: the caller at `$FDDF` stores `sub_FC80`'s result into `$3A`, `sub_F3AB` still requests an `EngineMain` at `$F3ED`, and the Go key after Set Up needs the flag (`$F41C`).
  - The oracle checks, for every computer reply, that exactly one fresh search ran, that the legality run took the miss path, and that every ponder run stopped at `$8137` with no makes.
- **Baseline options considered** (kept for the record). The first two are things the real machine does; the last three are not.
  1. **Completed ponder, at Training levels.** The opponent replies only after the ponder search has reached its fixed depth. This is original behaviour (a user who thinks longer than the ponder takes) and is deterministic given the ponder's predicted move. It needs the ponder path ported: the `EngineMain` variant `$8137–$817C`, `sub_84F6`, `sub_7903`, `MakePonderMove`, the legality run, and the hit path, where the reply is the ponder's own result and no new search runs. It is not available on Analysis level, where the ponder never stops; on timed levels the ponder is finite only through the timer, which runs at a reduced rate while pondering (half rate by the reading in `docs/UCI_TIME.md` §15; first recorded here as one eighth).
  2. **Fastest possible user.** The opponent's move is entered at the first cycle the ROM accepts it. This is original behaviour and deterministic in the emulator, but the ponder is cut off at a cycle-dependent point, so a port could match it only by modelling cycle counts. Not practical.
  3. **No ponder.** State flows straight from the end of one own search (plus the legality run on the opponent's move) to the next own search. The real machine cannot do this, so it is a deviation. It is the simplest to port and to test.
  4. **Reset before every search.** Reset killers, `$0B3A/$0B4A`, `$0BBD` and `$54–$57/$69–$6C` to their post-New-Game (or post-Set-Up) values before each search, so nothing is carried between moves. A deviation, and the furthest from the original.
  5. **Fixed-length ponder.** Run the ponder search to an arbitrary fixed limit (iterations or nodes) on timed levels as well. A deviation wherever the limit differs from option 1.

  Two sub-decisions follow from the choice:
  - **The pre-think** after New Game, Set Up and level changes: run it to completion (original, at Training levels) or omit it (deviation).
  - **The ponder hit.** How UCI `go ponder` / `ponderhit` relates to the original's hit path (AGENTS.md §14, open question 4). A faithful hit plays from a tree rooted one ply earlier, with a book selection that skipped the `$1C >= 3` clamp.
- **Fix:** Option 3, decided (decision 14). The goldens are re-recorded under it (2026-11-28), and the chained test exists: `check_golden_with_model.py` carries the state from each search to the next through the recorded game-move transitions (74 chain links, 163 legality runs). Source location: the baseline interventions `PONDER` (`$8137`: a ponder run stops before `PreScanRoot`) and `HIT` (`$FCB3`: the ponder-hit path is never taken), in `tools/oracle/interventions.py`, R and `src/ref/driver.zig`. UCI pondering is DEV-023.
- **Behaviour change where the original worked:** Under the chosen option 3 the carried state differs from every real run, by whatever the original's pondering would have left. (Under option 1 it would have matched a real run in which the opponent waited for each ponder to finish; options 4 and 5 also differ from every real run.)
- **Related:** DEV-005 (one instance); DEV-008 (uninitialised CMOS bytes that the first, unrecorded, search reads); `docs/OBSERVATIONS.md` (book candidate overrun into `$0B4A`).
- **Test:** `src/ref_driver_test.zig` plays all 34 golden scenarios from power-on, carrying the state forward, and checks the 74 chain links from one search to the next; the golden games include 30 and 27 consecutive searches (`game_a_depth3`, `game_b_depth4`).

---

## DEV-007: Illegal en passant: `IsOwnKingInCheck` misses a discovered check through the captured pawn's square

- **Class:** B (illegal move). **Status:** implemented in the UCI shell (steps 5 and 6, 2026-11-29): the root filter, the guarded `bestmove` and the PV cut. Class B is always fixed (AGENTS.md §14 decision 5), at the output per §9.3; the search itself stays faithful.
- **Original:** `IsOwnKingInCheck` (`$8F30–$8F41`) `[read]`:
  ```6502
  $8F30  LDA $A8,X           ; slot moved at ply X
  $8F32  AND #$0F
  $8F34  BEQ $8EF6           ; king moved -> full IsSquareAttacked on the king
  $8F36  LDA $3F,X
  $8F38  AND #$01
  $8F3A  BNE $8EF6           ; side was in check -> full test
  $8F3C  LDA $54,X           ; from square
  $8F3E  JSR $8F7B           ; CheckDiscoveredPin(from): one line, king -> from
  $8F41  RTS
  ```
  `CheckDiscoveredPin` (`$8F7B–$8FBD`) tests only the line from the own king through the from-square. An en passant capture also empties the captured pawn's square. A slider attacking the king along a line through **that** square is never tested.
- **Reproduction** `[traced]` (re-run 2026-11-27 on `tools/oracle/sconst_emu.py`, scratch script outside the repository):
  1. Training level, depth 2, book off.
  2. Set Up White Kb3, Pe5; Black Kh8, Bf7, Pd7; Black to move.
  3. The user plays `d7d5`.
  4. The ROM replies **`e5d6`** (think time 0.3 s virtual).

  The board afterwards is White Kb3, Pd6 against Black Kh8, Bf7. White's king is in check from f7 along f7–e6–d5–c4–b3. The review reports that the Python movegen model reproduces the same move (`docs/CODE_REVIEW.md` §3.2).
- **Trigger:** An en passant capture where the captured pawn's square lies between the capturing side's king and an enemy slider on a rank, file or diagonal, and the capture does not also open a line through the from-square.
- **Fix:** AGENTS.md §9.3, at the output only:
  1. Filter root moves with an independent full legality test before searching.
  2. Treat an illegal book move as a book miss.
  3. Guard `bestmove`: if the chosen move is illegal while legal moves exist, play the first legal root move in the original's order and emit `info string`.
  4. Cut a reported PV at its first illegal move.

  Inside the search the illegal en passant stays, or node counts change. (Source location: `src/uci/shell.zig`, with the shell's own chess rules in `src/uci/chess.zig`.)
- **The root filter as built** (step 6): it uses the original's own mechanism for an illegal root move. In the pre-scan, after the make of each root move, `$874D JSR IsOwnKingInCheck` returns `C = 1` for a move that leaves the king attacked, and `$8750 BCC` then falls through to `$8752` (unmake) and `$8755` (the next move), so the move never enters the root list. R's shell switch `ROOTFILTER` (`Options.root_filter`, `tools/port/ref_patches.py` `SHELL`) sets `C = 1` at `$8750`, at ply 1 of the pre-scan only (`$21` = 0), for the moves the shell's own rules find illegal (`State.root_exclude`). It is on in UCI play and off in the golden tests. The book chooses from that same list (`$A0BB`). DEV-027 separately checks that the requested index exists.
- **King capture inside the search: resolved** `[traced]` (2026-11-27, `docs/OPEN_QUESTIONS.md` Q2). In a depth-5 search of this position the illegal capture is made in 60 subtrees (493 makes beneath them, to ply 8), and no king is ever captured: the capture phase starts its victim index at the opponent's base slot (`$89F5`) and increments before first use (`$8A0A`), so the king slot is never a victim. Nothing indexes out of range. The search does evaluate positions in which its own king is en prise.
- **Behaviour change where the original worked:** None. The filter and guard act only when the original would play or report an illegal move. The root filter could change node counts only in positions where the original's root list contains an illegal en passant.
- **Test:** the golden scenarios `dev007_ep_depth2` and `dev007_ep_depth5` record the original's `e5d6`; `src/uci/shell_test.zig`, "DEV-007 through the FEN after d7d5": with the root filter off the search keeps `e5d6` with the recorded make counts (63 and 1,967) and the guard replaces it; with the filter on, as in UCI play, the search chooses `b3b4` (40 makes) and `b3c3` (1,449 makes) and the guard does not fire; the other 101 recorded searches that UCI commands reach run with the filter on and are unchanged; `tools/scripts/uci_protocol_test.py` checks the same on the executable.

---

## DEV-008: Uninitialised CMOS bytes read before they are written (`$0BBD`, `$0AF3–$0B32`)

- **Class:** Uninitialised RAM read (AGENTS.md §9.1). **Status:** implemented, with a test (2026-12-16) (found by `docs/CODE_REVIEW.md` §4.12; addresses re-checked 2026-11-27; baseline decided 2026-11-28).
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 17: `ucinewgame` is a factory-fresh machine switched on with New Game pressed:
  1. all RAM `$FF`;
  2. the user-book area cleared (decision 7: `$0BD2–$0FFE = 0`);
  3. then the ROM's own clears (the cold-boot and New Game paths, below).

  State never depends on earlier games. This is the MAME power-on baseline the review proposed (Fix, below).
- **Original:**
  - **New Game clears only `$0100–$0AFF`** `[read]`. `$ED6D`: `JSR $F69A` returns `A = 0`; `$ED7E–$ED8C` stores it through `($00),Y` for pages `$0A` down to `$01`. Everything from `$0B00` up, the battery-backed part of RAM, survives New Game, except bytes set explicitly, such as `$0B3A/$0B4A = $80` at `$EDC6–$EDCB`.
  - **`$0BBD` (passed-pawn slot)** `[read]`. Its only writer is `$81A9 STA $0BBD`, which stores `$30` if `$1E == 0`, otherwise `BOARD_SLOT[$1E]`. It runs once per `EngineMain`, after `PreScanRoot` and the PSH. It is read at `$95C7 CPY $0BBD`, `$99AF` and `$99C6` (`EvalKing`, DEV-003). The `PreScanRoot` root evaluation in the first `EngineMain` after power-on runs before `$81A9`, so it can read a value no code has written. After that, the value is whatever the previous `EngineMain` left, including a ponder run (DEV-006).
  - **`RAM_DYN_VAL_H/L` (`$0AE3 + slot` / `$0B03 + slot`, i.e. `$0AF3–$0B12` / `$0B13–$0B32` for slots `$10–$2F`)** `[read]`:
    - `sub_A164` reads the high byte of **all 32 slots** at `$A190–$A1A2` (`LDA $0AF3,X` for `X = $1F..0`) and clamps negative values to `$0020`.
    - `EvalMovedPiece` reads the old low byte at `$A25A` (`LDA $0B03,Y`) into the undo save `$09B5,X` before `$A266` overwrites it.

    For slots that hold no piece, nothing need have written these bytes. Their high bytes for slots `$10–$1C` lie in the cleared range `$0AF3–$0AFF`, while those for slots `$1D–$2F` (`$0B00–$0B12`), and all the low bytes, lie in the uncleared range.
  - **Correction to the review:** `docs/CODE_REVIEW.md` §4.12 says "`$0B00–$0B1F` is never written". That is not accurate: `$A199`, `$A19E`, `$A266` and `$A270` write into this range for the slots they handle. What holds `[read]` is that the bytes are **not cleared by New Game and not necessarily written for empty slots before `$A192` reads them**.
- **Observed effect** (reported by the review, not re-run here):
  - With random NVRAM instead of the `$FF` fill, `passed_pawn_slot_in` becomes 65 instead of 255 (make sequences unchanged).
  - `endgame_kbnk_dark`'s `state_in` shows `last_score_hi` 135/121 instead of 134/122. The value arrives through the unrecorded search before Set Up (DEV-006).
- **Trigger:** The first `EngineMain` after power-on, for `$0BBD`. Any `sub_A164` or `EvalMovedPiece` call that touches a slot whose bytes were never written since power-on, for `$0AF3–$0B32`.
- **Fix:** Decided (decision 17): the MAME power-on state, as the review proposed, is the deterministic baseline: all RAM `$FF` (MAME `DEFAULT_ALL_1`, the emulator's fill), with the CMOS user book cleared per decision 7 (`$0BD2–$0FFE = 0`), followed by the ROM's own power-on and New Game clears. Source location: `powerOn` and `newGame` in `src/ref/driver.zig`, which `ucinewgame` runs. `docs/arch/22-setup-gamemove-levels.md` describes "`$0BBD` reset to `$FF` on `ucinewgame`, matching New Game". That is a consequence of this baseline (`$0BBD` keeps the `$FF` fill until `$81A9` writes it), not something the ROM's New Game does.
- **Behaviour change where the original worked:** None for a machine whose battery RAM holds the baseline values. Other power-on contents give other results.
- **Related:** DEV-005, DEV-006.
- **Test:** `src/ref_driver_test.zig`, "DEV-008: power-on and New Game leave the same machine whatever the RAM and registers held": machines started from different random RAM, registers and stack pointers are byte-identical after power-on and New Game, with `$0BBD` = `$FF`. Filling only `$0000–$0AFF` at power-on makes it fail (checked 2026-12-16).

---

## DEV-009: Queen-promotion material delta gives 10, where the other three give the native value

- **Class:** C *candidate* (possible table anomaly), treated as D. **Status:** decided: preserved (class D) (found by `docs/CODE_REVIEW.md` §4.9; bytes re-checked 2026-11-27; decided 2026-11-28). It may equally be a deliberate encouragement to promote.
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 16: preserved as it is, with no switch, because the intent is unclear (AGENTS.md §9.1, "if unclear, treat as D"). Listed in `docs/OBSERVATIONS.md` (Position and make/unmake).
- **Original** `[read]`:
  - `MakeMove` promotion at `$8D8C–$8D9B`:
    - `LDA $8D43,Y / STA $D0,X` sets the new piece type from `$8D43 = 05 03 04 02` (Q, R, B, N);
    - `LDA $0AA3,X / CLC / ADC $8D47,Y / STA $0AA3,X` adds the delta from `$8D47 = 09 04 02 02` to the slot's base-material high byte `RAM_BASE_MAT_H` (`$0AA3 + slot`).
  - `UnmakeMove` subtracts the same delta at `$8E4B–$8E52`.
  - The native material table `$A2B0 = 01 1E 03 05 03 09` (P, K, N, R, B, Q), used at `$A3AC`.

  | Promoted piece | Pawn base (1) + delta | Native (`$A2B0`) |
  | --- | --- | --- |
  | Queen | **10** | 9 |
  | Rook | 5 | 5 |
  | Bishop | 3 | 3 |
  | Knight | 3 | 3 |

  This assumes the promoting pawn's base-material high byte is 1. Root adjustments can change base material, so the exact result can differ.
- **Evidence of intent:** Three of the four deltas are "native − 1"; the queen's is "native". That fits the "unmistakable table anomaly" test in AGENTS.md §9.1, but a deliberate bonus cannot be excluded from the code alone.
- **Trigger:** Any queen promotion made inside the search (including quiescence, which generates queen promotions only).
- **Fix:** None (decision 16). The class C fix that was considered, not adopted: delta `$08` for the queen, behind a named switch.
- **Behaviour change where the original worked:** None: the delta `$09` is kept. (The considered fix would have valued a promoted queen 1 pawn, `$0100`, lower in the search until the next root evaluation recomputes base material from `$A2B0`.)
- **Test:** `src/fast/eval_test.zig`, "DEV-009 kept": `MakeMove` and `UnmakeMove` of each promotion for both colours, in R and F: material 10, 5, 3, 3 and back to 1.

---

## DEV-010: `sub_9825` slot walk runs past the opponent's slots

- **Class:** for a White pawn, a stale, timing-dependent read (AGENTS.md §9.1); for both colours it was also considered as a class C candidate (a missing bound that makes White and Black behave differently), which decision 16 does not take up (switches only for DEV-001 and DEV-003). **Status:** implemented in the oracle, R and F, with a test (2026-12-16) (found by `docs/Architecture Review.md` §10 item 1; addresses re-checked and the walk re-traced 2026-11-28; baseline decided 2026-11-28).
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 17: a White pawn's `sub_9825` scan that runs past the enemy's slots returns "not found" (`C = 0`); a Black pawn's scan is kept exactly as the original (it lands on its own king slot). This is option 2 below. In ROM terms `[read]` from the listing at `$9825–$9855`:
  - For a White pawn (`Y = $10`), `$9825 LDX $8084,Y` gives `X = $20` (Black's king slot) and `$9828 INX` starts the walk at `$21`. Black's slots are `$20–$2F`, so "past the enemy's slots" means the walk reaches `X = $30` (the first `INX` result above `$2F`) without having stopped at a slot with a positive type and a non-negative square.
  - At that point the routine returns `C = 0`, as at `loc_9854` (`$9854 CLC / $9855 RTS`), and does not read `$D0 + $30` (= `$00`) or any later byte. The caller then takes `$976E BCC $97AF`.
  - A White walk that stops on a live piece in `$21–$2F` is unchanged, and so is every Black walk (`Y = $20`, `X` from `$11`, stopping at `$20` at the latest).
- **Original** `[read]`, `sub_9825` (`$9825–$9855`), with `Y = ZP_SIDE`, the pawn's owner:

  ```6502
  $9825  LDX $8084,Y   ; opponent's king slot: $8094 = $20 (White pawn), $80A4 = $10 (Black pawn)
  $9828  INX
  $9829  LDA $D0,X     ; zero-page indexed: X = $30 reads $00
  $982B  BEQ $9828     ; pawn: next slot
  $982D  BMI $9828     ; unused ($FF): next slot
  $982F  STA $0C       ; type
  $9831  LDA $B0,X     ; zero-page indexed: X = $30 reads $E0
  $9833  BMI $9828     ; captured: next slot
  $9835  STA $0E       ; square
  ```

  `$9837–$9855` then return `C = 1` iff `TBL_PIECE_MASK[type] & TBL_0X88_ATTACK[q − square] != 0`, where `q = ($0A & 7) | $85D1,Y` is the pawn's queening square (`$85E1 = $00`, rank 8, for White; `$85F1 = $70`, rank 1, for Black). The loop has no bound: it ends only at a slot with a positive type and a non-negative square.
- **Caller** `[read]`: `$976B`, in the pawn evaluator's rule-of-the-square block (`$96F0–$97AF`, endgame only: `$96EB BIT $3C / BMI`). It is the tie branch: `$9759–$976B` runs when `$17 − $15 − 1 = 0` (`$9752–$9757`), and the call is made only if the own-king test at `$9759–$9769` has not already branched to the bonus. `C = 0` returns without the race bonus (`$976E BCC $97AF`); `C = 1` falls through to the bonus at `$9770–$97AD`.
- **The overrun.** When the opponent has no live piece except its king and pawns, the walk leaves the opponent's slots:
  - **White pawn** (`Y = $10`): `X` runs `$21..$2F`, then `$30, $31, $32, …`. `$D0,X` wraps to `$00, $01, $02, …` and `$B0,X` reads White's type bytes `$E0, $E1, $E2, …` as the "square". The type therefore comes from `$00/$01/$02`, which the user-interface and game-move code write (pointers and scratch), not from the search.
  - **Black pawn** (`Y = $20`): `X` runs `$11..$1F`, then `$20`, Black's own king slot (type 1 at `$F0`, square at `$D0`, always live). The walk always stops there, so the routine tests whether Black's own king stands a king's step from Black's queening square. This is deterministic.
- **Traced:**
  - By the review `[traced]`, not re-run here: 109 White overrun calls, all `C = 0`; `$00 ∈ {$00, $16, $23, $50}`, `$01 ∈ {$FF, $F4}`, `$02 ∈ {$1A, $04}`, changing during a search; one stop at `X = $32` on type `$1A` from `$02`, whose mask byte `$EC92` is 0; 33 type values would have returned `C = 1`. For Black, a rook-ending trace of 1,092 calls with 410 own-king hits.
  - Re-traced 2026-11-28 `[traced]` on `tools/oracle/sconst_emu.py` (scratch script outside the repository): the `endgame_kp_square` position at Training level 4, White to move. 20 `sub_9825` calls, all `C = 0`. 15 were White overruns, stopping at `X = $30` (`$00 = $23`, "square" `$E0 = $01`) or at `X = $32` (`$02 = $1A`), with `$01 ∈ {$F4, $FF}` skipped as negative. 5 were Black calls stopping at slot `$20`. In the same run `$00–$02` were written from `$ED39–$ED8A` (boot and New Game), `$EEDD/$EEE2` (keypad dispatch), `$F33F–$F761`, `$F816`, `$FB79/$FB7C`, `$FDD8/$FDDD` and `$FF6F–$FF93`.
  - `[read]`: `TBL_PIECE_MASK` (`$EC78`) indexed by a type above 7 reads the step table; 39 of the positive values `$01–$7F` index a nonzero byte. Whether a given value returns `C = 1` also depends on the attack byte, so the review's count of 33 presumably applies to the deltas it saw; I have not re-derived it.
- **Evidence of intent:** The walk starts at the opponent's first slot after the king and looks for its first live piece. The neighbouring slot walks in the same evaluator stop at a slot-range bound (`$9732–$9738 AND #$0F`, `$9664 DEX / BNE`). The missing bound when no such piece exists is the defect. The code does not show what the routine should return in that case: "no piece, `C = 0`" is the natural reading, not a proved one.
- **Trigger:** An endgame; a pawn evaluated whose opponent has only king and pawns; the tie branch `$9759–$976B` reaching the call.
- **Fix:** Option 2, decided (decision 17). Source location: the baseline intervention `DEV010` at `$9829` (`tools/oracle/interventions.py`; R's `Options.dev010`; `sub_9825` in `src/fast/eval.zig`). The options that were considered:
  1. **Deterministic stale read (§9.1)** *(not adopted)*: keep both walks literal and give `$00–$02` fixed documented values at this point, for example one traced state.
  2. **"No piece" for White only** *(adopted)*: when the White walk leaves the opponent's slots, return `C = 0`. This matches every traced White call; Black is unchanged.
  3. **Class C fix for both colours** *(not adopted; decision 16 gives no switch here)*: bound the walk at the opponent's last slot and return `C = 0`.
- **Behaviour change where the original worked:** None on any traced call (every traced White overrun returned `C = 0`). The rewrite differs from the original only where `$00–$02` and `$E0…` would have made a White overrun return `C = 1` (`docs/OPEN_QUESTIONS.md` Q15).
- **Port note:** a port that keeps the canonical state as the RAM image (`docs/Architecture Review.md` §6.2; AGENTS.md §14 decision 15) gets the wrap for free, but not the user-interface values in `$00–$02`. Under decision 17 the White walk no longer reaches them, and the Black walk never did.
- **Test:** `src/fast/eval_test.zig`, "DEV-010: sub_9825 past the opponent's men, White and Black, original and baseline, R and F": a White pawn's overrun where `$00` holds a queen's type gives `C = 1` in the original and `C = 0` in the baseline; a Black pawn gives `C = 1` with its own king a king's step from the queening square and `C = 0` without, in both. In the golden files `DEV010` never changes a result (0 of its applications).
- **State on the White overrun's return** `[traced]` (2026-11-28, 24 redirects): nothing reads what A, X, `$0C` and `$0E` hold after the `C = 0` return. The path is always `$9854 → $9855 → $976E → $97AF → $A23F LDX` (rewrites X) `→ $A241 LDA` (rewrites A), and `$0C`/`$0E` are written before any read. So the rule needs to fix only the carry. The oracle applies it as the `DEV010` intervention at `$9829` (Y = `$10`, X = `$30` → `$9854`).

---

## DEV-011: `RecordRootMove` appends moves left by earlier searches to a root move's chain

- **Class:** A (the original leaves its code). **Status:** reproduced on the 6502 and fixed (step 6, 2026-11-29; decision 27): the baseline intervention `DEV011`. Found by `docs/Architecture Review.md` §10 item 11; first seen in play by the step 6 game campaigns. `docs/OPEN_QUESTIONS.md` Q16 is answered.
- **Decision (owner, 2026-11-29):** AGENTS.md §14, decision 27: a PV move whose from-square is empty is not played, as if the node were not following the PV; every other stale move is played as the original plays it.
- **Original** `[read]`:
  - `RecordRootMove` (`$90CD–$913C`) runs at ply 1 after every root move, on every iteration (the append at `$90D1–$90EF` only on the `PreScanRoot` pass).
  - The walk at `$9102–$911B` uses `X = $0B`, starting at 1, so it reads ply `k = $0B + 1`: `GEN_PHASE[k]` (`$7F,X`), `PLY_FLAGS[k]` (`$40,X`), `MOVE_FROM/TO[k]` (`$55,X` / `$6A,X`) and `PV_LEN[k]` (`$0201,X`).
  - While `GEN_PHASE[k] ≥ 0` and `PLY_FLAGS[k] & $02` (a legal move was made at ply `k`), it appends `MOVE_FROM/TO[k]` through `AllocPVNode`. At the first ply with `GEN_PHASE[k] < 0` it copies `PV_LEN[k]` moves from the triangular PV (`$0800 + $8FBE,X`). It stops when `PLY_FLAGS[k] & $02` is clear or `PV_LEN[k] = 0`.
  - `AllocPVNode` (`$913D–$9176`) allocates only while `$0B < 7` (`$913F–$9141`), but always ends with `INC $0B / RTS` (`$9174`), so `Z` is clear and `$9119 BNE $9102` always loops. The `$0B < 7` cap limits allocation, not the walk.
- **What the walk reads.** The per-ply bytes of ply `k` belong to the most recent node at ply `k`, which need not be in the current root move's subtree. Node entry clears `PLY_FLAGS[k]` and `PV_LEN[k]` (`$8674/$8676`) but writes `GEN_PHASE[k]` only at `$86F6`, after the stand-pat and mate-ply returns (`$86DD`) `[read]`.
  - **Benign** `[traced]` by the review: `GEN_PHASE[2]` from an older child was read 1,543 times; each time the next test read `PLY_FLAGS[2]` or `PV_LEN[2]`, which node entry had cleared, and the walk stopped.
  - **Stale** `[traced]` by the review: when ply `k` was cut off by a move that did not descend (a horizon leaf, `$87CE`, or a repetition draw, `$879C`), ply `k + 1` held the flags, phase and move of an earlier `Search` call, and the walk appended them. Seen twice in an opening depth-4 trace, in iteration-0 searches with `ZP_MAX_PLY = 2` (believed to be the legality pre-scans, `$812E`, not confirmed), appending `g8f6, d1d1, f6e4, b5c6, e4c3`.
- **Consequence if it occurred in a move-choosing search** `[read]`:
  - At ply 1, phase 0 copies the root move's chain into `RAM_CUR_PV_FROM/TO` and sets `PV_FOLLOW` (`$89B8–$89CD`). Plies 2 and up then play it at `$89DE–$89E8` without any check that the move fits the position.
  - `MakeMove` takes the moving slot from `BOARD_SLOT[from]` (`$8D4B–$8D53`). A stale move from an empty square gives `ZP_MOVE_SLOT = 0`, and `$8D60 STA $00B0,Y` writes the to-square into `ZP_SLOT_SQ[0]` = `$B0`, which is `ZP_MOVE_SLOT[8]` (`$A8 + 8`). That is memory corruption, class A. A stale move by a piece that cannot make it would be an illegal move inside the search, class B if it reached the output.
  - A stale chain whose moves are legal only changes the order of the PV-follow moves. That is original behaviour and must be reproduced, not fixed.
- **Reproduced** `[traced]` (2026-11-29). The step 6 campaigns met it about 2 to 3 times in 1,000 fast games, always in endgames reached by moves. Two of those games are kept (`tools/port/fixes/`): 153 plies to `7R/8/7k/6p1/6K1/8/8/2r5 b - - 11 77`, and 77 plies to `5r1k/pp4pp/8/2p5/5n2/6KP/PpP5/1R2R3 b - - 9 39`. Given the first game by Multi Move under the baseline of that day, the ROM on the C emulator and on `cpu6502` plays a stale PV move from an empty square at ply 3 of iteration 3 (`ZP_MOVE_SLOT[3]` = 0). `EvalPiece` then dispatches through slot 0's type byte (`$D0` = `$26`; `$94A2–$94AC`, `JMP ($0008)`) to `$8080`, which is data: `cpu6502` stops on the undocumented opcode `$07` there. In the second game `$D0` = `$07`, the dispatch reads `EvalPiece`'s own code as its table and jumps to `$D0B9`. So the fault is the original's, not the port's: the reference engine R stops at the same make (`BadDispatch` at `$94AC`). The coordinating session re-ran the first game on the C emulator with the same result.
- **Trigger:** A cutoff at ply `k ≥ 2` by a move that did not descend, while ply `k + 1` still holds a legal-move flag and a non-negative phase from an earlier search, followed by a later iteration that follows the chain.
- **Fix:** the baseline intervention `DEV011` (bit 8 of the intervention mask; `tools/oracle/interventions.py`, `tools/oracle/fast/scfast.c`, the lifter's `tools/port/ref_patches.py`; R's `Options.dev011`). Before the instruction at `$89DE`, at ply `X ≥ 2`: when `BOARD_SLOT[$0219+X & $77]` = 0 (the slot `MakeMove` would take at `$8D4B–$8D53`; the mask removes the from byte's special-move flags), `$23` (`ZP_PV_FOLLOW`) is set to 0 and the node continues at `$89F1`, the path of a node that is not following the PV. Nothing else is written: the stale move is never stored in `MOVE_FROM/TO[X]`, the flag `$08` is not set, and the phase is already 1 as on that path.
  - **`$23` after the fix.** The decision does not name it. The coordinating session read "as if the node were not following the PV" as `$23` = 0, which is what the ROM's own test means (`$89DA LDA $23 / $89DC BEQ`), and what the original does itself when a line breaks (`$86DD–$86DF`). Leaving `$23` alone would fire again on the same dead chain; decrementing it would keep the children following the continuation of a move that was never made. Reported to the owner on 2026-11-29 (AGENTS.md §14, "Assumed by the implementer").
  - **Ply 1** is excluded: `$89DE` is also reached there (`$89CF/$89D1`) with the root move just taken from the root list, whose square is never empty.
  - **What is not skipped.** Stale PV moves from an occupied square are played as the original plays them, however odd: a move by an enemy man, a move onto the mover's own man, a move the man cannot make (`docs/OBSERVATIONS.md`). One family of them, a move that captures a king, led to a second fault, fixed where it happens (DEV-021).
- **Behaviour change where the original worked:** none. The intervention acts only on the make that sends the original out of its code. It does not act anywhere in the golden corpus.
- **Test:** `tools/port/fuzz_fixes.py`: `EngineMain` start states of the two games, taken from the C emulator. With `DEV011` on, `cpu6502`, the Python translation and the Zig engine agree (2,419 and 7,506 makes; the intervention acts once in each). With it off, the 6502 leaves the lifted code and R stops with `BadDispatch` at the same make (1,826 and 2,385). `src/uci/shell_test.zig`: "DEV-011 fixed" (the two games through UCI: the intervention acts, the machine does not stop, the move is legal) and a test with the fixes off that keeps the original's fault. In the first ten campaigns after the fix (12,600 games; `docs/PORT_STATUS.md`, step 6) `DEV011` acted 41 times and no machine stopped.

---

## DEV-012: `$0B38`, White's root non-pawn material, read whatever the side

- **Class:** C candidate, treated as D. **Status:** decided: preserved (class D) (found by `docs/Architecture Review.md` §10 item 5; addresses re-checked 2026-11-28; decided 2026-11-28). The code shows the operand is not side-indexed. It does not show which side was meant.
- **Decision (owner, 2026-11-28):** AGENTS.md §14, decision 16: preserved as it is, with no switch, because the intent is unclear (AGENTS.md §9.1, "if unclear, treat as D"). The candidate fixes below are kept for the record and are not planned. Listed in `docs/OBSERVATIONS.md` (Evaluation).
- **Original** `[read]`. `$0B28 + side` is each side's non-pawn material, set at the root by `sub_A375` (`docs/arch/50-evaluation.md` §3), so `$0B38` is White's. Three search-time evaluators read `$0B38` absolutely:

  | Address | Routine | Code | Effect |
  | --- | --- | --- | --- |
  | `$95BB` | Pawn (`sub_959B`) | `LDA $0B38 / CMP #$24 / BCC` | In an endgame, a pawn on d4, e4, d5 or e5 gets `+$18` only if `$0B38 ≥ $24` (unsigned) |
  | `$9A35` | Knight (`sub_99EF`) | `LDA $0B38 / CMP #$25 / BPL` | Returns early, skipping the outpost terms, `sub_9BF2` and the fork loop, when `$0B38 < $25` (signed) |
  | `$9B05` | Rook (`sub_9AD9`) | `LDX $0B38 / CPX #$27 / BPL` | The 7th-rank (`$95`) or 8th-rank (`$63`) bonus is divided by 4 (`LSR / LSR`) when `$0B38 < $27` (signed) |

  So for White's pieces the test reads the own side, and for Black's the opponent.
- **Evidence of intent:** The side-indexed form exists beside these reads: `$95CE LDA $0B28,Y` (`Y = ZP_SIDE`) in the same pawn evaluator, and `$99A8 LDA $0B28,X` in `EvalKing`. An absolute `$0B38` for both colours is out of pattern. Compare DEV-002, which shows the same table read with a wrong index. The code gives no evidence for the own side over the opponent, or the reverse.
- **Trigger:** Any evaluation of a Black pawn, knight or rook on the paths above in which `$0B48` and `$0B38` fall on different sides of the threshold.
- **Fix:** None (decision 16). The two candidate fixes that were considered, neither adopted:
  1. **Own side:** `$0B28 + side` at all three sites. Black's evaluation changes; White's is unchanged.
  2. **Opponent:** `$0B28 + opp(side)`. White's evaluation changes; Black's is unchanged.

  The three sites need not have shared a fix.
- **Behaviour change where the original worked:** None: the absolute `$0B38` reads are kept. (Under either candidate fix one colour's evaluation would have changed whenever the two material counts straddle a threshold.)
- **Test:** `src/fast/eval_test.zig`, "DEV-012 kept": at each of the three sites and for both colours, moving `$0B38` across its threshold changes the score and moving `$0B48` does not, in R and F.

---

## DEV-013: `sub_9BF2` halves its penalty in the root set-up (entry corrected: not a deviation and not a fault)

- **Class:** none. **Status:** closed 2026-12-17. The entry claimed that the halving at `$9C15–$9C19` could never fire. That is wrong. Nothing in the engine changes: it always followed the ROM here.
- **What was claimed** (`docs/Architecture Review.md` §10 item 6; re-checked 2026-11-28; preserved under decision 16): `$9C15 BIT $20` tests bit 7 of `ZP_MAX_PLY`, which is at most 19 in the tree, so `$9C19 LSR A` is dead, and `$3C` was probably meant.
- **What the ROM does** `[traced]` (2026-12-17, the unmodified ROM on the C emulator): `sub_A115`, the root set-up, stores `$FF` in `$20` (`$A11A DEX / $A11B STX ZP_MAX_PLY`) and evaluates every man through `sub_A5F9` before `Search` sets the ply ceiling. With a bishop on d3 in front of its own d2 pawn, and with a knight on d3 and a bishop on d6, the instruction at `$9C19` ran on all 15 calls that reached `$9C15` with `$20` = `$FF`, and on none from the tree.
- **So the byte is a marker:** the penalty (`$18` or `$A9`) is halved when the root values every man, and full when the tree re-values the man that moved. That looks deliberate.
- **In the port:** R runs the root code as lifted; F runs only in the tree, where the ceiling is at most 32 with Extended Depth, so bit 7 is clear.
- **Test:** `src/fast/eval_test.zig`, "DEV-013": `$54` at `$20` = `$FF`; `$A9` at 2, 19 and 32.

---

## DEV-014: The square tests read the user interface's stack, which changes during a search

- **Class:** stale, timing-dependent read (AGENTS.md §9.1): the original's move choice depends on bytes that are not part of the game and that change at a moment set by the interrupt. **Status:** decided and implemented in the reference engine (found 2026-11-29 by `tools/port/compare_fast.py`; the question behind it is `docs/OPEN_QUESTIONS.md` Q11).
- **Decision (owner, 2026-11-29):** AGENTS.md §14, decision 23: for the whole of a search these bytes hold what the original's own handling of the game left there when the search began; what the user interface writes there during a search is not reproduced. This is option 1 below.
- **Original** `[read]` from the listing, `[traced]` as noted:

  ```6502
  sub_C7F8:  $C7F8  LDA BOARD_SLOT,X   ; $0108,X: X is a square
             $C7FB  BEQ $C812          ; empty
             $C7FD  TAX
             $C7FE  BNE $C808
  sub_C800:  $C800  LDA BOARD_SLOT,X
             $C803  BEQ $C812
             $C805  TAX
             $C806  EOR #$30
             $C808  AND ZP_SIDE        ; a piece of the side asked for?
             $C80A  BEQ $C812
             $C80C  LDA ZP_SLOT_TYPE,X ; $D0,X: the slot's type
             $C80E  TAX
             $C80F  LDA TBL_PIECE_MASK,X  ; $EC78,X
             $C812  RTS
  ```

  - The callers pass squares stepped from a piece's square or from a side's home squares (`sub_C79F`–`sub_C7F5`: `LDX $85E6,Y` and the like), with no test that the square is on the board. A square "above rank 8" has `X = $F0–$FF`, and `$0108 + X` is then `$01F8–$0207`: the top of the 6502 stack page. The reads seen land on `$01F9`, `$01FD`, `$01FE` and `$01FF` `[traced]`.
  - That is the stack of the **user-interface coroutine** (its stack pointer is saved in `$0232`; the search has its own, `$0233`). The bytes are return addresses and saved registers of the user interface's main loop. The byte read is then used as a slot number: it decides whether "a piece" stands there (`$C808`), which type it has (`$C80C`, where a slot number above `$2F` reads an unrelated zero-page byte), and which mask is returned (`$C80F`, where any index from 0 to `$FF` can occur, so `$EC78–$ED77` can all be read).
  - **What the bytes hold when a search starts** `[traced]` (the start checkpoints of the 103 searches of `tests/golden/searches.json`): `$01FE/$01FF = $2F/$EE` after a move entered in a game (83 searches) and `$21/$EE` after Set Up and Go (20); `$01F9 = $FB` (90) or `$F8` (13); `$01FD = $FB` (83) or `$F4` (20).
  - **What rewrites them** `[traced]` (write watch on the C emulator, by the step 3 agent): the interrupt hands the processor to the user interface in the middle of a search when `$38 & $43` is not 0 (`$F084–$F0AD`). When the user interface gives it back, its calls leave new bytes: `$EE6A JSR ResumeSearchStack` leaves `$01FE/$01FF = $6C/$EE`; `$FC04 JSR ResumeSearchStack` (the wait loop of `sub_FBF3`) leaves `$01F9 = $FC`; the `PHA` at `$F093` leaves the user interface's X register in `$01FD`. In the recorded searches `$01FE` is `$6C` at the end of 84 of 103, and `$01FD` takes 30 or so different values.
  - So the value a square test sees depends on whether the user interface has run between the start of the run and the read.
- **Evidence** (2026-11-29):
  - `tools/port/compare_fast.py`, R (no interrupt) against the C emulator on generated games and Set Up positions, by the step 3 agent over seven seeds (44,563 runs): 14 runs differ, all of them searches after Set Up and Go (about 0.5% of the 2,800 Set Up positions; none in the 420 games). The coordinating session's runs: seed 77031, 5 of 6,322 runs; seed 606060, 4 of 6,377 runs.
  - In 8 of the coordinating session's 9 cases the make sequence is the same and only a few bytes differ, nearly all of them Pre-Scan Heuristic root scores (`$0354+`), by 5. In the ninth the tree differs (seed 77031, run 6198: 718 makes against 723, from make 686).
  - **Checked by the coordinating session on all 9 of its cases:** `cpu6502` running `EngineMain` from the same start RAM with no interrupt equals R on every make and on the whole end RAM outside `UI_OWNED`; the square tests read `$01FE = $21` (and `$01F9 = $FB`); the emulator's run changed `$01FE` to `$6C` and `$01F9` to `$FC`; and `cpu6502` started with the emulator's `$01F0–$01FF` makes exactly the emulator's moves. So the reference engine is right for the bytes it is given, and the difference is the bytes.
  - **The golden files** hold the stack page at each run's start (format 2), and R reproduces all 501 recorded runs with no interrupt, so no recorded run depends on a rewrite. By the step 3 agent's measurement (not repeated by the coordinating session): 47 of the recorded searches read stack-page bytes in a square test; trying all 255 other values of each byte, 17 runs would make a different sequence of moves for some values and 3 would choose a different move; none of the values the user interface was seen to leave changes a recorded run.
  - **Where the reads are made** (coordinating session; the 74 recorded searches of at most 6,000 makes, 121,196 makes in all, run on `cpu6502` with a watch on `$C7F8` and `$C800`): 37 searches make a square-test read in `$0180–$01FF`. Every such read is made at ply 0, before the search, from the Pre-Scan Heuristic (callers `$AE6B`, `$BA41`, `$BA6D`, `$BA8E`, `$C4D0`, `$C759`, `$D15D`); none comes from the square tests called inside the search tree. The addresses read: `$01F9` (76 reads), `$01FE` (46), `$01FC` (12), `$018D` and `$018E` (49), `$0188–$018A` (20), and `$0207` (7), which is past the stack page. So the window in which a rewrite matters is the Pre-Scan Heuristic at the start of the run, not the whole search.
- **Trigger:** A search whose Pre-Scan Heuristic tests a square above rank 8 (typically for Black's back-rank pieces), where the byte read looks like a slot of the side asked for, and the user interface runs between the start of the run and the read.
- **Fix:** option 1, decided (decision 23). Source location: R needs no change, since it runs no interrupt and so reads the image as the search found it; the game driver that produces the image is `src/ref/driver.zig` (step 4), which pushes on the user interface's stack what the original pushes and checks the result in `uiStackAtSearchStart`; what decides each byte is in `docs/OPEN_QUESTIONS.md` Q11. The options that were considered:
  1. **The values at the start of the run** *(adopted; what R and the golden files do)*: the bytes hold what the original's own handling of the game left there when the search began, and the user interface's rewrites during the search are not reproduced. This follows the rule already set for pondering and the timer (§8.4; decisions 14 and 20): the state a search starts from is defined by the game alone, and what depends on the interrupt's timing is not copied. It equals the original in every game run and about 99.5% of the Set Up searches compared. The game driver of step 4 must then give `$0180–$01FF` the values each start path leaves (a move in a game, Set Up and Go), checked against the recorded start states.
  2. **One fixed image** *(not adopted)*: the same bytes in every search, for example the game values (`$01F9 = $FB`, `$01FD = $FB`, `$01FE/$01FF = $2F/$EE`). Simpler, but it differs from the original in every search after Set Up and Go that reads these bytes.
  3. **"Off the board is empty"** *(not adopted)*: the square tests return 0 for a square off the board. It makes the result independent of the stack, but it changes what the original does in the usual case, where the stale byte is read as a piece; it needs an intervention in the oracle and a re-recording of the golden files, and it would change an unknown number of the 47 recorded searches that read these bytes.
- **Behaviour change where the original worked:** none where the user interface did not run before the read; where it did, the rewrite keeps the start value (seen in about 1 search in 200 after Set Up and Go, never in a game).
- **Test:** `src/ref/ref.zig`, "Q11: a square test reads the user interface's stack off the board, and any byte there is safe" (the read itself, and that any byte there is safe for R); `tools/port/compare_fast.py` reports each such divergence and whether the stack bytes explain it; `src/ref_driver_test.zig` compares `$01F0–$01FF` and `$0188–$018F` with the recording at all 1,503 run entries, and fails on a flipped `$01F9`.
- **Port note:** R needed 119 more ROM bytes so that the mask read at `$C80F` cannot fail whatever the stack byte is: `$ED00–$ED77` (jump vectors, display data and boot code read as data) are now in `src/rom_data.zig` (`tools/port/rom_data_ranges.txt`).

---

## DEV-015: `go depth`, `go nodes` and the end of the search at the cap

- **Class:** F (platform adaptation; T2 of `docs/UCI_TIME.md` §12). **Status:** implemented in the UCI shell (steps 5 and 6, 2026-11-29). Decisions 20, 21 and 30.
- **Original:** no node limit and no depth setting outside Training mode, whose cap (`CheckIterStop` `$8257`) is tied to the timer of the same level; at level 8 it repeats iteration 18 until it is stopped (`$81BD`).
- **Fix:** UCI play runs at level 8 with Training off (decision 12). `go depth N` ends the run at the N-th boundary check at `$8257`, where Training level N ends: N − 1 completed iterations, N = 1 the pre-scan alone (R's shell switch `DEPTH`, `Options.depth_cap`, in `tools/port/ref_patches.py` `SHELL`). `go nodes N` abandons the search at legal make N (`$875A`). The search ends after iteration 18 (`go depth 19`, bare `go`, `go infinite`, which then holds `bestmove` until `stop`). The level-8 stops (one legal move `$8265`, a losing mate `$826B`, a winning mate `$898C`) stay and act at once.
  - **`go mate N`** is the level-8 search, ended at the boundary of the first iteration whose root score is a mate in N or fewer for the side to move (raw high byte ≥ `$E0`, moves = max(1, ⌈(`$100` − hi) / 2⌉)); otherwise it runs to the cap. It is not the original's Mate Solver, which belongs to the reference mode (step 9).
  - **`go movetime N`** stops inside an iteration at elapsed ≥ max(1, N − `Move Overhead`) at a clock poll, and at a boundary at elapsed ≥ N.
  - **A limit that falls in the pre-scan** (a node limit, a `stop`, the clock) is carried out at the boundary before iteration 1, so the search is `go depth 1`: `PreScanRoot` clears the stored best move (`$82E7–$82F2`), and a stop before its first root move is scored would leave no move (decision 30; `docs/UCI_TIME.md` §5.4). From iteration 1 on, `go nodes N` abandons at make N.
- **Behaviour change where the original worked:** none in the tree: a search to depth N makes the moves the original's Training level N makes under the golden baseline. The level bytes differ at the start of a search (`$BD` = 7 against the Training level; `$3B` bit 6 clear); the search reads them only at `$825E` (under Training), in `sub_8291` (which returns at once at level 8), at `$9068/$9078` (to decide whether to call `sub_8291`) and in the time allocator `sub_9C54` (which writes scratch and timer bytes).
- **Test:** `src/uci/shell_test.zig`: the 101 recorded searches that UCI commands can reach, through `position` + `go depth L`: make sequence, best move, score, and the start state apart from those two level bytes; "`go nodes N` abandons the search at legal make N" (exactly 137 makes for `go nodes 137`); every make 1 to 121 of the first `opening_depth2_game` search as a stop point (the pre-scan's makes end at `go depth 1`; later ones give `$0800/$0801` as R holds them there). `tools/scripts/uci_protocol_test.py` (every `go` mode).

## DEV-016: A stop abandons the search at a legal make

- **Class:** F (T3 of `docs/UCI_TIME.md` §12). **Status:** implemented (step 5, 2026-11-29). Decision 21.
- **Original:** the stop flag `$38` bit 0 is acted on by the next interrupt (`$F084–$F0BF`), 0 to 8,192 cycles after it is set, at any instruction; the search itself never tests it. The move played is the stored best move `$0800/$0801`.
- **Fix:** R tests a stop request (`State.stop_request`) and the node limit at every legal make (`$875A`) and abandons the run there (`error.Abandoned`); the driver then does what the original's frozen stop does (`$38 |= 1`) and plays `$0800/$0801`. Nothing unwinds.
- **As built in step 6:** the shell raises R's stop request only inside an iteration (`$21` ≥ 1). A stop that comes in the pre-scan is carried out at the boundary before iteration 1 (DEV-015). A stop decided at an iteration boundary (the time manager's end-of-iteration rule, `depth`, `mate`) ends the run there, as the Training cap does (`$8262`). A legal make is never inside the two stretches the original's interrupt cannot interrupt usefully (`$8846–$885E`, `$8FFA–$9030`).
- **Behaviour change where the original worked:** none beyond choosing one of the points at which the original's interrupt could land.
- **Test:** `src/uci/shell_test.zig` (`go nodes`); `tools/scripts/uci_protocol_test.py` (`stop` during `go infinite`, `stop` with no search, `quit` during a search; every `bestmove` legal).

## DEV-017: FEN entry

- **Class:** F (and E for what is rejected). **Status:** implemented (step 5, 2026-11-29; decision 22). The owner decided on 2026-11-29 that the FEN's move number sets `$1C` (decision 25); the mapping was built in step 6, with decision 30's rule above move 256.
- **Original:** a position is entered with Set Up (`sub_F4EB`): the men, then the side to move. Set Up leaves the castling mask `$022D` clear (a king and rook on their home squares may castle), no last move, the 50-move clock `$07EF` and the repetition count `$07F0` at 0, and the move counter `$1C` at 0 (`$F56B`).
- **Fix** (`src/uci/shell.zig`): `position fen` is Set Up through R's driver (White's men, then Black's, each by square from a1; Change Color for Black to move), then:
  - **castling** (decision 38): a right the FEN does not give sets its bit in `$022D` (`$80` White king side, `$40` White queen side, `$20`, `$10` Black), wherever its king and rook stand. This is the mask the original's own move handling (`sub_F246`) leaves in the game that reached the position. A right the FEN gives leaves its bit clear, so the field `KQkq` gives Set Up's own state for any position;
  - **en passant:** the double step is written as the last history move (`$0236` = 1, `$0401` the from-square with bit 7 for a Black man, `$0500` the to-square, `$05FF` = 6), which is what `EngineMain` reads (`$80EF–$8115`);
  - **halfmove clock** h: `$07EF` = 0 when h is 0, else h + 1; the repetition ring starts empty;
  - **short FENs** are accepted (White to move, no castling, no en passant, `0 1`);
  - **the move number** (decision 25): `$1C` is set to the value the game would have left, the FEN's move number less 1 with White to move and the move number with Black to move; a FEN that gives no move number, or gives 0, leaves Set Up's 0. It is `shell.moveCounter`: the original's rule (`sub_F144`, `$F178–$F183`) increments `$1C` on every White move and on a Black move only while `$1C` is 0, and `INC $1C` wraps at 256, after which a Black move increments it once more; above move 256 the value is what that rule gives, with no clamp (decision 30). The search reads `$1C` in the book's clamp (`$A097`, move 3 and later), Random mode (`$C6C6`, before move 15), the Pre-Scan Heuristic (`$C243`, `$CC7E`) and the root static evaluator (`$DD80`, before move 12: opening development; `$DE2B`). So without the mapping a FEN taken from the middle of a game would be searched with the original's opening terms on, as the original does after Set Up; with it, the position is searched as in the game it came from. The clock's own move counter `$0186`, which only the original's time allocator reads, is left for the reference mode (step 9).
  - **Rejected** with a reason: a FEN that does not parse; no king or two kings on a side; more than 16 men on a side; more men of a kind than Set Up accepts (`$F78C`); a pawn on the first or last rank; the side not to move in check.
  - **Corrected 2026-12-17** (Phase 4): the en passant square must fit the position (rank 6 with White to move, rank 3 with Black; the other side's pawn in front of it; the square and the pawn's start empty), else the FEN is rejected. Before, `4k3/8/8/8/8/8/3PP3/4K3 w - e3 0 1` was accepted and the shell then allowed `d2e3`, which removed White's own pawn. Counters near 2^32 saturate instead of overflowing.
  - **Corrected 2026-12-17** (decision 38): until then a castling right the FEN did not give was marked lost only where its king and rook stood on their home squares. With the king elsewhere the mask stayed clear, so inside the search a king that stepped home could castle (`rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8`: 169 such moves in the tree to depth 4, none now). The root filter kept the move from being played, but the node count differed from the same position reached by moves.
- **Behaviour change where the original worked:** none for a position Set Up can express: a recorded Set Up position entered as a FEN with the field `KQkq` gives the same state byte for byte. The adaptations give states the original reaches only by play.
- **Test:** `src/uci/shell_test.zig` (the recorded Set Up scenarios entered as FENs; FEN errors; the mask `$022D` after four games entered by moves and after their FENs); `src/uci/engine_perft_test.zig` (no castling in the tree after `5k1r/8/8/8/8/8/8/4K3 b - -`); `tools/scripts/uci_protocol_test.py` (castling, en passant, a halfmove clock, a short FEN, 11 rejected positions). The move number: `src/uci/shell_test.zig` enters games of 2 to 1,020 plies by moves, so the lifted `sub_F144` runs on every ply, and compares `$1C` at the search start with the rule and with the same position given as a FEN; a move list and its full FEN start with the same `$1C`, and differ in 36 to 288 other bytes that the game left and Set Up did not.

## DEV-018: Move lists, take-backs and checkpoints

- **Class:** F. **Status:** implemented (step 5, 2026-11-29). The owner confirmed on 2026-11-29 that the abandoned Multi Move searches are not run (decision 26).
- **Original:** one machine left running: each user move is entered on the board (`sub_FC9C`), the machine searches and plays its reply (`sub_FDC3`). Moves for both sides without a reply are entered with the Multi Move key (`sub_F4DB`, `$3B` bit 5): after each move `$EE36–$EE3C` jumps to `$EDF2` and the next side gets its legality run. Take-back is a key (`sub_F5FF`).
- **Fix:** the shell keeps a state checkpoint (the whole machine: RAM, registers, the driver's state) whenever the machine waits in its main loop with Multi Move off. A move list that continues the game (the machine's own last move, then one move) enters only the new move, so what the machine's own searches left is carried over as on the original. Any other list restores the checkpoint at the longest common start of the two lists and enters the rest with Multi Move, the last move as an ordinary user move. A take-back is therefore a checkpoint restore; the original's take-back key is not used. A restore drops every checkpoint after the one it uses: they belong to the game being left (as built in step 5 they were kept, and a later position could restore one from another game; found by the step 6 campaigns and fixed, with a regression test). A machine that stops or refuses a move drops them all (DEV-024).
- **The abandoned search.** With Multi Move on, the side flip's tone after each move resumes the search coroutine with `$3A` bit 4 clear, so the original starts a search there and abandons it about two tones later for the next legality run. How far it gets depends on the interrupt's timing, and it can leave killers, `$0B3A/$0B4A`, `$0BBD` and root lists behind. The driver does not run it (`multi_move_search_not_run`): the next legality run's own entry redoes everything such a run does before its first make. This is the PONDER baseline's rule (decision 14) applied to another search whose length is set by the clock (decision 26).
- **Behaviour change where the original worked:** a game entered move by move is the original's. A position reached through a replayed move list starts its search without whatever the abandoned searches would have left, and after a take-back the state is that of the earlier moment, not the original's take-back state.
- **Test:** `tools/scripts/uci_protocol_test.py`: a game entered at once and then continued; a take-back to a checkpoint giving the same reply as before; `go` on the position the machine reached itself.

## DEV-019: A seeded source stands in for the entropy byte `$0251`

- **Class:** F (AGENTS.md §8.2). **Status:** implemented (step 5, 2026-11-29).
- **Original:** `$0251` is decremented by every interrupt (`$EF03`) and read in two places: book selection (`$A0A7`) and Random mode (`$C6CC`). Its value depends on the moment of the read.
- **Fix:** the option `Seed` seeds a xoshiro256 generator, reset at `ucinewgame` and when the option is set; each of the two reads takes its next byte (R's `RNG` switch through `State.rng_source`).
- **Behaviour change where the original worked:** none in the logic that uses the byte; the byte's value is the generator's, so a game is reproducible.
- **Test:** `tools/scripts/uci_protocol_test.py`: the same commands twice with Random on and Seed 99 give the same output; `src/uci/shell_test.zig`: the 10 recorded book hits play the recorded move when given the recorded `$0251`.

## DEV-020: An end-of-game marker hides the machine's own double step from the legality run

- **Class:** B (the original refuses a legal move). **Status:** implemented (step 6, 2026-11-29; decision 28): the baseline intervention `EPMARK`. Found by the step 6 game campaigns, where the shell's rules accepted a move the machine refused.
- **Decision (owner, 2026-11-29):** AGENTS.md §14, decision 28.
- **Original** `[traced]` on the C emulator (the agent's trace; the coordinating session re-ran the settings with no intervention and with the baseline):
  - After its own move the original checks whether the game is over. `sub_FE35` (`$FE5E–$FE60`) increments `$018C` when the root score's high byte `$0230` is below `$77` (the machine judges itself lost). `sub_FEC7` then appends a null entry to the move history through `sub_F1FB` and stores its result in the entry's third byte: the top entry becomes `00,08,C0` (`$0400/$04FF/$05FE` at index `$0236`). These are the end-of-game markers of `docs/OPEN_QUESTIONS.md` Q13. The machine plays on if a move is entered.
  - The legality run on the opponent's next move loads "the last move" from the top history entry (`EngineMain` `$80EF–$8115`), which is now the marker: `$2A/$2B` = `00/00`. `PreScanRoot` copies them into ply 0's move (`$82F4–$82FA`), and the en passant generator (`$8AAD–$8AD6`) reads ply − 1's move. So when the machine's move was a pawn's double step, the opponent's en passant capture is not in the legality run's root list, `sub_FD58` does not find it, and the move is refused (`$FCD5 BEQ $FD24`; the machine lights the squares to take it back).
  - **The original accepts the capture only on a ponder hit.** When the capture is the machine's predicted reply (`$28/$29`), the hit test `$FCAD–$FCC1` matches and `$FCC3–$FCCB` goes straight to `$FCE1`, without a legality run. With the capture predicted, the unmodified ROM accepts it and the ROM with only the `HIT` intervention refuses it. When the capture is not the predicted reply the unmodified ROM takes the same miss path `[read]`.
  - Example: Set Up `8/1p3K1k/2p4P/2P3P1/1B6/pP6/P7/8`, Black to move, Training level 5. The machine plays `b7b5` (`$0230` = `$73`), and the user's `c5b6` is refused under the baseline of that day: the legality run's root list has 11 moves and the capture is not among them.
- **Trigger:** the machine judges the game over after its own move, that move is a pawn's double step, and the opponent captures the pawn en passant. Under the golden baseline, which never takes the ponder-hit path (decision 14), the capture is then always refused.
- **Fix:** the baseline intervention `EPMARK` (bit 9; the same three places as `DEV011`; R's `Options.epmark`). Before the instruction at `$80F4`, with `Y = $0236`: in a legality run (`$3A` bit 1), when `Y ≥ 2`, the top entry is a marker by the ROM's own test (`sub_FC8D`: (`$0400+Y` | `$04FF+Y`) & `$77` = 0) and the entry below is a pawn's double step (`$05FE+Y−1` & `$38` = 0; from and to on the same file and two rows apart, for either colour), `$2A/$2B` are loaded from the entry below (its from and to, masked with `$77`) and the run continues at `$8102`. `$93` and `$3A` bit 5 come out as the ROM leaves them, since `$8102` still reads the marker's third byte.
- **Behaviour change where the original worked:** none. The intervention adds one legal move to a legality run's root list where the original refuses it. It does not act anywhere in the golden corpus: the only markers there stand over king moves (4 legality runs in `repetition_blocked_depth3`).
- **Test:** `tools/port/fuzz_fixes.py`: a legality run with a marker over Black's `b7b5` and its mirror over White's `b2b4`. With `EPMARK` on, 12 makes with the capture in the root list; off, 11 without it; `cpu6502`, the Python translation and the Zig engine agree in both settings. Two controls (a marker over a king move; a run that is not a legality run) never act. `src/uci/shell_test.zig`, "DEV-020 fixed": the example through UCI accepts `c5b6` and the reply search equals the emulator's (1,489 makes, `c6c5`); a test with the fixes off keeps the refusal. In the first ten campaigns after the fix (12,600 games) `EPMARK` acted 160 times and no move was refused.

## DEV-021: With White's king captured, the capture generator's scan runs below the piece list

- **Class:** A (the original leaves its code). **Status:** implemented (step 6, 2026-11-29; decision 31): the baseline intervention `SCANKING`. Found by the step 6 campaigns after `DEV011` was in place.
- **Decision (owner, 2026-11-29):** AGENTS.md §14, decision 31: the overrun is fixed where it happens; no stale move is skipped beyond decision 27's. Validating PV moves by colour or by full move legality was considered and not adopted.
- **Original:**
  - A stale PV move that decision 27 leaves in play can capture a king. `MakeMove` marks a captured man's square `$FF` (`$8D6E`), the king's included. Three campaign searches were traced on `cpu6502` from R's start state `[traced]`: twice a White pawn's stale move onto its own king's square (after `Kh4h3`, the PV move `h2h3`; after `Kb2c3`, `c2c3`), once a Black pawn's stale "push" onto White's king (after `Kg1h2`, `h3h2`).
  - The capture phase's scan of the side's men (`sub_8A5D`) loops at `$8A68 DEC ZP_MOVE_SLOT,X / $8A6A–$8A6F LDA ZP_SLOT_SQ,Y / BMI $8A68` over captured slots. The stop on the slot's low nibble is applied only at `$8A9A`, after a man has been processed `[read]`. So when the bottom slot of White's list, the king's `$10`, is `$FF`, the scan steps to slots `$0F…$01`, which are zero-page bytes (`ZP_MOVE_SLOT` and its neighbours), reads them as squares of men, and reaches slot 0. In the three traces it generated a move from an empty square two plies later, `MakeMove` took slot 0, and `EvalPiece` dispatched to `$0000`, `$1010` and `$FFFF`.
  - The quiet-move scan (`$8B98`, `$8C11`) and the attack scan (`$8F07–$8F18`) test the nibble before they decrement, and the other slot loops end some other way `[read]`.
  - **Black's king.** With only Black's king captured, Black's scan runs on from `$20` through White's slots `$1F…$10`, treats White's men as its own, and stops after White's king (nibble 0). That is nonsense in chess terms, but nothing is read or written outside the two piece lists, and the original completes such searches. It is kept (`docs/OBSERVATIONS.md`).
- **Trigger:** a stale PV move captures White's king (or both kings), and the side whose scan then starts reaches slot `$10` at `$8A68`.
- **Fix:** the baseline intervention `SCANKING` (bit 10; the same three places; R's `Options.scanking`). At `$8A68`, when `ZP_MOVE_SLOT[X]` = `$10`, the scan continues at `$8AA0`, where the low-nibble stop at `$8A9A` goes after the last man. Nothing is written.
  - `$8A68` is reached with slot `$10` only through `$8A6F BMI`, that is with White's king's square `$FF`: `$8A9E BNE` needs a nonzero low nibble, and no other path enters there `[read]`. With White's king on the board no side can meet the condition: Black's scan reaching slot `$10` processes White's king as a man and stops at `$8A9A`.
  - **Either side.** Decision 31 names White's scan. The intervention has no test of the side, so it also acts for Black's scan when both kings have been captured, which is the same overrun into the same bytes. Black's run through White's slots with only its own king captured is unchanged. This reading is the coordinating session's, reported to the owner on 2026-11-29 (AGENTS.md §14, "Assumed by the implementer").
- **Behaviour change where the original worked:** none: the intervention acts only where the scan is about to read zero page as piece squares.
- **Test:** `tools/port/fuzz_fixes.py`: the three campaign searches (start states in `tools/port/fixes/`), and `NextMove` (`$896D`) unit states with White's king captured and with both kings captured: with `SCANKING` on, `cpu6502`, the Python translation and the Zig engine agree and the search completes; off, the original's overrun. A control with only Black's king captured never acts. The three campaign games replayed through UCI no longer stop the machine (18 of 18 replays). Before the fix this family stopped 2 searches in 4,000 measured games; in the sixteen campaigns afterwards (24,600 games) the intervention never acted.

## DEV-022: UCI time management is Juggernaut's

- **Class:** F (T1 of `docs/UCI_TIME.md` §12). **Status:** implemented (step 6, 2026-11-29). Decisions 12 and 21.
- **Original:** levels 1 to 7 with their own budget (`sub_9C54`, `$9C54–$9D21`), a countdown with three stop tiers in the interrupt (`$EFF9–$F040`), a boundary stop (`CheckIterStop` `$828B`), the won-ending and easy-move stops (`SavePVLine` `$9055–$9088`) and the KBNK stop (`$827F`). They belong to the reference mode (step 9).
- **Fix:** UCI play runs at level 8 with Training off, where none of the original's time tests fire. `src/uci/timecontrol.zig` is Juggernaut's `TTimeControl`, taken from the MChess Pro 8 conversion with both of its corrections on, and margins of `$40` (a stable score) and `$80` (trouble at the root) on the root score (`docs/UCI_TIME.md` §2–4). It only decides when to stop. The clock is read every 1,024 legal makes once iteration 1 has begun, and at every iteration boundary (`CheckIterStop`'s entry `$8252`, R's observation `iter_check`). A stop decided inside an iteration abandons the search at that make (DEV-016); one decided at a boundary ends the run there, as Training would. The option `Move Overhead` (default 30 ms) is the design's `ovh`.
- **Behaviour change where the original worked:** every timed search ends at a different point from the original's at the same clock. The tree up to that point is the level-8 search: a timed search stopped after iteration k is `go depth k + 1`.
- **Test:** `src/uci/timecontrol_test.zig` replays three vector files (`tests/timecontrol/`, 259,401, 232,917 and 232,231 records) written by a separate Python transcription of the Delphi unit (`tools/port/uci_time/`). `src/uci/shell_test.zig`, under a scripted clock: a timed search stopped after iteration k equals `go depth k + 1` for k = 1 to 4 (make count, make-log hash, the whole end RAM); stops inside an iteration at makes 1,024, 2,048 and 5,120 equal `go nodes` of the same count. `tools/scripts/uci_protocol_test.py`. The game campaigns (`docs/PORT_STATUS.md`, step 6): no time loss with fewer searching engines than physical cores.
- **A limit of the design, not of the port:** with no increment and 750 ms or less on the clock the target is the 1 ms floor, so the engine answers as fast as the machine lets it. With pondering at 0.5+0 and every physical core running a searching engine, the reply latency alone (about 3.5 ms a move over 130 or more moves a side) lost 12 games in 2,000 on time; the same control with fewer searching engines than cores lost none.

## DEV-023: Pondering the UCI way

- **Class:** F (T4 of `docs/UCI_TIME.md` §12; replaces DEV-006's planned fix). **Status:** implemented (step 6, 2026-11-29). Decision 14.
- **Original:** its own ponder search (`EngineMain` `$8137–$817C`, `MakePonderMove` `$8228`) and ponder-hit reply (`$FCAD–$FCE1`), always on. Not reproduced (DEV-006).
- **Fix:** the option `Ponder` lets the GUI send `go ponder`. It is an ordinary search of the position given, which includes the predicted move; no time rule stops it. `ponderhit` turns pondering off at the next legal make, and the search goes on as the `go` it carried, with elapsed time counted from the `go ponder` line. A ponder search that has already ended holds its `bestmove` until `ponderhit` or `stop`. `stop` is a miss: the next `position` restores the checkpoint at the longest common start and enters the actual move. A `stop` or `ponderhit` the GUI writes right behind its `go` is kept for that search.
- **Behaviour change where the original worked:** none in a search. After a miss the state is byte for byte what it would have been with no ponder.
- **Test:** `src/uci/shell_test.zig`: after a miss, the start RAM, end RAM and make hash of the next search equal those with no ponder; a hit equals the normal search. `tools/scripts/uci_protocol_test.py` (hit, miss, a stray `ponderhit`, `stop` and `ponderhit` sent in the same write as their `go`). The Cutechess campaigns with `Ponder` on (`docs/PORT_STATUS.md`, step 6).

## DEV-024: A machine that stops in a search, or refuses a legal move, still answers and is rebuilt

- **Class:** F, a net in the sense of AGENTS.md §9.3: every time it is reached is a fault to trace. **Status:** implemented (step 6, 2026-11-29). Not reached in the sixteen campaigns run after the three fixes.
- **Original:** where the 6502 leaves its code (DEV-011 and DEV-021 before their fixes) the machine runs data. Where it refuses a move (DEV-020 before its fix) it waits for the move to be taken back.
- **Fix** (`src/uci/shell.zig`): when R leaves the lifted code during a search, the shell prints `info string error: the machine stopped …` and the `go` still gets its one `bestmove`: `$0800/$0801` as the search left them when the shell's rules find the move legal, else the guard's move (DEV-007). When the machine refuses a move the shell's rules find legal, the same follows. Every checkpoint is then dropped, and the next `position` builds a new machine from power-on and enters the game's moves with Multi Move. That game's carried-over state (killers, `$0B3A/$0B4A`, `$0BBD`, the repetition ring as the game left it) is lost.
- **A refused move, corrected 2026-12-17** (Phase 4). One refusal remains in the original: its root list holds 78 moves (`$90D3`), so a legal reply beyond the 78th of a side with more is not found by `sub_FD58` (`$FCD5`). Random many-queen positions showed it: 5 refusals in 24 replies to more than 78 legal moves, none in 325 others. The rebuild met the same refusal again, so from then on every `go` of that game was answered with an unsearched move. Now the shell enters the position itself with Set Up (`refused_set_up`) and searches it, at each `go` until the game ends. The machine then does not know the game before that position (repetitions, killers, last scores).
- **Behaviour change where the original worked:** none: it acts only where the original does not work.
- **Test:** `src/uci/shell_test.zig`, with the three fixes off (`Engine.test_without_fixes`): the two DEV-011 games stop the machine and the refused en passant is refused, and each `go` still answers with a legal move. In the campaigns before the fixes the net was reached a few times in 1,000 games; in the sixteen campaigns after the fixes (24,600 games) it was not reached.

## DEV-025 — Optional extended depth in the hand-written engine

- **Class F, implemented 2026-12-14.** Decisions 13, 15 and 21 approve the extension in `docs/UCI_TIME.md` §7. Decision 36 enables `Extended Depth` by default for native F as of 2026-12-15. Only F offers it, whether launched by default or with `--engine fast`.
- **Original.** EngineMain at `$81BD` ends after iteration 18. Search at `$8657–$865F` limits the ceiling to 19. The 4 KB image cannot accommodate 32 plies by increasing indices in place.
- **Change.** The generated loop asks `State.iterationLimit` for the limit. Only F with `Extended Depth` active may reach iteration 31. Iterations 0–18 use the ordinary path. For iterations 19–31 the ceiling equals the iteration plus one. In `src/ply.zig`, each of 20 fields has independent storage at indices 20–33, including the extra leaf slot. Game checkpoints carry these bytes. The DEV-002 read at `$9996` still uses image address `$0B28 + ply`. The mate encoding, stop thresholds, seven-move PV and six-move continuation limit are unchanged.
- **Exceptional exit.** A slot-zero move or a read of an unmodelled stack byte ordinarily makes F replay the tree in R. R cannot replay an extended iteration. In that case `treeEntry` restores the state at tree entry, counts the work already done and abandons the iteration. The test forces this path on the first make after depth 19.
- **Tests.** `src/fast/search_test.zig` runs the recorded corpus with the option enabled and checks storage isolation. `src/uci/shell_test.zig` compares R, F and extended F at depths 1–19, checks the depth-32 move log, abort handling and mate scores. `tools/scripts/uci_protocol_test.py` checks option visibility, depth limits, legal PVs and a forced mate in ten. Above 19 the ROM provides no comparison.

<a id="dev-026"></a>
## DEV-026 — Numbered levels and real-time 4 MHz play

- **Class F, implemented 2026-12-15.** Decision 34. The owner requires real seconds at either speed, including a five-second upper limit for level 1.
- **Original.** The allocator (`$9C54–$9D21`) uses cumulative 20-move budgets. The IRQ (`$EEF7–$F091`) advances a staged countdown. Neither guarantees the advertised maximum. The opening level 1 recording after 1.e4 took 26,574,581 cycles (6.64 seconds at 4 MHz).
- **Change.** The shell requests a stop at 5, 10, 180, 300 or 600 seconds less `Move Overhead` on levels 1, 2, 5, 6 or 7 respectively (minimum 1 ms). Levels 3 and 4 retain variable per-move budgets. Level 8 is analysis. Explicit UCI limits and a remaining-clock reserve can stop earlier. These stops may change the returned move. The allocator, early exits, move ordering and evaluation are unchanged.
- **Time source.** At native speed the lifted timer advances from wall time at search polls. `Original Speed` runs R with instruction timing, models idle panel work and paces the running search at 250 ns per cycle. `Seed` sets the initial interrupt phase. Checkpoints carry it forward. The engine excludes time spent entering moves and does not simulate physical key presses while thinking. The operating system can delay a wake-up. A stop during pre-scan finishes that scan to obtain a move.
- **Found 2026-12-18: the limit and a search handed to R.** At native speed White's clock `$0180/$0181` runs during White's search. The capture generator's pawn-source probe reads `$0180` as a slot number for a Black man on h2 (source `$78`, off the board; `$8A0C–$8A45`), and the type read at `$00D0,Y` then lands in the search's own stack while the byte holds `$D0–$DF`. The original discards the value. F does not model those stack bytes and hands the iteration to R: 515 iterations in the 4,023 searches of a level 1 campaign. Until `4f48cab` the limits above did not act while R redid the iteration, and level 1 moves took up to 26 seconds. They now act throughout (`State.replay_poll`; `docs/ROBUSTNESS.md`, fault 10).
- **Tests.** `src/uci/levels_test.zig` compares raw timer behaviour with the emulator before applying the UCI ceilings. `src/uci/shell_test.zig` checks the allocator and wall-clock limits, and that a search F hands to R is abandoned when its time is up. `tools/scripts/uci_protocol_test.py` exercises pacing and interruption. See `docs/PORT_STATUS.md`, "Step 9 verification".

<a id="dev-027"></a>
## DEV-027 — Out-of-range opening-book indices

- **Class B, implemented 2026-12-15.** Decision 37 and AGENTS.md §9.3 item 2. Always active in UCI play, independent of `Fix Bugs`.
- **Original.** `sub_A086` reads the selected one-based index at `$A0BB`. It copies the bytes at `$0837,Y` and `$08AF,Y` without checking Y against the count at `$24`. A stale slot can therefore supply an unrelated move. The root legality filter alone cannot catch an index beyond the end of the list.
- **Trigger.** The ROM book contains three such entries. Each affected history has one candidate. With the original selector the UCI legality guard replaced the resulting illegal move with the first legal root move.
- **Fix.** The lifter's `BOOKBOUNDS` rule (`tools/port/ref_patches.py`, `tools/port/lift.py`) checks the candidate list at `$0B43` on entry to `$A086`. If any index lies outside `1..$24`, it clears the count at `$0C`. The original `$A088` branch takes the miss exit at `$A0D5` before the RNG read at `$A0A7`. `EngineMain` continues at `$8190`. The shell sets `book_bounds` for both engines. The raw ROM comparison path leaves it off.
- **Effect.** Valid probes, candidate order, selection weights, book bytes and the last-resort UCI legality guard are unchanged. The affected positions get a normal search under the supplied limits.
- **Tests.** `src/ref_driver_test.zig` checks both endpoints, zero, out-of-range indices pointing to plausible stale moves, the untouched RNG byte and the full RAM after all 12 recorded selections. `tools/scripts/uci_protocol_test.py` compares the eight game histories (`docs/PORT_STATUS.md`, "Opening book index checks") with the book off and on.
