#pragma once

#include "PlayBackend.h"

#include <QVariantMap>

// Play1.Inspect's answer for the package at `path` (the Inspect record, a{sv}, api/dbus/org.ruyaos.Play1.xml) as the shell
// holds it: the single reading of every key, the client's. `d` is the record's map as QtDBus gives it. No QtDBus type is
// named here, so the tests (tst_main.cpp, `playInfoCheck`) include it. Keys a record lacks keep PlayInfo's defaults.
PlayInfo playInfoFromRecord(const QString &path, const QVariantMap &d);
