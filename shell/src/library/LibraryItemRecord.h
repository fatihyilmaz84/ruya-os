#pragma once

#include "LibraryBackend.h"

#include <QVariantMap>

// One row of Library1.ListItems (an Item record, a{sv}) as the shell holds it (api/dbus/org.ruyaos.Library1.xml, "Item
// record"): the single reading of every key, the client's. `d` is the record's map as QtDBus gives it; nested values
// (art, installations, players, play_rom_match_labels) arrive as QDBusArgument and are read from there, so a plain
// QVariantMap without them reads as an item without them. No QtDBus type is named here, so the tests (tst_main.cpp, `libraryItemCheck`) include it.
// Keys a record lacks keep the item's defaults: `play_rom_size` missing is 0, a port without `play_rom_system` does not
// require a ROM, the `rom_*` keys are read only for a ROM (RUY-144, RUY-1985).
LibraryItem libraryItemFromRecord(const QVariantMap &d);
// One of its `installations` (the Installation record).
LibraryInstallation libraryInstallationFromRecord(const QVariantMap &d);
