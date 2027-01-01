// English Emerald rev 0. Only decode windows with an active, matching task.
#include "GameRead.h"
#include "Storage.h"
#include "WaldaRead.h"
#include "BagText.h"
#include "MailText.h"
#include "BagIcon.h"
#include <stdio.h>

static unsigned byte(const GameReadPort *c, unsigned a) { return c->byte(a); }
static unsigned half(const GameReadPort *c, unsigned a) { return c->half(a); }
static unsigned word(const GameReadPort *c, unsigned a) { return c->word(a); }
static bool ram(unsigned p, unsigned length) {
    return p >= 0x02000000 && p <= 0x02040000 - length && !(p & 3);
}
enum {
    callback = 0x030022c4, field = 0x08085e5d, tasks = 0x03005e00, menu = 0x0203cd90,
    windows = 0x02020004, choices = 0x080e2059, systemMenu = 0x080c7269,
    personalMenu = 0x0816af99, itemsMenu = 0x0816b249,
    itemsSetup = 0x0816b07d, listSetup = 0x0816c159, depositFade = 0x0816b2f1,
    bagSetup = 0x081aad8d, bag = 0x0203ce54, depositDone = 0x0816b31d,
    depositField = 0x0816b33d, depositReturn = 0x0816b369,
    personalQuestion = 0x0816aed9, inboxSetup = 0x0816b0a9, inboxMenu = 0x0816b675,
    mailSelect = 0x0816b731,
    mailMenu = 0x0816b82d, mailErase = 0x0816b9d9,
    letterSetup = 0x081219f1, letterReader = 0x08121c65, mailbox = 0x0203bcb8,
    rosterSetup = 0x081b01e1, roster = 0x081b01b1,
    readerDone = 0x0816b901, rosterDone = 0x0816bb29, fieldReturn = 0x03005dac,
    mailPrinter = 0x08121f3d, afterPrint = 0x0300117c,
    mailEmpty = 0x0816b061, mailActions = 0x0816b7dd, mailWarning = 0x0816b9b1,
    mailResult = 0x0816bbd5, str4 = 0x02021fc4, printer = 0x020201b0,
    mailReadFade = 0x0816b8a5, mailGiveFade = 0x0816baf9, mailReturn = 0x0816b965,
    partyMenu = 0x0203cec4, partyRows = 0x0203cedc, chooseRecipient = 0x081b1371,
    giveResult = 0x081b8105, leaveRoster = 0x081b12f9,
    partyToField = 0x08086195, partyMessage = 0x081b1c1d,
    textMailboxFull = 0x085e9897, textTakeBagFull = 0x085e9a69, textChoose = 0x085e9e43,
    textMailbox = 0x085eab4e, textEmpty = 0x085eac4b, textFull = 0x085eacb5, textErased = 0x085eacc8,
    textHeld = 0x085e9a08, textGiven = 0x085e9a40, textEgg = 0x085e8264,
    browser = 0x080c7d55, pcState = 0x02039d08, position = 0x02039d78,
    storage = 0x03005d94, party = 0x020244ec, sprites = 0x02020630,
    navigate = 0x080c82ad, monMenu = 0x080c8865, titleMenu = 0x080c972d,
    markMenu = 0x080c90a5, boxMenu = 0x080c99d9, wallpaperMenu = 0x080c9825,
    deposit = 0x080c8d79, withdraw = 0x080c8c91, release = 0x080c8eb5,
    quit = 0x080c9be9, resume = 0x080c9d1d,
    itemTake = 0x080c9129, itemGive = 0x080c91dd, itemBag = 0x080c9299,
    itemSwap = 0x080c93b1, itemInfo = 0x080c9499, itemReturn = 0x080c954d,
    fromBag = 0x080c81f9, itemTable = 0x085839a0
};

// The action window is torn down before the list or deposit Bag exists.
// The Bag also reloads the field before restoring the action window.
// Require the PC-specific return target even when the callback is shared.
static bool depositTransition(const GameReadPort *c, unsigned cb) {
    if (cb == bagSetup || cb == depositDone)
        return word(c, bag+4) == depositDone && byte(c, bag+8) == 6;
    return (cb == 0x080860c9 || cb == 0x080860f5) && word(c, fieldReturn) == depositField;
}

static unsigned owner(const GameReadPort *c) {
    if (!c) return 0;
    unsigned cb = word(c, callback);
    // Between tasks the setup/return callback itself owns the screen.
    // Never carry a PC page across a generic party or field transition.
    bool itemPC = c->advanced && c->crc32 == 0x1f1c08fb && byte(c, 0x03000f2c);
    if (itemPC && depositTransition(c, cb)) return callback;
    if (cb == readerDone || cb == rosterDone) return callback;
    if (cb == 0x080860c9 || cb == 0x080860f5) {
        unsigned returning = word(c, fieldReturn);
        if (returning == 0x0816b921 || returning == 0x0816bb49) return callback;
        for (unsigned task = tasks; task < tasks + 40*16; task += 40) {
            if (!byte(c, task+4)) continue;
            unsigned fn = word(c, task);
            if (fn == mailReturn) return callback;
            if (itemPC && fn == depositReturn) return task;
        }
        return 0;
    }
    if (cb == letterReader || cb == letterSetup) {
        unsigned p = word(c, 0x0203a134);
        if (!ram(p, 0x22c) || word(c, p+0x20c) != readerDone) return 0;
        return cb == letterSetup ? callback : p;
    }
    if (cb == rosterSetup && word(c, partyMenu+4) == rosterDone) return callback;
    if (cb == roster && word(c, partyMenu+4) == rosterDone)
        return byte(c, tasks+4) ? tasks : 0;
    if (cb == browser) return byte(c, tasks+4) ? tasks : 0;
    if (cb != field || !byte(c, 0x03000f2c)) return 0;
    for (unsigned task = tasks; task < tasks + 40*16; task += 40) {
        if (!byte(c, task+4)) continue;
        switch (word(c, task)) {
            case itemsSetup: case listSetup: case depositFade: case depositReturn:
                if (itemPC) return task;
                break;
            case choices: case personalMenu: case itemsMenu: case systemMenu: return task;
            case inboxSetup: case inboxMenu: case mailSelect: case mailMenu: case mailErase: return task;
            case mailReadFade: case mailGiveFade: case mailReturn: return task;
            case mailPrinter:
                switch (word(c, afterPrint)) {
                    case personalQuestion: case mailEmpty: case mailActions:
                    case mailWarning: case mailResult: return task;
                }
                break;
        }
    }
    return 0;
}

static bool label(const GameReadPort *c, unsigned p, char *out, size_t size) {
    return p >= 0x08000000 && p < 0x08ffff80 && menuText(c, p, 120, out, size);
}

static bool monName(const GameReadPort *c, unsigned mon, char *name) {
    unsigned language = byte(c, mon+18);
    if (language < 1 || language > 7 || language == 6) return false;
    return pcText(c, mon+8, language == 1 ? 5 : 10, name, 32,
                  language == 1 ? JapaneseName : WesternName);
}

static bool sender(const GameReadPort *c, unsigned mail, char *name) {
    // Mail has no language byte. Emerald converts names of up to five
    // characters to the Japanese font when expanding the sender.
    unsigned n = 0;
    while (n < 7 && byte(c, mail+18+n) != 255) n++;
    return pcText(c, mail+18, n, name, 32, n <= 5 ? JapaneseName : WesternName);
}

static unsigned mailRecord(const GameReadPort *c, unsigned i) {
    unsigned save = word(c, 0x03005d8c);
    if (!ram(save, 0x2e20) || i >= 16) return 0;
    unsigned mail = save + 0x2be0 + i*36;
    unsigned paper = half(c, mail+32);
    return paper >= 121 && paper <= 132 ? mail : 0;
}

static unsigned mailAt(const GameReadPort *c, unsigned i) {
    return i < 10 ? mailRecord(c, 6+i) : 0;
}

// A party member's mail index travels with it when the party is reordered.
static unsigned heldMail(const GameReadPort *c, unsigned mon) {
    unsigned index = byte(c, mon+85);
    return index < 6 ? mailRecord(c, index) : 0;
}

static bool busy(StorageState *s) {
    s->mode = StorageBusy;
    s->ready = false;
    return true;
}

static bool inbox(const GameReadPort *c, unsigned task, StorageState *s, StorageAction *actions) {
    unsigned id = half(c, task+18);
    if (id >= 16 || word(c, windows+12) != 0x08010100) return false;
    unsigned list = tasks + 40*id;
    unsigned count = byte(c, mailbox+5);
    // Moving the final letter leaves a live, one-row CANCEL list.
    if (count > 10 || word(c, list) != 0x081ae459) return false;
    // On cancel/result the windows precede the input task by several
    // frames. Keep the old page locked until we can observe a neutral
    // frame on the new task. A field return has its own longer fade.
    if (word(c, task) == mailReturn) s->ready = false;
    else if (word(c, task) != inboxMenu) return busy(s);
    if (word(c, windows+24) != 0x08011500 || !byte(c, list+4) ||
        half(c, list+20) != count+1 || half(c, list+22) != byte(c, mailbox+4) ||
        half(c, list+32) != half(c, mailbox+2) || half(c, list+34) != half(c, mailbox))
        return false;
    unsigned names = word(c, list+8);
    if (!ram(names, (count+1)*8)) return false;
    for (unsigned i = 0; i < count; i++) {
        unsigned mail = mailAt(c, i);
        if (!mail || word(c, names+8*i+4) != i ||
            !sender(c, mail, actions[i].label)) return false;
        actions[i].id = half(c, mail+32);
    }
    s->mode = StorageInbox;
    s->count = count+1;
    s->cursor = half(c, mailbox+2) + half(c, mailbox);
    return s->cursor < s->count && word(c, names+count*8+4) == 0xfffffffe &&
        label(c, textMailbox, s->boxName, sizeof(s->boxName)) &&
        label(c, word(c, names+count*8), actions[count].label, sizeof(actions[0].label));
}

// Use the letter viewer's laid-out lines. Each stationery design has
// different line breaks. No independent Easy Chat dictionary is needed.
static bool letter(const GameReadPort *c, unsigned p, StorageState *s) {
    unsigned mail = word(c, p+0x214);
    int style = byte(c, p+0x21a);
    if (!mail || mail != mailAt(c, half(c, mailbox)+half(c, mailbox+2)) ||
        style != (int)half(c, mail+32)-121 || byte(c, p+0x218) != 1 ||
        word(c, p+0x228) != 0x0859f458u + style*12 ||
        !pcText(c, p+0x200, 12, s->nickname, sizeof(s->nickname), Expanded)) return false;
    int lines = byte(c, word(c, p+0x228));
    if (lines < 1 || lines > 8) return false;
    size_t used = 0;
    for (int i = 0; i < lines; i++) {
        unsigned start = p + i*64;
        if (byte(c, start) == 255) continue;
        if (used && used+1 < sizeof(s->prompt)) s->prompt[used++] = '\n';
        if (!menuText(c, start, 64, s->prompt+used, sizeof(s->prompt)-used)) return false;
        used += strlen(s->prompt+used);
    }
    s->mode = StorageLetter;
    s->option = StorageMailboxOption;
    s->wallpaper = style;
    s->ready &= word(c, p+0x210) == 0x08121cc1;
    return used > 0;
}

// Window 6 usually prints from ROM. TAKE's Bag warning, like the field
// printer, uses an expanded copy. In both cases FC 09 waits for A/B.
static bool mailAlert(const GameReadPort *c, StorageState *s, unsigned text, unsigned window) {
    bool take = text == textMailboxFull || text == textTakeBagFull;
    unsigned t = printer+window*36, start = window && text != textTakeBagFull ? text : str4;
    unsigned cursor = word(c, t), length = 0;
    unsigned active = byte(c, t+27);
    if (byte(c, t+4) != window || byte(c, t+5) != 1 || active > 1) return false;
    while (length < 64 && byte(c, text+length) != 0xfc) length++;
    if (length == 64 || byte(c, text+length+1) != 9 || byte(c, text+length+2) != 255) return false;
    // TAKE keeps its message task for two frames after consuming FF.
    // Keep the result locked until the roster replaces the old question.
    if (active ? cursor < start || cursor > start+length+2
               : !take || cursor != start+length+3) return false;
    if (start == str4) {
        // On the last frame the roster has expanded its own title over the
        // front of the finished Bag warning, but takes no input yet.
        unsigned i = 0;
        if (!active) {
            while (i < 18 && byte(c, start+i) == byte(c, textChoose+i)) i++;
            if (i != 18) i = 0;
        }
        for (; i < length+3; i++)
            if (byte(c, start+i) != byte(c, text+i)) return false;
    }
    if (!menuTextUntil(c, text, length+1, s->prompt, sizeof(s->prompt), 0xfc) ||
        !label(c, textMailbox, s->boxName, sizeof(s->boxName))) return false;
    s->mode = StorageAlert;
    s->option = take || text == textFull || text == textHeld ? StorageRefusedOption : StorageMailboxOption;
    s->ready &= active && byte(c, t+28) == 1 && cursor == start+length+2;
    return true;
}

// The field party controller suspends its last question during this shared
// message task. Claim only the two refusals of MAIL -> TAKE, never another
// held item, a success, a battle switch or the YES/NO menu itself.
static bool takeMailAlert(const GameReadPort *c, StorageState *s) {
    if (!c || word(c, callback) != roster || word(c, partyMenu+4) != partyToField ||
        !byte(c, tasks+4) || word(c, tasks) != partyMessage ||
        byte(c, partyMenu+12) || byte(c, partyMenu+15)) return false;
    unsigned data = word(c, partyMenu), count = byte(c, 0x020244e9), slot = byte(c, partyMenu+13);
    if (!ram(data, 24) || word(c, data) != chooseRecipient || slot >= count || count > 6 ||
        byte(c, data+23) != 3 || byte(c, data+15) != 8 || byte(c, data+16) != 7 ||
        byte(c, data+17) != 9 || word(c, windows+72) != 0x1c0f0102 ||
        !ram(word(c, windows+80), 32)) return false;
    unsigned mon = party + 100*slot, mail = heldMail(c, mon);
    if (!mail || (byte(c, mon+19)&7) != 2) return false;
    s->ready = !(byte(c, 0x02037fdb) & 128) && !half(c, 0x030022ec);
    if (!mailAlert(c, s, textMailboxFull, 6) && !mailAlert(c, s, textTakeBagFull, 6)) return false;
    s->area = 1;
    s->slot = slot;
    unsigned paper = half(c, mail+32);
    s->wallpaper = paper-121;
    return monName(c, mon, s->nickname) &&
        menuText(c, itemTable+paper*44, 14, s->heldItem, sizeof(s->heldItem));
}

bool storageVisible(void) {
    const GameReadPort *c = gameReadFrame();
    StorageState s = {0};
    return owner(c) || takeMailAlert(c, &s);
}

static bool activeSprite(const GameReadPort *c, unsigned p);

static bool recipient(const GameReadPort *c, StorageState *s, StorageAction *actions) {
    unsigned count = byte(c, 0x020244e9), cursor = byte(c, partyMenu+13);
    unsigned fn = word(c, tasks), data = word(c, partyMenu);
    if (!count || count > 6 || (cursor >= count && cursor != 7) ||
        !ram(data, 24) || word(c, data) != chooseRecipient ||
        word(c, windows+72) != 0x1c0f0102 || !ram(word(c, windows+80), 32)) return false;
    s->option = StorageMailboxOption;
    s->slot = half(c, mailbox)+half(c, mailbox+2);
    if (fn == leaveRoster || (fn == giveResult && !byte(c, printer+6*36+27))) return busy(s);
    if (fn == giveResult) {
        if (cursor >= count) return false;
        return mailAlert(c, s, textHeld, 6) || mailAlert(c, s, textGiven, 6);
    }
    unsigned rows = word(c, partyRows);
    unsigned mail = mailAt(c, s->slot);
    if (fn != chooseRecipient || !ram(rows, 6*16) || !mail ||
        !sender(c, mail, s->nickname) || !label(c, textMailbox, s->boxName, sizeof(s->boxName)) ||
        !menuText(c, str4, 64, s->prompt, sizeof(s->prompt)))
        return false;
    s->wallpaper = half(c, mail+32)-121;
    s->mode = StorageRecipient;
    s->count = count+1;
    s->cursor = cursor == 7 ? count : cursor;
    for (unsigned i = 0; i < count; i++) {
        unsigned mon = party+100*i;
        unsigned level = byte(c, mon+84);
        unsigned row = rows+16*i;
        unsigned icon = sprites + 68*byte(c, row+9), held = sprites + 68*byte(c, row+10);
        if (byte(c, row+8) != i || !activeSprite(c, icon) || !activeSprite(c, held) ||
            !(byte(c, mon+19)&2)) return false;
        if (word(c, icon+12) == word(c, 0x0857bca8+412*4)) {
            if ((byte(c, mon+19)&7) != 6 ||
                !label(c, textEgg, actions[i].label, sizeof(actions[i].label))) return false;
            actions[i].id = StorageRecipientEgg;
            continue;
        }
        char name[32];
        if (!level || level > 100 || !monName(c, mon, name)) return false;
        actions[i].id = byte(c, held+62)&4 ? StorageRecipientFree : StorageRecipientHeld;
        snprintf(actions[i].label, sizeof(actions[i].label), "%s    Lv. %u", name, level);
    }
    return label(c, 0x085e8cf7, actions[count].label, sizeof(actions[0].label));
}

static bool personalPage(const GameReadPort *c, StorageState *s, StorageAction *actions) {
    s->mode = StoragePersonal;
    s->count = 3;
    for (int i = 0; i < s->count; i++) {
        int id = byte(c, 0x085dfed8+i);
        if (!label(c, word(c, 0x085dfeb4+8*id), actions[i].label, sizeof(actions[i].label)))
            return false;
    }
    return label(c, 0x0827681a, s->prompt, sizeof(s->prompt));
}

static bool mailOperation(const GameReadPort *c, unsigned task, StorageState *s, StorageAction *actions) {
    unsigned fn = word(c, task);
    if (word(c, windows) != 0x1b0f0200) return false;
    if (fn == inboxSetup) return busy(s);
    if (fn == mailPrinter && word(c, afterPrint) == personalQuestion) {
        if (word(c, printer) < str4 || word(c, printer) > str4+27) return false;
        for (int i = 0; i < 27; i++)
            if (byte(c, str4+i) != byte(c, 0x0827681a+i)) return false;
        s->ready = false;
        return personalPage(c, s, actions);
    }
    s->option = StorageMailboxOption;
    // B / NO rebuilds the list before changing the task callback.
    if (fn == mailReturn || word(c, windows+12) == 0x08010100)
        return inbox(c, task, s, actions);
    if (fn == mailReadFade || fn == mailGiveFade || fn == mailSelect ||
        (fn == inboxMenu && byte(c, windows+12) == 255 && byte(c, windows+24) == 255))
        return busy(s);
    if (fn == inboxMenu) return false;
    if (fn == mailPrinter) {
        if (word(c, printer) < str4 || word(c, printer) > str4+100 || byte(c, printer+4))
            return false;
        unsigned after = word(c, afterPrint);
        if (!byte(c, printer+27) && after == mailActions && word(c, windows+12) == 0x09010100)
            return busy(s);
        if (!byte(c, printer+27)) return false;
        if (after == mailEmpty) return mailAlert(c, s, textEmpty, 0);
        if (after == mailResult)
            return mailAlert(c, s, textFull, 0) || mailAlert(c, s, textErased, 0);
        fn = after == mailWarning ? mailErase : mailMenu;
        s->ready = false;
    }
    s->slot = half(c, mailbox) + half(c, mailbox+2);
    unsigned mail = mailAt(c, s->slot);
    if (!mail || !sender(c, mail, s->nickname) ||
        !pcText(c, str4, 96, s->prompt, sizeof(s->prompt), Expanded)) return false;
    s->species = half(c, mail+30);
    s->wallpaper = half(c, mail+32)-121;
    bool erase = fn == mailErase;
    s->mode = erase ? StorageErase : StorageActions;
    s->count = erase ? 2 : 4;
    if (word(c, task) != mailPrinter) {
        if (word(c, windows+12) != 0x09010100 || (erase && word(c, windows+24) != 0x05091500) ||
            (int)byte(c, menu+4) != s->count-1 || byte(c, menu+5) != (erase ? 2 : 1)) return false;
        s->cursor = byte(c, menu+2);
        if (s->cursor >= s->count) return false;
    }
    if (erase) {
        return label(c, 0x085eae62, actions[0].label, sizeof(actions[0].label)) &&
            label(c, 0x085eae66, actions[1].label, sizeof(actions[1].label));
    }
    for (int i = 0; i < s->count; i++)
        if (!label(c, word(c, 0x085dff04+8*i), actions[i].label, sizeof(actions[i].label)))
            return false;
    return true;
}

static bool terminal(const GameReadPort *c, StorageState *s, StorageAction *actions) {
    // Other scripts use the very same multichoice callback. Verify the
    // PC's expanded player label and the surviving tail of its question.
    unsigned world = word(c, 0x03005d8c);
    unsigned trainer = word(c, 0x03005d90);
    if (!ram(world, 0x13a0) || !ram(trainer, 8)) return false;
    unsigned flags = world + 0x1270;
    bool hall = byte(c, flags + 0x864/8) & (1 << (0x864%8));
    bool lanette = byte(c, flags + 0x8ab/8) & (1 << (0x8ab%8));
    s->count = hall ? 4 : 3;
    const unsigned question = 0x0827266f, string4 = 0x02021fc4;
    if (word(c, windows+16) != 0x00640f00u + 2*s->count ||
        !label(c, question, s->prompt, sizeof(s->prompt))) return false;
    // On return the Hall viewer has expanded its numbered title through
    // byte 20 of string4. The terminal rewrites only the player label.
    bool fromHall = hall && word(c, 0x03000e48) == 0x08271e64;
    for (int i = fromHall ? 21 : 13; i < 29; i++)
      if (byte(c, string4 + i) != byte(c, question + i))
        return false;
    if (!pcText(c, string4, 13, actions[1].label, sizeof(actions[1].label), Expanded)) return false;
    int length = 0;
    while (length < 7 && byte(c, trainer+length) != 255) {
        if (byte(c, trainer+length) != byte(c, string4+length)) return false;
        length++;
    }
    if (!length || byte(c, string4+length) != 0xb4) return false;
    s->mode = StorageTerminal;
    return label(c, word(c, 0x0858bb70 + 4*lanette), actions[0].label, sizeof(actions[0].label)) &&
        (!hall || label(c, 0x085eb18b, actions[2].label, sizeof(actions[2].label))) &&
        label(c, 0x085eb198, actions[s->count-1].label, sizeof(actions[0].label));
}

static bool itemsPage(const GameReadPort *c, StorageState *s, StorageAction *actions) {
    s->mode = StorageItems;
    s->count = 4;
    if (s->cursor < 0 || s->cursor >= s->count) return false;
    for (int i = 0; i < s->count; i++)
        if (!label(c, word(c, 0x085dfedc+8*i), actions[i].label, sizeof(actions[i].label))) return false;
    return label(c, word(c, 0x085dfea4+4*s->cursor), s->prompt, sizeof(s->prompt));
}

static bool fieldMenu(const GameReadPort *c, unsigned task, StorageState *s, StorageAction *actions) {
    unsigned fn = word(c, task);
    if (word(c, windows) != 0x1b0f0200 || (word(c, windows+12) & 0xffffff) != 0x010100 ||
        !ram(word(c, windows+20), 32) || byte(c, menu+1) != 1) return false;
    s->cursor = byte(c, menu+2);
    s->ready = !(byte(c, 0x02037fdb) & 128) && !half(c, 0x030022ec);
    if (fn == choices) {
        if (!terminal(c, s, actions)) return false;
    } else if (fn == systemMenu) {
        int stage = half(c, task+8);
        if (stage < 2 || stage > 4 || s->cursor > 4 || s->cursor != (int)half(c, task+10) ||
            word(c, windows+16) != 0x00010f0a) return false;
        s->mode = StorageSystem;
        s->count = 5;
        s->ready &= stage != 4;
        unsigned table = 0x085716c0;
        unsigned prompt = word(c, table+8*s->cursor+4);
        if (stage == 3) {
            // The menu is still drawn behind the single-party / full-party warning.
            if (s->cursor > 1) return false;
            s->mode = StorageNotice;
            prompt = s->cursor ? 0x085ebc89 : 0x085ebcad;
        }
        if (!label(c, prompt, s->prompt, sizeof(s->prompt))) return false;
        for (int i = 0; i < s->count; i++)
            if (!label(c, word(c, table+8*i), actions[i].label, sizeof(actions[i].label))) return false;
    } else if (fn == personalMenu) {
        if (word(c, windows+16) != 0x00010f06 || !personalPage(c, s, actions)) return false;
    } else {
        return word(c, windows+16) == 0x00010f08 && byte(c, menu+4) == 3 &&
               itemsPage(c, s, actions);
    }
    return s->cursor < s->count && s->count == (int)byte(c, menu+4) + 1;
}

// The PC does not use gPlayerPartyCount while open. It removes a picked-up
// record immediately, holds that Pokémon in a separate slot, and compacts
// the party before handing the next input to the user.
static bool boxName(const GameReadPort *c, StorageState *s, int box) {
    unsigned data = word(c, storage);
    if (!ram(data, 0x83d0) || box < 0 || box >= 14 ||
        !pcText(c, data + 0x8344 + 9*box, 9, s->boxName, sizeof(s->boxName), Expanded)) return false;
    s->box = box;
    s->wallpaper = byte(c, data + 0x83c2 + box);
    s->filled = 0;
    for (int i = 0; i < 30; i++)
        s->filled += (byte(c, data + 4 + box*2400 + i*80 + 19) & 2) != 0;
    return true;
}

static bool popup(const GameReadPort *c, unsigned p, StorageState *s, StorageAction *actions) {
    s->cursor = byte(c, menu+2);
    bool binary = s->mode == StorageConfirm || s->mode == StorageRelease;
    s->count = binary ? 2 : byte(c, p+0xcac);
    if (s->count < 2 || s->count > 7 || s->cursor >= s->count ||
        s->count != (int)byte(c, menu+4)+1 || byte(c, menu+5) != 4 ||
        word(c, windows+52) != 0x005c0f00u + 2*s->count || !ram(word(c, windows+56), 32))
        return false;
    if (binary) {
        strcpy(actions[0].label, "YES");
        strcpy(actions[1].label, "NO");
        return true;
    }
    for (int i = 0; i < s->count; i++) {
        unsigned item = p + 0xc74 + 8*i;
        unsigned id = word(c, item+4);
        if (id > 38 || word(c, item) != word(c, 0x0857ba80+4*id) ||
            !label(c, word(c, item), actions[i].label, sizeof(actions[i].label))) return false;
        actions[i].id = id;
    }
    return true;
}

// The item id in the PC clipboard survives a completed move. Only
// associate it with the cursor while an active icon actually follows it.
static bool moveItems(const GameReadPort *c, unsigned p, unsigned fn, StorageState *s) {
    unsigned item = half(c, p+0xce6);
    if (item && s->species) {
        if (item > 376 || !menuText(c, itemTable+item*44, 14, s->heldItem, sizeof(s->heldItem)))
            return false;
    }
    if (fn == itemInfo) {
        if (!item || !*s->heldItem) return false;
        snprintf(s->nickname, sizeof(s->nickname), "%.31s", s->heldItem);
        return label(c, word(c, itemTable+item*44+20), s->prompt, sizeof(s->prompt));
    }
    if (s->mode != StorageBrowse) return true;
    for (int i = 0; i < 3; i++) {
        unsigned icon = p+0x2204+i*16;
        if (!byte(c, icon+12) || byte(c, icon+10) != 2) continue;
        unsigned carried = half(c, p+0x2234);
        return carried && carried <= 376 &&
            menuText(c, itemTable+carried*44, 14, s->carriedItem, sizeof(s->carriedItem));
    }
    return true;
}

static unsigned slotSprite(const GameReadPort *c, unsigned p, int area, int slot) {
    if (slot == -1) return word(c, p+0xa6c);
    if (slot < 0 || slot >= (area == 1 ? 6 : 30)) return 0;
    return word(c, p + (area == 1 ? 0xa70 : 0xa88) + slot*4);
}

static bool activeSprite(const GameReadPort *c, unsigned p) {
    return p >= sprites && p < sprites + 64*68 && (p-sprites)%68 == 0 &&
        (byte(c, p+62)&1);
}

static bool validSprite(const GameReadPort *c, unsigned p) {
    return activeSprite(c, p) && (half(c, p+2) >> 14) == 2;
}

// Emerald clears a bit each time another party/box member knows that move.
// The list is location-dependent. A small roster can also force a return
// without running the HM search, so the return itself isn't proof of an HM.
static bool releaseFlight(const GameReadPort *c, unsigned p, unsigned stage, StorageState *s) {
    unsigned done = byte(c, p+0x216d), allowed = byte(c, p+0x216c);
    if (!s->species || s->area > 1 || done > 1 || (done && allowed > 1) ||
        (stage >= 8 && (!done || allowed))) return false;
    s->checkingHM = !done;
    unsigned mask = half(c, p+0x2174);
    if (mask) {
        unsigned origin = s->carrying ? 255 : s->area == 1 ? 14 : s->box;
        unsigned slot = s->carrying ? 255 : s->slot;
        if (byte(c, p+0x2170) != origin || byte(c, p+0x2171) != slot)
            return false;
        size_t used = 0;
        for (int i = 0; mask; i++, mask >>= 1) {
            if (i >= 4) return false;
            unsigned move = half(c, p+0x2176+2*i);
            if (!move || move > 354) return false;
            if (!(mask & 1)) continue;
            char name[16];
            if (!menuText(c, 0x0831977c+13*move, 13, name, sizeof(name))) return false;
            int n = snprintf(s->hmMoves+used, sizeof(s->hmMoves)-used, "%s%s", used ? " and " : "", name);
            if (n < 0 || (size_t)n >= sizeof(s->hmMoves)-used) return false;
            used += n;
        }
    }

    // The clipboard, party and box have distinct sprites. Follow the same
    // affine matrix as the live icon, even after a restore mid-animation.
    unsigned obj = slotSprite(c, p, s->area, s->carrying ? -1 : s->slot);
    if (!validSprite(c, obj) || half(c, obj+46) != (unsigned)s->species ||
        word(c, obj+16) != 0x0857291c || (half(c, obj)&0x300) != 0x100) return false;
    if (!(byte(c, obj+62)&4)) {
        unsigned matrix = (half(c, obj+2) >> 9) & 31;
        unsigned inverse = half(c, 0x07000006 + matrix*32);
        if (inverse < 256 || inverse > 4096) return false;
        s->iconScale = 256.0f / inverse;
    }
    return true;
}

#include "StorageGroup.h"

static bool browserPage(const GameReadPort *c, StorageState *s, StorageAction *actions) {
    unsigned p = word(c, pcState), data = word(c, storage);
    if (!ram(p, 0x2250) || !ram(data, 0x83d0) ||
        word(c, windows) != 0x090b0001 || word(c, windows + 12) != 0x12110b00 ||
        word(c, windows + 24) != 0x150d0000)
      return false;
    s->option = byte(c, p+1);
    if (s->option > 3) return false;
    s->mode = StorageBusy;
    unsigned fn = word(c, tasks), stage = byte(c, p);
    unsigned display = half(c, 0x04000000);
    if (display != 0x1f40) {
      if (display != 0x1e40 || fn != navigate || !groupTask(c, p, stage))
        return false;
      s->navigating = byte(c, p + boxInput) == 1;
      s->ready = false;
      return true;
    }
    switch (fn) {
        case navigate:
          if (stage == 9 || (stage == 7 && byte(c, p + boxInput) == 1)) {
            if (!groupTask(c, p, stage))
              return false;
            s->navigating = true;
            break;
          }
            if (stage == 1) s->navigating = true;
            else if (stage == 0) s->mode = StorageBrowse;
            // Quick deposit and leaving the tray with Mail on the
            // clipboard print their own warning outside the action menu.
            else if (stage == 6) s->mode = StorageAlert;
            else if (stage != 2 && stage != 5 && stage != 7 && stage != 8) return false;
            break;
        case monMenu: case titleMenu: case wallpaperMenu:
            if (stage == 2 || (fn == wallpaperMenu && stage == 4)) s->mode = StorageActions;
            else if (fn == monMenu && stage == 6) s->mode = StorageAlert;
            else if (stage > 5) return false;
            break;
        case markMenu:
            if (stage == 1) s->mode = StorageTags;
            else if (stage != 0) return false;
            break;
        case deposit: case boxMenu:
            if (stage == 1) s->mode = StoragePicker;
            else if (fn == deposit && stage == 4) s->mode = StorageAlert;
            else if (stage > 3) return false;
            break;
        case withdraw:
            if (stage == 1) s->mode = StorageAlert;
            else if (stage > 5) return false;
            break;
        case release:
            switch (stage) {
                case 0: case 3: case 6: case 7: break; // setup, remove, compact party, finish
                case 1: s->mode = StorageRelease; break;
                case 2: case 8: s->flight = StorageLeaving; break;
                case 4: case 5: s->mode = StorageAlert; break;
                case 9: case 10:
                    s->flight = StorageAway;
                    s->mode = StorageAlert;
                    break;
                case 11: s->flight = StorageReturning; break;
                case 12: case 13:
                    s->flight = StorageReturned;
                    s->mode = StorageAlert;
                    break;
                default: return false;
            }
            break;
        case quit: case resume:
            if (stage == 1) s->mode = StorageAlert;
            else if (stage == 2) s->mode = StorageConfirm;
            else if (stage > 4) return false;
            break;
        case itemTake:
            if (stage > 3) return false;
            break;
        case fromBag:
            if (stage == 2) s->mode = StorageAlert;
            else if (stage > 4) return false; // 3 closes the receipt.
            break;
        case itemBag:
            if (stage == 2 || stage == 3) s->mode = StorageAlert; // placed / full
            else if (stage > 4) return false;
            break;
        case itemGive: case itemSwap:
            if (stage == 3) s->mode = StorageAlert;
            else if (stage > 4) return false; // 4 closes the receipt.
            break;
        case itemInfo:
            if (stage == 4) s->mode = StorageAlert;
            else if (stage > 6) return false;
            break;
        case itemReturn:
            if (stage == 1) s->mode = StorageConfirm;
            else if (stage == 2) s->mode = StorageAlert; // full, still carrying
            else if (stage > 5) return false; // 5 closes the warning.
            break;
        case 0x080c87a9: case 0x080c87e9: // slide party in / out
        case 0x080c8b91: case 0x080c8bed: case 0x080c8c49: // move, place, shift
        case 0x080c9671: // close gaps in party
        case 0x080c9ac9: case 0x080c9b29: case 0x080c9b89: case 0x080c9e51: // leave PC for a menu / field
            break;
        default: return false;
    }
    if (s->mode == StorageBusy) {
        s->ready = false;
        if (s->flight == StorageStill) return true;
    }
    s->area = byte(c, position);
    s->slot = byte(c, position+1);
    static const int limits[] = {30, 7, 1, 2};
    if (s->area > 3 || s->slot >= limits[s->area] || byte(c, position+2) > 1 ||
        byte(c, position+5) > 1) return false;
    s->carrying = byte(c, position+2);
    s->quick = byte(c, position+5);
    if (s->mode == StorageBrowse && !groupBounds(c, p, s))
      return false;
    s->species = half(c, p+0xce4);
    if (s->species != 0) {
        if (s->species > 439 ||
            !pcText(c, p+0xcee, 11, s->nickname, sizeof(s->nickname), Expanded)) return false;
        s->marks = byte(c, p+0xceb) & 15;
        s->level = byte(c, p+0xcec);
        if (s->level > 100) return false;
    }
    int box = byte(c, data);
    if (s->mode != StorageBrowse && s->mode != StorageBusy && fn != itemInfo &&
        !menuText(c, p+0x2190, 128, s->prompt, sizeof(s->prompt)) &&
        !pcText(c, p+0x2190, 128, s->prompt, sizeof(s->prompt), Expanded))
        return false;
    if (s->option == 3 && !moveItems(c, p, fn, s)) return false;
    switch (s->mode) {
        case StorageActions: case StorageConfirm: case StorageRelease:
            if (!popup(c, p, s, actions)) return false;
            break;
        case StorageTags:
            s->cursor = byte(c, p+0xda9);
            if (s->cursor >= 6) return false;
            s->marks = 0;
            for (int i = 0; i < 4; i++) {
                if (byte(c, p+0xdaa+i) > 1) return false;
                s->marks |= byte(c, p+0xdaa+i) << i;
            }
            break;
        case StoragePicker:
            box = byte(c, p+0x20a0);
            break;
        default: break;
    }
    if (!boxName(c, s, box))
      return false;
    if (s->mode == StorageBrowse && s->area != 1 && s->wallpaper == 16 &&
        !waldaDesign(c, &s->design))
      return false;
    return s->flight == StorageStill || releaseFlight(c, p, stage, s);
}

bool storageRead(StorageState *out, StorageAction actions[StorageRows]) {
    if (!out || !actions) return false;
    *out = (StorageState){0};
    memset(actions, 0, sizeof(*actions)*StorageRows);
    const GameReadPort *c = gameReadFrame();
    unsigned task = owner(c);
    if (!task) return takeMailAlert(c, out);
    // Build an inert page even when resuming mid-transition without a prior
    // menu. The list task stores Withdraw/Toss as 0/1 (menu rows 0/2).
    unsigned fn = word(c, task);
    if (task == callback) {
        if (!depositTransition(c, fn)) return busy(out);
        out->cursor = 1;
        return itemsPage(c, out, actions);
    }
    if (fn == itemsSetup || fn == listSetup || fn == depositFade || fn == depositReturn) {
        if (fn == listSetup) out->cursor = 2 * half(c, task+14);
        else if (fn != itemsSetup) out->cursor = 1;
        return itemsPage(c, out, actions);
    }
    out->ready = !(byte(c, 0x02037fdb) & 128) && !half(c, 0x030022ec);
    switch (word(c, callback)) {
        case browser: return browserPage(c, out, actions);
        case letterReader: return letter(c, task, out);
        case roster: return recipient(c, out, actions);
    }
    switch (word(c, task)) {
        case inboxSetup: case inboxMenu: case mailSelect: case mailMenu: case mailErase: case mailPrinter:
        case mailReadFade: case mailGiveFade: case mailReturn:
            return mailOperation(c, task, out, actions);
        default: return fieldMenu(c, task, out, actions);
    }
}

bool storageGrid(StorageCell cells[30]) {
    const GameReadPort *c = gameReadFrame();
    if (!cells || !c || word(c, callback) != browser || word(c, tasks) != navigate) return false;
    unsigned p = word(c, pcState), data = word(c, storage);
    if (!ram(p, 0x2250) || byte(c, p) || !ram(data, 0x83d0) || byte(c, data) >= 14) return false;
    memset(cells, 0, sizeof(*cells)*30);
    bool team = byte(c, position) == 1;
    unsigned records = team ? party : data + 4 + byte(c, data)*2400;
    for (int i = 0; i < (team ? 6 : 30); i++) {
        unsigned record = records + (team ? 100 : 80)*i;
        unsigned obj = slotSprite(c, p, team, i);
        if (!(byte(c, record+19)&2)) {
            if (obj) return false;
            continue;
        }
        if (!validSprite(c, obj)) return false;
        // Live icon IDs, not data extracted from the Pokémon's private stats.
        cells[i].species = half(c, obj+46);
        if (!cells[i].species || cells[i].species > 439) return false;
        cells[i].marks = byte(c, record+27)&15;
        // Move Items dims every icon without an attached item.
        cells[i].holdingItem = byte(c, p+1) == 3 && (half(c, obj)&0xc00) == 0;
        if (cells[i].species == 412) {
            if (!label(c, textEgg, cells[i].nickname, sizeof(cells[i].nickname))) return false;
        } else if (!monName(c, record, cells[i].nickname)) return false;
    }
    return byte(c, p + boxInput) != 2 || groupCells(c, p, cells);
}

bool storageIcon(int slot, int species, uint32_t pixels[1024]) {
    const GameReadPort *c = gameReadFrame();
    if (!pixels || !c || word(c, callback) != browser) return false;
    unsigned p = word(c, pcState);
    if (!ram(p, 0x2250)) return false;
    unsigned obj = slotSprite(c, p, byte(c, position), slot);
    return validSprite(c, obj) && (int)half(c, obj+46) == species && menuIcon(c, obj, pixels);
}

// The PC's full-size preview retains the selected Pokémon's form and
// palette while its small grid icon is shrinking or entirely hidden.
bool storageReleasePortrait(int species, uint32_t pixels[4096]) {
    const GameReadPort *c = gameReadFrame();
    if (!pixels || !c || word(c, callback) != browser || !byte(c, tasks+4) ||
        word(c, tasks) != release) return false;
    unsigned p = word(c, pcState);
    if (!ram(p, 0x2250) || !species || (int)half(c, p+0xce4) != species) return false;
    unsigned obj = word(c, p+0x2240);
    return activeSprite(c, obj) && !(byte(c, obj+62)&4) && menuPortrait(c, obj, 3, pixels);
}

bool waldaReward(WaldaDesign *out) {
  const GameReadPort *c = gameReadFrame();
  if (!out)
    return false;
  *out = (WaldaDesign){0};
  if (!c || !c->advanced || c->word(0x030022c4) != 0x08085e5d)
    return false;
  // Only the reward explanation, after the father's reaction. The
  // standard message script also runs on refusal and failed attempts.
  unsigned pc = c->word(0x03000e48);
  return c->byte(0x03000e40) == 1 && c->word(0x03000e4c) == 0x0821521f &&
         (pc == 0x08271330 || pc == 0x08271331) && waldaFather(c) &&
         waldaDesign(c, out);
}
