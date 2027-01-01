// Field readback for the exact BPEE profile. The saved map number can
// change before the new grid arrives. Reject that intermediate state.
#include "GameRead.h"
#include "Game.h"
#include "Props.h"
#include "PyramidGrid.h"

// Layout swaps retain the header's map ID, warps and events. Require the
// saved layout number, loaded pointer and event table to agree. During a
// warp they can belong to different maps for a frame.
static unsigned alternateRegion(unsigned id) {
    switch (id) {
    case ShoalEntrance:
      return 168;
    case ShoalInner:
      return 169;
    case 0x2d00: return 46;  // Mirage Island
    case 0x2e00: return 319; // Route 131, open reef
    case 0x0d0f: return 441; // Mystery Events House, stairs accessible
    case 0x2418: return 326; // Seafloor Cavern, lava
    case 0x4f18: return 433; // Sky Pillar, intact floors
    case 0x5018: return 434;
    case 0x5118: return 435;
    case 0x5218: return 436;
    case 0x5418: return 437;
    case 0x5518: return 438;
    default: return 0;
    }
}

static unsigned mapHeader(const GameReadPort *c, unsigned id) {
    unsigned group = id & 255;
    if (group >= 34) return 0;
    unsigned table = c->word(0x08486578 + group * 4);
    if (table < 0x08000000 || table >= 0x09000000) return 0;
    unsigned header = c->word(table + (id >> 8) * 4);
    return header >= 0x08000000 && header < 0x09000000 ? header : 0;
}

// The route is visible from Littleroot before the live grid changes maps.
bool route101Grass(uint8_t *out) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !out) return false;
    unsigned header = mapHeader(c, 0x1000);
    if (!header) return false;
    unsigned layout = c->word(header);
    if (layout < 0x08000000 || layout > 0x09000000-24 ||
        c->word(layout) != 20 || c->word(layout+4) != 20) return false;
    unsigned grid = c->word(layout+12);
    if (grid < 0x08000000 || grid > 0x09000000-800) return false;
    for (int i = 0; i < 400; i++) {
        unsigned tile = c->half(grid + 2*i) & 1023;
        out[i] = (tile == 0xd || tile == 0x1c6 || tile == 0x1c7) ? 255 : 0;
    }
    return true;
}

static bool loadedAlternate(const GameReadPort *c, unsigned index, unsigned save,
                            unsigned header, unsigned layout) {
    return index && header && save >= 0x02000000 && save <= 0x02040000-52 &&
           !(save & 3) && c->half(save + 0x32) == index &&
           layout == c->word(0x08481dd4 + (index - 1) * 4) &&
           c->word(0x0203731c) == c->word(header + 4);
}

int regionPresentationID(int map) {
    unsigned index = alternateRegion(map);
    if (!index) return map;
    const GameReadPort *c = gameReadFrame();
    if (!c) return map;
    unsigned save = c->word(0x03005d8c);
    if (loadedAlternate(c, index, save, mapHeader(c, map),
                        c->word(0x02037318)) &&
        c->half(save + 4) == map) {
      int scene = shoalScene(map);
      return scene != map ? scene : map + 65536;
    }
    return map;
}

static int regionLayout(const GameReadPort *c) {
    unsigned save = c->word(0x03005d8c);
    if (save < 0x02000000 || save > 0x02040000 - 6) return -1;
    unsigned id = c->half(save + 4);
    unsigned header = mapHeader(c, id);
    if (!header) return -1;
    unsigned layout = c->word(0x02037318);
    if (loadedAlternate(c, alternateRegion(id), save, header, layout)) return (int)id;
    // The storm changes the lagoon's water metatiles and makes a temporary
    // reef in front of the gym. Read its real collision until the city clears.
    if (id == 0x0700 && layout == 0x08469200 && save <= 0x02040000-52 &&
        c->half(save+0x32) == 357 && c->word(0x0203731c) == 0x08527574)
        return (int)id;
    // Only the professor's lab swaps in this postgame gift table.
    if (id == 0x401 && layout == 0x08480dac) return (int)id;
    // Route 111 without Mirage Tower is the ordinary first visit. Both
    // layouts share the same 40 x 140 field and live object coordinates.
    if (id == 0x1a00 && layout == 0x08470bd8) return (int)id;
    if (layout < 0x08000000 || layout >= 0x09000000 || layout != c->word(header))
        return -1;
    return (int)id;
}

// Where the last warp leads. The cartridge writes it before the door opens or the screen fades.
int regionDestination(void) {
    const GameReadPort *c = gameReadFrame();
    if (!c) return -1;
    unsigned group = c->byte(0x020322e4), number = c->byte(0x020322e5);
    return group < 34 ? (int)(group | number << 8) : -1;
}

int regionMap(void) {
    const GameReadPort *c = gameReadFrame();
    if (!c || c->word(0x030022c4) != 0x08085e5d) return -1;
    return regionLayout(c);
}

// The map the player is on, in a battle or a menu too.
int regionPlace(void) {
    const GameReadPort *c = gameReadFrame();
    return c ? regionLayout(c) : -1;
}

void regionCells(uint16_t *out, int count) {
  int map = regionMap();
  if (map < 0)
    return;
  const GameReadPort *c = gameReadFrame();
  unsigned layout = c->word(0x02037318);
  unsigned w = c->word(layout), h = c->word(layout + 4);
  if (map == PyramidFloorMap && !pyramidGridSize(c, &w, &h))
    return;
  if (!w || !h || w > 1024 || h > 1024 || w * h != count ||
      (w + 15) * (h + 14) > 10240)
    return;
  for (unsigned z = 0; z < h; z++)
    for (unsigned x = 0; x < w; x++)
      *out++ = c->half(0x02032318 + 2 * ((z + 7) * (w + 15) + x + 7));
}

bool regionTileSolid(int mapID, int x, int z) {
    const GameReadPort *c = gameReadFrame();
    if (!c || mapID < 0 || regionLayout(c) != mapID) return false;
    unsigned layout = c->word(0x02037318);
    unsigned w = c->word(layout), h = c->word(layout + 4);
    if (mapID == PyramidFloorMap && !pyramidGridSize(c, &w, &h))
      return false;
    if (x < 0 || z < 0 || x >= (int)w || z >= (int)h ||
        (w + 15) * (h + 14) > 10240)
      return false;
    return c->half(0x02032318 + 2*((z+7)*(w+15)+x+7)) & 0xc00;
}

int regionProps(int mapID, FieldProp *result, int capacity) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !result || capacity <= 0 || mapID < 0)
      return 0;
    int live = regionLayout(c);
    if (live != mapID &&
        (shoalScene(live) != mapID || regionPresentationID(live) != mapID))
      return 0;
    // The field remains visible during the challenge pan. Keep its props
    // while the matching grid exists, without re-enabling field movement.
    if (c->word(0x030022c4) != 0x08085e5d) {
        RegionPhase phase = regionPhase();
        if (phase != RegionBattlePan && phase != RegionBattleLoad) return 0;
    }
    const unsigned save = c->word(0x03005d8c);
    const unsigned events = c->word(0x0203731c);
    if (save > 0x0203e000 || events < 0x08000000 || events >= 0x09000000) return 0;
    const unsigned count = c->byte(events);
    if (count > 64) return 0;

    // Use the live SaveBlock1 event templates. Supplied positions can
    // change after a script, and off-screen sprites need not exist at all.
    int used = 0;
    for (unsigned i = 0; i < count && used < capacity; i++) {
        const unsigned object = save + 0xc70 + 24*i;
        const unsigned graphic = c->byte(object + 1);
        if (graphic != 59 && graphic != 60 && graphic != 82 && graphic != 86) continue;
        const unsigned id = c->byte(object);
        const unsigned flag = c->half(object + 20);
        if (!id || id > 64 || flag >= 0x900) continue;
        if (flag && (c->byte(save + 0x1270 + flag/8) & (1u << (flag % 8)))) continue;
        FieldProp prop = {
            .id = id, .graphic = graphic,
            .x = (int16_t)c->half(object + 4),
            .z = (int16_t)c->half(object + 6),
        };
        if (graphic == 60) {
            const unsigned slot = c->half(object + 14);
            if (slot >= 128) continue;
            const unsigned tree = save + 0x169c + slot * 8;
            // High bit of stage locks the pre-planted tree clock, not its
            // visibility. The high nibble at byte 5 records watering.
            prop.berry = c->byte(tree);
            prop.stage = c->byte(tree + 1) & 0x7f;
            prop.yieldCount = c->byte(tree + 4);
            if (prop.stage > 5 || prop.berry > 43) continue;
            if (prop.stage >= 1 && prop.stage <= 4)
                prop.watered = (c->byte(tree + 5) & (1u << (3 + prop.stage))) != 0;
        }
        result[used++] = prop;
    }
    return used;
}

// The same party call is shared by several moves. Confirm the task as
// well as its caller before using the effect arguments as a species.
// They are a party index until the trainer actually releases the ball.
static int fieldCall(const GameReadPort *c, bool flash, unsigned *mon) {
  for (unsigned i = 0; i < 16; ++i) {
    unsigned task = 0x03005e00 + i * 40;
    if (c->byte(task + 4) != 1)
      continue;
    switch (c->word(task)) {
    case 0x081b5751: // return to field after choosing an HM in Party
      if (flash)
        return FieldFlashPrepare;
      break;
    case 0x0813552d: // throw
      return flash ? FieldFlashCall : 1;
    case 0x08135579: // show
    case 0x0813561d: // recall
      *mon = c->half(0x02038c08);
      if (!*mon || *mon > 411 || (*mon > 251 && *mon < 277) ||
          *mon != c->half(0x0203ccee))
        return 0;
      return flash ? FieldFlashCall : 1;
    }
  }
  return 0;
}

// Confirm the effect by both script and the obstacle in front of the
// trainer. Generic field moves, the Party UI and battles keep their own path.
int fieldObstacleRead(FieldObstacle *out) {
    const GameReadPort *c = gameReadFrame();
    if (!out || !c || !gameLocked()) return 0;
    unsigned phase, graphic, partner = 0;
    switch (c->word(0x03000e48)) {
    case 0: { // Flash is invoked from Party, before setflashradius.
      if (c->word(0x0203ceec) != 0x08137179 ||
          c->word(0x0203cec8) != 0x080860c9 || c->byte(0x02037318 + 21) != 1 ||
          regionMap() < 0)
        return 0;
      unsigned level = c->byte(c->word(0x03005d8c) + 0x30);
      if (level < 2 || level > 7)
        return 0;
      graphic = 0;
      phase = fieldCall(c, true, &partner);
      if (!phase)
        return 0;
      break;
    }
    case 0x082908f7: // Strength on a boulder in front of the trainer
      graphic = 87;
      phase = fieldCall(c, false, &partner);
      if (!phase)
        return 0;
      break;
    case 0x082906ff: graphic=82; phase=1; break;
    case 0x0829071a: graphic=82; phase=2; break;
    case 0x082907ea: graphic=86; phase=1; break;
    case 0x08290805: graphic=86; phase=2; break;
    default: return 0;
    }
    if (regionMap() < 0) return 0;
    unsigned avatar = 0;
    for (unsigned i=0; i<16; ++i) {
        unsigned o=0x02037350+36*i;
        if ((c->byte(o)&1) && c->byte(o+8)==255) { avatar=o; break; }
    }
    if (!avatar ||
        c->byte(avatar + 28) != (phase == FieldFlashPrepare ? 255 : 57))
      return 0;
    unsigned face=c->byte(avatar+24)&15;
    if (face<1 || face>4) return 0;
    int x=(int)c->half(avatar+16)+(face==4)-(face==3);
    int z=(int)c->half(avatar+18)+(face==1)-(face==2);
    if (phase == FieldFlashPrepare || phase == FieldFlashCall) {
      *out = (FieldObstacle){0, phase, 255, x - 7, z - 7, partner};
      return (int)phase;
    }
    for (unsigned i=0; i<16; ++i) {
        unsigned o=0x02037350+36*i;
        if (!(c->byte(o)&1) || c->byte(o+5)!=graphic ||
            c->half(o+16)!=x || c->half(o+18)!=z) continue;
        unsigned id=c->byte(o+8), move=c->byte(o+28);
        if (!id || id>64 || (phase==2 && move!=(graphic==82?91:90) && move!=255)) return 0;
        if (graphic == 87) {
          if (move != 255)
            return 0;
          *out = (FieldObstacle){graphic, phase, id, x - 7, z - 7, partner};
          return (int)phase;
        }
        // The field-effect arguments contain the visible party species once
        // its show-mon task has started. Do not guess from the last battle.
        unsigned mon=c->half(0x02038c08);
        if (mon!=c->half(0x0203ccee) || mon>411 || (mon>251 && mon<277)) mon=0;
        *out=(FieldObstacle){graphic, phase, id, x-7, z-7, mon};
        return (int)phase;
    }
    return 0;
}

int ferryPassenger(void) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !gameLocked()) return -1;
    switch (regionMap()) {
    case 0x1300: case 0x1400: case 0x1500: case 0x0b00:
    case 0x1600: case 0x1700: case 0x1800: break;
    default: return -1;
    }
    int graphic = -1;
    bool boat = false;
    for (unsigned i = 0; i < 16; i++) {
        unsigned o = 0x02037350 + 36*i;
        if (!(c->byte(o) & 1) || c->byte(o + 4) >= 64) continue;
        unsigned id = c->byte(o + 8), gfx = c->byte(o + 5);
        bool hidden = c->byte(o + 1) & 32;
        if (id == 255 && hidden && (gfx == 0 || gfx == 89)) graphic = gfx;
        if ((id == 1 || id == 4 || id == 7) && !hidden && gfx == 88) boat = true;
    }
    return boat ? graphic : -1;
}

// The S.S. Tidal keeps the player hidden at the gangway until the
// destination loads. Only accept its shared boarding delay and travel
// script, paired with the live liner that is moving away from this quay.
// Return elapsed boarding ticks so a mid-script restore is deterministic.
int linerPassenger(int localID, FieldActor *out) {
  const GameReadPort *c = gameReadFrame();
  int map = regionMap();
  if (!out || !c || !gameLocked() || (map != 0x0909 && map != 0x0a0d))
    return -1;
  unsigned pc = c->word(0x03000e48), pause = c->half(0x020375c8);
  if ((pc != 0x082721e5 && pc != 0x082721ef) || pause > 60 ||
      (pc == 0x082721ef && pause))
    return -1;
  unsigned player = 0, ship = 0;
  for (unsigned i = 0; i < 16; ++i) {
    unsigned o = 0x02037350 + 36 * i;
    if (!(c->byte(o) & 1) || c->byte(o + 4) >= 64)
      continue;
    unsigned id = c->byte(o + 8), graphic = c->byte(o + 5);
    bool hidden = c->byte(o + 1) & 32;
    if (id == 255 && hidden && (graphic == 0 || graphic == 89))
      player = o;
    if (id == localID && !hidden && graphic == 140)
      ship = o;
  }
  if (!player || !ship)
    return -1;
  int x = c->half(player + 16) - 7, z = c->half(player + 18) - 7;
  int travel = c->half(ship + 16) - 7 - x;
  if (c->half(ship + 18) != z + 6 || travel < 0 || travel > 7 ||
      (pause && travel))
    return -1;
  *out = (FieldActor){
      255, x, z,     c->byte(player + 24) & 15, c->byte(player + 28), x,
      z,   1, false, c->byte(player + 5)};
  return 60 - (int)pause;
}

// Surfable tiles have no ordinary collision bit. When walking, the local
// steering grid must stop at the same shore as the cartridge. Keep passable
// shallows and elevated bridges open. Never alter the map in the core.
void shoreFootGrid(uint16_t *cells, int count) {
    const GameReadPort *c = gameReadFrame();
    if (!cells || count <= 0 || count > 10240 || !c || regionMap() < 0) return;
    unsigned layout = c->word(0x02037318), traits[2];
    for (int k=0; k<2; ++k) {
        unsigned set = c->word(layout + 16 + 4*k);
        if (set < 0x08000000 || set >= 0x09000000) return;
        traits[k] = c->word(set + 16);
        if (traits[k] < 0x08000000 || traits[k] >= 0x09000000) return;
    }
    for (int i=0; i<count; ++i) {
        if ((cells[i] & 0xfc00) != 0x1000) continue;
        unsigned tile = cells[i] & 0x3ff;
        unsigned behavior = c->byte(traits[tile >> 9] + 2*(tile & 511));
        if ((behavior >= 0x10 && behavior <= 0x15) ||
            (behavior >= 0x50 && behavior <= 0x53) || behavior == 0x19 ||
            behavior == 0x22 || behavior == 0x2a)
            cells[i] |= 0x0400;
    }
}

// Avatar flags flip before the board and dismount jumps. Read the script's
// actual task and jump counter so a mid-jump reload resumes in the air.
int fieldSurfRead(SurfState *out) {
    const GameReadPort *c = gameReadFrame();
    if (!out || !c || c->word(0x030022c4) != 0x08085e5d) return 0;
    unsigned flags = c->byte(0x02037590);
    bool swimming = flags & 8, diving = (flags & 16) && c->byte(0x02037318+23) == 5;
    if (!swimming && !diving && !gameLocked()) return 0;
    unsigned phase = 0, call = 0;
    bool dive = false;
    if (gameLocked()) {
        for (int i=0; i<16; ++i) {
            unsigned t = 0x03005e00 + i*40;
            if (c->byte(t+4) != 1) continue;
            unsigned fn = c->word(t);
            if (swimming && fn == 0x080b8d85) phase = 1;
            if (!swimming && fn == 0x0808c815) phase = 4;
            // Task_UseDive remains active through the field partner call.
            // Use the scrolling offset in that child task to time the
            // stroke. A held A, the Yes/No menu or Surf alone never fires it.
            if (fn == 0x080b750d && c->half(t+8) == 2) dive = true;
            if (fn == 0x080b8555) {
                int scroll = -(int16_t)c->half(t+18);
                if (scroll >= 0 && scroll <= 1248) call = 1 + scroll/16;
            }
        }
    }
    if (!phase && !swimming && !diving) return 0;
    for (int i=0; i<16; ++i) {
        unsigned a = 0x02037350 + 36*i;
        if (!(c->byte(a)&1) || c->byte(a+8)!=255) continue;
        unsigned g=c->byte(a+5), slot=c->byte(a+4);
        if (slot>=64) return 0;
        int mon=c->half(0x0203ccee);
        if (!mon || mon>411 || (mon>251 && mon<277)) mon=0;
        if (diving && (g == 111 || g == 112)) {
            *out = (SurfState){mon,dive ? (call ? call : 80) : 0};
            return 5;
        }
        if (phase==1 && (g==0 || g==89 || g==3 || g==93)) {
            if (mon!=c->half(0x02038c08)) mon=0;
            *out=(SurfState){ mon,0 };
            return 1;
        }
        if (g!=2 && g!=92) return 0;
        if (!phase) {
            *out=(SurfState){mon,dive ? (call ? call : 80) : 0};
            return 3;
        }
        unsigned action=c->byte(a+28);
        if (action<58 || action>61) return 0;
        int frame=c->half(0x02020630 + 68*slot + 58);
        if (frame>32) return 0;
        *out=(SurfState){mon,frame};
        return phase==4 ? 4 : 2;
    }
    return 0;
}

// English BPEE. The two station scripts suspend at different instructions
// while the shared cable animation runs. Its counter survives a save-state
// restore, including the one held frame at the change of scenery.
int fieldCableRead(FieldCable *out) {
    const GameReadPort *c = gameReadFrame();
    if (!c || !out) return 0;
    unsigned script = c->word(0x03000e48);
    int source = script == 0x0822ab65 ? 19 : script == 0x0822ac99 ? 0x113 : -1;
    if (source < 0 || regionLayout(c) != source) return 0;
    int tick = -1;
    switch (c->word(0x030022c4)) {
    case 0x08085e5d: case 0x0814fcc9:
        if (!gameLocked()) return 0;
        break;
    case 0x0815023d: case 0x08150259:
        tick = c->half(0x02002de6);
        if (tick > 617) return 0;
        break;
    default: return 0;
    }
    // The original hero object remains alive even after the OBJ graphics
    // have been replaced. Do not infer protagonist choice from a save name.
    for (unsigned i = 0; i < 16; i++) {
        unsigned o = 0x02037350 + i*36;
        if (!(c->byte(o) & 1) || c->byte(o+8) != 255) continue;
        int graphic = c->byte(o+5);
        if (graphic != 0 && graphic != 89) return 0;
        *out = (FieldCable){source, graphic, tick};
        return tick < 0 ? 1 : 2;
    }
    return 0;
}

// InsideOfTruck, on new game only. Task data[1] resets at each
// transition. During braking it stops, and the two child tasks take over.
int truckFrame(void) {
    const GameReadPort *c = gameReadFrame();
    if (!c || regionMap() != 0x2819 || !gameLocked()) return -1;
    unsigned task = 0x03005e00 + 4 * 40;
    if (c->byte(task + 4) != 1 || c->word(task) != 0x080fb36d) return -1;
    int age = c->half(task + 10);
    switch (c->half(task + 8)) {
    case 0: return age < 90 ? age : -1;
    case 1: return age < 150 ? 90 + age : -1;
    case 2: return age < 301 ? 240 + age : -1;
    case 3: {
        unsigned child = c->half(task + 14);
        if (child >= 16) return -1;
        unsigned slot = 0x03005e00 + child * 40;
        if (c->byte(slot + 4) == 0) return 654;
        unsigned fn = c->word(slot);
        if (fn != 0x080fb1ad && fn != 0x080fb2c1) return -1;
        int step = c->half(slot + 8) + 6*c->half(slot + 10);
        return step >= 1 && step < 114 ? 540 + step : -1;
    }
    case 4: return age < 90 ? 655 + age : -1;
    case 5: return age <= 120 ? 745 + age : -1;
    default: return -1;
    }
}

// Facility trainer battles share a transition task. The overworld can
// start it one tick before advancing past the script wait. Pike wild
// battles use the wild task with no paused trainer script.
static bool facilityEntry(const GameReadPort *c, unsigned callback) {
  unsigned script = c->word(0x03000e48);
  unsigned flags = c->word(0x02022fec) | 4u;
  unsigned id = c->half(0x02038bca), count = c->byte(0x020244e9);
  bool pike =
      (flags == PikeSingle || flags == PikePair || flags == PikeWild) &&
      (callback == 0x08085e5d || callback == 0x08085e51) &&
      pikeRoster(c, flags, regionLayout(c),
                 script + (callback == 0x08085e5d && flags != PikeWild));
  bool arena = (callback == 0x08085e5d && script == 0x08257b94) ||
               (callback == 0x08085e51 && script == 0x08257b95);
  bool tent = (callback == 0x08085e5d && script == 0x08209a0a) ||
              (callback == 0x08085e51 && script == 0x08209a0b);
  bool tower = (callback == 0x08085e5d && script == 0x08242136) ||
               (callback == 0x08085e51 && script == 0x08242137);
  unsigned next = script + (callback == 0x08085e5d);
  bool challenge =
      (callback == 0x08085e5d || callback == 0x08085e51) &&
      ((next == 0x0824c468 &&
        (flags == BattleDomeSingle || flags == BattleDomeDouble)) ||
       (id == 1022 && flags == BattleFactorySingle && next == 0x0825b104) ||
       ((script == 0x0825aee7 || script == 0x0825aee8) &&
        (flags == BattleFactorySingle || flags == BattleFactoryDouble)) ||
       (tower && (flags == BattleTowerMulti || flags == BattleTowerDouble)));
  // The maze keeps its script PC through the entire pan and takes
  // the wild transition even for trainers. The summit uses waitstate.
  bool pyramid =
      pyramidBattle(flags) &&
      (callback == 0x08085e5d || callback == 0x08085e51) &&
      pyramidRoster(c, flags, regionLayout(c),
                    id == PyramidKing && flags == PyramidSingle ? next
                                                                : script);
  if (!pike && !tent && !arena && !tower && !challenge && !pyramid)
    return false;
  int map = regionLayout(c);
  if (c->crc32 != 0x1f1c08fb ||
      (tent && !slateportBattle(c, flags, map, id, count)) ||
      (arena && !battleArenaRoster(flags, map, id, count)) ||
      (challenge && !challengeRoster(c, flags, map, id, count)) ||
      (tower && !challenge && !battleTowerRoster(flags, map, id, count)))
    return false;
  unsigned start = flags == PikeWild || (pyramid && map == PyramidFloorMap)
                       ? 0x080b05f1
                       : 0x08163a8d;
  for (unsigned i = 0; i < 16; ++i) {
    unsigned p = 0x03005e00 + 40 * i;
    if (c->byte(p + 4) == 1 && c->word(p) == start)
      return true;
  }
  return false;
}

// Read only the known non-interactive transition callbacks in BPEE.
// A lock, a palette fade or the absence of the player alone is insufficient:
// all three also occur in menus which must retain their original video.
// A Strength push commits the target grid cell before the sprite moves.
// Only follow a live push when the trainer, object slot and motion agree.
// townActors continues to provide the actual sub-tile motion during the lock.
static bool pushing(const GameReadPort *c, unsigned task) {
  unsigned slot = c->half(task + 10), facing = c->half(task + 12);
  if (slot >= 16 || facing < 1 || facing > 4 || c->half(task + 8) != 2)
    return false;
  unsigned objects = 0x02037350, rock = objects + 36 * slot;
  unsigned id = c->byte(rock + 8);
  if (!id || id > 64 || !(c->byte(rock) & 1) || c->byte(rock + 5) != 87 ||
      c->byte(rock + 28) != 3 + facing)
    return false;
  int dx = (facing == 4) - (facing == 3), dz = (facing == 1) - (facing == 2);
  for (unsigned i = 0; i < 16; ++i) {
    unsigned hero = objects + 36 * i;
    if (!(c->byte(hero) & 1) || c->byte(hero + 8) != 255)
      continue;
    return c->byte(hero + 28) == 28 + facing &&
           (c->byte(hero + 24) & 15) == facing &&
           (int)c->half(rock + 16) == (int)c->half(hero + 16) + 2 * dx &&
           (int)c->half(rock + 18) == (int)c->half(hero + 18) + 2 * dz;
  }
  return false;
}

// A pad can move to another room on the very same map. Resolve the goal
// from the live warp event, never from the preceding camera or grid.
static bool padArrival(const GameReadPort *c, unsigned parent, unsigned spin,
                       WarpPad *out) {
  int map = regionLayout(c);
  if ((map != 0x1818 && map != 0x1918) || !parent ||
      c->half(parent + 8) != !!spin)
    return false;
  unsigned b = c->word(0x03005d8c);
  unsigned events = c->word(0x0203731c);
  unsigned index = c->byte(0x020322e6);
  if (b > 0x02040000 - 7 || c->half(0x020322e4) != map ||
      c->byte(b + 6) != index || events != c->word(mapHeader(c, map) + 4) ||
      index >= c->byte(events + 1))
    return false;
  unsigned goal = c->word(events + 8) + 8 * index;
  int x = c->half(goal), z = c->half(goal + 2);
  if (c->half(b) != x || c->half(b + 2) != z)
    return false;

  // The spinning child starts one tick late. Its Y value is absolute
  // sixteenths of a pixel. Use its decelerating fall and live turn count
  // (including a held VBlank), then the two grounded turns.
  WarpPad pad = {.altitude = 1};
  if (spin) {
    int stage = c->half(spin + 8), turn = c->half(spin + 10);
    int speed = c->half(spin + 12), y = (int16_t)c->half(spin + 14);
    int floor = c->half(spin + 16), contact = c->half(spin + 24);
    if (floor != 112 || turn >= 8 || speed < 4 || speed > 113 || y < -512 ||
        y > 16 * floor + 3)
      return false;
    if (stage == 1 && !contact && y < 16 * floor) {
      pad.tick = speed > 4 ? (116 - speed) / 3 : 32 + turn;
      pad.altitude = (16 * floor - y) / (16.f * (floor + 32));
    } else if (stage == 2 && contact <= 8 && y >= 16 * floor) {
      pad.tick = 40 + contact;
      pad.altitude = 0;
    } else if (stage == 3 && contact == 9 && turn && y >= 16 * floor) {
      pad.tick = 48 + turn;
      pad.altitude = 0;
    } else {
      return false;
    }
  }
  // While the trainer is above the 160px viewport, the sprite is culled
  // for four frames. The active player object remains on the landing pad.
  for (unsigned i = 0; i < 16; i++) {
    unsigned o = 0x02037350 + i * 36;
    if (!(c->byte(o) & 1) || c->byte(o + 8) != 255 || !(c->byte(o + 2) & 1))
      continue;
    int face = c->byte(o + 24) & 15;
    if ((c->byte(o + 1) & 32) || c->byte(o + 4) >= 64 ||
        c->half(o + 16) != x + 7 || c->half(o + 18) != z + 7 || face < 1 ||
        face > 4)
      return false;
    pad.hero = (FieldActor){255, x, z, face,  c->byte(o + 28),
                            x,   z, 1, false, c->byte(o + 5)};
    if (out)
      *out = pad;
    return true;
  }
  return false;
}

// In the Frontier courts, an event actor plays the entrant while the
// hidden player tracks the director's camera. Read its position only. The
// actors still come from the live object list, including staged walk-ons.
static bool frontierStage(const GameReadPort *c, int map) {
  unsigned save = c->word(0x03005d8c);
  if (save < 0x02000000 || save > 0x02040000 - 0x153c || (save & 3))
    return false;
  unsigned mode = c->half(save + 0x1538), facility = c->half(save + 0x153a);
  unsigned pc = c->word(0x03000e48);
  switch (map) {
  case 0x0f1a: // partner hall exit
    return facility == 0 && mode == 2 && pc == 0x08243ef5;
  case 0x101a: // pair walk-on
  case 0x111a: // paired court
    return facility == 0 && mode == 2;
  case 0x121a:
  case 0x131a:
  case 0x141a:
  case 0x151a:
    return facility == 1 && mode <= 1;
  case 0x161a:
  case 0x171a:
  case 0x181a:
    return facility == 2 && mode <= 1;
  case 0x1c1a:
  case 0x1d1a:
  case 0x1e1a:
    return facility == 3 && mode == 0;
  case 0x211a:
    return facility == 4 && mode <= 1;
  default:
    return false;
  }
}

bool facilityCamera(int map, FieldActor *out) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !out || c->crc32 != 0x1f1c08fb ||
      c->word(0x030022c4) != 0x08085e5d || regionLayout(c) != map)
    return false;
  unsigned object = slateportCamera(c, map);
  if (!object) {
    // The Factory releases the entry lock for one tick before starting
    // its walk-on. The hidden camera object remains installed throughout.
    bool arriving = map == BattleFactoryRoom && !c->word(0x03000e48) &&
                    c->word(0x03005e00) == 0x080ab1b1 &&
                    c->word(0x030022cc) == 0x08086391;
    if (!frontierStage(c, map) || (!c->byte(0x03000f2c) && !arriving))
      return false;
    unsigned index = c->byte(0x02037594);
    object = 0x02037350 + 36 * index;
    if (index >= 16 || c->byte(object + 8) != 255 ||
        (c->word(object) & 0x12001) != 0x12001)
      return false;
  }
  unsigned x = c->half(object + 16) - 7, z = c->half(object + 18) - 7;
  unsigned layout = c->word(0x02037318);
  if (x >= c->word(layout) || z >= c->word(layout + 4))
    return false;
  *out = (FieldActor){.id = 255,
                      .tx = x,
                      .tz = z,
                      .face = c->byte(object + 24) & 15,
                      .action = 255,
                      .x = x,
                      .z = z,
                      .phase = 1,
                      .graphic = c->byte(object + 5)};
  return true;
}

// An escorted door hides the sprite while the animation and music fade
// continue. Use that active player object only as the camera anchor. Keep
// sampling NPCs and the palette, including after a mid-script restore.
int fieldDoorExit(RegionPhase phase, FieldActor *anchor) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !anchor || c->crc32 != 0x1f1c08fb)
    return -1;
  unsigned pc = c->word(0x03000e48);
  bool entering = phase == RegionEnter;
  bool closing = phase == RegionScript;
  int map;
  if (entering)
    map = 0x1a00;
  else if (closing && pc == 0x081dc3d4)
    map = 0;
  else if (closing && (pc == 0x0823f18e || pc == 0x0823f194))
    map = 0x051a;
  else if ((closing && pc == 0x08241b11) ||
           (phase == RegionFade && (pc == 0x08241b34 || pc == 0x08241b35)))
    map = 0x071a;
  else if (phase == RegionFade && (pc == 0x081dc3e3 || pc == 0x081dc3e4))
    map = 0;
  else if (phase == RegionFade && (pc == 0x0823f12e || pc == 0x0823f134))
    map = 0x051a;
  else
    return -1;
  unsigned events = c->word(0x0203731c);
  if (regionLayout(c) != map || c->word(mapHeader(c, map) + 4) != events)
    return -1;
  for (unsigned i = 0; i < 16; ++i) {
    unsigned o = 0x02037350 + i * 36;
    if (c->byte(o + 8) != 255 || (c->word(o) & 0x12001) != 0x12001)
      continue;
    int x = c->half(o + 16) - 7, z = c->half(o + 18) - 7;
    unsigned warps = c->word(events + 8);
    // The Tower corridor has no warp events. Its script moves the
    // escort and player out of view, then warps directly to the court.
    bool corridor = map == 0x071a;
    bool found =
        corridor && !c->byte(events + 1) && c->word(0x08241b2c) == 0xff081a39 &&
        (closing || regionDestination() == BattleTowerRoom) &&
        (unsigned)x < c->word(0x0844d130) && (unsigned)z < c->word(0x0844d134);
    for (unsigned j = 0; j < c->byte(events + 1); ++j) {
      unsigned door = warps + 8 * j;
      if (c->half(door) == x && c->half(door + 2) == z)
        found = true;
    }
    if (!found)
      return -1;
    float t = entering || corridor ? 0 : 1;
    for (unsigned j = 0; closing && j < 16; ++j) {
      unsigned p = 0x03005e00 + 40 * j;
      if (c->byte(p + 4) != 1 || c->word(p) != 0x0808a655)
        continue;
      if (c->half(p + 8) != 0x0849 || c->half(p + 10) != 0x6fa0 ||
          c->half(p + 20) != x + 7 || c->half(p + 22) != z + 7 ||
          c->half(p + 16) >= 4 || c->half(p + 18) > 4)
        return -1;
      t = (c->half(p + 16) * 5 + c->half(p + 18)) / 20.f;
    }
    *anchor = (FieldActor){255,
                           x,
                           z,
                           c->byte(o + 24) & 15,
                           255,
                           x,
                           z + 0.18f * t * t * (3 - 2 * t),
                           1,
                           false,
                           c->byte(o + 5)};
    return phase == RegionFade ? (c->half(0x02037fd8) >> 6) & 31 : 0;
  }
  return -1;
}

// BPEE: Steven on the bridge and the Fortree path both show the object
// and then delay. The sound task ends before the delay does. Use the
// actual delay operand and counter, including after a mid-script restore.
float fieldScopeRemaining(int localID) {
  const GameReadPort *c = gameReadFrame();
  if (!c || c->crc32 != 0x1f1c08fb || c->word(0x030022c4) != 0x08085e5d ||
      !gameLocked() || c->word(0x03000e44) != 0x08099d95)
    return 0;
  unsigned pc = c->word(0x03000e48);
  if ((pc != 0x081f56dd && pc != 0x081e2661) || c->byte(pc - 3) != 0x28)
    return 0;
  unsigned length = c->byte(pc - 2) | (c->byte(pc - 1) << 8);
  unsigned left = c->half(0x020375c8);
  if (!left || left > length)
    return 0;

  // The bridge also has a reflection and another invisible Kecleon.
  // Require the newly visible field actor, never a distant template.
  FieldActor actors[24];
  int count = townActors(actors);
  for (int i = 0; i < count; i++) {
    if (actors[i].graphic == 204 && !actors[i].distant &&
        (!localID || actors[i].id == localID))
      return (float)left / length;
  }
  return 0;
}

RegionPhase regionPhase(void) { return regionReadPhase(0); }

// A stair warp can destroy the map-name task one VBlank before BG0
// clears. Without the task, require the entire BPEE frame and text grid.
static bool retiringCaption(const GameReadPort *c, unsigned bg) {
  unsigned border = 0xe21d, text = 0xe107;
  for (unsigned y = 0; y < 5; y++)
    for (unsigned x = 0; x < 12; x++) {
      unsigned tile = y && y < 4 && x && x < 11 ? text++ : border++;
      if (c->half(bg + 64 * y + 2 * x) != tile)
        return false;
    }
  return true;
}

RegionPhase regionReadPhase(WarpPad *landing) {
  const GameReadPort *c = gameReadFrame();
  if (!c)
    return RegionIdle;
  unsigned callback = c->word(0x030022c4);
  if (facilityEntry(c, callback))
    return RegionBattlePan;
  switch (callback) {
  case 0x0819a515:
  case 0x0819dc1d:
    return factoryBoardSetup(c, callback) ? RegionFactorySetup : RegionIdle;
  case 0x08085fcd:
  case 0x08137201:
  case 0x08085ffd:
    return RegionLoad;
  case 0x081371d5:
    // The loader runs a separate transition task between its two
    // callbacks at a cave mouth. Accept only those timed passes.
    if (c->byte(0x03005e04) != 1)
      return RegionIdle;
    switch (c->word(0x03005e00)) {
    case 0x08137405:
    case 0x08137421:
    case 0x081374c5:
    case 0x0813750d:
    case 0x08137575: // into daylight
    case 0x081375bd:
    case 0x081375d9:
    case 0x08137679:
    case 0x081376dd: // going underground
      return RegionLoad;
    default:
      return RegionIdle;
    }
  case 0x08133f0d:
    return RegionStarterLoad;
  case 0x08036761:
  case 0x08036fad:
    return RegionBattleLoad;
  case 0x08038421:
    // Eight setup frames before BattleReader can identify both slots.
    // Never bridge a selection, a move, a switch or an unknown script.
    switch (c->word(0x03005d04)) {
    case 0x08039ecd:
    case 0x0803abc1:
    case 0x0803ac35:
    case 0x0803ac85:
      return RegionBattleLoad;
    case 0x0803de41:
    case 0x0803deb5:
    case 0x0803df71:
      if (c->byte(0x0202433a) && !c->word(0x02024068))
        return RegionBattleEnd;
      break;
    }
    return RegionIdle;
  case 0x080861cd:
  case 0x080860f5:
  case 0x080860c9: // Wild win, before field reload
    return RegionBattleReturn;
  case 0x08085f59: // Lost battle. The cartridge heals the party before
                   // reloading the field.
    return RegionWhiteOut;
  case 0x08085e51: { // Overworld suspended while the battle task runs.
    // BPEE sets the battle-started bit (4) after the overworld pan.
    // Only admit the local battle types the live readers can stage.
    // Steven starts a separate local multi-battle task after selection.
    unsigned startTask = 0x080b05f1;
    switch (c->word(0x02022fec) | 4u) {
    case 4:
    case 12:
    case BattleTrainerDouble:
    case BattleTwoTrainers:
    case BattleSummitWild:
      break;
    case BattleGolemWild:
    case BattleStormWild:
    case BattleDroughtWild:
      if (!caveOpponent(c, c->word(0x02022fec) | 4u))
        return RegionIdle;
      break;
    case BattleRoamerWild:
      if (!roamingOpponent(c))
        return RegionIdle;
      break;
    case IslandWild:
      if (!islandOpponent(c))
        return RegionIdle;
      break;
    case BattleHillSingle:
    case BattleHillPair:
      if (!hillTemplates(c, c->word(0x03005d8c)) ||
          c->word(0x03000e48) != 0x08271455)
        return RegionIdle;
      break;
    case BattlePalaceSingle:
    case BattlePalaceDouble:
      if (c->crc32 != 0x1f1c08fb || c->word(0x03000e48) != 0x0824fe20 ||
          !palaceRoster(c->word(0x02022fec) | 4u, regionLayout(c),
                        c->half(0x02038bca), c->byte(0x020244e9),
                        c->word(FacilityTrainerPool)))
        return RegionIdle;
      startTask = 0x08163a8d;
      break;
    case BattleStevenTeam:
      if (c->crc32 != 0x1f1c08fb || c->word(0x03000e48) != 0x08224050 ||
          regionLayout(c) != 0x0a0e || c->half(0x02038bce) != 3075)
        return RegionIdle;
      startTask = 0x08163a8d;
      break;
    default:
      return RegionIdle;
    }
    for (unsigned i = 0; i < 16; i++) {
      unsigned p = 0x03005e00 + 40 * i;
      if (c->byte(p + 4) == 1 && c->word(p) == startTask)
        return RegionBattlePan;
    }
    return RegionIdle;
  }
  case 0x08085e5d:
    break;
  default:
    return RegionIdle;
  }
  if (!gameLocked() || (c->half(0x04000000) & 0x180) != 0x100 ||
      c->half(0x04000008) != 0x1f08)
    return RegionIdle;
  // These two script sequences fade out, play a fanfare with the
  // palette black for 160 ticks, then restore the same room. The music
  // task alone is also used by interactive scenes and menus.
  unsigned script = c->word(0x03000e48);
  if (islandScript(c, script) || caveScript(c, script))
    return RegionScript;
  bool resting = script == 0x08272085 || script == 0x08272089 ||
                 ((script == 0x0820bc62 || script == 0x0820bc66) &&
                  regionLayout(c) == 0x0809);
  RegionPhase phase = resting ? RegionRest : RegionIdle;
  bool caption = false;
  bool award = false, preparingMessage = false;
  unsigned pad = 0, spin = 0;
  for (unsigned i = 0; i < 16; i++) {
    unsigned p = 0x03005e00 + 40 * i;
    if (c->byte(p + 4) != 1)
      continue;
    switch (c->word(p)) {
    case 0x080fb36d: // Moving truck and its vibration/braking child
    case 0x080fb0f9:
    case 0x080fb1ad:
    case 0x080fb2c1:
      if (truckFrame() < 0)
        return RegionIdle;
      phase = RegionScript;
      break;
    case 0x0808c34d:
      if (script || !pushing(c, p))
        return RegionIdle;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x080b0161:
      pad = p;
      break;
    case 0x0808d1fd:
      spin = p;
      break;
    case 0x080afa89:
      phase = RegionDoor;
      break;
    case 0x080afa0d:
      phase = RegionFade;
      break;
    case 0x080af439:
    case 0x080af551:
    case 0x080af611:
    case 0x080af149:
    case 0x080af6b1: // Finish the fade in after a wild battle
      phase = RegionEnter;
      break;
    case 0x081be699: {
      // Route 111 keeps a passive background task alive on every step.
      // It can coexist with an ordinary door or a trainer approach.
      unsigned effect = c->word(0x0203cf18);
      if (regionLayout(c) != 0x1a00 || c->word(0x02037318) != 0x083f8324 ||
          effect < 0x02000000 || effect > 0x02040000 - 200 ||
          c->byte(effect) != i)
        return RegionIdle;
      for (unsigned j = 8; j < 40; j += 4)
        if (c->word(p + j))
          return RegionIdle;
      if (phase == RegionIdle &&
          (script == 0x0827135d || script == 0x08271440 ||
           script == 0x08271455 || script == 0x081f139b ||
           script == 0x08271330 || script == 0x082742d5 ||
           script == 0x082742e5 ||
           // Rock Smash: read the prompt, then clear its yes/no frame.
           script == 0x082907a7 || script == 0x08271338 ||
           script == 0x0827133b))
        phase = RegionScript;
      break;
    }
    case 0x08138911: // Petalburg Gym, special 0x94 after a room battle
      if (script != 0x0820574a || regionLayout(c) != 0x0108 ||
          c->half(script - 4) != 0x9425 || c->half(script - 2) != 0x2700 ||
          c->byte(0x0202433a) != BattleWon || c->word(0x03005d04) != 0x0803df71)
        return RegionIdle;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x08139af5: // Tower elevator motor, sixteen alternating offsets
      if (script != 0x08241a0e || regionLayout(c) != 0x061a ||
          c->half(p + 10) > 2 || c->half(p + 12) >= 16 || c->half(p + 18) != 16)
        return RegionIdle;
      phase = RegionLift;
      break;
    case 0x08139c81: // Accompanying floor indicator
      if (script != 0x08241a0e || regionLayout(c) != 0x061a)
        return RegionIdle;
      break;
    case 0x080aeca9: // The storm task persists during walks, warps and Dive.
      switch (regionLayout(c)) {
      case 0x0700:
      case 0x2900:
      case 0x2b00:
      case 0x4e18:
        if (phase == RegionIdle)
          phase = RegionScript;
        break;
      default:
        return RegionIdle;
      }
      break;
    case 0x081395bd: {
      int map = regionLayout(c);
      unsigned left = c->half(p + 12), interval = c->half(p + 14);
      if (!left || c->half(p + 10) >= interval)
        return RegionIdle;
      if (map == 0x4e18 && script == 0x0823933d && interval == 3 && left <= 8)
        phase = RegionTremor;
      else if (map == 0x4e18 && script == 0x08239372 && interval == 5 &&
               left <= 20)
        phase = RegionQuake;
      else if (map == 0x0d18 && script == 0x082306d4 && interval == 5 &&
               left <= 8)
        phase = RegionRockfall;
      else if (map == 0x0d18 && script == 0x082306f5 && interval == 3 &&
               left <= 16)
        phase = RegionReveal;
      else
        return RegionIdle;
      break;
    }
    case 0x080d487d: // Map caption
      caption = true;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x0813b8b1: // Pike curtain, three four-tick stages
      if (script != 0x0825bb50 || !pikeField(c, regionLayout(c)) ||
          c->half(p + 14) > 2 || c->half(p + 8) > 4 || c->half(p + 10) > 4 ||
          c->half(p + 12) > 4)
        return RegionIdle;
      phase = RegionScript;
      break;
    case 0x080a370d:
      if (script == PikeStrike && regionLayout(c) == PikeRoom &&
          pikeField(c, PikeRoom)) {
        phase = RegionScript;
        break;
      }
      if (fieldScopeRemaining(0) > 0) {
        if (phase == RegionIdle)
          phase = RegionScript;
        break;
      }
      // Fall through to the cottage check.
    case 0x08098401: // Intercept Briney or Peeko in the cottage
      if (regionLayout(c) != 17)
        return RegionIdle;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x080983a5:
      // A lockall may spend one tick waiting for moving objects to stop
      // before Surf or another field prompt. The printer does not exist
      // yet. Check both the running task and the script it suspended.
      if (c->crc32 != 0x1f1c08fb || c->byte(p + 7) != 80 ||
          c->byte(0x03000e41) != 2 || c->word(0x03000e44) != 0x080983c5 ||
          script <= 0x08000000 || script >= 0x09000000 ||
          c->byte(script - 1) != 0x69)
        return RegionIdle;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x080a3141:
      if (resting)
        break;
      // The Pyramid pickup fanfare starts two frames before the message
      // window. Still require the ordinary task and overlay checks below.
      if (script == 0x08271c63 && regionLayout(c) == PyramidFloorMap) {
        if (phase == RegionIdle)
          phase = RegionScript;
        break;
      }
      // The fanfare for an item, badge or registration starts while
      // the text task is still building its window. Match both tasks;
      // an unrelated fanfare is not enough to claim the scene.
      if (script == 0x08271330 || script == 0x08271c63 ||
          script == 0x08271b9b || script == 0x0822968b) {
        award = true;
        break;
      }
      // Register Dad after the at-sea call.
      if (regionLayout(c) != 0x1400 || ferryPassenger() < 0)
        return RegionIdle;
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x080b4119:
    case 0x080b45bd:
    case 0x080985bd: // Trainer approach
    case 0x0801697d:
    case 0x0800eb45:
    case 0x08016ca1: // Center attendants
    case 0x0808a655:
    case 0x08199b85: // Scripted door and map crossing
      if (phase == RegionIdle)
        phase = RegionScript;
      break;
    case 0x08098155:
      preparingMessage = c->half(p + 8) == 1 || c->half(p + 8) == 2;
      break;
    case 0x080fae39:
      // The last two steps of Slateport's field effect overlap the
      // Center entrance. Only the actual door task below owns the scene.
      if (script || regionLayout(c) != 0x0100 ||
          regionDestination() != 0x0b09 ||
          !((c->half(p + 8) == 1 && c->half(p + 10) == 2) ||
            (c->half(p + 8) == 2 && !c->half(p + 10))))
        return RegionIdle;
      break;
    case 0x080ab1b1:
    case 0x0809d88d:
    case 0x0809e639:
    case 0x0809d909:
    case 0x080d3661:
    case 0x080ab161:
      break;
    default:
      return RegionIdle;
    }
  }
  // waitdooranim lasts through task teardown.
  if (phase == RegionIdle &&
      (script == 0x081dc3d4 || script == 0x0823f18e || script == 0x0823f194 ||
       (script == 0x08241b11 && regionLayout(c) == 0x071a)))
    phase = RegionScript;
  if (pad || spin) {
    if (script || (phase != RegionIdle && phase != RegionScript) ||
        !padArrival(c, pad, spin, landing))
      return RegionIdle;
    phase = RegionPad;
  }
  if (award) {
    if (!preparingMessage)
      return RegionIdle;
    if (phase == RegionIdle)
      phase = RegionScript;
  }
  // BPEE removes the map-name task before clearing its 12x5 window.
  // On the underwater warp and the opening of the surface question,
  // that final caption can overlap the first locked field sample.
  const unsigned bg = 0x0600f800;
  // Conversations, trainer approaches, repel and Surf can interrupt
  // the location ribbon too. Require its entire retired tile grid and
  // keep the separate underwater test for Dive.
  if ((phase == RegionIdle || phase == RegionScript) && script >= 0x08000000 &&
      script < 0x09000000 && script != 0x08290b5b && c->crc32 == 0x1f1c08fb &&
      c->word(bg) == 0xe21ee21d && retiringCaption(c, bg)) {
    caption = true;
    phase = RegionScript;
  }
  bool surface =
      phase == RegionIdle && script == 0x08290b5b && c->byte(0x03000e41) == 2;
  bool mapName = (phase != RegionIdle || surface) &&
                 c->word(bg) == 0xe21ee21d &&
                 c->word(bg + 4 * 64 + 20) == 0xe23ae239;
  if (mapName && (surface || (phase == RegionFade && !script)) &&
      c->crc32 == 0x1f1c08fb) {
    SurfState ride;
    if (fieldSurfRead(&ride) == 5) {
      caption = true;
      if (surface)
        phase = RegionScript;
    }
  }
  if (phase == RegionIdle)
    return phase;
  // Preserve any visible original window, including multi-choice and
  // save prompts. A recognized text box has its own native overlay.
  caption = mapName && (caption || phase == RegionDoor);
  if (!caption && phase == RegionFade && !script && c->crc32 == 0x1f1c08fb) {
    int from = regionLayout(c), to = regionDestination();
    if (((from & 255) == 24 && (to & 255) == 24) ||
        (from == 0x2800 && to == ShoalEntrance) ||
        (from == ShoalEntrance && to == 0x2800))
      caption = retiringCaption(c, bg);
  }
  // The Center's yes/no task leaves the frame for one VBlank after
  // consuming the answer. Any active choice task already failed above.
  bool residual = phase == RegionScript &&
                  c->word(bg + 8 * 64 + 40) == 0xe215e214 &&
                  c->word(bg + 13 * 64 + 40) == 0xe21be21a &&
                  c->word(bg + 14 * 64) == 0xf203f201 &&
                  c->word(bg + 19 * 64) == 0xfa03fa01;
  for (unsigned y = 0; y < (residual ? 14u : 20u); y++)
    for (unsigned x = caption && y < 5 ? 12 : 0; x < 30; x += 2) {
      if (residual && y >= 8 && x >= 20 && x <= 26)
        continue;
      if (c->word(bg + 64 * y + 2 * x) & 0x03ff03ff)
        return !resting && fieldDialogueVisible() ? phase : RegionIdle;
    }
  return phase;
}

// Lavaridge's transitions run with no visible player for part of each
// script. Read only the four BPEE tasks on their actual source floors.
// An arbitrary lock, hidden trainer or map warp does not imply a spring.
int fieldSpringRead(SpringState *out) {
    int mapID = regionMap();
    if (!out || (mapID != 0x104 && mapID != 0x204) || !gameLocked()) return 0;
    const GameReadPort *c = gameReadFrame();
    unsigned task = 0x03005e00;
    int kind = 0;
    for (int i = 0; i < 16; i++, task += 40) {
        if (!c->byte(task + 4)) continue;
        unsigned fn = c->word(task);
        if (mapID == 0x104) {
            if (fn == 0x080b7a8d) kind = 1;
            if (fn == 0x080b7891) kind = 4;
        } else {
            if (fn == 0x080b6b95) kind = 2;
            if (fn == 0x080b75f1) kind = 3;
        }
        if (kind) break;
    }
    if (!kind) return 0;
    for (unsigned i = 0; i < 16; i++) {
        unsigned a = 0x02037350 + i * 36;
        if (!(c->byte(a) & 1) || c->byte(a + 8) != 255) continue;
        unsigned slot = c->byte(a + 4);
        if (slot >= 64) return 0;
        int step = c->half(task + 8);
        int hop = 0;
        if (kind == 4 && step == 3) {
            // Sprite data[6] is the real step of the eastward jump. The
            // object has already published its destination on frame one.
            if (c->byte(a + 28) != 69) return 0;
            hop = c->half(0x02020630 + 68 * slot + 58);
            if (hop < 1 || hop > 16) return 0;
        }
        *out = (SpringState){
            step, c->half(task + 12), c->byte(a + 5),
            c->half(a + 16) - 7, c->half(a + 18) - 7,
            c->byte(a + 24) & 15, hop
        };
        return kind;
    }
    return 0;
}

SpringTrainers fieldSpringTrainers(void) {
    SpringTrainers state = {0};
    int mapID = regionMap();
    if (mapID != 0x104 && mapID != 0x204) return state;
    const GameReadPort *c = gameReadFrame();
    // Keep distant templates buried too. A revealed trainer replaces its
    // movement type, so a win does not re-bury either of the paired rivals.
    unsigned save = c->word(0x03005d8c);
    unsigned count = c->byte(c->word(0x0203731c));
    for (unsigned i = 0; i < count && i < 8; i++) {
        unsigned p = save + 0xc70 + 24*i;
        unsigned id = c->byte(p);
        if (id < 9 && c->byte(p + 9) == 63) state.buried |= 1u << id;
    }
    for (unsigned i = 0; i < 16; i++) {
        unsigned a = 0x02037350 + 36*i;
        unsigned id = c->byte(a + 8), slot = c->byte(a + 4);
        if (!(c->byte(a) & 1) || !id || id > 8 || slot >= 64) continue;
        state.buried &= ~(1u << id);
        if (c->byte(a + 6) != 63) continue;
        unsigned action = c->byte(a + 28);
        // On the first frame of the new floor, movement 63 has loaded
        // but hasn't set its hidden bit yet. The object's initialisation
        // flag occupies that single frame.
        if ((c->byte(a + 3) & 4) || (c->byte(a) & 4)) {
            if (action != 62) state.buried |= 1u << id;
            else {
                state.challenger = id;
                state.height = -1; // disturbed soil before the leap
            }
        } else if (action >= 70 && action <= 73) {
            state.challenger = id;
            state.height = -(int16_t)c->half(0x02020630 + 68*slot + 38);
        }
    }
    return state;
}

// Sky Pillar's clock starts on the virtual camera's first step. The
// waits for the cry and text may last arbitrarily long. Park on the
// corresponding pose until the cartridge starts the next action.
static int summitAction(const GameReadPort *c) {
    unsigned pc = c->word(0x03000e48);
    unsigned cursor = c->word(0x02039d98);
    bool camera = false;
    switch (pc) {
    // The return visit uses a different event, skips the first ascent
    // camera sequence and holds on the same challenge pose for a cry.
    case 0x0823972c: return 1040 - c->half(0x020375c8);
    case 0x0823972d: return 1041;
    case 0x082397b4:
        cursor = c->word(0x02039d94);
        camera = true; break;
    case 0x082397c1: case 0x08239808: break;
    case 0x082397c2: return 345;
    case 0x082397df: case 0x082397fd: {
        int start = pc == 0x082397df ? 347 : 374;
        int period = pc == 0x082397df ? 3 : 5;
        for (unsigned i = 0; i < 16; ++i) {
            unsigned task = 0x03005e00 + 40*i;
            if (!c->byte(task+4) || c->word(task) != 0x081395bd) continue;
            int left = c->half(task+12), sub = c->half(task+10);
            if (left > 0 && left <= 8 && sub <= period)
                return start + (8-left)*period + sub - 1;
        }
        return start + period*8-1;
    }
    case 0x082397e0: return 371;
    case 0x082397fe: return 414;
    case 0x08271330: case 0x08271331:
        // Shared dialogue helper. Only handle a call from this event.
        return c->word(0x03000e4c) == 0x08239813 ? 538 : -1;
    case 0x08239817: return 647 - c->half(0x020375c8);
    case 0x08239826: camera = true; break;
    default: return -1;
    }
    for (unsigned i = 0; i < 16; ++i) {
        unsigned obj = 0x02037350 + 36*i;
        if (!(c->byte(obj)&1) || c->byte(obj+8) != (camera ? 127 : 1)) continue;
        int slot = c->byte(obj+4);
        if (slot >= 64) return -1;
        unsigned sprite = 0x02020630 + 68*slot;
        int left = c->half(sprite+52);
        int moved = c->half(sprite+54);
        if (camera) {
            unsigned step = cursor - (pc == 0x082397b4 ? 0x08239859 : 0x0823985d);
            if (step > 2 || moved < 1 || moved > 31) return -1;
            return (pc == 0x082397b4 ? 0 : 648) + 31*step + moved - 1;
        }
        if (pc == 0x082397c1) {
            unsigned step = cursor - 0x0823983b;
            if (step > 15 || left > 15) return -1;
            return 110 + 16*step - (step >= 1 ? 8 : 0) - left;
        }
        unsigned step = cursor - 0x0823984c;
        static const int holds[] = {471,487,495,511,519};
        if (step < 5 && left <= 15) return holds[step] - left;
        if (step > 11) return -1;
        int speed = c->half(sprite+56);
        if (speed < 1 || speed > 4) return -1;
        return (step == 5 ? 519 : 523 + 2*(step-6)) + speed;
    }
    return -1;
}

// Magma Hideout 4F and Seafloor Cavern Room 9 use identical timings but
// separate script, movement and object slots. Reconstruct the exact frame
// from each wait instruction, including restores halfway through a cry.
// Advancing text faster never accelerates the cutscene.
int fieldAwakeningFrame(void) {
    const int map = regionMap();
    const bool sea = map == 0x2418;
    if (!gameLocked()) return -1;
    if (map == 0x5518) return summitAction(gameReadFrame());
    if (!sea && map != 0x5b18) return -1;
    const GameReadPort *c = gameReadFrame();
    const unsigned pc = c->word(0x03000e48);
    const unsigned delta = pc - (sea ? 0x08234ea2 : 0x0823a5a3);
    if (delta > 94) return -1;
    const int delay = c->half(0x020375c8);
    if (delta == 3) return 156 - delay;  // expanding orb
    if (delta == 13) return 223 - delay; // wait after replacing the statue
    if (delta == 67) return 660 - delay; // object removed
    if (delta == 94) return 731 - delay; // settle

    unsigned blend = 0, expand = 0, shake = 0;
    for (unsigned i = 0; i < 16; ++i) {
        unsigned t = 0x03005e00 + i * 40;
        if (!c->byte(t + 4)) continue;
        switch (c->word(t)) {
        case 0x080b0319: blend = t + 8; break;
        case 0x080afecd: expand = t + 8; break;
        case 0x081395bd: shake = t + 8; break;
        }
    }
    if (delta == 0 || delta == 10) {
        if (!blend || c->half(blend+2) != !sea) return -1;
        if (!expand) {
            if (delta == 0) return 0;
            return c->half(blend) == 3 ? 162 : 161;
        }
        int radius = c->half(expand+6);
        return radius - (c->half(expand) != 1);
    }
    if (delta == 23 || delta == 61) {
        // Two slow body lengths, then a two-tile rush on departure.
        // The script pointer advances before the movement starts. Get
        // sub-tile time from the active sprite even on a 16-frame hold.
        const unsigned start = sea ? 0x08235040 : 0x0823a672;
        unsigned step = 0;
        for (int i = 0; i < 16; ++i) {
            unsigned cmd = c->word(0x02039d8c + i * 4) - start;
            if ((delta == 23 && cmd >= 1 && cmd <= 10)
                || (delta == 61 && (cmd == 12 || cmd == 13))) {
                step = cmd;
                break;
            }
        }
        if (!step) return -1;
        for (int i = 0; i < 16; ++i) {
            unsigned o = 0x02037350 + i * 36;
            if (!(c->byte(o) & 1) || c->byte(o+8) != 1
                || c->byte(o+5) != (sea ? 197 : 198)) continue;
            unsigned slot = c->byte(o+4);
            if (slot >= 64) return -1;
            unsigned sprite = 0x02020630 + slot * 68;
            int status = c->half(sprite+50);
            if (!status) return (delta == 23 ? 414 : 654) + (c->byte(0x03000e41) == 1);
            if (delta == 61) return 650 + (step - 12) * 2 + (status == 2);
            static const int begin[] = {0,224,240,256,287,303,319,335,366,382,398};
            int sub = (step == 3 || step == 7)
                ? c->half(sprite+54)-1 : 15-c->half(sprite+52);
            return begin[step] + sub;
        }
    }
    if (delta == 27) {
        // Each eight-frame half cycle either dims the orb or restores
        // the field. The second coefficient saturates first.
        if (!blend) return 609;
        if (c->half(blend) == 5) return 608;
        int dim = c->half(0x04000052) & 31;
        int half = 2*(12-dim) + (c->half(blend+10) == 0);
        return 416 + 8*half + 8 - c->half(blend+8);
    }
    if (delta == 51 || delta == 91) {
        int start = delta == 51 ? 610 : 661;
        if (!shake) return start + 39;
        return start + 5*(8-c->half(shake+4)) + c->half(shake+2)-1;
    }
    return -1;
}

// The English BPEE weather movie temporarily replaces all overworld
// sprites. Its tasks, not object-event sprite pointers, own this interval.
// Use the current task as a restore point. VBlank keeps time across the
// short gaps between the cloud, dive and landing scenes.
static int calderaMovie(const GameReadPort *c, bool arrival) {
    unsigned screen = 0x03005e00;
    if (!c->byte(screen+4)) return -1;
    unsigned fn = c->word(screen);
    int state = c->half(screen+8);
    int timer = c->half(screen+10);
    int height = c->half(screen+12);
    unsigned child = c->byte(screen+44) ? c->word(screen+40) : 0;
    int age = c->half(screen+48);
    switch (fn) {
    case 0x081d7135: return 1;
    case 0x081d691d: case 0x081d736d:
        return state ? 28 + state : 6;
    case 0x081d7601:
        if (!arrival && child == 0x081d7229) {
            // The rain plane advances by 128 units on the slowest layer.
            unsigned shift = c->half(screen+58);
            return 6 + shift/128;
        }
        return arrival ? 447 : 362;
    case 0x081d6801: return arrival ? 2608 : 380;
    case 0x081d6841:
        if (!arrival) return 379;
        if (height == 1376) return 916;
        if (state == 4) return 1434;
        if (state == 3) return c->half(screen+14) ? 1613 : 2607;
        return 479;
    }
    if (!arrival) return -1;
    switch (fn) {
    case 0x081d7f4d: return 480;
    case 0x081d7fc1:
        if (state == 2) return 534 + timer;
        if (state == 3) return 846 + (height-256)/16;
        return state == 1 ? 507 : 484;
    case 0x081d84ed: return 917;
    case 0x081d857d:
        if (state == 3) return 1043 + timer;
        if (state == 2) return 962 + timer;
        return state == 4 ? 1411 : 929;
    case 0x081d8685: return 1412;
    case 0x081d8981: return 1436;
    case 0x081d89e1: return 1440 + c->half(screen+14);
    case 0x081d8bed: return 1591;
    case 0x081d8db5: return 1614;
    case 0x081d8e81: case 0x081d9035:
        return child == 0x081d8fb1 ? 1620 + age : 2574 + timer;
    default: return -1;
    }
}

int fieldCalderaRead(CalderaState *out) {
    const GameReadPort *c = gameReadFrame();
    if (!out || !c || c->word(0x02037318) != 0x08469200 ||
        regionLayout(c) != 0x0700) return 0;
    unsigned cb = c->word(0x030022c4);
    unsigned pc = c->word(0x03000e48);
    bool field = cb == 0x08085e5d;
    *out = (CalderaState){ .clock = c->word(0x030022e0) };
    // The combatants are gone. The script takes one final palette fade
    // to replace the reef layout before unlocking the real camera.
    if (pc == 0x081e5ccc || pc == 0x081e5ccd) return 0;
    if (!gameLocked()) return field;
    if (pc == 0x081e5aa8 || pc == 0x081e5c4e) {
        out->arrival = pc == 0x081e5c4e;
        out->cinematic = 1;
        if (cb == 0x081d6775) return 2;
        if (cb == 0x081d67d1) {
            out->seed = calderaMovie(c,out->arrival);
            return out->seed >= 0 ? 2 : 0;
        }
        // The map is restored before the script releases its camera.
        if (cb != 0x080861cd && cb != 0x080860f5 && !field) return 0;
        out->seed = out->arrival ? 2609 : 381;
        return 2;
    }
    if (!field) return 0;
    unsigned save = c->word(0x03005d8c);
    int x = c->half(save), z = c->half(save+2);
    int delay = c->half(0x020375c8);
    out->arrival = pc >= 0x081e5c21;
    switch (pc) {
    case 0x081e5a92: out->seed = -150 - 16*(z-44 + 31-x); break;
    case 0x081e5c2e: out->seed = -162 - 16*(44-z + x-31); break;
    case 0x081e5a98: case 0x081e5c34: out->seed = -88 - delay; break;
    case 0x081e5a9b: case 0x081e5c37: out->seed = -87; break;
    case 0x081e5ab9: out->seed = 412; break;
    case 0x081e5abc: out->seed = 478 - delay; break;
    case 0x081e5abd: out->seed = 479; break;
    // Alternating approaches and the three camera shakes on impact.
    case 0x081e5ad3: case 0x081e5b13: case 0x081e5b53: {
        int pass = (pc - 0x081e5ad3)/64;
        out->seed = 481 + pass*264;
        // One side gets three long holds and the other nine short
        // holds. Find the first queued command in the current pass.
        unsigned cmd = c->word(0x02039d90);
        unsigned hold = pass == 1 ? cmd-0x081e5bc3 : cmd-0x081e5bb9;
        unsigned count = pass == 1 ? 9 : 6;
        if (hold >= count) { out->seed += 144; break; }
        for (int i=0; i<16; i++) {
            unsigned obj = 0x02037350 + 36*i;
            if (!(c->byte(obj)&1) || c->byte(obj+8) != 9) continue;
            int slot = c->byte(obj+4);
            if (slot >= 64) break;
            int left = c->half(0x02020630+68*slot+52);
            int scale = pass == 1 ? 16 : (hold < 3 ? 32 : 16);
            int prior = hold*scale + (count == 6 && hold >= 3 ? 48 : 0);
            out->seed += prior + scale - 1 - left;
            break;
        }
        break;
    }
    case 0x081e5aeb: case 0x081e5b2b: case 0x081e5b6b:
        out->seed = 635 + 264*((pc-0x081e5aeb)/64); break;
    case 0x081e5afc: case 0x081e5b3c: case 0x081e5b7c:
        out->seed = 675 + 264*((pc-0x081e5afc)/64); break;
    case 0x081e5afd: case 0x081e5b3d: out->seed = pc == 0x081e5afd ? 743 : 1007; break;
    case 0x081e5b97: out->seed = 1273 + 16*(z-44 + 31-x); break;
    case 0x081e5c5e: out->seed = 2640; break;
    case 0x081e5c5f: out->seed = 2706; break;
    case 0x081e5c7c: case 0x081e5c7d: out->seed = 2745; break;
    case 0x081e5c9a: case 0x081e5c9b: out->seed = 2772; break;
    case 0x081e5ca9: out->seed = 2854; break;
    case 0x081e5cb0: out->seed = 2888; break;
    case 0x081e5cc1: out->seed = 3522 - delay; break;
    default: return 1;
    }
    return 2;
}

// BPEE, Mauville Pokémon Center. The old man's other roles share this
// map and event. Require the suspended script AND its current input task.
static bool traderContext(const GameReadPort *c) {
  if (regionMap() != 0x050a)
    return false;
  unsigned save = c->word(0x03005d8c);
  return !(save & 3) && save >= 0x02000000 && save <= 0x02040000 - 0x2e5a &&
         c->byte(save + 0x2e28) == 2;
}

// Keep the field behind the panel, including the frame after a task
// releases input but before the script resumes. This grants no controls.
bool trendTalkField(void) {
  const GameReadPort *c = gameReadFrame();
  if (!c || !c->advanced || c->crc32 != 0x1f1c08fb || !gameLocked() ||
      (c->half(0x04000000) & 0x180) != 0x100 || c->half(0x04000008) != 0x1f08)
    return false;
  unsigned caller = c->word(0x03000e4c);
  switch (c->word(0x03000e48)) {
  case 0x081e9923: // Dewford boy facing the player
    return regionMap() == 0x0b00;
  case 0x08271e83: // Returning from his two-word Easy Chat form
    return caller == 0x081e9964 && regionMap() == 0x0b00;
  case 0x0828e4d5: // Trader facing the player
  case 0x0828e51a: // 116 is still building the window
  case 0x0828e51b: // Special 116, stock
  case 0x0828e590: // Special 120, player inventory
    return traderContext(c);
  case 0x08271338: // Question printer opening
  case 0x0827133b: // Answer border retiring
    return (caller == 0x0828e4de || caller == 0x0828e539 ||
            caller == 0x0828e5bc) &&
           traderContext(c);
  default:
    return false;
  }
}
