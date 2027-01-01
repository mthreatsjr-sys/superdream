#include "GameRead.h"
#include "Game.h"
#include "PartyName.h"
#include "PartyRoster.h"
#include "PartyMovePicker.h"
#include "PartyPartner.h"
#include "TowerMultiParty.h"
#include "SizeJudge.h"
#include "NameRater.h"
#include "StartReturn.h"
#include "BagIcon.h"
#include "BagText.h"
#include "MailText.h"

static unsigned byte(const GameReadPort *c, unsigned a) { return c->byte(a); }
static unsigned half(const GameReadPort *c, unsigned a) { return c->half(a); }
static unsigned word(const GameReadPort *c, unsigned a) { return c->word(a); }
static bool ram(unsigned p, unsigned size) {
  return !(p & 3) && p >= 0x02000000 && p <= 0x02040000 - size;
}

enum {
  partyCount = 0x020244e9,
  partyBase = 0x020244ec,
  menu = 0x0203cec4,
  boxes = 0x0203cedc,
  actionTable = 0x08615c08,
  callback = 0x030022c4,
  task = 0x03005e00,
  selection = 0x0203cd90,
  printer = 0x020201b0 + 6 * 36,
  text = 0x02021fc4,
  partyScreen = 0x081b01b1,
  field = 0x08086195,
  returnBag = 0x081b6255,
  returnScript = 0x081b9391,
  returnBattle = 0x08059d41,
  battleScreen = 0x08038421,
  openUse = 0x081b617d,
  loadParty = 0x081b01e1,
  openSummary = 0x081b3829,
  loadSummary = 0x081bfae5,
  returnSummary = 0x081b3895,
  lastViewed = 0x0203cf20,
  switchMessage = 0x081b1c1d,
  handleRoster = 0x081b1371,
  handleActions = 0x081b3731,
  reopen = 0x081b36fd,
  swapSlots = 0x081b3d49,
  finishSwap = 0x081b3e61,
  fade = 0x081b12f9,
  give = 0x081b42d1,
  replace = 0x081b4351,
  receipt = 0x081b469d,
  bag = 0x0203ce54,
  pockets = 0x02039dd8,
  items = 0x085839a0,
  choose = 0x081abd29,
  flip = 0x081ac10d,
  exitBag = 0x081ab931
};

// Extra presentation data is private to PartyMenu.swift. The shared Game.h
// roster, action IDs and paired replacement entry points remain unchanged.
#define PARTY_SWIFT __attribute__((swiftcall))
enum {
  hidden,
  browsing,
  printing,
  waiting,
  question,
  changing,
  readingMail,
  arriving,
  choosingMove,
  targetingHP,
  donatingHP,
  receivingHP
};

static bool dayCareRoster(const GameReadPort *c) {
  if (word(c, menu + 4) != returnScript || byte(c, menu + 12) != 6)
    return false;
  unsigned save = word(c, 0x03005d8c);
  return ram(save, 0x4000) && half(c, save + 4) == 0x16;
}

static bool giftBag(const GameReadPort *c) {
  return word(c, callback) == 0x081aad5d && word(c, bag + 4) == 0x081b41f1 &&
         byte(c, bag + 8) == 2;
}

// These loaders free the old windows before constructing the next list.
// Keep the previous artwork with input disabled, never read a freed list.
static bool giftLoading(const GameReadPort *c, unsigned cb) {
  if (cb == 0x081b41c5)
    return word(c, menu + 4) == field && word(c, task) == fade;
  if (cb != 0x081aad8d && cb != 0x081b41f1 && cb != 0x081b01e1)
    return false;
  return word(c, bag + 4) == 0x081b41f1 && byte(c, bag + 8) == 2 &&
         word(c, menu + 4) == field && !byte(c, menu + 12);
}

static unsigned letter(const GameReadPort *c) {
  if (word(c, callback) != 0x08121c65)
    return 0;
  unsigned p = word(c, 0x0203a134);
  return ram(p, 0x22c) && word(c, p + 0x20c) == 0x081b4ae1 ? p : 0;
}

static bool fromBag(const GameReadPort *c) {
  // Give and Use share their return callback with the move teaching UI.
  // The latter owns TM/HM compatibility and all move replacement prompts.
  unsigned mode = byte(c, menu + 15), id = half(c, bag + 40);
  if (word(c, bag + 4) != field || byte(c, bag + 8) || !id || id >= 377 ||
      byte(c, bag + 9) >= 5 ||
      byte(c, items + 44 * id + 26) != 1 + byte(c, bag + 9))
    return false;
  if (mode == 5)
    return half(c, menu + 16) == id;
  return mode == 3 && (id < 289 || id > 346);
}

// Field PP restoratives use a different Bag handler from HP medicine.
// At openUse the previous Party menu fields may still be stale.
static bool openingPPItem(const GameReadPort *c, unsigned cb) {
  if ((cb != openUse && cb != loadParty) || c->crc32 != 0x1f1c08fb ||
      word(c, bag + 4) != field || byte(c, bag + 8) || byte(c, bag + 9))
    return false;
  unsigned id = half(c, bag + 40);
  if (!id || id >= 377 || word(c, items + 44 * id + 28) != 0x080fdef5)
    return false;
  return cb == openUse || (word(c, menu + 4) == returnBag &&
                           !byte(c, menu + 12) && byte(c, menu + 15) == 3);
}

// During a battle switch the party windows don't exist for two stretches:
// from the controller's request until the sprites load, then while battle
// rebuilds. Follow the one pending player command, not stale menu pointers.
enum Picker { noPicker, openingPicker, livePicker, closingPicker };
static enum Picker battlePicker(const GameReadPort *c, unsigned cb) {
  bool loadingSummary = cb == openSummary || cb == loadSummary;
  bool fromSummary = cb == returnSummary;
  if (!loadingSummary && !fromSummary && cb != battleScreen &&
      cb != loadParty && cb != partyScreen && cb != returnBattle &&
      cb != 0x080a92f9 && cb != 0x080a933d)
    return noPicker;
  unsigned flags = word(c, 0x02022fec), mask = word(c, 0x02024068);
  bool hill = flags == BattleHillPair || flags == BattleHillSingle;
  if (hill && !battleHillMenu(c, flags))
    return noPicker;
  bool pair = flags == BattleHillPair || flags == BattleTrainerDouble ||
              flags == BattleTwoTrainers || flags == BattlePalaceDouble ||
              flags == PikePair || challengeDouble(flags);
  bool mixed =
      (flags == BattleStevenTeam && stevenRequest(c, BattleChooseParty)) ||
      (flags == TowerPartyBattle && towerSwitchRequest(c));
  // Partner summaries retain their interleaved roster in PartySummary.
  // Other summaries restore the selected row of the ordinary battle list.
  if (fromSummary && (mixed || word(c, task) != 0x081c0485))
    return noPicker;
  if (flags == BattleArenaSingle) {
    // Arena and Fallarbor allow inspecting the team, never changing
    // its order. Match the active room, trainer and its facility data.
    unsigned save = word(c, 0x03005d8c);
    if (!ram(save, 6) || c->crc32 != 0x1f1c08fb ||
        !battleArenaRoster(flags, half(c, save + 4), half(c, 0x02038bca),
                           byte(c, partyCount)) ||
        byte(c, 0x02023065) != 2)
      return noPicker;
    bool tent = half(c, save + 4) == FallarborRing;
    if (word(c, 0x0203bc88) != (tent ? FallarborTrainers : 0x085d5acc) ||
        word(c, 0x0203bc8c) != (tent ? FallarborPool : 0x085d97bc))
      return noPicker;
  } else if (challengeDouble(flags) || flags == SlateportTentSingle ||
             flags == BattleDomeSingle || flags == BattleTowerSingle ||
             flags == PikePair || flags == PikeWild || pyramidBattle(flags) ||
             palaceBattle(flags)) {
    unsigned save = word(c, 0x03005d8c);
    if (!ram(save, 6) || (palaceBattle(flags) && c->crc32 != 0x1f1c08fb))
      return noPicker;
    unsigned origin = half(c, save + 4), trainer = half(c, 0x02038bca);
    unsigned size = byte(c, partyCount);
    if (!battleTowerRoster(flags, origin, trainer, size) &&
        !challengeRoster(c, flags, origin, trainer, size) &&
        !slateportBattle(c, flags, origin, trainer, size) &&
        !pikeRoster(c, flags, origin, word(c, 0x03000e48)) &&
        !pyramidRoster(c, flags, origin, word(c, 0x03000e48)) &&
        !palaceRoster(flags, origin, trainer, size,
                      word(c, FacilityTrainerPool)))
      return noPicker;
  } else if (!hill && !pair && !mixed && !battlePlainSingle(flags)) {
    return noPicker;
  }
  if (byte(c, 0x0202406c) != (pair || mixed ? 4 : 2) ||
      (mask != 1 && !(pair && mask == 4)))
    return noPicker;
  unsigned id = mask == 1 ? 0 : 2, packet = 0x02023064 + 512 * id;
  unsigned controller = word(c, 0x03005d60 + 4 * id),
           reason = byte(c, packet + 1) & 15;
  // A trapping ability also packs the source battler into the high nibble.
  if (byte(c, packet) != BattleChooseParty || reason > 4)
    return noPicker;
  if (cb == battleScreen && controller == 0x080597cd)
    return openingPicker;
  if (controller != 0x08059829 || word(c, menu + 4) != returnBattle ||
      byte(c, menu + 12) != (mixed  ? 0x21
                             : pair ? 0x11
                                    : 1) ||
      byte(c, menu + 15) != reason)
    return noPicker;
  if (cb == partyScreen)
    return livePicker;
  return cb == loadParty || fromSummary ? openingPicker : closingPicker;
}

enum {
  openFromStart = 0x081b7f35,
  startAction = 0x03005df4,
  startParty = 0x0809fbf1,
  loadFly = 0x08124691
};

// A full Pyramid Bag can send the player back to the current entrants to
// free a held item. The return callback alone also belongs to trades and
// the day care. Only this script's menu allows Take / Toss / Cancel.
static bool pyramidHeld(const GameReadPort *c) {
  unsigned save = word(c, 0x03005d8c);
  return word(c, menu + 4) == returnScript && byte(c, menu + 12) == 12 &&
         byte(c, menu + 15) == 0 && word(c, menu + 8) == 0x081b879d &&
         word(c, 0x03000e48) == 0x08250e54 && byte(c, 0x03000f2c) &&
         ram(save, 6) && half(c, save + 4) == 0x191a;
}

// Only ordinary Start and Day Care rosters. NPC trades share returnScript,
// and the summary loader also serves the PC and move tutor.
static bool fieldRoster(const GameReadPort *c) {
  if (byte(c, menu + 15) || !byte(c, 0x03000f2c))
    return false;
  if (word(c, menu + 4) == field)
    return !byte(c, menu + 12) && word(c, startAction) == startParty;
  return dayCareRoster(c) && word(c, 0x03000e48) == 0x08291d84;
}

static enum Picker fieldRosterPhase(const GameReadPort *c, unsigned cb) {
  if (cb != loadParty && cb != openSummary && cb != loadSummary &&
      cb != returnSummary)
    return noPicker;
  if (!fieldRoster(c))
    return noPicker;
  if (cb == loadParty && dayCareRoster(c)) {
    unsigned p = word(c, menu);
    if (ram(p, 24) && (word(c, p) == handleRoster || word(c, p) == reopen))
      return openingPicker;
  }
  // Party has freed its windows. Keep only the outgoing roster until
  // Summary has its own page. Never dereference the old Party pointer.
  if (cb == openSummary && word(c, task) == fade)
    return closingPicker;
  if (cb == loadSummary) {
    unsigned p = word(c, 0x0203cf1c);
    if (ram(p, 0x40c0) && word(c, p) == partyBase &&
        word(c, p + 4) == returnSummary && !byte(c, p + 0x40bc))
      return closingPicker;
  }
  if (cb == returnSummary && word(c, task) == 0x081c0485)
    return openingPicker;
  return noPicker;
}

// Keep the Day Care heading while the same picker fades in and out.
bool dayCareChoosing(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !dayCareRoster(c))
    return false;
  unsigned cb = word(c, callback);
  return cb == partyScreen || fieldRosterPhase(c, cb) != noPicker;
}

// Start hands off before the icon sprites exist. Show the same validated,
// noninteractive roster as the battle loader, in field order. The generic
// loader also serves Bag, storage and script requests, so require Start's
// Party action and the field roster with its own return callback.
static enum Picker rosterPhase(const GameReadPort *c, unsigned cb) {
  enum Picker phase = fieldRosterPhase(c, cb);
  if (phase != noPicker)
    return phase;
  if ((cb == loadParty || cb == returnScript || cb == 0x080860c9 ||
       cb == 0x080860f5) &&
      pyramidHeld(c))
    return cb == loadParty ? openingPicker : closingPicker;
  if (cb != partyScreen && bagMoveTarget())
    return closingPicker;
  if (sizeJudgeTransition(c, cb) || nameRaterParty(c, cb))
    return cb == loadParty ? openingPicker : closingPicker;
  if (cb == loadParty && towerPreview(c, cb))
    return openingPicker;
  if (openingPPItem(c, cb))
    return openingPicker;
  if ((cb == openFromStart || cb == loadParty) &&
      word(c, startAction) == startParty) {
    if (cb == openFromStart)
      return openingPicker;
    if (word(c, menu + 4) == field && !byte(c, menu + 12) &&
        !byte(c, menu + 15) && !giftLoading(c, cb))
      return openingPicker;
  }
  // Return from the actual field roster, never a battle switch, daycare,
  // a held-item recipient or a move performed on the map.
  if ((cb == field || cb == 0x080860f5) && word(c, menu + 4) == field &&
      !byte(c, menu + 12) && !byte(c, menu + 15) && rebuildingStart(c, 1, fade))
    return closingPicker;
  // Flash reloads the dark floor before the partner's entry. Keep the
  // already selected party member visible, with input disabled, until
  // the first field frame. The return callbacks are shared with battles.
  if ((cb == 0x080860c9 || cb == 0x080860f5) &&
      word(c, menu + 4) == 0x080860c9 && !byte(c, menu + 12) &&
      byte(c, menu + 13) < byte(c, partyCount) &&
      word(c, 0x0203ceec) == 0x08137179 && byte(c, 0x02037318 + 21) == 1 &&
      word(c, 0x030022c0) == 0x08085e05 && !word(c, 0x03000e48)) {
    unsigned save = word(c, 0x03005d8c);
    if (ram(save, 0x34) && byte(c, save + 0x30) >= 2 &&
        byte(c, save + 0x30) <= 7)
      return closingPicker;
  }
  if (bloomLeaving(c, cb))
    return closingPicker;
  // Fly replaces the return callback before the Party fade, then frees
  // the windows. Retain only the last decoded page until Fly owns the chart.
  if ((cb == partyScreen || cb == loadFly) && word(c, menu + 4) == loadFly &&
      !byte(c, menu + 12) &&
      (cb == loadFly || (byte(c, task + 4) == 1 && word(c, task) == fade)))
    return closingPicker;
  return battlePicker(c, cb);
}

// Only called for a validated Party screen. Keep gPlayerPartyCount
// unchanged: it counts the two local entrants, not the partner.
static bool towerLineup(const GameReadPort *c) {
  unsigned flags = word(c, 0x02022fec);
  return (flags == TowerPartyPreview && towerPreview(c, word(c, callback))) ||
         (flags == TowerPartyBattle && towerSwitchRequest(c));
}

// The slide task counts down in pixels. Its successor reuses data[0]
// as an elapsed timer, so never interpret that timer as displacement.
PARTY_SWIFT unsigned partyTowerSlide(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !towerPreview(c, word(c, callback)))
    return 0;
  if (word(c, callback) == loadParty || word(c, task) == 0x081b917d)
    return 256;
  return word(c, task) == TowerSlide ? half(c, task + 8) : 0;
}

PARTY_SWIFT unsigned partyPartnerRows(char name[32]) {
  const GameReadPort *c = gameReadFrame();
  name[0] = 0;
  if (c && towerLineup(c)) {
    unsigned record = TowerPartyPool + 52 * half(c, TowerPartyPartner);
    if (!menuText(c, record + 4, 8, name, 32))
      strcpy(name, "PARTNER");
    return TowerPartnerRows;
  }
  return c && word(c, 0x02022fec) == BattleStevenTeam &&
                 (battlePicker(c, word(c, callback)) != noPicker ||
                  bagMoveTarget())
             ? StevenRows
             : 0;
}

bool partyMenuVisible(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c)
    return false;
  unsigned cb = word(c, callback);
  if (towerPreview(c, cb))
    return true;
  if (cb != partyScreen)
    return giftBag(c) || giftLoading(c, cb) || letter(c) ||
           rosterPhase(c, cb) != noPicker;
  unsigned dest = word(c, menu + 4), kind = byte(c, menu + 12);
  if (dest == field || dayCareChoosing())
    return true;
  // The Name Rater and NPC trades ask a script for exactly one slot.
  // This callback also serves Day Care, which has a separate STORE menu.
  if (dest == returnScript)
    return (kind == 3 && byte(c, menu + 15) == 11 && byte(c, 0x03000f2c)) ||
           pyramidHeld(c);
  if (dest == returnBag)
    return (!kind && fromBag(c)) || bagMoveTarget();
  if (dest == loadFly)
    return rosterPhase(c, cb) == closingPicker;
  if (dest == 0x080860c9)
    return !kind && word(c, task) == fade; // field move
  // Leave PC recipients, Wally and link battle selections to their owners.
  unsigned flags = word(c, 0x02022fec);
  if (challengeDouble(flags) || flags == SlateportTentSingle ||
      flags == BattleDomeSingle || flags == BattleStevenTeam ||
      flags == BattleTowerSingle || flags == PikePair ||
      flags == BattleArenaSingle || flags == BattleHillSingle ||
      flags == BattleHillPair || flags == TowerPartyBattle ||
      flags == PikeWild || pyramidBattle(flags) || palaceBattle(flags))
    return battlePicker(c, cb) == livePicker;
  return dest == returnBattle &&
         ((kind == 1 && battlePlainSingle(flags)) ||
          (kind == 0x11 &&
           (flags == BattleTrainerDouble || flags == BattleTwoTrainers)));
}

static bool itemName(const GameReadPort *c, unsigned id, char *name) {
  return id && id < 377 && half(c, items + 44 * id + 14) == id &&
         menuText(c, items + 44 * id, 14, name, 48);
}

// Follow window 6 only as far as its live glyph pointer. A page break
// waits for a separate key before the confirmation even starts printing.
static int message(const GameReadPort *c, bool yesNo, bool bagAlert,
                   char *out) {
  unsigned end = word(c, printer), active = byte(c, printer + 27),
           step = byte(c, printer + 28);
  if (byte(c, printer + 4) != 6 || byte(c, printer + 5) != 1 || active > 1 ||
      step > 6)
    return hidden;
  if (yesNo && (active || byte(c, selection + 2) > 1 ||
                byte(c, selection + 4) != 1 || byte(c, selection + 5) != 8))
    return hidden;
  unsigned start = text;
  if (end < start || end > start + 256) {
    // Fixed refusals and Mail prompts print directly from the ROM.
    static const unsigned fixed[] = {
        0x085e96f6, 0x085e9712, 0x085e97e5, 0x085e97fc, 0x085e9855,
        0x085e9877, 0x085e9897, 0x085e98b4, 0x085e98ec, 0x085e99b8,
        0x085e9a08, 0x085e9a69, 0x085e9cb7};
    start = 0;
    for (unsigned i = 0; i < sizeof(fixed) / sizeof(*fixed); ++i)
      if (end > fixed[i] && end <= fixed[i] + 96)
        start = fixed[i];
    if (!start || bagAlert)
      return hidden;
  }
  if (!active && !yesNo && !bagAlert)
    return changing;
  size_t used = 0;
  for (unsigned p = start; p < end;) {
    unsigned ch = byte(c, p++);
    if (ch == 255) {
      if (p != end || active)
        return hidden;
      break;
    }
    if (ch == 0xfb) {
      if (p < end || step != 2)
        used = 0;
      continue;
    }
    if (ch == 0xfc) {
      if (p == end || byte(c, p++) != 9)
        return hidden; // wait for A/B
      continue;
    }
    char glyph[4] = " ";
    if (ch >= 187 && ch <= 212)
      glyph[0] = 'A' + ch - 187;
    else if (ch >= 213 && ch <= 238)
      glyph[0] = 'a' + ch - 213;
    else if (ch >= 161 && ch <= 170)
      glyph[0] = '0' + ch - 161;
    else
      switch (ch) {
      case 0:
      case 0xfe:
        break;
      case 0x1b:
        strcpy(glyph, "é");
        break;
      case 0x5c:
        glyph[0] = '(';
        break;
      case 0x5d:
        glyph[0] = ')';
        break;
      case 0xab:
        glyph[0] = '!';
        break;
      case 0xac:
        glyph[0] = '?';
        break;
      case 0xad:
        glyph[0] = '.';
        break;
      case 0xb4:
        strcpy(glyph, "’");
        break;
      case 0xb8:
        glyph[0] = ',';
        break;
      default:
        if (!readPartyName(c, p - 1, 1, glyph))
          return hidden;
      }
    size_t n = strlen(glyph);
    if (used + n >= 256)
      return hidden;
    memcpy(out + used, glyph, n);
    used += n;
  }
  out[used] = 0;
  if (!active && (!used || byte(c, end - 1) != 255))
    return changing;
  if (yesNo)
    return question;
  return !active || step == 1 || step == 2 ? waiting : printing;
}

static int letterRead(const GameReadPort *c, unsigned p, char *out,
                      char *sender) {
  unsigned mail = word(c, p + 0x214), save = word(c, 0x03005d8c);
  unsigned style = byte(c, p + 0x21a), layout = word(c, p + 0x228);
  if (!ram(save, 0x2e20) || mail < save + 0x2be0 ||
      mail >= save + 0x2be0 + 6 * 36 || (mail - save - 0x2be0) % 36 ||
      style >= 12 || half(c, mail + 32) != 121 + style ||
      byte(c, p + 0x218) != 1 || layout != 0x0859f458 + style * 12 ||
      !pcText(c, p + 0x200, 12, sender, 48, Expanded))
    return hidden;
  unsigned lines = byte(c, layout);
  if (!lines || lines > 8)
    return hidden;
  size_t used = 0;
  for (unsigned i = 0; i < lines; i++) {
    unsigned line = p + 64 * i;
    if (byte(c, line) == 255)
      continue;
    if (used)
      out[used++] = '\n';
    if (used >= 256 || !menuText(c, line, 64, out + used, 256 - used))
      return hidden;
    used += strlen(out + used);
  }
  return used ? readingMail : hidden;
}

static bool canPress(const GameReadPort *c) {
  return !(byte(c, 0x02037fdb) & 128) && !half(c, 0x030022ec);
}

#include "PartyRecovery.h"

PARTY_SWIFT int partyPanelRead(PartyMenuState *out, uint8_t actions[8],
                               char prompt[256], char labels[8 * 72],
                               char item[48]) {
  if (!out || !actions || !prompt || !labels || !item || !partyMenuVisible())
    return hidden;
  const GameReadPort *c = gameReadFrame();
  prompt[0] = item[0] = 0;
  unsigned cb = word(c, callback);
  bool tower = towerLineup(c);
  if (tower && word(c, 0x02022fec) == TowerPartyPreview) {
    // Automatic slide-in, hold and fade. There is no selectable cursor.
    *out = (PartyMenuState){.count = 4,
                            .selected = -1,
                            .cursor = -1,
                            .departing =
                                cb == partyScreen && word(c, task) == fade};
    return cb == loadParty ? arriving : browsing;
  }
  enum Picker picker = rosterPhase(c, cb);
  if (picker == openingPicker) {
    unsigned count = tower ? 4 : byte(c, partyCount),
             slot = cb == loadParty || cb == returnSummary ? byte(c, menu + 13)
                                                           : 0;
    // Summary has published the last inspected slot, but the old
    // Party cursor still points at the member Summary opened with.
    if (cb == returnSummary && fieldRoster(c))
      slot = byte(c, lastViewed);
    if (tower)
      slot = towerPartyRow(slot);
    if (!count || count > BattleSlots || slot >= count)
      return hidden;
    if (openingPPItem(c, cb) && (!itemName(c, half(c, bag + 40), item) ||
                                 !menuText(c, 0x085e9e79, 64, prompt, 256)))
      return hidden;
    *out = (PartyMenuState){.count = count, .selected = slot, .cursor = slot};
    return arriving;
  }
  if (picker == closingPicker || giftLoading(c, cb)) {
    *out = (PartyMenuState){.departing = true};
    return changing;
  }
  unsigned mail = letter(c);
  if (mail) {
    *out = (PartyMenuState){.ready = canPress(c) &&
                                     word(c, mail + 0x210) == 0x08121cc1};
    return letterRead(c, mail, prompt, item);
  }
  if (cb != partyScreen || !byte(c, task + 4))
    return hidden;
  unsigned p = word(c, menu);
  if (!ram(p, 24))
    return hidden;
  unsigned owner = word(c, p), fn = word(c, task), dest = word(c, menu + 4);
  bool fieldMenu = dest == field && byte(c, menu + 12) == 0;
  bool pyramid = dest == returnScript && pyramidHeld(c);
  if (owner != handleRoster && owner != reopen &&
      !(fieldMenu && (owner == give || owner == replace)))
    return hidden;
  int count = tower ? 4 : byte(c, partyCount), slot = byte(c, menu + 13);
  if (tower)
    slot = towerPartyRow(slot);
  if (count < 1 || count > 6 || (slot >= count && slot != 7))
    return hidden;
  if (fieldMenu && owner == handleRoster &&
      (byte(c, menu + 15) == 10 || fn == recoveryReceipt))
    return recoveryPanel(c, out, count, slot, fn, prompt);
  // Match the full action byte. Script selection (11) also has bit 3 set.
  bool switching = byte(c, menu + 15) == 8;
  int cursor = switching ? byte(c, menu + 14) : slot;
  if ((cursor >= count && cursor != 7) || (switching && slot >= count))
    return hidden;
  bool swapping = fn == swapSlots || fn == finishSwap;
  int n = 0, mode = browsing;
  if ((dest == returnBag || fn == 0x081b43a9 || fn == 0x081b43dd) &&
      !itemName(c, half(c, bag + 40), item))
    return hidden;
  if (fn == handleActions) {
    if (slot >= count || dest == returnBag)
      return hidden;
    n = byte(c, p + 23);
    cursor = byte(c, selection + 2);
    // Switching between the item actions and the main roster rebuilds
    // the window across VBlanks. The old cursor still refers to a row
    // in the previous list while the action window is deallocated.
    if (fieldMenu && byte(c, p + 13) == 255 && n >= 2 && n <= 8 &&
        (int)byte(c, selection + 4) != n - 1) {
      *out = (PartyMenuState){0};
      return changing;
    }
    if (n < 2 || n > 8 || cursor >= n || (int)byte(c, selection + 4) != n - 1)
      return hidden;
    if (pyramid && (n != 3 || byte(c, p + 15) != 5 || byte(c, p + 16) != 18 ||
                    byte(c, p + 17) != 2))
      return hidden;
    for (int i = 0; i < n; i++) {
      unsigned id = byte(c, p + 15 + i);
      // A forced replacement selects Send Out, Summary or Cancel.
      bool sendOut = id == 11 && i == 0 && n == 3 && picker == livePicker &&
                     byte(c, menu + 15) == 1 && byte(c, p + 16) == 0 &&
                     byte(c, p + 17) == 2;
      if (id > 5 && id != 9 && id != 10 && !sendOut && !(id == 18 && pyramid) &&
          !(id == 14 && dayCareChoosing()) &&
          !(fieldMenu && ((id >= 6 && id <= 8) || (id >= 19 && id <= 32))))
        return hidden;
      unsigned name = word(c, actionTable + 8 * id);
      if (name < 0x08000000 || name > 0x08ffffe0 ||
          !menuText(c, name, 24, labels + 72 * i, 72))
        return hidden;
      actions[i] = id;
    }
  } else if (pyramid && fn != handleRoster && fn != fade) {
    if (slot >= count)
      return hidden;
    switch (fn) {
    case switchMessage:
      mode = changing;
      break;
    case receipt:    // no held item, full bag or successfully taken
    case 0x081b48a9: // confirm discarding
    case 0x081b4989: // discarded
      mode = message(c, false, false, prompt);
      break;
    case 0x081b48dd:
      mode = message(c, true, false, prompt);
      cursor = byte(c, selection + 2);
      break;
    default:
      return hidden;
    }
  } else if (picker == livePicker && fn == switchMessage) {
    if (slot >= count)
      return hidden;
    // In battle this task runs the entire refusal, including the A/B
    // wait. Its final frames erase the printer and restore the roster.
    mode = message(c, false, false, prompt);
    if (mode == printing && !prompt[0])
      mode = changing;
  } else if (fn == reopen && owner == reopen &&
             (picker == livePicker || dayCareChoosing())) {
    mode = arriving; // returning from Summary
  } else if (fn != handleRoster && !swapping && fn != fade) {
    if (slot >= count || (!fieldMenu && dest != returnBag))
      return hidden;
    switch (fn) {
    case give:
    case replace:
    case reopen:
    case switchMessage: // rebuilding roster
      mode = changing;
      break;
    case 0x081b6ab5: // Single-move PP item
      if (dest != returnBag || byte(c, menu + 15) != 3)
        return hidden;
      if (byte(c, p + 12) == 255 && byte(c, p + 13) == 255) {
        // The windows are retired one frame before the receipt task takes
        // over. Cancel the touch request and preserve the previous sheet.
        mode = changing;
        break;
      }
      cursor = byte(c, selection + 2);
      n = byte(c, selection + 4) + 1;
      if (cursor >= n || !partyMoveChoices(slot, n, actions, labels) ||
          !menuText(c, text, 96, prompt, 256))
        return hidden;
      mode = choosingMove;
      break;
    case 0x081b1e61:
    case 0x081b672d: // applying HP recovery
      if (dest != returnBag || byte(c, menu + 15) != 3)
        return hidden;
      mode = changing;
      break;
    case 0x081b57b5: // immediate field move refusal
      if (!fieldMenu || !menuText(c, text, 96, prompt, 256))
        return hidden;
      mode = waiting;
      break;
    case receipt:
    case 0x081b43a9:
    case 0x081b4b6d:
    case 0x081b4c61:
    case 0x081b56a5: // field move, held item and Mail questions
    case 0x081b8105:
    case 0x081b82a1:
    case 0x081b6795: // from Bag
      mode = message(c, false, false, prompt);
      break;
    case 0x081b43dd:
    case 0x081b4ba1:
    case 0x081b4c95:
    case 0x081b56d9:
    case 0x081b82d5:
      mode = message(c, true, false, prompt);
      cursor = byte(c, selection + 2);
      break;
    default:
      return hidden;
    }
  }
  // The cartridge installs its input task before the palette finishes.
  // A touch on that still-fading roster must not queue an action.
  if ((fn == handleRoster || fn == handleActions) && mode == browsing &&
      (byte(c, 0x02037fdb) & 128) && (owner == reopen || dayCareRoster(c)) &&
      fieldRoster(c))
    mode = arriving;
  if (mode == browsing && !swapping && fn != fade &&
      !menuText(c, text, 96, prompt, 256))
    return hidden;
  *out = (PartyMenuState){count,
                          slot,
                          cursor,
                          n,
                          switching,
                          swapping,
                          fn == fade,
                          mode != changing && mode != arriving && !swapping &&
                              fn != fade && canPress(c)};
  return mode;
}

bool partyMenuRead(PartyMenuState *out, uint8_t actions[8]) {
  char prompt[256], labels[8 * 72], item[48];
  int mode = partyPanelRead(out, actions, prompt, labels, item);
  return mode != hidden && out->count > 0;
}

// The Give picker uses Bag's live list but bypasses its action grid.
// Read only rows belonging to this list, never the outgoing pocket's rows.
PARTY_SWIFT int partyGiftRead(BagMenuState *out, char labels[8 * 72],
                              int stock[8], char detail[256]) {
  const GameReadPort *c = gameReadFrame();
  if (!out || !labels || !stock || !detail || !c || !giftBag(c) ||
      !byte(c, task + 4))
    return hidden;
  unsigned pocket = byte(c, bag + 9), fn = word(c, task),
           id = half(c, task + 8);
  if (pocket >= 5 || !ram(word(c, bag), 0x834))
    return hidden;
  *out = (BagMenuState){.pocket = pocket};
  if (fn == exitBag || fn == 0x081ab8f9 || fn == flip) {
    out->departing = fn != flip;
    out->changing = fn == flip;
    return changing;
  }
  if (!id || id >= 16 || (fn != choose && fn != 0x08121f3d))
    return hidden;
  if (fn == 0x08121f3d) {
    if (word(c, 0x0300117c) != 0x081ad351 || half(c, task + 28) != 6)
      return hidden;
    // The printer task survives for several frames while its window is
    // torn down and the shared text buffer is reused for quantities.
    if (byte(c, 0x02020004 + 6 * 12) == 255)
      return changing;
  }
  unsigned listTask = task + 40 * id, data = listTask + 8;
  if (word(c, listTask) != 0x081ae459)
    return hidden;
  if (!byte(c, listTask + 4)) {
    out->changing = fn == choose;
    return changing;
  }
  unsigned count = half(c, data + 12), visible = half(c, data + 14);
  unsigned first = half(c, data + 24), cursor = half(c, data + 26);
  unsigned list = word(c, data), names = word(c, bag + 36),
           base = word(c, pockets + 8 * pocket);
  unsigned trainer = word(c, 0x03005d90),
           limit = byte(c, pockets + 8 * pocket + 4);
  if (!limit || limit > 64 || !count || count > limit + 1 ||
      visible != (count < 8 ? count : 8) || first + visible > count ||
      cursor >= visible || !ram(base, limit * 4) || !ram(trainer, 0xb0) ||
      !ram(list, count * 8) || list != word(c, bag + 32) ||
      !ram(names, count * 24))
    return hidden;
  unsigned mask = half(c, trainer + 0xac);
  for (unsigned i = 0; i < visible; ++i) {
    unsigned index = first + i, name = names + 24 * index;
    bool close = index == count - 1;
    if (word(c, list + 8 * index) != name ||
        word(c, list + 8 * index + 4) != (close ? 0xfffffffe : index))
      return hidden;
    unsigned item = close ? 0 : half(c, base + 4 * index);
    unsigned qty = close ? 0 : half(c, base + 4 * index + 2) ^ mask;
    if (!close &&
        (!item || item >= 377 || half(c, items + 44 * item + 14) != item ||
         byte(c, items + 44 * item + 26) != pocket + 1 || !qty ||
         qty > (pocket == 3 ? 999 : 99)))
      return hidden;
    bool hm = item >= 339 && item <= 346;
    char *title = labels + 72 * i;
    if (hm) {
      if (half(c, name) != 0x13fc || byte(c, name + 2) != 17)
        return hidden;
      strcpy(title, "HM0");
      if (!menuText(c, name + 3, 21, title + 3, 69))
        return hidden;
    } else if (!menuText(c, name, 24, title, 72))
      return hidden;
    stock[i] = hm || pocket == 4 ? 0 : qty;
    if (i != cursor || fn != choose)
      continue;
    if (close) {
      if (!menuText(c, text, 64, detail, 256))
        return hidden;
    } else {
      unsigned desc = word(c, items + 44 * item + 20);
      if (desc < 0x08000000 || desc > 0x08ffff80 ||
          !menuText(c, desc, 128, detail, 256))
        return hidden;
    }
  }
  *out = (BagMenuState){.pocket = pocket,
                        .first = first,
                        .count = count,
                        .visible = visible,
                        .cursor = first + cursor,
                        .ready = canPress(c)};
  if (fn == choose)
    return browsing;
  return message(c, false, true, detail);
}

PARTY_SWIFT int partyGiftIcon(uint32_t pixels[1024]) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !pixels || !giftBag(c) || word(c, task) != choose)
    return 0;
  unsigned info = word(c, bag);
  if (!ram(info, 0x834))
    return 0;
  for (int i = 0; i < 2; ++i) {
    unsigned id = byte(c, info + 0x806 + i), sprite = 0x02020630 + 68 * id;
    if (id < 64 && (byte(c, sprite + 62) & 5) == 1)
      return menuIcon(c, sprite, pixels);
  }
  return 0;
}

// The controller sends six party indices packed into the high then low
// nibble of three bytes. The loader applies this order to the live party
// only after the outgoing battle fades. Show the same order throughout.
static unsigned partySlot(const GameReadPort *c, unsigned row) {
  if (towerLineup(c))
    return towerPartySlot(c, row);
  return row < byte(c, partyCount) ? row : 6;
}

static unsigned memberRecord(const GameReadPort *c, unsigned row) {
  if (word(c, callback) == battleScreen) {
    unsigned id = word(c, 0x02024068) == 1 ? 0 : 2;
    unsigned order = byte(c, 0x02023064 + 512 * id + 4 + row / 2);
    row = row & 1 ? order & 15 : order >> 4;
    if (row >= (towerSwitchRequest(c) ? 6 : byte(c, partyCount)))
      return 0;
  }
  return partyBase + 100 * row;
}

PARTY_SWIFT int partyHeldName(int row, char name[48]) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !name || !partyMenuVisible() || row < 0 || row >= 6)
    return 0;
  row = partySlot(c, row);
  if (row >= 6)
    return 0;
  unsigned cb = word(c, callback);
  if (cb != partyScreen && rosterPhase(c, cb) != openingPicker)
    return 0;
  unsigned mon = memberRecord(c, row);
  int id = mon ? growthData(c, mon, NULL) : 0;
  return id > 0 && itemName(c, id, name) ? id : 0;
}

static unsigned spriteAt(const GameReadPort *c, int slot, int offset) {
  unsigned list = word(c, boxes);
  if (list < 0x02000000 || list > 0x0203ffa0 || slot < 0 || slot >= 6)
    return 0;
  unsigned id = byte(c, list + 16 * slot + offset);
  unsigned sprite = 0x02020630 + id * 68;
  if (id >= 64 || !(byte(c, sprite + 62) & 1))
    return 0;
  return sprite;
}

bool partyEntryRead(int row, PartyEntry *out, char nickname[32]) {
  if (!out || !nickname || row < 0 || row >= 6 || !partyMenuVisible())
    return false;
  const GameReadPort *c = gameReadFrame();
  row = partySlot(c, row);
  if (row >= 6)
    return false;
  unsigned mon = memberRecord(c, row);
  if (!mon)
    return false;
  unsigned cb = word(c, callback), icon = 0, held = 0;
  int item;
  if (cb == partyScreen) {
    unsigned sprite = spriteAt(c, row, 9);
    if (!sprite)
      return false;
    // The menu's sprite is authoritative once loaded, including forms.
    unsigned sheet = word(c, sprite + 12);
    for (unsigned i = 1; i < 440; i++) {
      if (word(c, 0x0857bca8 + 4 * i) == sheet) {
        icon = i;
        break;
      }
    }
    held = spriteAt(c, row, 10);
    item = growthData(c, mon, NULL);
  } else {
    if (rosterPhase(c, cb) != openingPicker)
      return false;
    // No sprite table exists yet. Use only validated party records and
    // the public Egg marker while the controller builds the picker.
    if ((byte(c, mon + 19) & 7) == 6) {
      icon = 412;
      item = 0;
    } else {
      item = growthData(c, mon, &icon);
      if (item < 0 || (icon > 251 && icon < 277) || icon > 411)
        return false;
    }
  }
  if (!icon)
    return false;
  if (icon == 412) {
    // An unhatched Egg has the localized Egg icon and a Japanese
    // internal name. Never expose the hidden species, stats or moves.
    if ((byte(c, mon + 19) & 7) != 6)
      return false;
    strcpy(nickname, "EGG");
    *out = (PartyEntry){.icon = icon};
    return true;
  }
  if ((byte(c, mon + 19) & 7) != 2 || byte(c, mon + 18) != 2 ||
      !readPartyName(c, mon + 8, 10, nickname))
    return false;
  *out =
      (PartyEntry){half(c, mon + 86),
                   half(c, mon + 88),
                   byte(c, mon + 84),
                   word(c, mon + 80),
                   icon,
                   item >= 0 ? item != 0 : held && !(byte(c, held + 62) & 4)};
  return out->maxHP > 0 && out->hp <= out->maxHP && out->level >= 1 &&
         out->level <= 100;
}

bool partyIconRead(int row, uint32_t pixels[1024]) {
  if (!pixels || !partyMenuVisible())
    return false;
  const GameReadPort *c = gameReadFrame();
  if (word(c, callback) != partyScreen)
    return false;
  unsigned sprite = spriteAt(c, partySlot(c, row), 9);
  if (!sprite)
    return false;
  return menuIcon(c, sprite, pixels);
}

// Existing Encounter owns staged singles. Check for local doubles before
// decoding a BattleFrame so regular field and single battles pay no extra pass.
bool partyBattleCommands(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c || word(c, 0x030022c4) != 0x08038421)
    return false;
  unsigned flags = word(c, 0x02022fec);
  return (flags == BattleTrainerDouble || flags == BattleTwoTrainers ||
          (flags == BattleHillPair && battleHillMenu(c, flags)) ||
          (flags == PikePair && pikePairRequest(c))) &&
         byte(c, 0x0202406c) == 4;
}
