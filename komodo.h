#import <Foundation/Foundation.h>
#import "engine.h"

// Komodo / Dragon support. Komodo is closed source, so unlike Stockfish it
// cannot be statically linked — instead we talk UCI to a Dragon/Komodo
// binary the user drops on the device. All of Komodo's official
// personalities are exposed.

#ifdef __cplusplus
extern "C" {
#endif

// Spawn the engine and complete the UCI handshake. Safe to call repeatedly.
void KomodoStart(void);

// YES once the engine binary was found and answered "uciok".
bool KomodoAvailable(void);

// Number of official Komodo personalities (includes Default).
int KomodoPersonalityCount(void);

const char *KomodoPersonalityName(int idx);
const char *KomodoPersonalityDesc(int idx);

// Search one position. `personality` is an index into the table above,
// `elo` (400-3500) is mapped onto the engine's skill levels.
void KomodoGo(const char *fen, int depth, int elo, int personality,
              int multipv, EngineResultBlock done);

#ifdef __cplusplus
}
#endif
