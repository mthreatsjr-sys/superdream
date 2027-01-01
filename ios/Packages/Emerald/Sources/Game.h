#ifndef GAME_H
#define GAME_H
#include "Factory.h"
#include "Props.h"
#include "CurrentRide.h"
#include "Fishing.h"
#include "BattleReader.h"
#include "PairedBattle.h"
#include "BattleStage.h"
#include "Bag.h"
#include "IndexBook.h"
#include "Market.h"
#include "TrainerCard.h"
#include "Diploma.h"
#include "Braille.h"
#include "FrontierPass.h"
#include "Dome.h"
#include "FrontierRecords.h"
#include "TrainerHill.h"
#include "LocationPlacard.h"
#include "Storage.h"
#include "MailPreview.h"
#include "ContestPainting.h"
#include "ContestGallery.h"
#include "Evolution.h"
#include "NPCTrade.h"
#include "SavePrompt.h"
#include "BootService.h"
#include "BerryUpdate.h"
#include "MysteryGift.h"
#include "Healing.h"
#include "PartnerSelect.h"
#include "HallOfFame.h"
#include "HallReplay.h"
#include "ContestResults.h"
#include "PCItems.h"
#include "EasyChat.h"
#include "MauvilleMan.h"
#include "NavPages.h"
#include "MuseumDesk.h"
#include "AirGate.h"
#include "OrbitGym.h"
#include "TrickFloor.h"
#include "IceGym.h"
#include "MirageTower.h"
#include "ShoalCave.h"
#include "AshField.h"
#include "RoadDeck.h"
#include "Waterfall.h"
#include "FlyMap.h"
#include "TunnelExit.h"
#include "FieldBloom.h"
#include "PoisonWalk.h"
#include "DexEntry.h"
#include "MatchCall.h"
#include "Berry.h"
#include "BerryBlender.h"
#include "ContestAppeal.h"
#include "DayCare.h"
#include "Feeding.h"
#include "Decorations.h"
#include "ContestEntry.h"
#include "GameCorner.h"
#include "PowderJar.h"
#include "GlassWorkshop.h"
#include "StoreLift.h"
#include "WallyIntro.h"
#include "DojoLight.h"
#include "ConditionFX.h"
#include "SellMenu.h"
#include "DexSearch.h"
#include "DexViewer.h"
#include "LearnMove.h"
#include "MoveDeleter.h"
#include "HitResult.h"
#include "PartySummary.h"
#include "Opening.h"
#include "ClockReader.h"
#include "TouchReader.h"
#include "GameCore.h"
#include "GameRead.h"
#ifdef __OBJC__
#include "CartridgeText.h"
#endif

// Only EmeraldProfile may invoke the field adapter.
typedef struct {
    int id, tx, tz, face, action;
    float x, z, phase;
    bool distant;
    uint8_t graphic;
} FieldActor;
bool townActive(void);
bool gameLocked(void);
int townActors(FieldActor *out); // 16 slots + up to 8 distant actors
void townCells(uint16_t *out);   // 20 rows of 20
int townDoors(int32_t *out);     // pairs, at most 16 doors
int regionMap(void);
int regionPlace(void);
int linerPassenger(int localID, FieldActor *out);
int regionPresentationID(int map); // Select alternate scenery without changing the functional ID
int truckFrame(void);
typedef enum {
  RegionIdle,
  RegionScript,
  RegionDoor,
  RegionFade,
  RegionLoad,
  RegionEnter,
  RegionBattlePan,
  RegionBattleLoad,
  RegionBattleEnd,
  RegionBattleReturn,
  RegionStarterLoad,
  RegionWhiteOut,
  RegionRest,
  RegionTremor,
  RegionQuake,
  RegionPad,
  RegionLift,
  RegionRockfall,
  RegionReveal,
  RegionFactorySetup
} RegionPhase;
typedef struct {
  FieldActor hero;
  int tick;
  float altitude;
} WarpPad;
RegionPhase regionReadPhase(WarpPad *landing);
int fieldDoorExit(RegionPhase phase, FieldActor *anchor);
bool facilityCamera(int map, FieldActor *anchor);
RegionPhase regionPhase(void);
float fieldScopeRemaining(int localID);
int regionDestination(void);
bool journeyAt(int area,int x,int z,int callback);
void journeyClock(bool fixed);
void regionCells(uint16_t *out, int count);
bool route101Grass(uint8_t *out);  // 20 by 20, including the tree edges

// Decoded from Emerald's live field printer and script task. No game state is written.
typedef struct {
  int choice;   // -1 for prose, otherwise the cursor in the live list
  bool waiting; // wait for A/B to clear or scroll
  bool ready;   // the yes/no task has stopped ignoring keys
} FieldDialogue;
const char *fieldGlyph(unsigned c, char ascii[2]);
bool fieldDialogueVisible(void);
bool trendTalkField(void);
bool fieldScriptLabels(char *labels, size_t capacity);
bool fieldDialogueRead(FieldDialogue *state, char *text, size_t capacity);

typedef struct {
    int count, cursor;
    bool departing;
    int detail; // Safari Ball stock or one-based Pyramid floor, zero elsewhere
} StartMenuState;
bool startMenuVisible(void);
bool startMenuRead(StartMenuState *out, uint8_t actions[8], char trainer[32]);

typedef struct {
    int count, selected, cursor, actionCount;
    bool switching, swapping, departing, ready;
} PartyMenuState;
typedef struct {
    int hp, maxHP, level;
    unsigned status, icon;
    bool held;
} PartyEntry;
bool partyMenuVisible(void);
bool partyBattleCommands(void);
bool partyMenuRead(PartyMenuState *out, uint8_t actions[8]);
bool partyEntryRead(int row, PartyEntry *out, char nickname[32]);
bool partyIconRead(int row, uint32_t pixels[1024]);

typedef struct {int species,level,hp,maxHP,first,second,pp1,pp2;} Combatant;
bool routeActive(void);
int rescueMode(void);
int rescueCursor(int mode);
// Game-owned labels for interfaces that precede the normal battle roster.
bool emeraldSpeciesName(int id, char name[32]);
int starterIndex(void);
bool starterReady(void);
bool rescueTransition(void);
Combatant rescueCombatant(int side);
void rescueCaption(char *out);
#include "Tutorial.h"
#include "Packs.h"
#include "TransformReader.h"
#endif
