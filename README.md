<p align="center">
  <img src="background/Novag-Super-Constellation.jpg" alt="Novag Super Constellation: UCI chess engine" width="100%">
</p>

<h1 align="center">Novag Super Constellation: UCI Compatible</h1>

<p align="center">
  <b>David Kittinger's chess computer of 1984, the first with an official Expert rating, reborn as a UCI engine in Zig:<br>the same search, the same evaluation, the same moves, several thousand times faster.</b>
</p>

<p align="center">
  <img alt="Zig 0.17.1" src="https://img.shields.io/badge/Zig-0.17.1-F7A41D?logo=zig&logoColor=white">
  <img alt="UCI engine" src="https://img.shields.io/badge/protocol-UCI-2ea44f">
  <img alt="Original: a 6502 at 4 MHz, 1984" src="https://img.shields.io/badge/original-6502%20%40%204%20MHz%2C%201984-1a1a1a">
  <img alt="Certified at USCF 2018, Expert class" src="https://img.shields.io/badge/USCF-2018%20Expert-c0392b">
  <img alt="Verified against the original ROM, node for node" src="https://img.shields.io/badge/fidelity-node%20for%20node-8e44ad">
  <img alt="About 6 million nodes a second" src="https://img.shields.io/badge/speed-~6M%20nodes%2Fs-e67e22">
  <img alt="Windows (7 and later), Linux, macOS, Android" src="https://img.shields.io/badge/platforms-Windows%207%2B%20%7C%20Linux%20%7C%20macOS%20%7C%20Android-555555">
  <a href="LICENSE"><img alt="License: PolyForm Noncommercial 1.0.0" src="https://img.shields.io/badge/license-PolyForm%20Noncommercial-blue"></a>
</p>

---

The **Novag Super Constellation** was a chess computer you sat down at: a sensor board with red lights along its edges, a 6502 processor at 4 MHz, 56 KB of program and 4 KB of memory. It went on sale in the autumn of 1984 and became the first commercial chess computer to hold an official Expert rating. Reviewers of the day noticed something else: it attacked, it sacrificed, and it played more like a person than the machines before it.

This project takes that program apart and rebuilds it as a modern **UCI chess engine** written in **Zig**. It is not a new engine that plays "in the style of" the Super Constellation. It is the Super Constellation: the original's search and the original's evaluation, translated from the machine code of the ROM and checked against the ROM running in an emulator, **move for move and node for node**. Drop it into any chess GUI and a classic of the 8-bit era plays again, either at today's speed or, at the flick of an option, at the pace of its own 4 MHz processor.

## Contents

- [At a glance](#at-a-glance)
- [A short history](#a-short-history)
- [The game that beat a master](#the-game-that-beat-a-master)
- [Download and run](#download-and-run)
- [Speed](#speed)
- [The philosophy of the rewrite](#the-philosophy-of-the-rewrite)
- [Inside the engine](#inside-the-engine)
- [Anomalies and bugs](#anomalies-and-bugs)
- [UCI support and the original levels](#uci-support-and-the-original-levels)
- [Opening book](#opening-book)
- [Platforms](#platforms)
- [How we know it is faithful](#how-we-know-it-is-faithful)
- [Building from source](#building-from-source)
- [Credits and licence](#credits-and-licence)
- [Feedback](#feedback)

## At a glance

- **The real thing.** Same move generation and move order, same evaluation, same search. With the bug corrections switched off, it reproduces the original ROM on all 105 recorded searches: the same move, the same line of play, and the same 2.5 million moves tried inside the search, in the same order.
- **Fast.** About 6 to 7 million positions a second on one thread of a current laptop. The original managed about 1,100.
- **Or exactly as slow as it was.** `Original Speed` counts the cycles of the 6502 and plays at the pace of the 4 MHz machine, on the original's own eight levels.
- **A proper UCI engine.** Every `go` command, increments, moves-to-go, pondering, analysis of any legal position, full `info` output with mates shown as mates.
- **One file of about 2 MB.** The opening book is inside the executable. There is nothing to install.
- **Its faults are documented.** Five that could crash the original or make it play or refuse a move wrongly are always corrected. Two plain coding slips are corrected behind a switch. The oddities whose intent is unclear are kept.
- **Written in Zig** 0.17.1, and checked by 151 tests.

## A short history

**David Kittinger** was an electrical engineer in Anchorage, Alaska, when he wrote MyChess in 1979, mainly, a later profile says, to have an opponent. It tied for fourth place at that year's North American computer championship, ahead of Sargon, and **Novag Industries** of Hong Kong, the firm Peter Auge had founded the year before, took him on. From 1981 every Novag chess program was his. In 1983 came the Constellation, a completely new program for the 6502, and the Super Constellation grew out of it.

The **Super Constellation**, written with the chess master **Scott McDonald**, competed as a prototype during 1983 and reached the shops in the autumn of 1984: three and a half times the program of its parent, an opening book of about 20,000 moves, and a second book the owner could program, which Novag advertised as a world first. The United States Chess Federation had just set up an agency to rate chess computers. It tested production machines over 40 games against human players and certified the Super Constellation at **2018**: the first commercial chess computer officially rated Expert, some 400 to 550 points above the best machines of 1980 and 1981.

It never won a computer championship. Its name was made against people. In Hong Kong in March 1984 a pre-production machine scored 4 out of 11 in a tournament of masters and then beat 18 of them at blitz, which earned it the nickname "Blitz Monster". Reviewers wrote of a machine that carried out attacks and gave up material for them; David Welsh in *Chess Life* called it "a quantum leap in chess capability". It stayed at or near the top for about a year, until the 16-bit machines arrived, and a German catalogue ten years later called it "probably the only cult chess computer". The longer story, with its sources and the points on which they disagree, is in [`background/SuperConstellationHistory.md`](background/SuperConstellationHistory.md).

## The game that beat a master

At the US Open in Pasadena in 1983, a prototype of the machine beat **Jerry Simon**, a master rated 2207, in 55 moves. *Personal Computer World* reported it as "the first win of any microcomputer over a rated master under actual tournament play conditions".

<p align="center">
  <img src="docs/images/simon-1983-move-30.png" alt="Novag prototype against Jerry Simon, US Open 1983, after 30.d5+" width="440">
  <br>
  <sub>After 30.d5+. The pawn steps aside, the queen on c3 gives check along the long diagonal, and the knight on c6 falls next move.</sub>
</p>

Simon, with Black, has just taken a pawn beside White's king. The machine answered with a rook check and then the pawn move in the diagram, which wins a piece.

```text
1. c4 e5 2. Nc3 Nc6 3. Nf3 Nf6 4. g3 d6 5. Bg2 Be6 6. d3 Be7 7. O-O Qc8 8. Qb3 O-O
9. Nd5 Bd8 10. Bg5 Rb8 11. Nxf6+ gxf6 12. Bh6 Re8 13. Qc3 Bh3 14. Rac1 Bxg2
15. Kxg2 Qg4 16. Bd2 f5 17. h3 Qh5 18. e3 Re6 19. d4 e4 20. Ng1 Rg6 21. f3 Bh4
22. Ne2 Bg5 23. Nf4 Bxf4 24. exf4 Re8 25. fxe4 Rxe4 26. Rce1 Re2+ 27. Rf2 Rxf2+
28. Kxf2 Qxh3 29. Re8+ Kg7 30. d5+ Kh6 31. dxc6 Qh2+ 32. Kf1 Rxg3 33. Be3 Qh1+
34. Ke2 Qh5+ 35. Kd3 bxc6 36. Qf6+ Qg6 37. Qh4+ Kg7 38. Qd8 Kh6 39. Qxc7 d5
40. Qxa7 dxc4+ 41. Kxc4 Rg2 42. Qd4 Rc2+ 43. Kb3 c5 44. Qd5 Rh2 45. Qxc5 Rh3
46. Kc2 Rh2+ 47. Bd2 Qg2 48. Qf8+ Kh5 49. Qxf7+ Kh4 50. Qe7+ Kh5 51. Qxh7+ Kg4
52. Qg7+ Kf3 53. Qc3+ Kf2 54. Qe3+ Kf1 55. Qe1# 1-0
```

The game is in [`background/SuperConstellation-Simon-USOpen1983.pgn`](background/SuperConstellation-Simon-USOpen1983.pgn). Two cautions. The machine was a 3 MHz prototype of 1983, which the sources call either an experimental Super Constellation or a tournament Constellation; it was not the machine sold a year later, whose program this engine is, so the engine will not necessarily repeat its moves. And the score comes from a single source, [Adam's Computer Chess Pages](https://adamsccpages.blogspot.com/2012/06/novag-super-constellation.html).

## Download and run

1. Download the executable for your platform from the [Releases](../../releases) page (see [Platforms](#platforms)). On Windows 10 and 11 take `supercon-windows-x64.exe`; on Windows 7 and 8, `supercon-windows7-x64.exe`.
2. Add it to your chess GUI as a UCI engine.
3. Play.

That is all. The engine is one file of about 2 MB that needs nothing else. It identifies itself as:

```text
id name Novag Super Constellation
id author David Kittinger
```

### Options

| Option | Default | Range | What it does |
|---|---|---|---|
| `Level` | `UCI` | `UCI`, `1` to `8` | `UCI` plays to the clock or the limits the GUI gives. `1` to `8` are the original's own playing levels ([below](#the-original-levels)). |
| `Original Speed` | `false` | | Thinks at the pace of the original's 4 MHz processor, on any level. |
| `OwnBook` | `false` | | Play from the original's opening book. Off by default, so that engine tournaments use their own openings. |
| `Random` | `false` | | The original's Random mode: a little variety in the first 14 moves of a game. Off is the original's Best Move mode. |
| `Seed` | 0 | 0 to 2147483647 | Seed for the random choices of the book and of Random mode. The same seed gives the same game. |
| `Fix Bugs` | `true` | | Corrects two logic bugs of the original ([below](#anomalies-and-bugs)). Set it to `false` for the original's own logic. |
| `Extended Depth` | `true` | | Lets the search go to 32 plies where the original stopped at 19. Up to 19 plies the two are identical. |
| `Ponder` | `false` | | Tells the GUI that pondering is available. |
| `Move Overhead` | 30 | 0 to 5000 ms | Time kept back on each move for GUI and network delay. |

There is no `Hash` option and no `Threads` option, because the original has no hash table and one processor.

### Play it as it was in 1984

To sit opposite the machine as its owners did, set four options:

```text
setoption name Level value 5
setoption name Original Speed value true
setoption name Fix Bugs value false
setoption name OwnBook value true
```

Level 5 allows up to three minutes a move, the pace of tournament play. The engine counts the cycles of the 6502 as it searches, so in that time it sees what the original would have seen. The original also thought while its opponent was thinking; turn on pondering in the GUI for the nearest equivalent.

## Speed

The original ran on an 8-bit processor at 4 MHz and spent about 3,700 processor cycles on every move it tried. The rewrite makes exactly the same decisions in native code.

| | Positions a second |
|---|---:|
| The original, a 6502 at 4 MHz | about 1,100 |
| **This rewrite** (AMD Ryzen AI 9 HX PRO 375, one thread) | **6 to 7 million** in the opening and middlegame, **10 to 12 million** in a rook ending |

Put another way: the start position searched to depth 9 is 21,365,430 positions. The original would have needed about five and a half hours. The rewrite takes about three seconds.

The original's figure comes from counting cycles in this project's emulator. The rewrite's figures are for the released Windows build on one of that processor's fast cores; on one of its compact cores it does 4 to 5 million and 6 to 9 million. A position counts when a legal move is made on the board, which is how the original's own search is structured. Given the same position and depth, and with `Fix Bugs` off, both visit exactly the same positions. Only the time differs.

## The philosophy of the rewrite

**Same move, same line of play, same node count.** That is the rule everything else follows from. For any position at any depth, given the same game history and settings, the rewrite must choose the same move as the original *for the same reasons*: it must try the same moves in the same order and visit the same number of positions.

**The ROM is the specification.** Where the manual and the code disagree, the code wins. Every table, and the whole opening book, is taken from the ROM by program and never retyped. Nothing is added: if the original lacks a technique, so does the rewrite.

**The board stays a mailbox.** The original keeps its position on a `0x88` board with a list of pieces for each side. The rewrite keeps that representation, the order of the piece lists included, because the order decides which capture is tried first. It is free to be fast within that design, and uses extra tables and SIMD instructions where measurement shows a gain.

**Two engines, each proved against the one before.** A program called the lifter translates 11,370 instructions of the ROM into Zig, one instruction at a time, working on a copy of the original's 4 KB of memory. That is the *reference engine*: exact by construction, and never edited by hand. The *fast engine* replaces the search tree with hand-written code, keeps the reference engine's code for the work done once a move, and must match the reference engine node for node before any change to it is accepted. The fast engine is the one you play. `supercon --engine reference` gives you the other.

Three things are deliberately different:

- **Faults are corrected** ([below](#anomalies-and-bugs)): anything that crashed the original, made it play or refuse a move wrongly, or made its play depend on stray memory.
- **It speaks UCI.** The board sensors, the keys, the lights, the beeper and the printer port are gone.
- **Time management is modern** when the GUI runs the clock. A modern time manager decides only *when to stop* the original's search; it never changes what the search does. The original's own levels and timer are there too, under `Level`.

Everything else stays, including weak play, odd evaluation and the occasional chess misconception. A design choice we disagree with is not a bug. This is a restoration, not an improvement.

## Inside the engine

What made the Super Constellation play the way it did? Disassembled, the program answers for itself. The search is plain and quick. The evaluation inside the search is deliberately thin. The chess knowledge is somewhere else: in a very large routine that runs **once, before the search starts**, and tells the search which moves a chess player would want to play.

Scores below are in pawns. Inside the program a pawn is worth 256 points.

### The 56 KB

| Part of the ROM | Size | What it is |
|---|---:|---|
| Opening book | 21.1 KB | About 20,000 moves, one byte each |
| Search, move generation, evaluation | 7.0 KB | The core engine |
| Root preparation and static evaluation | 5.0 KB | The plan for each move, drawn up before the search |
| Pre-Scan Heuristic | 11.8 KB | The chess knowledge: some 400 rules about the moves on the board |
| Opening-book code, mate with bishop and knight | 1.4 KB | The book reader and editor, and a table of 128 patterns |
| A stray copy of part of the program | 1.2 KB | Never run, never read |
| The rest | about 9 KB | Keys, lights, clock, printer, set-up, the record of the game, tables and unused space |

The working memory is 4 KB, and the search has no hash table of any kind.

### The search

- **Iterative deepening** with an **aspiration window** of three quarters of a pawn either side of the last score. If the score falls out of the bottom, the iteration is searched again with the floor removed; if a move breaks through the top, that one move is searched again.
- **Alpha-beta**, written as a loop with its own stack of plies, not as a routine that calls itself. Every move at a full-width node is searched to full depth with the full window: there is no null move, no reduction and no null-window search.
- **A check extends the search by a ply**, in the full-width part and beyond it. A side in check always gets every legal reply.
- **A quiescence search** past the full-width depth: captures, en passant, and pawns promoting from the seventh rank, with the side to move free to stand on the position's score instead. It runs up to eight plies past the full-width depth, and at the very end allows only a recapture on the square just captured on.
- **Move ordering in stages**, one move generated at a time: the move from the principal variation; captures, biggest victim first and smallest attacker first; en passant; promotions; **two killer moves** for each ply; castling; then the quiet moves, piece by piece. There is no history table.
- **Repetition** is caught in two ways: near the root by a 32-bit signature of the pieces other than pawns, compared with the positions of the game, and deeper in the tree by spotting two pieces shuffling to and fro.
- **Mates** are scored by distance, and the search stops by itself when it has found one, or when there is only one legal move.

The parts that are less ordinary:

**Every root move is searched before the search starts.** In the *pre-scan* each legal move is made and followed by a quiescence search, which gives the first iteration its order. The book stores its moves as positions in this list, and the Pre-Scan Heuristic scores them.

**The piece lists are sorted by value at the root**, and the capture generator walks them in that order. So the order of captures in the whole tree is settled before the first iteration and never revised.

**The evaluation only looks at the piece that moved.** After each move the search re-values that one piece, takes off the value of anything captured, and adjusts a running score. Every other piece keeps the value it had when it last moved. Two positions that look identical can therefore score differently, depending on the route by which they were reached.

### The evaluation

**The plan is made at the root.** Before every search about 5 KB of code studies the position and writes its conclusions into tables the search will use: whether this is a middlegame, an endgame, or an ending to be won by driving the king to the edge; a target square for each king; four target squares for the pieces to attack; a value for every file a rook might stand on, from open and half-open files and where the enemy king and queen are; which passed pawn matters most; and adjustments to the worth of each piece. The score of the previous search is consulted too, in deciding how much to favour exchanges.

**Inside the search, each kind of piece has its own short routine:**

- *Pawns:* advancement, the centre files, doubled, isolated, backward and connected pawns, passed pawns valued by rank and by the distance of the kings, and the rule of the square in pawn endings.
- *Knights:* a table for the centre and the rim, outposts supported by a pawn, distance to the enemy king, and a count of the rooks, bishops and queens it forks.
- *Bishops:* the long diagonals, the fianchetto, pawns in the way, and pieces lined up on its diagonals.
- *Rooks:* the value of its file as worked out at the root, and the seventh rank.
- *Queens:* closeness to the enemy king, and a penalty for coming out early.
- *Kings:* in the middlegame, the distance to the target square chosen at the root; in the endgame, a table that brings the king to the centre, and the distance to the other king when there is a mate to be forced.

Castling earns a bonus of about a third of a pawn, and a piece that goes straight back to the square it came from pays a small penalty.

### The Pre-Scan Heuristic

This is the heart of the machine, and the reason it played as it did. Kittinger and McDonald described the idea in 1984 and credited it to James Gillogly's program Tech: keep the evaluation inside the tree simple and fast, and put the specific chess knowledge into a preprocessor that acts on the moves at the root.

Here it is 4,783 instructions, nearly 12 KB, a fifth of the ROM. After the pre-scan it takes each legal move in turn and passes it to one of six handlers, according to the piece that moves. The rules for pawn moves alone take 4.5 KB. Each rule tests something about the move in the position on the board and adds or subtracts a little: bonuses from a fiftieth to a quarter of a pawn, penalties from a twenty-fifth of a pawn to nearly a whole one. A review in *Chess Life* in 1984 said that about half of this advice concerned pawn play, about a quarter existed to forbid typical "computer moves", and the rest pushed the machine towards active play.

The result is not only used to sort the moves. **It is added to the score of everything the search finds beneath that move.** A move the rules like starts its search a fraction of a pawn ahead; a move they dislike has to win material to be chosen. That is how a program searching five or six plies came to play moves that looked like a plan.

The same mechanism delivers the **mate with bishop and knight**, which Novag advertised: a table of 128 patterns of the four pieces, each tried in four reflections of the board, rewards the king, bishop and knight moves that herd the bare king towards the right corner.

### What it does not have

A hash table, a null move, a history table, late-move reductions, static exchange evaluation, or more than one thread. In its Best Move mode there is no randomness anywhere in the search or the evaluation.

### Found in the ROM

Taking a program apart instruction by instruction turns up things nobody was meant to see.

- **The random numbers are the program itself.** The machine has one source of chance: a byte that a timer interrupt decrements 488 times a second. To choose among book moves, the program uses that byte as an index into the machine code of its own search routine and tests a bit or two of the byte it finds there.
- **One byte for each book move.** A book move is not stored as squares. It is stored as the position of the move in the list the move generator produces. The book is therefore unreadable without a move generator that produces exactly the same moves in exactly the same order.
- **Tables that borrow from the code.** One table of four values begins with the last byte of the routine before it, a return instruction, because that byte happened to be the first value needed. The queen's evaluation can read one byte past the end of its table, and then uses the instruction that follows as a value. Both are reproduced.
- **The search cannot be told to stop.** It never tests its own stop flag. The timer interrupt switches between the search and the keyboard-and-lights code, each with its own stack; when time is up the search is simply never resumed, and the best move it had stored is played.
- **It always thinks on your time**, and there is no way to switch that off.
- **It marks the game as over when it judges itself lost**, by nine pawns or more, and plays on regardless if you enter a move.
- **Castling rights do not change inside the search.** A king can step off its square, step back, and castle later in the same line.
- **Only 78 moves fit in the root list.** A position with more legal moves than that has the rest ignored.
- **1,228 bytes of the ROM are a second copy of part of the program**, most likely filler left by the tool that built the image.

## Anomalies and bugs

Every difference between this engine and the original is recorded, with the original's code address and a test, in [`docs/DEVIATIONS.md`](docs/DEVIATIONS.md). The quirks that are kept on purpose are in [`docs/OBSERVATIONS.md`](docs/OBSERVATIONS.md).

**Always corrected.** These crash the original, or make it play or refuse a move wrongly. The corrections act only where the original goes wrong, so no search the original completes correctly is changed.

| Fault | What the original does | What the rewrite does |
|---|---|---|
| A remembered move from an empty square | The search replays, without checking them, moves remembered from an earlier search. When the square such a move starts from is empty, the processor jumps into data and the machine is lost. About two fast games in a thousand reached it. | Skips that one move. Every other remembered move, however odd, is played as the original plays it. |
| A captured king | A remembered move can capture a king. With White's king gone, the capture generator walks off the end of the piece list into unrelated memory, and the machine is lost. | Ends the walk at the end of the list. |
| An illegal en passant capture | The legality test misses a check that opens through the square of the pawn being captured, so the original can capture en passant and leave its own king in check. | Never plays the move. Inside the search the mistake is kept, so that the node counts stay the original's. |
| A legal en passant capture refused | After judging the game over, the original adds a marker to its record of the game. If its own last move was a pawn's double step, the marker hides it, and the opponent's en passant capture is refused. | Accepts the capture. |
| Three bad entries in the opening book | Three book entries point past the end of the move list. The original plays whatever move the memory there happens to hold, which can be illegal. | Treats each as "out of book" and searches. |

**Made repeatable.** In four places the original reads memory it has not set, or memory that its keyboard-and-lights code changes at a moment decided by the timer. Its play then depends on what the machine did earlier and on timing. Each of these is pinned to a defined value, and the original is run the same way in the emulator for comparison. A new game always starts from a machine fresh from the factory.

**Corrected behind `Fix Bugs`** (on by default; switch it off for the original's logic). These are coding slips where the code itself shows what was meant:

- **White's two-square pawn moves are never accepted as killer moves.** The routine that checks a killer move is the same for both colours, but a missing instruction leaves a carry set for White and the sum comes out one too high. Black's are accepted. In the recorded searches the correction changes the order in which moves are tried in 20 of 501 runs and the move chosen in none.
- **A lone king gets a bonus for blocking a passed pawn that is not there.** The loop that looks at the three squares in front of the king ends with the wrong test, and awards the smallest bonus when it has found nothing.

**Kept, because the intent is unclear.** Four more places look like mistakes: the king's edge penalty indexes a table by the depth of the search where it should use the side; a bishop bonus and three other evaluation terms read White's figures whichever side is being evaluated; and a pawn that promotes to a queen is worth ten pawns where a queen is worth nine. In each case the code shows that something is odd but not what was meant, and one of them may be deliberate. A restoration does not guess. They play as the original plays them.

## UCI support and the original levels

- **Every `go` form:** `depth`, `nodes`, `movetime`, `wtime`/`btime` with `winc`/`binc`, `movestogo`, `mate`, `infinite` and `ponder`.
- **Any legal position**, from `startpos` or a FEN, including the short FENs some GUIs send. Positions and moves are entered through the original's own Set Up and move-entry code. A position the original could not hold (two kings on a side, for example, or the side not to move in check) is refused with a clear reason.
- **Full feedback while it thinks:** `depth`, `seldepth`, `score cp` or `score mate`, `nodes`, `nps`, `time`, `pv`, `currmove`.
- **`go depth N`** runs the original's search for exactly N plies of full width, with none of its time tests active. It is the setting under which the engine was compared with the ROM.
- **`isready`** is answered at once, even in the middle of a search.
- **A net under every move.** The engine's output passes through an independent set of chess rules, so an illegal move can never be printed.

What it does not do: there is no `MultiPV` and no `Threads`; the principal variation is at most seven moves, because that is all the original stores; and pondering runs an ordinary search of the expected position, not the original's own thinking on the opponent's time, which depended on how long the opponent took and cannot be reproduced move for move. The original's user-programmable book, its Training levels, its Mate Solver and its printer are left out. Full details are in [`docs/UCI.md`](docs/UCI.md).

### The original levels

With `Level` at `UCI`, the GUI's clock is managed by a modern time manager, taken from the engine Juggernaut. The search underneath is the original's, running at its level 8, where none of its own time tests fire.

Set `Level` to a number and the original's own time allocation and timer take over:

| Level | Thinking time |
|---|---|
| 1 | Up to 5 seconds |
| 2 | Up to 10 seconds |
| 3 | About 30 seconds on average |
| 4 | About 1 minute on average |
| 5 | Up to 3 minutes |
| 6 | Up to 5 minutes |
| 7 | Up to 10 minutes |
| 8 | Analysis: no limit, until `stop` |

These are real seconds whichever speed is chosen. At native speed the engine sees several thousand times more in its five seconds than the original did; with `Original Speed` on it sees what the original saw. After 1.e4, a level 1 reply examined 14 million positions at native speed and 3,688 at 4 MHz.

## Opening book

The book is the original's: about 20,000 moves in 21,556 bytes, **built into the executable**. It is off by default; set `OwnBook` to use it.

- From the third move on, in Best Move mode, the original chooses between the first two book moves only. Random mode chooses among all of them.
- Three of its entries are faulty (see [Anomalies and bugs](#anomalies-and-bugs)). The engine searches in those positions instead.
- The original's second book, which the owner programmed move by move and which lived in battery-backed memory, is not included. Nothing is ever written to disk.

## Platforms

All builds are optimised release builds of the same engine.

| File | Platform | Status |
|---|---|---|
| `supercon-windows-x64.exe` | Windows 10 and 11, 64-bit Intel and AMD | **Tested**: the protocol tests, the stress tests and the comparison of fixed searches |
| `supercon-windows-x86.exe` | Windows, 32-bit | Run: the same moves and node counts as the 64-bit build, and the protocol tests |
| `supercon-windows-arm64.exe` | Windows on ARM | Compiled, not yet run |
| `supercon-windows7-x64.exe` | Windows 7 and 8, 64-bit | Run on Windows 11: the same moves and node counts, the protocol tests. Not yet run on Windows 7 itself |
| `supercon-windows7-x86.exe` | Windows 7 and 8, 32-bit (also runs on 64-bit Windows) | The same, and the stress tests |
| `supercon-macos-arm64` | macOS on Apple silicon | Compiled, not yet run |
| `supercon-linux-x64` | Linux, 64-bit Intel and AMD | Run under WSL 2: the same moves and node counts, the protocol tests |
| `supercon-linux-arm64` | Linux, 64-bit ARM (a Raspberry Pi, for instance) | Run under emulation (QEMU): the same |
| `supercon-linux-armv7` | Linux, 32-bit ARM: ARMv7-A with NEON and hardware floating point | Run under emulation (QEMU): the same. Not yet run on ARM hardware |
| `supercon-android-arm64` | Android, 64-bit ARM | Run under emulation as a Linux program: the same moves and node counts. Not yet run on Android |

"The same moves and node counts" means that 20 fixed searches give, line for line, the output of the build the game campaigns were played with. The builds that have not been run come from the same source through Zig's cross-compiler, and nothing in the engine depends on the operating system beyond input, output, the clock and threads. They should work. If you run one, please say how it went.

**Millennium's Phoenix.** `supercon-linux-armv7` is also packaged for the Phoenix, in the layout its other engines use. It is one static file that needs no library and under 30 MB of memory. It has not yet been run on a Phoenix.

**Windows 7 and 8.** The standard Windows builds need Windows 10 or later, because the Zig standard library they are built on does. The two `windows7` builds are the same engine on a small layer of their own for threads, locks, the clock and input and output, using only what Windows 7 provides. Each has been checked to import nothing that Windows 7 lacks, but neither has yet been run on a Windows 7 machine. Details are in [`docs/UCI.md`](docs/UCI.md#windows-7-build-decision-39).

**Playing strength.** The original was certified at USCF 2018 against people, and stands at about 1800 on the later lists of computer against computer. The rewrite, searching several thousand times as many positions, has not yet been measured against rated engines. Results are very welcome.

## How we know it is faithful

"It looks right" is not evidence. The original ROM runs in a 6502 emulator written for this project, driven through its own keys and board sensors, and what it does is recorded and compared. The emulator itself was checked against MAME on the moves of a test game.

| Compared | Size of the comparison | Result |
|---|---:|---|
| Searches recorded from the ROM: openings, middlegames, endings, castling, promotions, repetitions, the mate with bishop and knight | 105 searches, 2,513,805 moves made | all equal |
| Everything else the ROM does in those games: its checks of the opponent's moves, book moves, the memory it leaves behind | 501 runs; 6 million bytes of memory at 1,550 points | all equal |
| The original's levels and timer, counted cycle by cycle | 24 searches at levels 1 to 8 | all equal |
| The ROM with none of this project's corrections | 17 searches | all equal |
| The fast engine against the reference engine, on generated games | over 1,000,000 searches for each change to the fast engine | no difference |

"Equal" means the same move, the same score, the same line of play, and the same sequence of every move the search made, in order. Beyond that:

- Move generation gives the published perft counts on the six standard test positions.
- All 464 blocks of the hand-written engine have been executed in the comparisons with the reference engine. None is taken on trust.
- 29,620 fast games, at controls from half a second for the whole game upwards, ended with no illegal move, no crash and no stall. Four games were lost on time, all at half a second a game with pondering on a machine that was busy with other work; that is still being looked into.
- A stress harness throws malformed input, extreme positions and every `go` parameter at the engine and checks every move it prints for legality: about 22,000 checks in a run.

## Building from source

The source is here to read and to build. It is Zig 0.17.1, in `src/`, with a comment on every ported routine giving the address of the original code it came from. `zig build -Doptimize=ReleaseFast` builds the engine for your machine, and `zig build release` builds the ten released executables.

This repository holds the engine and nothing else. The disassembly, the emulator, the recordings of the original and the tests that compare the engine with them are kept with the working project, so the other steps named in `build.zig` do not run here. The original ROM images are not published. The engine was developed against the MAME set `supercon` (`novag_8443`, CRC32 `b853cf6e`, and `novag_8442`, CRC32 `c8f82331`). What the engine needs of the ROM is in the source: the opening book and the tables as data, taken from the ROM by program (`src/rom_data.zig`), and the reference engine, which is the ROM's code translated by the lifter (`src/ref/gen_*.zig`).

## Credits and licence

- The **Super Constellation** program is the work of **David Kittinger**, with the chess master **Scott McDonald**. All of the chess in this engine is theirs.
- The machine was made by **Novag Industries Ltd.** of Hong Kong.
- The emulator behind the comparison follows the hardware description in the **MAME** project's Novag Constellation driver.
- The history draws on the Chess Programming Wiki, Mike Watters's chesscomputeruk.com, Hein Veldhuis's archive of period magazines and the other sources listed in [`background/SuperConstellationHistory.md`](background/SuperConstellationHistory.md). The pieces in the diagram are Colin M.L. Burnett's, from python-chess.
- The rewrite is by **Steve Maughan**, 2026. The time manager is taken from his engine Juggernaut, and the method from the sibling projects [Cyrus IS Chess](https://github.com/stevemaughan/Cyrus-IS-Chess) and [MChess Pro 8](https://github.com/stevemaughan/MChess-Pro-8.0-UCI-Compatible).

**Licence.** The rewrite is free for any non-commercial purpose, under the [PolyForm Noncommercial License 1.0.0](LICENSE): © 2026 Steve Maughan. It is based on the Novag Super Constellation program, © 1982 David Kittinger and © 1984 Novag Industries Ltd. The licence covers the rewrite only, and grants no right in the original program or its opening book.

## Feedback

Test results are wanted: tournament and rating-list results, games at longer time controls, and reports from the platforms not yet run, above all from a Phoenix and from real ARM hardware. Bug reports are welcome too, with one request: before reporting weak or strange play, remember that this engine is meant to play exactly as the Super Constellation did. If the original would have played it, it is not a bug.

Please open an issue on this repository.
