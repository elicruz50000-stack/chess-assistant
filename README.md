# Zephyr

A chess assistant for the Chess.com iOS app. It sits on top of the game and
draws the best move as an arrow on the board.

The engine (Stockfish 19, compiled into the tweak) runs entirely on your
device. Nothing is sent anywhere.

## What it does

- **Arrows** — one arrow per turn: the engine's top choice (after humanizing),
  labeled with eval or win %. No second/third arrows, no move playing — you
  make every move yourself.
- **Komodo mode** — optional. Flip on "Use Komodo · Positional" and Zephyr
  hands the position to a Komodo/Dragon binary running as its own process
  (drop the binary in the app's files, or at
  `/var/jb/Library/Application Support/Chess/komodo`). Personality is locked
  to Positional. Missing binary = falls back to Stockfish.
- **Move Analysis** — grades every move you play (Brilliant / Great / Book /
  Best / Excellent / Good / Forced / Inaccuracy / Miss / Mistake / Blunder),
  tracks accuracy for the whole game and per phase (opening / middlegame /
  endgame). Grading uses two full-strength engine searches per move — the
  position before your move and after — so the number is honest. "Book" is
  detected against the Catalan repertoire.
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
(depth 8, arrows only).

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
| `Tweak.xm` | Board/FEN detection, arrows, settings panel, book grading, accuracy review |
| `engine.mm` | Stockfish embedded in-process (search, legal moves, evals) |
| `web/` | Landing page |
| `.github/workflows/` | CI: builds the deb + IPA, publishes releases |

## Credits

Original idea by @epicccccc. Engine is
[Stockfish](https://stockfishchess.org) (GPL v3 — this project is licensed the
same because of that linkage). The optional Komodo mode talks to the
commercial [Komodo](https://komodochess.com)/Dragon binary if you own one and
place it on the device.
