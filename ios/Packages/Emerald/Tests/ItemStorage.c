// From ios/Packages/Emerald on macOS:
// clang -ISources -I../../Platform/Core Tests/ItemStorage.c Sources/Storage.c -o /tmp/item-storage && /tmp/item-storage
#include "GameRead.h"
#include "Storage.h"
#include <assert.h>

static unsigned callback, target, kind, returning, task, action;
static unsigned locked = 1, active = 1;

static unsigned readValue(unsigned address) {
    switch (address) {
        case 0x030022c4: return callback;
        case 0x0203ce58: return target;
        case 0x0203ce5c: return kind;
        case 0x03005dac: return returning;
        case 0x03000f2c: return locked;
        case 0x03005e00: return task;
        case 0x03005e04: return active;
        case 0x03005e0e: return action;
        // A single synthetic letter for every label and prompt.
        case 0x08001000: return 0xbb;
        case 0x08001001: return 0xff;
    }
    if ((address >= 0x085dfedc && address < 0x085dfefc) ||
        (address >= 0x085dfea4 && address < 0x085dfeb4)) return 0x08001000;
    return 0;
}

static GameReadPort port = {
    .advanced = true, .crc32 = 0x1f1c08fb,
    .byte = readValue, .half = readValue, .word = readValue
};
const GameReadPort *gameReadFrame(void) { return &port; }

static void expect(int row) {
    StorageState state;
    StorageAction rows[StorageRows];
    if (row < 0) {
        assert(!storageRead(&state, rows));
        return;
    }
    assert(storageVisible() && storageRead(&state, rows));
    assert(state.mode == StorageItems && !state.ready);
    assert(state.count == 4 && state.cursor == row);
}

int main(void) {
    callback = 0x08085e5d;
    task = 0x0816b07d;
    expect(0);
    task = 0x0816c159;
    expect(0);
    action = 1;
    expect(2);
    action = 2;
    expect(-1);
    task = 0x0816b2f1;
    expect(1);

    // A generic Bag setup must not be enough to claim Item Storage.
    task = 0;
    callback = 0x081aad8d;
    expect(-1);
    target = 0x0816b31d;
    expect(-1);
    kind = 6;
    expect(1);
    callback = target;
    expect(1);
    locked = 0;
    expect(-1);
    locked = 1;

    // The field callback clears its return pointer before the task ends.
    callback = 0x080860c9;
    expect(-1);
    returning = 0x0816b33d;
    expect(1);
    callback = 0x080860f5;
    expect(1);
    returning = 0;
    expect(-1);
    task = 0x0816b369;
    expect(1);
    active = 0;
    expect(-1);
    active = 1;
    callback = 0x08085e5d;
    expect(1);
    port.crc32 = 0;
    expect(-1);
}
