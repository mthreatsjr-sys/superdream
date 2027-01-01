#ifndef BATTLE_READER_H
#define BATTLE_READER_H

#include <stdbool.h>
#include <stdint.h>
#include "BattlePalace.h"
#include "BattlePike.h"
#include "IslandEvents.h"
#include "TrainerHill.h"
#include "BattlePyramid.h"
#include "FallarborTent.h"

// BPEE, on the game thread after each frame. All indices are zero based.
// No pointers into the core, mutable decoder state, or input injection.
enum { BattleSides = 2, BattleSlots = 6, BattleMaxBattlers = 4, BattleMoves = 4 };
// Exact local battle types. Never admit an arbitrary multi or link battle.
// The legendary single at Sky Pillar also uses the wild command,
// inventory, capture and nickname scripts.
enum { BattleRecorded = 0x01000000 };
enum {
  BattleSafari = 0x84,
  BattleRoamerWild = 0x404,
  BattleSummitWild = 0x40002004
};
static inline bool battleSafariMap(int origin) {
  return (origin & 255) == 26 &&
         ((unsigned)origin <= 0x031a || origin == 0x0c1a || origin == 0x0d1a);
}
// English Emerald's three sealed chambers and two weather caves. A room's
// waitstate and loaded events identify the encounter before the opposing
// battler exists. Never infer an opponent from the legendary bit alone.
enum {
  BattleGolemWild = 0x6004,
  BattleStormWild = 0x20002004,
  BattleDroughtWild = 0x10002004
};
typedef struct {
  unsigned location, events, wait, flags, species;
} CaveFight;
static inline const CaveFight *caveEncounter(const GameReadPort *c) {
  static const CaveFight rooms[] = {
      {0x0618, 0x085343a8, 0x0822da1b, BattleGolemWild, 401},
      {0x4318, 0x08536cc8, 0x08238f71, BattleGolemWild, 402},
      {0x4418, 0x08536d30, 0x08239073, BattleGolemWild, 403},
      {0x6718, 0x08537818, 0x0823b04c, BattleStormWild, 404},
      {0x6918, 0x08537880, 0x0823b11d, BattleDroughtWild, 405},
  };
  if (!c || !c->advanced || c->crc32 != 0x1f1c08fb)
    return 0;
  unsigned save = c->word(0x03005d8c);
  if (save < 0x02000000 || save > 0x0203fffa || (save & 3))
    return 0;
  unsigned map = c->half(save + 4), events = c->word(0x0203731c);
  for (unsigned i = 0; i < sizeof rooms / sizeof *rooms; ++i)
    if (map == rooms[i].location && events == rooms[i].events)
      return &rooms[i];
  return 0;
}

static inline bool caveScript(const GameReadPort *c, unsigned pc) {
  const CaveFight *room = caveEncounter(c);
  if (!room)
    return false;
  // Suspended script instructions during a statue's cry or the weather
  // guardian's approach. Do not absorb an arbitrary menu lock in the room.
  unsigned back = room->wait - pc;
  if (room->flags == BattleGolemWild)
    return back == 24 || back == 22 || back == 14 || back == 13 || back == 7;
  return back == 28 || back == 27 || back == 19 || back == 18 || back == 7;
}

static inline unsigned caveOpponent(const GameReadPort *c, unsigned flags) {
  const CaveFight *room = caveEncounter(c);
  if (!room || room->flags != flags || room->wait != c->word(0x03000e48))
    return 0;
  return room->species;
}

unsigned roamingOpponent(const GameReadPort *c);

static inline bool battleWildSingle(uint32_t flags) {
  if (flags == BattleRoamerWild) {
    GameReadPort c;
    if (!gameReadPort(&c))
      return false;
    unsigned species = roamingOpponent(&c);
    return species && c.half(0x020240dc) == species;
  }
  if (flags == BattleGolemWild || flags == BattleStormWild ||
      flags == BattleDroughtWild) {
    GameReadPort c;
    if (!gameReadPort(&c))
      return false;
    unsigned species = caveOpponent(&c, flags);
    return species && c.half(0x020240dc) == species;
  }
  return flags == 4 || flags == BattleSummitWild ||
         (flags == IslandWild && islandBattle());
}
// Saving Birch from the Zigzagoon. Its party and bag work as in any other single.
enum { BattleRescue = 0x14 };
static inline bool battlePlainSingle(uint32_t flags) {
  return battleWildSingle(flags) || flags == 12 || flags == BattleRescue;
}
enum { BattleArenaSingle = 0x4000c, BattleArenaRoom = 0x1e1a };
static inline bool battleArenaRoster(unsigned flags, int origin, unsigned id,
                                     unsigned count) {
  if (flags != BattleArenaSingle || count != 3)
    return false;
  if (origin == FallarborRing)
    return id < FallarborCount;
  return origin == BattleArenaRoom && (id < 300 || id == 1022);
}
typedef struct {
  float fall[2];
  bool visible, verdict;
  int rows, points[3], total[2];
  char categories[3][12];
} ArenaJudgment;

// Local Tower multi uses the same paired controls as the Space Center,
// with two occupied slots in each trainer's half. Factory singles share
// a flag with Slateport, so require both the actual room and roster.
enum {
  BattleTowerDouble = 0x10d,
  BattleDomeDouble = 0x1000d,
  BattleFactoryDouble = 0x8000d,
  BattleTowerMulti = 0x40814d,
  BattleTowerMultiRoom = 0x111a,
  BattleDomeSingle = 0x1000c,
  BattleDomeRoom = 0x151a,
  BattleFactorySingle = 0x8000c,
  BattleFactoryRoom = 0x211a,
  BattleTowerRoom = 0x081a
};
static inline bool challengeDouble(unsigned flags) {
  return flags == BattleTowerDouble || flags == BattleDomeDouble ||
         flags == BattleFactoryDouble;
}
static inline bool challengeRoster(const GameReadPort *c, unsigned flags,
                                   int map, unsigned id, unsigned size) {
  unsigned save = c->word(0x03005d8c);
  if (c->crc32 != 0x1f1c08fb || (save & 3) || save < 0x02000000 ||
      save > 0x02040000 - 0x153c || c->half(save + 4) != (unsigned)map ||
      c->word(FacilityTrainerPool) != 0x085d5acc ||
      c->word(0x0203bc8c) != 0x085d97bc)
    return false;
  unsigned mode = c->half(save + 0x1538), facility = c->half(save + 0x153a);
  if (flags == BattleTowerMulti) {
    unsigned b = c->half(0x02038bcc), p = c->half(0x02038bce);
    return map == BattleTowerMultiRoom && !facility && mode == 2 &&
           (size == 2 || size == 3) && id < 300 && b < 300 && p < 300 &&
           id != b && id != p && b != p;
  }
  if (challengeDouble(flags)) {
    if (mode != 1 || id >= 300)
      return false;
    // Both leads have the same owner here, unlike a local Multi team.
    return (flags == BattleTowerDouble && map == BattleTowerRoom && !facility &&
            size == 4) ||
           (flags == BattleDomeDouble && map == BattleDomeRoom &&
            facility == 1 && size == 2) ||
           (flags == BattleFactoryDouble && map == BattleFactoryRoom &&
            facility == 4 && size == 3);
  }
  if (mode || (id >= 300 && id != 1022))
    return false;
  return (flags == BattleDomeSingle && map == BattleDomeRoom && facility == 1 &&
          size == 2) ||
         (flags == BattleFactorySingle && map == BattleFactoryRoom &&
          facility == 4 && size == 3);
}

// Tower singles. The Salon Maiden uses the Brain sentinel, never a row
// in the regular pool. Mixed records and apprentices use separate tables.
enum { BattleTowerSingle = 0x010c };
static inline bool battleTowerRoster(unsigned flags, int origin, unsigned id, unsigned count) {
  return flags == BattleTowerSingle && origin == BattleTowerRoom &&
         (id < 300 || id == 1022) && count == 3;
}
static inline bool battleHillFloor(int map) {
  return (map & 255) == 26 && map >= 0x3d1a && map <= 0x401a;
}
enum { BattleHillSingle = 0x0400000c, BattleHillPair = 0x0400800d };
static inline bool battleHillMenu(const GameReadPort *c, unsigned flags) {
  if (flags != BattleHillSingle && flags != BattleHillPair)
    return false;
  unsigned save = c->word(0x03005d8c);
  unsigned lead = c->half(0x02038bca);
  if (!hillTrainerRecord(c, save, lead))
    return false;
  if (flags == BattleHillSingle)
    return true;
  unsigned second = c->half(0x02038bcc);
  return lead != second && hillTrainerRecord(c, save, second);
}
enum { BattleTrainerDouble = 0x0d, BattleTwoTrainers = 0x800d, BattleStevenTeam = 0x40804d };
enum {
    BattleNoCursor, BattleActionCursor, BattleMoveCursor, BattleTargetCursor,
    BattleYesNoCursor
};
enum {
    BattleOngoing, BattleWon, BattleLost, BattleDrew, BattleRan,
    BattleTeleported, BattleFoeFled, BattleCaught, BattleNoBalls,
    BattleForfeited, BattleFoeTeleported
};
// Emerald controller IDs, distinct from menu ownership and animation IDs.
enum {
    BattleIdle = -1, BattleLoadMon = 4, BattleSwitchIn = 5, BattleReturn = 6,
    BattleTrainerIntro = 7, BattleTrainerIn = 8, BattleTrainerOut = 9,
    BattleFaintAnimation = 10, BattleThrowBall = 13, BattleAnimateMove = 15,
    BattlePrint = 16, BattlePrintSelection = 17, BattleChooseAction = 18,
    BattleChooseYesNo = 19, BattleChooseMove = 20, BattleChooseItem = 21,
    BattleChooseParty = 22, BattleHealthBar = 24, BattleExpBar = 25,
    BattleStatusIcon = 26, BattleStatusAnimation = 27, BattleHitAnimation = 41,
    BattleThrowMon = 47, BattlePartySummary = 48, BattleAnimation = 52,
    BattleStandby = 53
};

typedef struct {
    int id, pp, maxPP, type, power, accuracy, effect, target; // base ROM move data
    char name[24];
} BattleMove;

typedef struct {
    int species, national, level, hp, maxHP, item;
    uint32_t personality, trainerID, experience, status; // status1, including sleep/toxic counters
    char name[32], nickname[32];
    BattleMove moves[BattleMoves]; // id 0 is an empty slot
} BattleMon;

typedef struct {
    int count; // occupied records, including fainted members. Empty slots have species 0.
    BattleMon slots[BattleSlots]; // party records can lag the live battle copies
    uint16_t conditions;
} BattleParty;

typedef struct {
    int id, trainerClass, portrait, partySize;
    bool female;
    char name[32], className[32];
} BattleTrainer;

typedef struct {
    int slot, step; // slot -1 outside the level-up box
    bool ready;     // steps 6 (gains) and 8 (totals) accept a key
    uint16_t before[6], after[6]; // Max HP, Atk, Def, Spe, SpA, SpD
} BattleLevelBox;

typedef struct {
    int position, side, slot, partyIndex; // slot owns mon, partyIndex may already point at its replacement
    bool absent;
    uint8_t visualForm;   // displayed Castform index on the battler, never a party slot
    int copiedSpecies;    // live Transform graphic, 0 while using the original
                          // body
    uint8_t forecastTick; // 1...90, sprite swap between 45 and 46
    bool substituteShown;
    bool fieldAnimation;  // weather belongs to the field, not the lead
    BattleMon mon;
    int ability, type1, type2;
    uint8_t stages[8]; // HP, Atk, Def, Spe, SpA, SpD, accuracy, evasion. Neutral = 6.
    uint32_t status2, status3;
    uint32_t controller; // live function pointer value, for diagnostics only
    int command;         // BattleIdle unless this battler's execution bit is set
    int stringID;        // -1 except during print commands
    int animation, argument; // move ID or animation ID, turn or animation argument
    int barDamage;       // signed health bar request, positive for damage. HP is authoritative.
    int shownHP;         // where the moving health bar stands now, -1 while it is at rest
    bool sparkling; // the cartridge's own rare-colour animation is running on
                    // this battler
} BattleBattler;

// The move offer can be written before its corresponding party record.
typedef struct {
  uint32_t frame, flags;
  int owner, from, to;
  uint16_t moves[BattleMoves];
  bool active;
} BattleReorder;

uint32_t battleReorderWrite(const BattleReorder *previous);

typedef struct {
  bool valid, trainer, rescue, canStopRecord;
  bool captureReturn; // registration portrait still displayed in battle
  uint8_t sunTick;    // 1...128 while the opening sun layer is scrolling
  uint8_t sandTick;   // 1...157 through dust buildup, crosswind and release
  uint8_t rainTick; // 1...59 while the field's opening shower is falling
  uint32_t frame, flags, mainFunction, executing;
  int terrain, outcome;
  BattleTrainer
      opponent; // zero for wild encounters, even after a trainer battle
  // With two enemies, 1 uses opponent's slots 0..2 and 3 uses opponentB's
  // 3..5, without packing gaps. Only the Space Center splits the near side.
  BattleTrainer opponentB;
  BattleTrainer partner; // Steven's special ID or the Frontier partner pool ID
  BattleLevelBox levelBox;
  BattleParty
      parties[BattleSides]; // near, far (physical records, not party menu rows)
  int count;
  BattleBattler battlers[BattleMaxBattlers]; // by battler ID
  // Script registers can persist through menus. Use events to start actions.
  int attacker, target, move, chosenMove, resultFlags, criticalMultiplier;
  uint32_t hitMarker, script;
  int opcode, waitElapsed,
      waitDuration; // -1 opcode outside a running battle script
  int menu, owner,
      cursor;   // owner is battler ID or -1 for script/no menu. No cursor = -1.
  int damage;   // of the running move, final from the start of its animation.
                // Negative heals.
  BattleReorder
      reorder;  // moveSlot is the held move, cursor is its new destination
  int moveSlot; // move index in move/target menus, otherwise -1. Target cursor
                // is a battler ID.
  int printerOwner, printerStep,
      textOffset; // -1 owner outside a live print command
  bool printing,
      waiting; // waiting for a key to advance text, distinct from a timed wait
  int textLength; // of the whole message in the printer's units, to time its
                  // end. Never its letters.
  char text[512]; // UTF-8 visible page, never the unprinted tail or PP/type
                  // scratch text
  int origin;     // SaveBlock1 map ID, recorded facility court, or -1
  ArenaJudgment judgment;
  int safariBalls;
  int item; // last item used in this battle, 1...12 for the kinds of ball
  char safariActions[4][16]; // only on the live Safari action cursor
} BattleFrame;

// A cursor can be live for several VBlanks inside one controller call.
// The execution mask even clears between controllers. Delay only queued
// action taps until the local AI positions report selectionDone.
static inline bool battleChoosingOrders(unsigned alive) {
  const GameReadPort *c = gameReadFrame();
  if (!c || c->word(0x03005d04) != 0x0803be75)
    return false;
  unsigned flags = c->word(0x02022fec);
  if (flags != BattleTowerMulti && flags != BattlePalaceDouble &&
      flags != BattleHillPair && flags != BattleDomeSingle &&
      flags != BattleFactorySingle && flags != BattleTowerSingle &&
      flags != BattleArenaSingle && flags != BattlePalaceSingle &&
      !pyramidBattle(flags) && !challengeDouble(flags))
    return false;
  return ((alive & 2) && c->byte(0x02024333) != 5) ||
         (flags == BattleTowerMulti && (alive & 4) &&
          c->byte(0x02024334) != 5) ||
         ((alive & 8) && c->byte(0x02024335) != 5);
}

static inline bool battleSplitSide(uint32_t flags, int side) {
  return flags == BattleStevenTeam ||
         (flags & ~BattleRecorded) == BattleTowerMulti ||
         (side == 1 && (flags == BattleTwoTrainers || flags == PikePair ||
                        flags == BattleHillPair));
}

static inline bool battlePlayerControls(const BattleFrame *f, int id) {
  return !(f->flags & BattleRecorded) && id >= 0 && id < f->count &&
         (id == 0 || (id == 2 && !battleSplitSide(f->flags, 0)));
}

// Physical party indices are shared by battle copies, switch requests and events.
static inline bool battleOwnsSlot(const BattleFrame *f, int id, int slot) {
    if (id < 0 || id >= f->count || slot < 0 || slot >= BattleSlots) return false;
    if (battleSplitSide(f->flags, id & 1) && id/2 != slot/(BattleSlots/2)) return false;
    return f->parties[id & 1].slots[slot].species != 0;
}

// False clears the output and means use original video. The parent profile
// still owns game selection, asset coverage and the existing rescue presentation.
bool battleRead(BattleFrame *out);
// Resolve a called technique that is absent from all four live move slots.
bool battleReadMove(int id, BattleMove *out);
// Physical player party slot, including the pre-battle partner roster.
bool battleReadPartySlot(unsigned slot, BattleMon *out);
// Reader for asset hints during RegionBattleLoad only, not a live battler.
bool battleLeadHint(unsigned side, BattleMon *out);
// A capture belongs to the wild party record even after Transform.
unsigned battleCaughtSpecies(const GameReadPort *c);
// True only while the first fight's main callback still owns the display.
bool rescueResultActive(void);

// Compare consecutive successful reads, clearing the baseline after a restore,
// fallback or session change. Repeated/skipped frames emit nothing. No history
// is retained here. Within a frame events are ordered by battler, then UI/result.
enum {
    BattleEventCommand, BattleEventMove, BattleEventSwitch, BattleEventHP,
    BattleEventFaint, BattleEventStatus, BattleEventStages, BattleEventMoves,
    BattleEventLevel, BattleEventMenu, BattleEventCursor, BattleEventWait, BattleEventOutcome
};
typedef struct {
    int kind, battler, target, value, previous;
} BattleEvent;
// Command carries the controller ID (payload in battlers[battler]). Move is
// the announcement, with move ID, attacker and target. HP, level, switch slot,
// menu and outcome carry new and old values. Status, stages and moves signal
// changes to the corresponding records. -1 denotes no battler/target.
enum { BattleMaxEvents = BattleMaxBattlers * 8 + 3 };
int battleEvents(const BattleFrame *before, const BattleFrame *now,
                 BattleEvent out[BattleMaxEvents]);
#endif
