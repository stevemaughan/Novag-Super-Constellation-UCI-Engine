# UCI interface (as built)

**Updated 2026-12-15.** `supercon` and `supercon --engine fast` use the hand-written search (F). Launch `supercon --engine reference` for the generated engine (R). Both use the same UCI shell, time management and pondering. Select `Level` to change the clock and `Original Speed` to run the search at 4 MHz.

Code: `src/main.zig` (the two threads, the pipe I/O), `src/uci/shell.zig` (the shell), `src/uci/chess.zig` (the shell's own chess rules), `src/uci/timecontrol.zig` (the time manager), `src/uci/pipe_io.zig` (Windows pipe I/O), `src/ref/driver.zig` (the machine: R's game driver). Tests: `src/uci/shell_test.zig` and `src/uci/timecontrol_test.zig` (in `zig build test`), `tools/scripts/uci_protocol_test.py` (the built executable), `tools/scripts/uci_campaign.py` (game campaigns under FastChess and Cutechess).

## Identity and options

```text
id name Novag Super Constellation
id author David Kittinger
option name Level type combo default UCI var UCI var 1 var 2 var 3 var 4 var 5 var 6 var 7 var 8
option name Original Speed type check default false
option name OwnBook type check default false
option name Random type check default false
option name Seed type spin default 0 min 0 max 2147483647
option name Move Overhead type spin default 30 min 0 max 5000
option name Ponder type check default false
option name Fix Bugs type check default true
option name Extended Depth type check default true
```

| Option | Meaning |
| --- | --- |
| `Level` | `UCI` (default) takes limits from the GUI. Choices `1` through `8` select the original regular levels. |
| `Original Speed` | Off by default. On selects R and paces it at 4 MHz on any level, including `UCI`. Extended Depth is inactive while paced. |
| `OwnBook` | The original's ROM book (`$38` bit 2 clear), set with the original's level menu (`sub_F816`, the Book key) when the machine is built. Off by default (decision 7). The 21,556-byte book is embedded. An invalid book index triggers a normal search, even with `Fix Bugs` off. The CMOS user book is never used. |
| `Random` | The original's Random mode (`$3A` bit 7, the Random key `sub_F4E4`), pressed after New Game. Off gives Best Move. On adds the original pre-scan variation in the opening. |
| `Seed` | The seed of the source that stands in for the entropy byte `$0251` at its two reads (book selection `$A0A7`, Random mode `$C6CC`; AGENTS.md §8.2): a xoshiro256 generator, reset at `ucinewgame` and when the option is set; each read takes its next byte. |
| `Move Overhead` | `ovh` of `docs/UCI_TIME.md` §2, in milliseconds (D8). It changes when a timed search stops, nothing in a search. |
| `Ponder` | The GUI may send `go ponder` (§9). It changes nothing in a search. |
| `Extended Depth` | On by default for native F, allowing up to 32 plies. Send `setoption name Extended Depth value false` before `position` to restore the 19-ply ceiling. The reference engine always uses 19 and omits this option (DEV-025). |
| `Fix Bugs` | On by default. Allows White’s two-square pawn advances as killer moves (DEV-001) and removes an undeserved king bonus when the passed pawn is absent from the three squares ahead (DEV-003). |

For historical comparisons, send `setoption name Fix Bugs value false` before `position`. This restores the original move ordering and evaluation for both cases at either speed. Crash and illegal-move protections stay active.

A change to `Level`, `Original Speed`, `OwnBook`, `Random`, `Extended Depth` or `Fix Bugs` causes the next `position` to rebuild the machine from New Game. `Move Overhead` and `Ponder` take effect at once and never rebuild the machine.

## Choosing a level

Leave `Level` at `UCI` for GUI tournaments, fixed depths (`go depth N`) and fixed thinking times (`go movetime N`, in milliseconds). The engine also accepts `go time N` as a shorthand for `go movetime N`. There is no Training switch. A fixed depth sets a search limit directly.

For the original levels, set the options before `position`. For example, to play Black at 4 MHz with the Level 1 clock, send these commands after the UCI handshake.

```text
setoption name Level value 1
setoption name Original Speed value true
ucinewgame
position startpos moves e2e4
go
```

| Level | Wall-clock behaviour at either speed |
| --- | --- |
| 1 | Up to 5 seconds |
| 2 | Up to 10 seconds |
| 3 | About 30 seconds on average |
| 4 | About 1 minute on average |
| 5 | Up to 3 minutes |
| 6 | Up to 5 minutes |
| 7 | Up to 10 minutes |
| 8 | Analysis, no level time limit. Use `stop` or specify a limit. |

The averages are nominal. The original allocator divides a cumulative budget into 20-move blocks. It considers time already spent and can stop early, especially on easy moves. Book replies can be immediate. The ROM alone can exceed the advertised ranges. The shell enforces the upper limits shown above, allowing for `Move Overhead` (default 30 ms). The operating system and finishing the initial pre-scan can still delay an answer. See [DEV-026](DEVIATIONS.md#dev-026).

On levels 1–8, `depth`, `nodes` and `movetime` can end a search earlier. A GUI game clock guards against flagging by reserving the greater of 20% of the remaining time and `Move Overhead`, leaving at least 1 ms for the search. Use `UCI` for increment and moves-to-go budgeting. With `go infinite` the engine holds the answer until `stop`, even if a level has ended the search.

At native speed the engine advances the original timer from elapsed wall time. `Original Speed` counts 6502 instruction and interrupt cycles as the search runs and waits for the corresponding wall time. A faster processor can therefore search more moves in the same five seconds with this switch off. `Seed` sets the initial interrupt phase. Checkpoints carry the phase and side clocks across moves. A fresh FEN starts new level clocks.

## The machine and position entry

The engine is one Super Constellation left running for the whole game (AGENTS.md §10.3): R's game driver, every position reaching it through the original's own handling.

- **`ucinewgame`** forgets the game and every checkpoint. The next `position` builds the machine: a factory-fresh machine switched on (RAM `$FF`, `$0BD2–$0FFF` clear), New Game, the level menu to the chosen level (8 for `UCI`, Training always off, Book off unless `OwnBook`), Random if set (decision 17).
- **`position startpos`** is that machine. **`position fen …`** is Set Up on it (`sub_F4EB`, the men White's then Black's, each by square from a1, with the oracle's keys), Change Color for Black to move (`sub_F3FF`), then decision 22's adaptations (class F, to be logged):
  - a short FEN is accepted (White to move, no castling, no en passant, `0 1`);
  - **castling** (decision 38): a right the FEN does not give sets its bit in the lost-rights mask `$022D` (`$80` White king side, `$40` White queen side, `$20`/`$10` Black), wherever its king and rook stand, as in the game that reached the position. A right the FEN gives leaves its bit clear. To search a position exactly as the original does after Set Up, which grants all four rights, give the field `KQkq`;
  - **en passant**: the double step that made the square possible is written as the last history move (`$0236` = 1, `$0401` from-square with bit 7 for a Black man, `$0500` to-square, `$05FF` = 6: no capture, a pawn), which is what `EngineMain` reads (`$80EF–$8115`);
  - **halfmove clock** h: `$07EF` = 0 when h = 0, else h + 1; the repetition ring starts empty (`$07F0` = 0, from Set Up);
  - **the move number** (decisions 25 and 30): `$1C`, White's move count, is set to what a game from the start position leaves at that move number, by the original's own rule (`sub_F144` `$F178–$F183`): `INC $1C` on every White move, wrapping at `$FF`, and on a Black move only while `$1C` is 0. With White to move at move n that is n − 1, and with Black to move n, up to move 256; White's 256th move wraps it to 0, Black's reply makes it 1, and from there it repeats every 255 move pairs (`moveCounter` in `src/uci/shell.zig`; a test replays knight moves up to 1,020 plies and compares `$1C` with the rule and with the same position given as a FEN). No move number, or 0, leaves Set Up's 0. The clock's move counter `$0186` (incremented beside it at `$F183`) is left as Set Up leaves it: it is read only by the time budget `sub_9C54` (`$9C61`), and a test shows the level-8 search the same for every value of it (`src/uci/shell_test.zig`). The search reads `$1C` in the book's clamp (`$A097`), Random mode (`$C6C6`), the Pre-Scan Heuristic (`$C243`, `$CC7E`) and the root static evaluator (`$DD80`, `$DE2B`), so a FEN from the middle of a game is searched as in that game, not with the opening terms Set Up's 0 turns on. The recorded Set Up scenarios with Black to move have `$1C` = 0; the golden test enters them with a FEN that ends after its en passant field (no halfmove clock and no move number), which leaves it at 0.
  - **A FEN and the same position reached by moves** start their searches with the same `$1C`; the rest of the state differs where the game left it and Set Up did not (the test counts, for three openings of 1 to 7 plies, 36 to 288 bytes outside the bytes the user interface owns: zero page, the board's out-of-board bytes, the stack, the root work area, the history, the repetition ring, the PV and root lists, the killers and the `$0B` page). That is the original's behaviour: a Set Up position is a new game.
  - **Rejected**, with `info string error: position rejected: <reason>` (and the next `go` answers `bestmove 0000`): a FEN that does not parse; no king or two kings on a side; more than 16 men on a side; more men of a kind than Set Up accepts (`$F78C`: P 8, N/B/R 10, Q 9); a pawn on the first or last rank; the side not to move in check; an en passant square that does not fit the position (it must lie behind a pawn of the side that has just moved, with that square and the pawn's start empty); an illegal move in the move list; more than 1,024 moves (plies) in the list. The machine itself keeps any length of game: its history shifts down by one entry when `$0236` reaches `$FF` (`docs/arch/22-setup-gamemove-levels.md`).
- **Moves.** When the move list continues the game the machine holds (its own last move, then one move for the other side), only the new move is entered, as the user enters it on the board (`sub_FC9C`: the legality run, `sub_F144`, the side flip): what the engine's own searches left is carried over exactly. Otherwise the machine is restored from the **state checkpoint** at the longest common start of the two move lists (one is taken whenever the machine waits in its main loop after a move; the first is the new game or Set Up; a restore drops every checkpoint after the one it uses, since those belong to the game being left), and the rest is entered with **Multi Move** (`sub_F4DB`, `$3B` bit 5: the original's way of taking moves for both sides, each followed by the next side's legality run, `$EE36 → $EDF2`), the last move as an ordinary user move. A take-back is therefore a checkpoint restore.
- **Where the search starts.** After a user move, the machine starts its reply search where the original does (the side flip's tone, `sub_F7EF` or `sub_F7FE`) and waits there for `go`. With no move to enter (`position startpos`, a FEN, or the position the machine has just reached by its own move), `go` presses the Go key (`sub_F416`). The two start the search with different user-interface stack bytes, which the Pre-Scan Heuristic reads (decision 23, DEV-014): that is the original's behaviour and is kept.
- **The original's thinking on the opponent's time** is not reproduced (§8.4, decision 14): where the original starts it (after its own move, after New Game, Set Up and a level change) the run is stopped before `PreScanRoot` (`$8137`, the PONDER baseline). Those stopped runs are kept because the original's own game handling starts them and their entry (`$80C9–$8137`) depends only on the game; they are in the recorded start states. The ponder-hit path is never taken (HIT).

## `go`

The following table describes `Level UCI`, which runs at level 8 with Training off (decision 12). The time manager (`src/uci/timecontrol.zig`, Juggernaut's `TTimeControl` taken from MChess with both corrections on: `docs/UCI_TIME.md` §2–4) decides only when to stop. It reads the clock every 1,024 legal makes once iteration 1 has begun (`$21` ≥ 1) and at every iteration boundary (CheckIterStop's entry `$8252`, the observation `iter_check`), D2. Its score is the root score (`$09F6:$0A0C`) − `$8000`; its margins are `$40` (stable score) and `$80` (root trouble), §4. A stop it decides inside an iteration is acted on at that make; one at a boundary ends the search there, as Training would end (the shell switch `depth_cap`), so a timed search stopped after iteration k is `go depth k + 1`.

| `go` | What it does |
| --- | --- |
| `wtime`, `btime` [`winc`, `binc`] [`movestogo`] | the clock (§3): `panic` and `max` inside an iteration, the end-of-iteration rule at a boundary; a given time below 0 counts as 0. A clock is used whenever either side's time is given, whatever else the `go` carries. |
| `movetime N` or `time N` | stopped inside an iteration at elapsed ≥ max(1, N − `Move Overhead`), at a boundary at elapsed ≥ N. |
| `depth N` | The pre-scan alone is depth 1. Stop after iteration N − 1 at CheckIterStop (`$8257`). The ceiling is 32 by default on native F and 19 with Extended Depth off, Original Speed on or the reference engine selected. |
| `nodes N` | abandoned at legal make N (`$875A`; decision 21, `docs/UCI_TIME.md` §5.3); the move is `$0800/$0801` there. When N falls in the pre-scan, the pre-scan is completed and the search ends at the boundary before iteration 1 (`go depth 1`; decision 30, `docs/UCI_TIME.md` §5.4). |
| `mate N` | the level-8 search (D7 (a)), ended at the boundary of the first iteration whose score is a mate in N or fewer for the side to move (raw high byte ≥ `$E0`, moves = ⌈(`$100` − hi) / 2⌉, §7.4); otherwise to the cap. The original Mate Solver remains separate from this command. |
| `infinite` | to the cap; `bestmove` is held until `stop`. |
| bare `go` | Search to the active cap. |
| `ponder` (with any of the above) | below. |
| several limits | whichever comes first: `depth` and `nodes` apply with any mode; of a clock, `movetime` and `mate`, the first in that order is the time manager's mode (`mate` with a clock or `movetime` is not tested). |

In UCI play the original level-8 stops for one legal move and mate still apply (decision 21). Extended Depth preserves each iteration through depth 19. For iterations 19–31 the ply ceiling equals the reported depth. The PV still holds at most seven moves. The ROM cannot search these extra depths.

`stop` is acted on at the next legal make of an iteration; one that comes in the pre-scan (`$21` = 0, where `PreScanRoot` has cleared `$0800–$0803`, `$82E7–$82F2`) is carried out at the boundary before iteration 1, so the move is the pre-scan's (`docs/UCI_TIME.md` §5.4). A `stop` or `ponderhit` that the GUI writes right behind its `go`, before the search has started, is kept for that search. Exactly one `bestmove` per `go`; `bestmove 0000` after a rejected position or with no legal move (mate or stalemate), without a search. `bestmove … ponder …` gives `$0802/$0803` when it is legal after the move.

### Pondering (`docs/UCI_TIME.md` §9, decision 14)

- `go ponder …` is an ordinary search of the position given (which includes the predicted move), entered as any other: the GUI clock is ignored until a hit. A numbered level can finish its own search and hold the answer. In UCI play `depth`, `nodes`, the cap and the level-8 stops still end it, and its `bestmove` is then held.
- `ponderhit` turns pondering off at the next legal make or pacing check: the search goes on as the `go` it carried, with elapsed time counted from the `go ponder` line and the budget from its clock values. If the search had already ended, `bestmove` is printed at once. Its state is kept, as for any search.
- `stop` ends a ponder search (a miss): its `bestmove` is printed; the next `position` restores the checkpoint at the longest common start and enters the actual move, so the state is byte for byte what it would have been with no ponder (`src/uci/shell_test.zig`).
- The expected move for the next search (§4) is the search's PV move 3 (`$0804/$0805` when `$0201` ≥ 3) when the opponent then plays the predicted reply `$0802/$0803`.

After `bestmove` the machine plays the move itself (`sub_FDC3`), as the original does, and waits for the next move.

## The legality net (AGENTS.md §9.3)

The shell has its own chess rules (`src/uci/chess.zig`, proved by perft on six positions against the known values), independent of the engine's move generator. A `bestmove` that is illegal is replaced by the first legal root move in the original's root order (`$0B6F`), with `info string`; a PV is cut at its first illegal move.

**A machine that stops inside a search.** When R leaves its lifted code during a search (DEV-011's stale PV move from an empty square, and the king captures of DEV-021, did this before decisions 27 and 31 fixed them), the shell prints `info string error: the machine stopped …`, and the `go` still gets its one `bestmove`: `$0800/$0801` as the search left it when the shell's rules find it legal, else the guard's move; a ponder search's is held as usual. Every checkpoint is then dropped, so the next `position` (or the `go` that follows) builds a new machine: power-on, New Game, the moves. The campaigns record each such stop and the `position` command that reached it (`--stats-dir`). It is a net: with the baseline of decisions 27, 28 and 31 the campaigns of decision 29 have not reached it.

**A move the machine refuses.** The same rebuild follows when the machine refuses a move that the shell's rules find legal. The case the campaigns found, the opponent's en passant capture right after the machine's own double step when the machine has just appended an end-of-game marker to its history, is fixed by decision 28 (below). One refusal remains: the original's root list holds 78 moves (`$90D3`), so when the side to move has more, a legal move past the 78th is refused. A rebuild would refuse it again, so the shell then enters the position itself with Set Up and searches that (`info string the position is entered with Set Up instead`). The machine does not know the game before it. This takes several queens and has been seen only in constructed positions.

**The root filter** (AGENTS.md §9.3 item 1, on in UCI play): before the search, every root move that the shell's rules find illegal is rejected by the original's own mechanism for an illegal root move. In the pre-scan, after the make of each root move (ply 1), `$874D JSR IsOwnKingInCheck` returns C = 1 for a move that leaves the king attacked, and `$8750 BCC` falls through to `$8752` (unmake) and `$8755` (the next move), so the move never enters the root list `$0837/$08AF`. The shell switch `root_filter` at `$8750` sets C = 1 there, at ply 1 in the pre-scan (`$21` = 0), for the moves in `State.root_exclude` (from, to and promotion piece). For a move the original rejects anyway this changes nothing; it removes the ones it does not: DEV-007's en passant. Inside the tree the original's illegal en passant stays, so with the filter off (every differential test) the DEV-007 searches are the recorded ones (e5d6, 63 and 1,967 makes) and the guard replaces their move; with it on, the search chooses a legal move itself (b3b4 in 40 makes at depth 2, b3c3 in 1,449 at depth 5) and the guard does not fire. No other recorded search changes (the golden searches through UCI run with it on). The book addresses this list by index.

**Invalid book indices** ([DEV-027](DEVIATIONS.md#dev-027)). At `$A086` both UCI engines check the indices before selecting a book move. A zero index or an index beyond the last root move makes the probe a miss. The engine continues the same search with the original limits and without consuming a book random number. This protection is always active, including at Original Speed.

## Reporting (by observation only)

- `info depth D seldepth S score (cp X | mate N) nodes N nps N time T pv …` at the end of every iteration and once at the end of the search: D = the iteration + 1 (`$21` + 1 at `$81D4`); seldepth the highest ply of a legal make; score from `$09F6:$0A0C`, cp = (raw − `$8000`) × 100 / 256, mate N for a raw high byte ≥ `$E0` (N = (`$100` − hi) / 2) and mate −N below `$20`; nodes = legal makes (`$875A`, D1); pv `$0800` + 2i for `$0201` moves (the stored best move when the PV is empty).
- `info currmove M currmovenumber K` at every root move (a make at ply 1) once the search has made 2^20 legal makes (counted from the start: K is the root move's number in its iteration). Before that a short search's root moves were most of its output and, in fast games, of its cost; the threshold is in makes, not time, so the output stays deterministic.
- `info nodes N nps N time T` every 2^20 legal makes.
- Lines are emitted at search events, never by the clock (UCI_TIME §10, determinism). The golden tests disable `Fix Bugs`, run with reporting on and off and compare the make sequences.
- `info string the reference engine took over N iteration(s) of this search` at the end of a search in which F handed work to R (a read of the search's own stack, or a move through slot 0). The result is the one F would have given; those iterations ran at R's speed. The clock, `stop` and the node limit act throughout (`docs/ROBUSTNESS.md`, fault 10).

## Other commands

`uci`, `isready` (answered at once while a search runs, also when it was sent right behind the `go`; else after the commands before it), `debug on|off` (with `debug on`, `quit` prints the shell's and the driver's branch counts as `info string`), `quit` (also during a search). When the input ends without a `quit`, a search with a limit (depth, nodes, time, or a level with its own clock) is finished and any other is stopped; then the process ends. While a finished `go ponder` or `go infinite` holds its move, only `stop`, `ponderhit`, `quit`, `position` or `ucinewgame` releases it; `setoption`, `uci`, `debug` and `isready` are handled and the move stays held. Up to 31 commands can wait behind a running search; the input thread reads no further until one is taken. Unknown commands, empty lines and malformed input are ignored or answered with `info string error`; a line over 8,192 bytes is dropped. Nothing in parsing can panic.

On Windows, when standard input or output is a pipe the engine reads and writes it with its own pipe I/O (`src/uci/pipe_io.zig`, as in MChess and Cyrus): FastChess opens overlapped pipes, which the Zig standard library's reader does not handle.

The command-line argument `--stats-dir DIR` (for campaigns, `tools/scripts/uci_campaign.py`) writes a file of counters into DIR at `quit`: searches, the iteration cap, level-8 stops, time stops inside an iteration and at a boundary, the largest share of its clock one move used, the least clock seen, and the branch counts of the shell and the driver. It changes nothing in play.

## Windows 7 build (decision 39)

The standard Windows builds need Windows 10: Zig's standard I/O (`std.Io.Threaded`) imports `ntdll` functions that first appeared in Windows 8, and Windows refuses to start a program with an import it cannot resolve. `zig build -Dwin7=true` (with `-Dtarget=x86_64-windows.win7` or `x86-windows.win7`, ReleaseFast or ReleaseSafe) builds the same engine on a small I/O layer of its own:

- `src/uci/win7_io.zig` gives the shell what it uses of `std.Io` through `kernel32` functions that Windows Vista and 7 have: the mutex and the condition variable of the two threads, the awake clock, the sleep that paces `Original Speed`, the engine's thread and the panic output.
- `src/uci/pipe_io.zig` reads and writes standard input and output through `kernel32` for consoles and files as well as pipes.
- `src/main_win7.zig` is the entry point. It does what `src/main.zig` does.

The differences in behaviour:

- `--stats-dir` is accepted and writes nothing, because this build has no file output.
- A panic prints one line (`panic: <message>`) and exits with status 3, with no stack trace.
- The 32-bit build also runs on 64-bit Windows.

The search and the evaluation are the same code, so every result is the same (`docs/PORT_STATUS.md`, "Release builds"). `tools/scripts/check_win7_imports.py` reads an executable's import table and fails if any import is not known to be in Windows 7. The layer comes from Cyrus IS Chess, where both Windows 7 executables were run on a Windows 7 machine, by way of MChess Pro 8. **This project's Windows 7 builds have been run on Windows 11 only.**

## Moves entered without a search (decision 26)

With Multi Move on, the side flip's tone after each user move resumes the search coroutine with `$3A` bit 4 clear, so the original starts a search there and abandons it for the next legality run (`$EE36 → $EDF2`) after about two tones; how far it gets depends on the interrupt's timing. The driver does not run that search (`multi_move_search_not_run`); the legality run's own entry redoes what such a run does before its first make, but the moves such a search would make (killers, `$0B3A/$0B4A`, `$0BBD`, the root lists) are not reproduced. This is a baseline, like PONDER (decision 26).

## Three fixes in the machine's baseline (decisions 27, 28 and 31)

R runs with the oracle's baseline interventions (`tools/oracle/interventions.py`; mask `0x7BF`), which include three fixes of the original, shared by the oracle, the C emulator and R and proved against the emulator (`tools/port/fuzz_fixes.py`). Details in `docs/DEVIATIONS.md`.

- **`DEV011`** (DEV-011, class A, decision 27): at `NextMove`'s PV play (`$89DE`), a PV move left by an earlier search whose from-square is empty is not played: `ZP_PV_FOLLOW` (`$23`) is set to 0 and the node goes on as a node that is not following the PV (`$89F1`). The original makes such a move with slot 0 and jumps through slot 0's type byte into data. About two fast games in 1,000 reached it; none of the golden searches does.
- **`EPMARK`** (DEV-020, class B, decision 28): when the original judges the game over after its own move it appends an end-of-game marker to its history (`sub_FEC7`); the legality run on the opponent's next move then reads the marker as the last move (`$80EF–$8115`), so an en passant capture of the machine's double step was refused (`$FCD5`). In a legality run, a marker over a pawn's double step now gives the last move from the entry below (`$80F4`). None of the golden searches reaches it.
- **`SCANKING`** (DEV-021, class A, decision 31): a stale PV move that decision 27 leaves in play can capture a king (a White pawn onto its own king, a Black pawn onto White's king). With White's king marked captured, the capture generator's scan of the side's men (`sub_8A5D`, `$8A68–$8A6F`) skips it and steps below slot `$10` into zero page, and the original jumps into data: White's scan, or Black's when both kings are captured. When the scan is about to step below slot `$10` (`$8A68` with the slot at `$10`, reached only when White's king's square is `$FF`), it ends where its low-nibble stop goes (`$8AA0`). No stale move is skipped. Black's scan with only its own king captured runs on through White's slots and stops after White's king, without a memory fault, as the original's does. None of the golden searches reaches it.

The odd stale PV moves the original plays and completes (a man onto one of its own men, an enemy man moved, a move no man could make) are kept; the shell counts them in campaigns (`src/uci/pvstale.zig`, the counters file's `pvplay` line).

## Facts that were open points

- **The level bytes.** UCI play runs at level 8 with Training off; the golden files were recorded at Training level L. The searches are identical (decisions 12 and 20), and `$BD` and `$3B` bit 6 differ at every search start (`src/uci/shell_test.zig`).
- **A stop in the pre-scan** ends at the boundary before iteration 1 (decision 30).
- **A FEN move number above 256** follows the original's own rule, with its wrap (decision 30; above).
- **`info currmove`** begins after 2^20 legal makes of a search (decision 30).
- **DEV-011's scope** is the empty from-square (decision 27); the king captures it leaves are fixed at the scan (decision 31); wider validation of PV moves was not adopted.
