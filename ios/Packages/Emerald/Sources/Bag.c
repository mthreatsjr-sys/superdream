#include "GameRead.h"
#include "LilycoveLady.h"
#include "Bag.h"
#include "BattleReader.h"
#include "BagIcon.h"
#include "BagText.h"
#include "PartyName.h"
#include "PartyPartner.h"
#include <stdio.h>
#include <string.h>

static unsigned byte(const GameReadPort *c, unsigned a) { return c->byte(a); }
static unsigned half(const GameReadPort *c, unsigned a) { return c->half(a); }
static unsigned word(const GameReadPort *c, unsigned a) { return c->word(a); }

enum {
  task = 0x03005e00,
  bag = 0x0203ce54,
  pockets = 0x02039dd8,
  itemTable = 0x085839a0,
  choose = 0x081abd29,
  context = 0x081acc79,
  shortContext = 0x081acc05,
  flip = 0x081ac10d,
  closing = 0x081ab8f9,
  exitBag = 0x081ab931,
  openFieldBag = 0x081aab9d,
  callback = 0x030022c4,
  runBag = 0x081aad5d,
  fieldReturn = 0x08086195,
  menu = 0x0203cd90,
  amount = 0x081ad045,
  yesNo = 0x08121fdd,
  tossed = 0x081ad151,
  printer = 0x020201b0 + 36 * 6,
  window = 0x02020004 + 12 * 6,
  string4 = 0x02021fc4,
  printing = 0x08121f3d,
  afterPrint = 0x0300117c,
  refresh = 0x081abbbd,
  openUse = 0x081b617d,
  openGive = 0x081b7f61,
  openTeam = 0x081b01e1,
  runTeam = 0x081b01b1,
  returnBag = 0x081b6255,
  reloadBag = 0x081aad8d,
  team = 0x0203cec4,
  player = 0x020244ec,
  teamCount = 0x020244e9,
  pickMember = 0x081b1371,
  closeTeam = 0x081b12f9,
  restoreHP = 0x081b1e61,
  finishHP = 0x081b672d,
  useResult = 0x081b6795,
  giveResult = 0x081b8105,
  askSwap = 0x081b82a1,
  swapChoice = 0x081b82d5,
  noEffect = 0x085e96f6
};

bool bagPlanting(void) {
    const GameReadPort *c = gameReadFrame();
    return c && word(c, 0x030022c4) == 0x081aad5d && word(c, bag+4) == 0x080861b1 &&
        byte(c, bag+8) == 4 && byte(c, bag+9) == 3;
}

static bool blenderBag(const GameReadPort *c) {
  if (word(c, bag + 4) != 0x0807ffa5 || byte(c, bag + 8) != 5 ||
      byte(c, bag + 9) != 3)
    return false;
  unsigned opponents = half(c, 0x020375e0);
  return opponents >= 1 && opponents <= 3 && !byte(c, 0x03003124);
}

static bool fieldBag(const GameReadPort *c) {
    return word(c, bag+4) == fieldReturn && byte(c, bag+8) == 0;
}

static bool partnerBag(const GameReadPort *c) {
    return word(c,bag+4) == 0x08059d51 && byte(c,bag+8) == 1 &&
        word(c,0x03005d60) == 0x080598e1 && stevenRequest(c,BattleChooseItem);
}

// The item controller owns the Bag through its fades and the return
// from a successful use. Healing the active battler replaces its request
// packet with an attribute update, while the controller stays the same.
static bool itemController(const GameReadPort *c, unsigned fn) {
  unsigned flags = word(c, 0x02022fec), active = word(c, 0x02024068);
  bool hill = battleHillMenu(c, flags);
  bool paired = flags == BattleTrainerDouble || flags == BattleTwoTrainers ||
                (hill && flags == BattleHillPair);
  if ((!hill && !paired && !battlePlainSingle(flags)) ||
      byte(c, 0x0202406c) != (paired ? 4 : 2) ||
      (active != 1 && !(paired && active == 4)))
    return false;
  unsigned owner = active == 4 ? 2 : 0;
  unsigned command = byte(c, 0x02023064 + 512 * owner);
  return word(c, 0x03005d60 + 4 * owner) == fn &&
         (command == BattleChooseItem || (fn == 0x080598e1 && command == 0));
}

static bool localBattleBag(const GameReadPort *c) {
  return word(c, bag + 4) == 0x08059d51 && byte(c, bag + 8) == 1 &&
         itemController(c, 0x080598e1);
}

// The outgoing controller starts the fade before setting the Bag location
// and return callback. Its successor also runs on exit, so require setup
// or the fading-in list task there. Save data includes the last pocket,
// even when a player backed out of a machine or berry list.
static bool openingItems(const GameReadPort *c, unsigned cb) {
  if (cb == returnBag && word(c, task) == closeTeam &&
      word(c, team + 4) == returnBag && byte(c, team + 15) == 3)
    return localBattleBag(c) || partnerBag(c);
  if (cb != 0x08038421 && cb != reloadBag && cb != runBag)
    return false;
  unsigned pocket = byte(c, bag + 9);
  if (pocket >= 5 || c->crc32 != 0x1f1c08fb)
    return false;
  if (cb == 0x08038421)
    return itemController(c, 0x080598a5) ||
           (word(c, 0x03005d60) == 0x080598a5 &&
            stevenRequest(c, BattleChooseItem));
  return (cb == reloadBag ||
          (word(c, task) == choose && (byte(c, 0x02037fdb) & 128))) &&
         (localBattleBag(c) || partnerBag(c));
}

static bool validItem(const GameReadPort *c, unsigned id) {
    return id && id < 377 && half(c, itemTable + id*44 + 14) == id &&
        byte(c, itemTable + id*44 + 26) == byte(c, bag+9) + 1;
}

// The normal party menu, teaching, PC, battle and field item pickers all
// use runTeam. Match the Bag location, item handler and return route.
static bool recipient(const GameReadPort *c, unsigned cb) {
    if (cb != openUse && cb != openGive && cb != openTeam && cb != runTeam &&
        cb != 0x081b89f1 && cb != returnBag && cb != reloadBag) return false;
    unsigned id = half(c, bag+40);
    if (!validItem(c,id)) return false;
    bool partner = partnerBag(c);
    if (partner || localBattleBag(c)) {
      unsigned handler = word(c, itemTable + id * 44 + 36);
      if (handler != 0x080fe591 &&
          !(handler == 0x080fe5c9 && (cb == 0x081b89f1 || cb == openTeam)))
        return false;
      // The medicine picker keeps the Party layout in the high nibble:
      // singles, doubles, or two trainers sharing a roster.
      unsigned layout = partner ? 0x21 : byte(c, 0x0202406c) == 4 ? 0x11 : 0x01;
      return cb == 0x081b89f1 ||
             (word(c, team + 4) == returnBag && byte(c, team + 12) == layout &&
              byte(c, team + 15) == 3);
    }
    if (cb == 0x081b89f1 || !fieldBag(c)) return false;
    bool medicine = word(c, itemTable + id*44 + 28) == 0x080fdea1;
    if (cb == openUse) return medicine;
    if (cb == openGive) return byte(c, bag+9) != 4;
    if (word(c, team+4) != returnBag || byte(c, team+12) != 0) return false;
    if (byte(c, team+15) == 5) return half(c, team+16) == id && byte(c, bag+9) != 4;
    return byte(c, team+15) == 3 && medicine;
}

static unsigned listData(const GameReadPort *c);
static bool bagPrinted(const GameReadPort *c, BagMenuState *s, bool question,
                       unsigned slot);

static bool tossAmount(const GameReadPort *c, BagMenuState *s) {
  // gStringVar4 now holds only ×01. Expand the original ROM template.
  char prefix[64], suffix[24];
  if (s->selectedQuantity < 2 ||
      !menuTextUntil(c, 0x085e8ee0, 24, prefix, sizeof(prefix), 0xfd) ||
      !menuText(c, 0x085e8ef4, 5, suffix, sizeof(suffix)))
    return false;
  s->prompt = BagTossAmount;
  snprintf(s->message, sizeof(s->message), "%s%s%s", prefix, s->itemName,
           suffix);
  return true;
}

#include "PyramidBag.h"

// Ether and Elixir use the Party controller's move and message windows,
// including in battle. Once that screen is live the Party sheet owns the
// recipient, prompt and successful return fade. HP medicine stays in Bag.
bool bagMoveTarget(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !c->advanced)
    return false;
  unsigned cb = word(c, callback);
  if (cb != runTeam &&
      !((cb == 0x081b9141 || cb == 0x08059d41 || cb == 0x080a92f9 ||
         cb == 0x080a933d || cb == 0x08038421) &&
        word(c, task) == closeTeam))
    return false;
  unsigned id = half(c, bag + 40);
  if (!id || id >= 377 || half(c, itemTable + id * 44 + 14) != id ||
      word(c, team + 4) != returnBag || byte(c, team + 15) != 3)
    return false;
  unsigned layout = byte(c, team + 12);
  if (!layout)
    return cb == runTeam && pyramidRoute(c) == PyramidField &&
           word(c, itemTable + id * 44 + 28) == 0x080fdef5;
  if (word(c, itemTable + id * 44 + 36) != 0x080fe5c9)
    return false;
  if (pyramidRoute(c) == PyramidBattle)
    return layout == 1 && pyramidChallenge(c);
  if (!validItem(c, id))
    return false;
  if (partnerBag(c))
    return layout == 0x21;
  return localBattleBag(c) && layout == (byte(c, 0x0202406c) == 4 ? 0x11 : 1);
}

// BPEE keeps the chosen bike in Key Items while the field rebuilds.
// The field callback is consumed before the last loader frame. From
// there require the live item task, never just the saved item pointer.
static bool bikeUse(const GameReadPort *c, unsigned cb) {
  if (cb != 0x080860c9 && cb != 0x080860f5 && cb != 0x08085e5d)
    return false;
  if (c->crc32 != 0x1f1c08fb || !byte(c, 0x03000f2c) ||
      word(c, 0x0203a0f4) != 0x080fd359 || !fieldBag(c) ||
      word(c, 0x03005df4) != 0x0809fc25 || byte(c, bag + 9) != 4)
    return false;
  unsigned id = half(c, bag + 40);
  if (!validItem(c, id) || word(c, itemTable + id * 44 + 28) != 0x080fd299)
    return false;
  unsigned stage = byte(c, 0x030026f8), after = word(c, 0x03005dac);
  if (cb == 0x080860c9)
    return !stage && after == 0x080fd125 && word(c, task) == exitBag;
  if (cb == 0x080860f5 && stage < 3)
    return after == 0x080fd125;
  if (after || stage != (cb == 0x080860f5 ? 3 : 0))
    return false;
  for (unsigned p = task; p < task + 16 * 40; p += 40)
    if (byte(c, p + 4) == 1 && word(c, p) == 0x080fd13d)
      return true;
  return false;
}

// Special 0197/19 opens the Show picker, returning to the same lobby script.
static bool apprenticeBag(const GameReadPort *c) {
  return byte(c, bag + 8) == 9 && word(c, bag + 4) == 0x081ade6d &&
         c->crc32 == 0x1f1c08fb && word(c, 0x03000e48) == 0x082b6b19 &&
         word(c, 0x0203731c) == 0x0853b764 && half(c, 0x020375f2) == 6;
}

bool bagMenuVisible(void) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !c->advanced)
      return false;
    unsigned cb = word(c, callback);
    if ((cb == reloadBag || cb == runBag) && apprenticeBag(c))
      return true;
    if (cb == pyramidRun)
      return pyramidRoute(c) != PyramidNone;
    if (bagMoveTarget())
      return false;
    if (pyramidTeam(c) || pyramidTransfer(c, cb).route != PyramidNone)
      return true;
    if (bikeUse(c, cb))
      return true;
    if (cb != runBag) {
      // Start has committed to Bag before the old location (possibly
      // battle) is overwritten. The shared loader needs the new route.
      if (cb == openFieldBag)
        return word(c, 0x03005df4) == 0x0809fc25;
      if (cb == reloadBag && (fieldBag(c) || lilycoveBagActions(c)))
        return true;
      if (cb == returnBag && fieldBag(c) && word(c, team + 4) == returnBag &&
          byte(c, team + 12) == 0 && word(c, task) == closeTeam)
        return true;
      // Returning from the field Bag temporarily destroys both the item
      // list and map. Hold the previous page, with input disabled, only
      // through the reload that rebuilds the Start menu.
      if ((cb == fieldReturn || cb == 0x080860f5) && fieldBag(c) &&
          word(c, 0x03005df4) == 0x0809fc25) {
        if (cb == fieldReturn)
          return word(c, task) == exitBag;
        unsigned after = word(c, 0x03005db0);
        if (after == 0x080af6a5 || after == 0x0809fa01)
          return true;
        if (!after) {
          for (unsigned i = 0; i < 16; ++i) {
            unsigned p = task + 40 * i;
            if (byte(c, p + 4) == 1 && word(c, p) == 0x080af661)
              return true;
          }
        }
      }
      if (openingItems(c, cb))
        return true;
      // Fade back to the controlled player's battle, including the
      // distinct successful medicine return through the party menu.
      if (cb == 0x08059d51 || cb == 0x081b9141 || cb == 0x08059d41 ||
          cb == 0x080a92f9 || cb == 0x080a933d || cb == 0x08038421)
        return partnerBag(c) || localBattleBag(c);
      return recipient(c, cb);
    }
    unsigned dest = word(c, bag + 4), location = byte(c, bag + 8);
    if (fieldBag(c))
      return true;
    if (bagPlanting() || blenderBag(c) || lilycoveBagActions(c))
      return true;
    // The battle Bag and Wally's demonstration use the same return
    // callback. Only handle ordinary, locally controlled battles.
    unsigned flags = word(c, 0x02022fec);
    if (flags == BattleStevenTeam)
      return partnerBag(c);
    if (flags == BattleHillPair || flags == BattleHillSingle)
      return localBattleBag(c);
    return dest == 0x08059d51 && location == 1 &&
           (battlePlainSingle(flags) ||
            flags == BattleTrainerDouble || flags == BattleTwoTrainers);
}

static unsigned listData(const GameReadPort *c) {
    unsigned id = half(c, task + 8);
    if (id >= 16) return 0;
    unsigned list = task + 40 * id;
    if (!byte(c, list + 4) || word(c, list) != 0x081ae459) return 0;
    return list + 8;
}

// The field and party printers share window 6. Stop at the live glyph
// pointer, including at a scroll or page break. A full string in gStringVar4
// is not evidence that its next page has appeared.
static bool printed(const GameReadPort *c, BagMenuState *s, bool question) {
  return bagPrinted(c, s, question, 6);
}

static bool bagPrinted(const GameReadPort *c, BagMenuState *s, bool question,
                       unsigned slot) {
  unsigned printer = 0x020201b0 + 36 * slot;
  unsigned end = word(c, printer), active = byte(c, printer + 27),
           step = byte(c, printer + 28);
  unsigned start = string4;
  if (word(c, task) == useResult && end >= noEffect && end <= noEffect + 28)
    start = noEffect;
  if (byte(c, printer + 4) != slot || byte(c, printer + 5) != 1 || active > 1 ||
      step > 6 || end < start || end > start + 256 ||
      (question && (active || end == start || byte(c, end - 1) != 255)))
    return false;
  size_t used = 0, line = 0;
  for (unsigned p = start; p < end;) {
    unsigned ch = byte(c, p++);
    if (ch == 255) {
      if (active || p != end)
        return false;
      break;
    }
    if (ch == 0xfc) {
      if (p == end)
        return false;
      unsigned code = byte(c, p++);
      if (code == 9)
        continue; // wait for input
      if (code != 8 || p == end)
        return false;
      p++; // timed pause
      continue;
    }
    if (ch == 0xfb || ch == 0xfa) {
      if (p == end && (step == 2 || step == 3 || step == 4))
        continue;
      if (ch == 0xfb) {
        line = used = 0;
        continue;
      }
      if (!line)
        return false;
      used -= line;
      memmove(s->message, s->message + line, used);
      ch = 0xfe;
    }
    char letter[2] = {0};
    const char *glyph = letter;
    if (ch >= 187 && ch <= 212)
      letter[0] = 'A' + ch - 187;
    else if (ch >= 213 && ch <= 238)
      letter[0] = 'a' + ch - 213;
    else if (ch >= 161 && ch <= 170)
      letter[0] = '0' + ch - 161;
    else {
      static const char *const signs[256] = {
          [0] = " ",    [0x1b] = "é", [0x2d] = "&", [0x2e] = "+", [0x5b] = "%",
          [0x5c] = "(", [0x5d] = ")", [0x77] = " ", [0xab] = "!", [0xac] = "?",
          [0xad] = ".", [0xae] = "-", [0xb0] = "…", [0xb1] = "“", [0xb2] = "”",
          [0xb3] = "‘", [0xb4] = "’", [0xb5] = "♂", [0xb6] = "♀", [0xb8] = ",",
          [0xba] = "/", [0xf0] = ":", [0xfe] = " "};
      if (!(glyph = signs[ch]))
        return false;
    }
    size_t length = strlen(glyph);
    if (used + length >= sizeof(s->message))
      return false;
    memcpy(s->message + used, glyph, length);
    used += length;
    if (ch == 0xfe)
      line = used;
  }
  s->message[used] = 0;
  if (question)
    return used > 0;
  s->prompt = BagMessage;
  s->waiting = step >= 1 && step <= 3;
  s->ready &= active && (step == 0 || s->waiting);
  return true;
}

static bool selectedItem(const GameReadPort *c, BagMenuState *s) {
    s->item = half(c, bag+40);
    return (s->pyramid || validItem(c, s->item)) &&
           menuText(c, itemTable + s->item * 44, 14, s->itemName,
                    sizeof(s->itemName));
}

static int currentID(const GameReadPort *c, int pocket, int index);

static bool readTeam(const GameReadPort *c, BagMenuState *s, unsigned cb, unsigned fn) {
    if (cb != runTeam || fn == closeTeam) {
        s->departing = true;
        s->ready = false;
        return true;
    }
    unsigned p = word(c, team);
    if (byte(c, task+4) != 1 || p < 0x02000000 || p > 0x0203ffe8 ||
        word(c, p) != pickMember || word(c, window) != 0x1c0f0102 ||
        !selectedItem(c, s)) return false;
    s->memberCount = byte(c, teamCount);
    s->memberCursor = byte(c, team+13);
    s->giving = byte(c, team+15) == 5;
    if (s->memberCount < 1 || s->memberCount > 6 ||
        (s->memberCursor >= s->memberCount && !(fn == pickMember && s->memberCursor == 7)))
        return false;
    // Before any commitment, the saved Bag position must still identify
    // this item. A successful use may already have removed its last unit.
    if (fn == pickMember || fn == swapChoice) {
        unsigned pos = bag + 12 + 2*s->pocket;
        int index = half(c, pos) + half(c, pos+10);
        if (s->pyramid) {
          index = half(c, pyramidPosition + 6) + half(c, pyramidPosition + 8);
          if (pyramidItem(c, index, NULL) != s->item)
            return false;
        } else if (currentID(c, s->pocket, index) != s->item)
          return false;
    }
    if (fn == pickMember) {
        s->prompt = BagTarget;
        return menuText(c, string4, 48, s->message, sizeof(s->message));
    }
    if (s->giving) {
        if (fn == swapChoice) {
            s->prompt = BagSwapConfirm;
            s->choice = byte(c, menu+2);
            return s->choice < 2 && byte(c, menu+4) == 1 && byte(c, menu+5) == 8 &&
                printed(c, s, true);
        }
        if (fn != giveResult && fn != askSwap) return false;
        if (!byte(c, printer+27) && fn == giveResult) {
            s->departing = true;
            s->ready = false;
            return true;
        }
    } else if (fn == restoreHP || fn == finishHP) {
        if (word(c, task+36) != finishHP || half(c, task+8) > half(c, task+10)) return false;
        s->prompt = BagRestoreHP;
        s->ready = false;
        return true;
    } else if (fn != useResult) return false;
    return printed(c, s, false);
}

bool bagMemberRead(int index, BagMember *out, uint32_t pixels[1024]) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !out || word(c, callback) != runTeam ||
        (!recipient(c, runTeam) && !pyramidTeam(c)) || !byte(c, task + 4) ||
        word(c, window) != 0x1c0f0102 || index < 0 || index >= 6 ||
        index >= (int)byte(c, teamCount))
      return false;
    unsigned boxes = word(c, team+24);
    if (boxes < 0x02000000 || boxes > 0x0203ffa0) return false;
    unsigned face = byte(c, boxes + index*16 + 9), held = byte(c, boxes + index*16 + 10);
    unsigned sprite = 0x02020630 + 68*face, record = player + 100*index;
    if (face >= 64 || !(byte(c, sprite+62)&1) || (pixels && !menuIcon(c, sprite, pixels)))
        return false;
    unsigned sheet = word(c, sprite+12);
    if (!sheet) return false;
    *out = (BagMember){0};
    for (int i = 1; i <= 439; ++i) {
        if (word(c, 0x0857bca8 + 4*i) == sheet) { out->species = i; break; }
    }
    if (out->species == 412 && (byte(c, record+19)&7) == 6) {
        strcpy(out->name, "EGG");
        return true;
    }
    if (!out->species || out->species == 412 || byte(c, record+18) != 2 ||
        !readPartyName(c, record+8, 10, out->name)) return false;
    out->status = word(c, record+80);
    out->partner = partnerBag(c) && (StevenRows & (1 << index));
    out->held = held < 64 && (byte(c, 0x02020630 + 68*held + 62)&5) == 1;
    out->level = byte(c, record+84);
    out->hp = half(c, record+86);
    out->maxHP = half(c, record+88);
    // The party record commits first. The visible meter follows task data[0].
    if (word(c, task) == restoreHP && byte(c, team + 13) == (unsigned)index) {
      out->hp = half(c, task + 8);
      out->targetHP = half(c, task + 10);
      if (out->targetHP < out->hp || out->targetHP > out->maxHP)
        return false;
    }
    return out->level > 0 && out->level <= 100 && out->maxHP > 0 && out->hp <= out->maxHP;
}

static bool itemPrompt(const GameReadPort *c, BagMenuState *s, unsigned fn, unsigned list) {
    if (!selectedItem(c, s)) return false;
    unsigned battleUse = localBattleBag(c) || partnerBag(c)
                             ? word(c, itemTable + 44 * s->item + 36)
                             : 0;
    bool boost = s->pocket == 0 && battleUse == 0x080fe4b9;
    if (boost && (fn != printing || word(c, afterPrint) != refresh)) {
      // Battle stat items consume a stack before posting the result.
      if (fn == 0x080fe441) {
        s->prompt = BagUsing;
        s->ready = false;
        return true;
      }
      if (fn != printing || word(c, afterPrint) != 0x080fe409 ||
          half(c, task + 28) != 6 || word(c, window) != 0x1b0f0201 ||
          byte(c, 0x0203a140) != 6)
        return false;
      bool ready = s->ready;
      if (!printed(c, s, false))
        return false;
      // The task waits for a fresh button edge after the printer retires.
      if (!byte(c, printer + 27)) {
        s->waiting = true;
        s->ready = ready;
      }
      return true;
    }
    // Full storage, capped stats and failed escapes return to this list.
    // A successful escape still waits here for a tap before closing the Bag.
    bool ball = s->pocket == 1 && battleUse == 0x080fe395;
    bool escape = s->pocket == 0 && battleUse == 0x080fe5e5;
    if (fn == printing && half(c, task + 28) == 6 &&
        ((word(c, afterPrint) == refresh &&
          (fieldBag(c) || ball || boost || escape)) ||
         (word(c, afterPrint) == closing && escape && !s->trainerBattle))) {
      // A final use can remove the stack before this message starts. When
      // redrawing, the stock column immediately overwrites the text buffer.
      if (!byte(c, printer + 27)) {
        s->changing = true;
        s->ready = false;
        return true;
      }
      return word(c, window) == 0x1b0f0201 && byte(c, 0x0203a140) == 6 &&
             printed(c, s, false);
    }
    if (!fieldBag(c))
      return false;
    if ((fn == 0x080fe125 || fn == 0x080fe165) &&
        word(c, itemTable + 44*s->item + 28) == 0x080fe0bd) {
        s->prompt = BagUsing; // REPEL wind-up, no input
        s->ready = false;
        return true;
    }
    if (fn != amount && fn != yesNo && fn != tossed) return false;
    if (fn == yesNo && (word(c, 0x0203a138) != 0x081ad0cd ||
        word(c, 0x0203a13c) != 0x081ad011)) return false;
    if (s->pocket == 2 || s->pocket == 4) return false;
    s->cursor = half(c, task+10);
    s->selectedQuantity = half(c, task+12);
    s->quantity = half(c, task+24);
    if (s->quantity < 1 || s->quantity > s->selectedQuantity ||
        s->selectedQuantity > (s->pocket == 3 ? 999 : 99)) return false;
    // Window destruction and rebuilding the list can span multiple VBlanks.
    if ((fn != tossed && word(c, window) == 0xff) ||
        (fn == tossed && (half(c, 0x030022ec)&3) && byte(c, string4) != byte(c, 0x085e8ef9))) {
        s->changing = true;
        s->ready = false;
        return true;
    }
    if (!list || s->cursor != (int)(half(c, list+24) + half(c, list+26)) ||
        s->cursor+1 >= (int)half(c, list+12) || currentID(c, s->pocket, s->cursor) != s->item)
        return false;
    if (fn == amount) {
      return word(c, window) == 0x05111801 && tossAmount(c, s);
    }
    if (fn == yesNo) {
        s->choice = byte(c, menu+2);
        if (word(c, window) != 0x050f1801 || byte(c, menu+4) != 1 ||
            byte(c, menu+5) != 6 || s->choice > 1) return false;
        s->prompt = BagTossConfirm;
    } else {
        s->prompt = BagTossResult;
        s->waiting = true;
    }
    return menuText(c, string4, 96, s->message, sizeof(s->message));
}

// During setup neither the heap list nor its printed stock column is
// available. Read the current pocket, including removals by the Party menu.
// The saved scroll can extend past the new end until Bag clamps it.
static bool loadingPocket(const GameReadPort *c, BagMenuState *s,
                          BagEntry entry) {
  unsigned slot = pockets + 8 * s->pocket, base = word(c, slot);
  int limit = byte(c, slot + 4);
  if (!limit || limit > 64 || base < 0x02000000 || base > 0x0203ff00)
    return false;
  int count = 0;
  while (count < limit && half(c, base + 4 * count))
    ++count;
  s->count = count + 1; // Close Bag
  s->visible = s->count < 8 ? s->count : 8;
  unsigned pos = bag + 12 + 2 * s->pocket;
  int row = half(c, pos), first = half(c, pos + 10);
  if (row >= 8 || first > limit)
    return false;
  s->first = first > s->count - s->visible ? s->count - s->visible : first;
  s->cursor = s->first + (row < s->visible ? row : s->visible - 1);
  s->entry = entry;
  if (entry == BagEnteringBattle) {
    // Items, Balls, machines, Berries, Key Items. Match the game's live
    // table before reading count or quantity from a saved pocket.
    static const uint8_t capacities[] = {30, 16, 64, 46, 30};
    if ((unsigned)s->pocket >= sizeof(capacities) ||
        limit != capacities[s->pocket])
      return false;
    if (word(c, callback) == 0x08038421) {
      unsigned fade = (half(c, 0x02037fd8) >> 6) & 31;
      if (fade <= 16)
        s->lift = 16 - fade;
    }
    s->trainerBattle = (word(c, 0x02022fec) & 8) != 0;
  }
  s->ready = false;
  return true;
}

bool bagMenuRead(BagMenuState *out, uint8_t actions[6]) {
    if (!out || !actions || !bagMenuVisible()) return false;
    const GameReadPort *c = gameReadFrame();
    unsigned p = word(c, bag), fn = word(c, task);
    int pocket = byte(c, bag + 9);
    unsigned cb = word(c, callback);
    PyramidTransfer transit = pyramidTransfer(c, cb);
    bool pyramid =
        cb == pyramidRun || pyramidTeam(c) || transit.route != PyramidNone;
    if (pyramid)
      pocket = 0;
    if (pocket >= 5) return false;
    *out = (BagMenuState){.pocket = pocket, .actionCursor = -1, .selectedQuantity = -1,
                         .choice = -1, .memberCursor = -1, .neutral = !half(c, 0x030022ec),
                         .ready = !(byte(c, 0x02037fdb) & 128)};
    if (transit.route != PyramidNone) {
      out->pyramid = transit.route;
      if (transit.opening)
        return pyramidEntering(c, out);
      out->departing = true;
      out->ready = false;
      return true;
    }
    if (pyramid) {
      out->pyramid = pyramidRoute(c);
      if (cb == pyramidRun)
        return pyramidRead(c, out, actions);
    }
    if (bikeUse(c, cb)) {
      out->prompt = BagUsing;
      out->ready = false;
      return selectedItem(c, out);
    }
    unsigned lady = lilycoveBagActions(c);
    if ((cb == reloadBag && (lady || apprenticeBag(c))) || cb == openFieldBag ||
        ((cb == reloadBag || cb == returnBag) && fieldBag(c)))
      return loadingPocket(c, out, BagEnteringField);
    if (openingItems(c, cb))
      return loadingPocket(c, out, BagEnteringBattle);
    if (cb != runBag) return readTeam(c, out, cb, fn);
    out->blending = blenderBag(c);
    out->trainerBattle = byte(c,bag+8) == 1 && (word(c,0x02022fec) & 8);
    if (p < 0x02000000 || p > 0x0203f700 || !byte(c, task + 4)) return false;
    // After declining a TM/HM, the prompt is already gone but its
    // task survives while the cartridge rebuilds the pocket. Show the
    // current inventory with input suspended until the cursor is live.
    if (fn == yesNo && fieldBag(c) && pocket == 2 &&
        word(c, afterPrint) == 0x080fe025 && word(c, window) == 0xff &&
        word(c, 0x0203a138) == 0x080fe03d && word(c, 0x0203a13c) == refresh) {
      unsigned machine = half(c, bag + 40);
      return machine >= 289 && machine <= 346 &&
             loadingPocket(c, out, BagEnteringField) &&
             currentID(c, pocket, out->cursor) == machine;
    }
    // A pocket change destroys the old list before creating its replacement.
    // Retain the published page through these frames, with input suspended.
    unsigned list = listData(c);
    // The emulated VBlank can also catch the old choose task between
    // destroying its list and assigning the flip callback on the next line.
    if (fn == flip || fn == closing || fn == exitBag || (!list && fn == choose)) {
        out->departing = fn == closing || fn == exitBag;
        out->changing = !out->departing;
        out->ready = false;
        return true;
    }
    if (fn != choose && fn != context && fn != shortContext)
        return itemPrompt(c, out, fn, list);
    if (!list) return false;
    int count = half(c, list + 12), visible = half(c, list + 14);
    int first = half(c, list + 24), cursor = half(c, list + 26);
    int limit = byte(c, pockets + pocket * 8 + 4);
    if (count < 1 || count > limit + 1 || count > 65 || visible < 1 || visible > 8 ||
        first + visible > count || cursor >= visible) return false;
    int n = 0, selected = -1, stock = -1;
    if (fn == context || fn == shortContext) {
        n = byte(c, p + 0x828);
        selected = byte(c, menu+2);
        stock = half(c, task + 12);
        unsigned options = word(c, p + 0x820);
        if (lady &&
            (fn != shortContext || options != (n == 1 ? 0x08614046 : lady)))
          return false;
        bool valid = fn == shortContext ? (n == 1 || n == 2) : (n == 4 || n == 6);
        // Items and Key Items build their field grid in the live Bag
        // (Use / Check, Register / Deselect). Battle uses static tables.
        bool dynamic = fieldBag(c) && (pocket == 0 || pocket == 4) &&
                       n == 4 && options == p + 0x824;
        if (!valid || selected >= n || first + cursor == count - 1 ||
            (!dynamic && (options < 0x08000000 || options > 0x08fffffa))) return false;
        for (int i = 0; i < n; i++) {
            int id = byte(c, options + i);
            if (id > 9 && id != 14 && !(out->blending && id == 10) &&
                !(id == 11 && options == 0x0861404b && apprenticeBag(c)) &&
                !(lady && (id == 12 || id == 13)))
              return false;
            actions[i] = id;
        }
        if (actions[selected] == 14) return false; // blank grid position
    }
    // The list task starts before the stock tiles arrive. During
    // fade-in the cursor is live, but use the slots until input opens.
    if (fn == choose && !out->ready &&
        (fieldBag(c) || lady || apprenticeBag(c)))
      out->entry = BagEnteringField;
    out->first = first;
    out->count = count;
    out->visible = visible;
    out->cursor = first + cursor;
    out->actionCount = n;
    out->actionCursor = selected;
    out->selectedQuantity = stock;
    return true;
}

// Read the printed stock column directly from the field Bag window. The
// small Latin numerals are four pixels wide. Horizontal stroke counts
// disambiguate all but 0 and 8, whose midlines differ at the left edge.
// This remains independent of save-file quantity encoding and palette fades.
static int amountDigit(const GameReadPort *c, unsigned x, unsigned y) {
    unsigned signature = 0;
    bool left = false;
    for (unsigned j = 0; j < 9; j++) {
        unsigned sum = 0;
        for (unsigned i = 0; i < 4; i++) {
            unsigned tx = x+i, ty = y+j;
            unsigned tile = half(c, 0x0600f800 + 64*(ty/8) + 2*(tx/8)) & 1023;
            unsigned row = word(c, 0x06000000 + 32*tile + 4*(ty%8));
            bool ink = ((row >> (4 * (tx%8))) & 15) == 1;
            if (j == 4 && i == 0) left = ink;
            sum += ink;
        }
        signature = 10 * signature + sum;
    }
    switch (signature) {
        case 0: return -1; // leading space
        case 222222222: return left ? 0 : 8;
        case 211111113: return 1;
        case 222111114: return 2;
        case 221121122: return 3;
        case 222222411: return 4;
        case 411131113: return 5;
        case 221132222: return 6;
        case 411111111: return 7;
        case 222231122: return 9;
        default: return -2;
    }
}

static int stockCount(const GameReadPort *c, int row, int pocket) {
    if (pocket == 4) return 0;
    unsigned baseline = 20 + 16 * row;
    int total = 0;
    for (int col = pocket == 3 ? 2 : 1; col >= 0; --col) {
        int digit = amountDigit(c, 226 - 5*col, baseline);
        if (digit == -1 && !total && col) continue;
        if (digit < 0) return -1;
        total = total * 10 + digit;
    }
    return total > 0 ? total : -1;
}

static int currentID(const GameReadPort *c, int pocket, int index) {
    unsigned slot = pockets + 8*pocket;
    unsigned base = word(c, slot);
    if (base < 0x02000000 || base > 0x0203ff00 || index < 0 || index >= (int)byte(c, slot + 4))
        return -1;
    int id = half(c, base + 4*index);
    return id > 0 && id < 377 ? id : -1;
}

bool bagEntryRead(int index, char label[72], int *quantity) {
    BagMenuState state;
    uint8_t options[6];
    if (!label || !quantity || !bagMenuRead(&state, options) || index < state.first ||
        index >= state.first + state.visible) return false;
    const GameReadPort *c = gameReadFrame();
    if (state.pyramid) {
      if (state.entry != BagPublished) {
        *quantity = 0;
        if (index == state.count - 1) {
          strcpy(label, "CLOSE BAG");
          return true;
        }
        unsigned id = pyramidPreview(c, index, quantity);
        return id && menuText(c, itemTable + 44 * id, 14, label, 72);
      }
      unsigned p = word(c, pyramidMenu);
      unsigned name = word(c, p + 0x824 + 8 * index);
      *quantity = 0;
      return name == p + 0x87c + 24 * index &&
             (index == state.count - 1 || pyramidItem(c, index, quantity)) &&
             menuText(c, name, 24, label, 72);
    }
    if (state.entry != BagPublished) {
      *quantity = 0;
      if (index == state.count - 1) {
        strcpy(label, "CLOSE BAG");
        return true;
      }
      int id = currentID(c, state.pocket, index);
      if (id < 0 || !validItem(c, id))
        return false;
      if (state.pocket == 2) {
        if (id < 289 || id > 346)
          return false;
        unsigned move = half(c, 0x08615b94 + (id - 289) * 2);
        if (!move || move > 354)
          return false;
        int n = id >= 339 ? snprintf(label, 72, "HM%02d ", id - 338)
                          : snprintf(label, 72, "№%02d ", id - 288);
        if (!menuText(c, 0x0831977c + 13 * move, 13, label + n, 72 - n))
          return false;
        if (id >= 339)
          return true;
      } else {
        int n = state.pocket == 3 ? snprintf(label, 72, "№%02d ", id - 132) : 0;
        if (!menuText(c, itemTable + id * 44, 14, label + n, 72 - n))
          return false;
        if (state.pocket == 4)
          return true;
      }
      unsigned playerData = word(c, 0x03005d90);
      if (playerData < 0x02000000 || playerData > 0x0203ff50)
        return false;
      unsigned base = word(c, pockets + 8 * state.pocket);
      *quantity = half(c, base + 4 * index + 2) ^ half(c, playerData + 0xac);
      return *quantity > 0 && *quantity <= (state.pocket == 3 ? 999 : 99);
    }
    unsigned rows = word(c, bag + 32);
    if (rows < 0x02000000 || rows > 0x0203fdf8) return false;
    unsigned name = word(c, rows + index*8);
    if (name < 0x02000000 || name > 0x0203ffe8) return false;
    // The HM badge is a sprite. The text starts with a horizontal
    // offset followed by its number and the move name. HMs are reusable
    // and don't display a stock column, including while USE is open.
    if (state.pocket == 2 && index < state.count-1) {
        int item = currentID(c, state.pocket, index);
        if (item >= 339 && item <= 346) {
            if (half(c, name) != 0x13fc || byte(c, name+2) != 17 ||
                (int)byte(c, name+3) != 0xa1+item-338) return false;
            strcpy(label, "HM0");
            *quantity = 0;
            return menuText(c, name+3, 21, label+3, 69);
        }
    }
    if (!menuText(c, name, 24, label, 72)) return false;
    if (index == state.count - 1) {
        *quantity = 0;
        return word(c, rows + index*8 + 4) == 0xfffffffe;
    }
    if (currentID(c, state.pocket, index) < 0) return false;
    *quantity = state.actionCount && state.cursor == index && state.pocket != 4
        ? state.selectedQuantity : stockCount(c, index - state.first, state.pocket);
    return *quantity >= 0;
}

bool bagDescriptionRead(char detail[256]) {
    BagMenuState state;
    uint8_t options[6];
    if (!detail || !bagMenuRead(&state,options) || !state.visible) return false;
    const GameReadPort *c = gameReadFrame();
    if (state.moving) {
      strcpy(detail, state.message);
      return true;
    }
    if (state.pyramid && state.entry == BagPublished &&
        state.cursor == state.count - 1)
      return menuText(c, string4, 96, detail, 256);
    if (state.cursor == state.count - 1) {
      bool battle = state.entry == BagEnteringBattle ||
                    (state.entry == BagPublished && byte(c, bag + 8) == 1);
      strcpy(detail, state.blending ? "Choose a berry to continue."
                     : battle       ? "Return to the battle."
                                    : "Return to the field.");
      return true;
    }
    int id = !state.pyramid ? currentID(c, state.pocket, state.cursor)
             : state.entry == BagPublished
                 ? (int)pyramidItem(c, state.cursor, NULL)
                 : (int)pyramidPreview(c, state.cursor, NULL);
    if (state.pyramid && !id)
      return false;
    if (id < 0) return false;
    unsigned ptr = word(c, itemTable + id*44 + 20);
    return ptr >= 0x08000000 && ptr <= 0x08ffff80 && menuText(c, ptr, 128, detail, 256);
}

bool bagIconRead(uint32_t pixels[1024]) {
    if (!pixels || !bagMenuVisible()) return false;
    const GameReadPort *c = gameReadFrame();
    bool pyramid = word(c, callback) == pyramidRun;
    if (!pyramid && word(c, callback) != runBag)
      return false;
    unsigned state = word(c, pyramid ? pyramidMenu : bag);
    if (state < 0x02000000 || state > 0x0203f700) return false;
    for (int i = 0; i < 2; i++) {
      unsigned spriteID = byte(c, state + (pyramid ? 0x805 : 0x806) + i);
      if (spriteID >= 64)
        continue;
      unsigned sprite = 0x02020630 + 68 * spriteID;
      if ((byte(c, sprite + 62) & 5) == 1)
        return menuIcon(c, sprite, pixels);
    }
    return false;
}
