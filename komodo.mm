#import "komodo.h"

// Komodo / Dragon engine bridge.
//
// Komodo is closed source, so we cannot embed it the way Stockfish is
// embedded. Instead we spawn a Dragon/Komodo binary as a UCI subprocess
// (pipes on stdin/stdout) and drive it like any GUI would: set the
// Personality and Skill Level options, "position fen", "go depth N",
// parse "info" lines and complete on "bestmove".
//
// Personality table: the eight official ones from Komodo 13.2+ / Dragon —
// Default, Aggressive, Defensive, Active, Positional, Endgame, Beginner,
// Human.

#include <spawn.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/stat.h>

#include <atomic>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <functional>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>

extern "C" {

// internal hooks used by the reader thread (defined further below)
void komodoHandleLine(const std::string &ln);
void komodoAbortPending(void);

// ---------------------------------------------------------------------------
// Personalities (Komodo 13.2+ / Dragon readme order)
// ---------------------------------------------------------------------------

static const char *kPersNames[] = {
    "Default", "Aggressive", "Defensive", "Active",
    "Positional", "Endgame", "Beginner", "Human",
};
static const char *kPersDescs[] = {
    "Full-strength Komodo, full control over Contempt",
    "Relentless attacks, active pieces, queen-biased",
    "King safety and solid positions above all",
    "Open positions and well-placed pieces",
    "Solid maneuvering, prefers closed positions",
    "Steers toward a decisive endgame",
    "Shallow grasp of fundamentals, check-and-capture play",
    "Optimized to play like (and beat) strong human players",
};

int KomodoPersonalityCount(void) {
    return (int)(sizeof(kPersNames) / sizeof(kPersNames[0]));
}

const char *KomodoPersonalityName(int idx) {
    if (idx < 0 || idx >= KomodoPersonalityCount()) return kPersNames[0];
    return kPersNames[idx];
}

const char *KomodoPersonalityDesc(int idx) {
    if (idx < 0 || idx >= KomodoPersonalityCount()) return kPersDescs[0];
    return kPersDescs[idx];
}

// ---------------------------------------------------------------------------
// Process plumbing
// ---------------------------------------------------------------------------

static std::atomic<bool> gSpawned{false};
static std::atomic<bool> gReady{false};
static std::atomic<bool> gDead{false};
static std::atomic<pid_t> gPid{-1};
static std::atomic<int>   gWriteFd{-1};


static NSArray<NSString *> *komodoCandidatePaths(void) {
    NSMutableArray *c = [NSMutableArray array];
    // the hosting app's own container works even inside the sandbox
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (docs) [c addObject:[docs stringByAppendingPathComponent:@"komodo"]];
    [c addObjectsFromArray:@[
        @"/var/jb/Library/Application Support/Chess/komodo",
        @"/var/jb/Library/Application Support/Chess/dragon",
        @"/var/jb/usr/bin/komodo",
        @"/var/jb/usr/bin/dragon",
        @"/usr/bin/komodo",
        @"/usr/bin/dragon",
        @"/var/mobile/Library/Application Support/Chess/komodo",
    ]];
    // resolve the real jailbreak root via /private/preboot if /var/jb is
    // unreadable from the app sandbox
    @try {
        NSArray *uuids = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/private/preboot" error:nil];
        for (NSString *uuid in uuids) {
            NSString *base = [@"/private/preboot/" stringByAppendingString:uuid];
            NSArray *subs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:nil];
            for (NSString *s in subs) {
                if (![s hasPrefix:@"jb-"]) continue;
                NSString *lib = [[base stringByAppendingPathComponent:s]
                                 stringByAppendingPathComponent:@"Library/Application Support/Chess"];
                [c addObject:[lib stringByAppendingPathComponent:@"komodo"]];
                [c addObject:[lib stringByAppendingPathComponent:@"dragon"]];
            }
        }
    } @catch (NSException *e) {}
    return c;
}

static bool spawnEngine(NSString *path) {
    const char *bin = path.fileSystemRepresentation;

    // make sure it is executable (Filza drops are often not)
    @try {
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if (attrs) {
            unsigned short m = [attrs filePosixPermissions] & 07777;
            if (!(m & 0111)) chmod(bin, m | 0755);
        }
    } @catch (NSException *e) {}

    int inPipe[2] = {-1, -1}, outPipe[2] = {-1, -1};
    if (pipe(inPipe) != 0) return false;
    if (pipe(outPipe) != 0) { close(inPipe[0]); close(inPipe[1]); return false; }

    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addclose(&fa, inPipe[1]);
    posix_spawn_file_actions_addclose(&fa, outPipe[0]);
    posix_spawn_file_actions_adddup2(&fa, inPipe[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&fa, outPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addclose(&fa, inPipe[0]);
    posix_spawn_file_actions_addclose(&fa, outPipe[1]);

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);

    char *const argv[] = { (char *)bin, nullptr };
    extern char **environ;
    pid_t pid = -1;
    int rc = posix_spawn(&pid, bin, &fa, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&fa);

    close(inPipe[0]);
    close(outPipe[1]);

    if (rc != 0) {
        close(inPipe[1]);
        close(outPipe[0]);
        return false;
    }

    gPid.store(pid);
    gWriteFd.store(inPipe[1]);
    gSpawned.store(true);

    // reader keeps gReadFd via a small thread on the read end
    int readFd = outPipe[0];
    std::thread([readFd] {
        std::string line;
        char buf[4096];
        ssize_t n;
        while ((n = read(readFd, buf, sizeof(buf))) > 0) {
            for (ssize_t i = 0; i < n; i++) {
                if (buf[i] == '\n') {
                    if (!line.empty()) komodoHandleLine(line);
                    line.clear();
                } else {
                    line.push_back(buf[i]);
                }
            }
        }
        // EOF: engine died or was closed
        gDead.store(true);
        gReady.store(false);
        komodoAbortPending();
        close(readFd);
    }).detach();

    return true;
}

// ---------------------------------------------------------------------------
// UCI state machine
// ---------------------------------------------------------------------------

#define K_MAXPV 8
struct KCand { std::string move; bool hasScore = false; bool isMate = false; int score = 0; bool filled = false; };
struct KReq  { std::string fen; int depth; int elo; int personality; int multipv; EngineResultBlock cb; };

static std::mutex        gKMutex;
static std::deque<KReq>  gKQueue;
static bool              gKBusy = false;
static EngineResultBlock gKPending = nil;
static KCand             gKCand[K_MAXPV + 1];
static int               gKWantPV = 1;

static int gCurSkill = -1, gCurPers = -1, gCurPV = -1;
static bool gOptSkill = false;   // engine advertises "Skill Level"
static bool gOptPersonality = false; // engine advertises "Personality"
static bool gOptProbed = false;

static void sendLine(const std::string &s) {
    int fd = gWriteFd.load();
    if (fd < 0) return;
    std::string out = s;
    out.push_back('\n');
    (void)!write(fd, out.data(), out.size());
}

static void resetKCands() {
    for (int i = 0; i <= K_MAXPV; i++) gKCand[i] = KCand();
}

static void probeOptions_locked(const std::string &ln) {
    // "option name Personality type enum var Default var Aggressive ..."
    size_t p = ln.find("option name ");
    if (p == std::string::npos) return;
    std::string rest = ln.substr(p + 12);
    size_t typeP = rest.find(" type ");
    if (typeP == std::string::npos) return;
    std::string name = rest.substr(0, typeP);
    if (name == "Skill Level")     gOptSkill = true;
    if (name == "Personality")     gOptPersonality = true;
}

static void applyOptions_locked(int elo, int personality, int multipv) {
    int skill = (int)lround((elo - 400) * 24.0 / 3100.0);
    if (skill < 0) skill = 0;
    if (skill > 24) skill = 24;
    if (!gOptSkill) skill = -1; // full strength only option left

    if (skill != gCurSkill && skill >= 0) {
        gCurSkill = skill;
        sendLine("setoption name Skill Level value " + std::to_string(skill));
    }
    if (gOptPersonality && personality != gCurPers) {
        gCurPers = personality;
        if (personality > 0)
            sendLine(std::string("setoption name Personality value ") + KomodoPersonalityName(personality));
        else
            sendLine("setoption name Personality value Default");
    }
    if (multipv != gCurPV) {
        gCurPV = multipv;
        sendLine("setoption name MultiPV value " + std::to_string(multipv));
    }
}

static void startNext_locked() {
    if (gKBusy || gKQueue.empty()) return;
    KReq r = gKQueue.front(); gKQueue.pop_front();
    gKBusy = true;
    gKPending = r.cb;
    gKWantPV = r.multipv;
    resetKCands();
    applyOptions_locked(r.elo, r.personality, r.multipv);
    sendLine("position fen " + r.fen);
    sendLine("go depth " + std::to_string(r.depth));
}

void komodoHandleLine(const std::string &ln) {
    if (ln.compare(0, 6, "uciok") == 0) {
        gOptProbed = true; // probe happened during option lines
        gReady.store(true);
        std::lock_guard<std::mutex> lk(gKMutex);
        startNext_locked();
        return;
    }

    if (ln.compare(0, 12, "option name ") == 0) {
        std::lock_guard<std::mutex> lk(gKMutex);
        probeOptions_locked(ln);
        return;
    }

    if (ln.compare(0, 5, "info ") == 0) {
        size_t pvp = ln.find(" pv ");
        if (pvp == std::string::npos) return;
        int idx = 1;
        size_t mp = ln.find(" multipv ");
        if (mp != std::string::npos) { std::istringstream is(ln.substr(mp + 9)); is >> idx; }
        if (idx < 1 || idx > K_MAXPV) return;

        std::string firstMove;
        { std::istringstream is(ln.substr(pvp + 4)); is >> firstMove; }
        if (firstMove.empty()) return;

        KCand &c = gKCand[idx];
        c.move = firstMove; c.filled = true;
        size_t sp = ln.find(" score ");
        if (sp != std::string::npos) {
            std::istringstream is(ln.substr(sp + 7));
            std::string kind; int val = 0;
            if (is >> kind >> val) {
                if (kind == "cp")        { c.hasScore = true; c.isMate = false; c.score = val; }
                else if (kind == "mate") { c.hasScore = true; c.isMate = true;  c.score = val; }
            }
        }
        return;
    }

    if (ln.compare(0, 9, "bestmove ") == 0) {
        std::string bm;
        { std::istringstream is(ln.substr(9)); is >> bm; }

        EngineResultBlock cb = nil;
        EngineLine out[K_MAXPV];
        int count = 0;
        {
            std::lock_guard<std::mutex> lk(gKMutex);
            cb = gKPending; gKPending = nil;
            gKBusy = false;
            for (int i = 1; i <= gKWantPV && i <= K_MAXPV; i++) {
                if (!gKCand[i].filled) break;
                EngineLine &l = out[count];
                strncpy(l.move, gKCand[i].move.c_str(), sizeof(l.move) - 1);
                l.move[sizeof(l.move) - 1] = '\0';
                l.hasScore = gKCand[i].hasScore; l.isMate = gKCand[i].isMate; l.score = gKCand[i].score;
                count++;
            }
            if (count == 0) {
                EngineLine &l = out[0];
                strncpy(l.move, bm.c_str(), sizeof(l.move) - 1);
                l.move[sizeof(l.move) - 1] = '\0';
                l.hasScore = false; l.isMate = false; l.score = 0;
                count = 1;
            }
            startNext_locked();
        }
        if (cb) cb(out, count);
    }
}

void komodoAbortPending(void) {
    EngineResultBlock cb = nil;
    {
        std::lock_guard<std::mutex> lk(gKMutex);
        cb = gKPending; gKPending = nil;
        gKBusy = false;
        // drop queued work — the engine is gone
        gKQueue.clear();
    }
    if (cb) {
        EngineLine l; memset(&l, 0, sizeof(l));
        strcpy(l.move, "(none)");
        cb(&l, 0);
    }
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

void KomodoStart(void) {
    static std::atomic<bool> sInFlight{false};
    if (gSpawned.load()) return;
    bool exp = false;
    if (!sInFlight.compare_exchange_strong(exp, true)) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        for (NSString *path in komodoCandidatePaths()) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) continue;
            if (spawnEngine(path)) {
                sendLine("uci");
                break;
            }
        }
        sInFlight.store(false);
    });
}

bool KomodoAvailable(void) {
    return gReady.load() && !gDead.load();
}

void KomodoGo(const char *fen, int depth, int elo, int personality,
              int multipv, EngineResultBlock done) {
    KomodoStart();
    if (multipv < 1) multipv = 1; if (multipv > K_MAXPV) multipv = K_MAXPV;
    if (personality < 0 || personality >= KomodoPersonalityCount()) personality = 0;

    std::lock_guard<std::mutex> lk(gKMutex);
    while (gKQueue.size() >= 4) gKQueue.pop_front();
    gKQueue.push_back(KReq{ std::string(fen ? fen : ""), depth, elo, personality, multipv, [done copy] });
    if (gReady.load()) startNext_locked();
}

} // extern "C"
