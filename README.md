# Zephyr

A chess assistant for the Chess.com iOS app. It sits on top of the game, draws
moves as arrows on the board, and can play for you if you let it.

The engine (Stockfish 19, compiled into the tweak) runs entirely on your
device. Nothing is sent anywhere.

## What it does

- **Arrows** — shows the best move (up to 3 candidates) on the board each turn,
  labeled with eval or win %.
- **Auto Play** — plays the moves for you at whatever pace you set, with random
  jitter so the timing isn't robotic. The move itself is humanized: it never
  plays the engine's #1 choice every single time.
- **Opening Auto** — plays the Catalan for both colors at premove speed
  (~0.1s per move) while the game is still on book. As White you get the
  Catalan; as Black you get the matching solid setups (QGD/Slav vs 1.d4,
  Caro-Kann/Berlin vs 1.e4). The moment the opponent steps off book, the
  engine takes over.
- **Auto Recapture** — if the opponent takes a piece (minor or better), it
  takes back on its own. Never instantly, and sometimes with a little pause,
  so it reads like a human reaction.
- **Flag Mode** — when your clock hits 10 seconds, replies switch to true
  premove speed (~0.1s) with a fast full-strength search.
- **Move Analysis** — grades every move (Brilliant / Great / Book / Best /
  Excellent / Good / Forced / Inaccuracy / Miss / Mistake / Blunder), tracks
  accuracy for the whole game and per phase (opening / middlegame / endgame),
  chess.com-review style.
- Strength dial is **depth 1–20** with approximate CCRL labels. Depth 4 plays
  around 1800; depth 20 is near the engine's ceiling (~3300). Even at 20 it
  stays humanized — the "second best move" dice never fully goes away.

## Install

Jailbroken (rootless): add the repo in Sileo/Zebra, install, respring:

```
https://elicruz50000-stack.github.io/chess-assistant/
```

TrollStore: grab an IPA from the
[releases](https://github.com/elicruz50000-stack/chess-assistant/releases) and
sideload it.

## Using it

Open Chess.com, start a game, tap the floating ♟ button. Long-press it to
pause/resume instantly. The ⚡ preset applies the safe settings in one tap
(depth 8, Auto Play off).

> Heads up: this breaks Chess.com's fair-play policy and can get accounts
> banned. High depth in particular stands out.

## Building

Needs [Theos](https://theos.dev) and the iOS SDK. CI does everything below
automatically.

```bash
git clone --depth 1 --branch sf_19 https://github.com/official-stockfish/Stockfish.git sf
cd sf/src && make net && cd ../..

cd sf/src
SDK=$(xcrun -sdk iphoneos --show-sdk-path)
CXX=$(xcrun -sdk iphoneos -f clang++)
for f in $(find . -name '*.cpp'); do
  $CXX -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
       -std=c++17 -O3 -DNDEBUG -fno-exceptions \
       -DUSE_PTHREADS -DIS_64BIT -DUSE_POPCNT -DUSE_NEON=8 -I. -w \
       -c "$f" -o "$f.o"
done
ar rcs libstockfish.a $(find . -name '*.cpp.o' ! -name 'main.cpp.o')
cd ../..
make package FINALPACKAGE=1
```

## Files

| File | What it is |
|------|-----------|
| `Tweak.xm` | Board/FEN detection, arrows, settings panel, auto play, book |
| `engine.mm` | Stockfish embedded in-process (search, legal moves, evals) |
| `web/` | Landing page |
| `.github/workflows/` | CI: builds the deb + IPA, publishes releases |

## Credits

Original idea by @epicccccc. Engine is
[Stockfish](https://stockfishchess.org) (GPL v3 — this project is licensed the
same because of that linkage).
