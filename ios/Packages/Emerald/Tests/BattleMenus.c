// Exercise the real transition readers with a synthetic controller packet.
#ifdef TEST_BAG
#include "Bag.c"
#else
#include "Party.c"
#endif
#include <assert.h>

static unsigned type, count, command, controller;
static unsigned readValue(unsigned address) {
  switch (address) {
  case 0x02022fec: return type;
  case 0x02024068: return 1;
  case 0x0202406c: return count;
  case 0x02023064: return command;
  case 0x03005d60: return controller;
  default: return 0;
  }
}

bool gameReadPort(GameReadPort *out) { return false; }
unsigned roamingOpponent(const GameReadPort *c) { return 0; }

static bool opens(unsigned flags, unsigned battlers) {
  GameReadPort c = {.advanced=true, .crc32=0x1f1c08fb,
                    .byte=readValue, .half=readValue, .word=readValue};
  type = flags;
  count = battlers;
#ifdef TEST_BAG
  command = BattleChooseItem;
  controller = 0x080598a5;
  return itemController(&c, controller);
#else
  command = BattleChooseParty;
  controller = 0x080597cd;
  return battlePicker(&c, battleScreen) == openingPicker;
#endif
}

int main(void) {
  assert(opens(4, 2));
  assert(opens(12, 2));
  assert(opens(0x14, 2));
  assert(opens(BattleSummitWild, 2));
  assert(opens(BattleTrainerDouble, 4));
  assert(opens(BattleTwoTrainers, 4));
  assert(!opens(0x14, 4));
  assert(!opens(0x14 | BattleRecorded, 2));
  assert(!opens(4 | 2, 2));
  assert(!opens(BattleSafari, 2));
  assert(!opens(BattleTowerSingle, 2));
  assert(!opens(BattleGolemWild, 2));
}
