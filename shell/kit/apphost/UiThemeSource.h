#pragma once

#include "RuyaAppHostGlobal.h"
#include "ThemeSource.h"

#include <QPointer>

class KitUiReader;

// The app host's ThemeSource provider (ADR-015 A2.3, A3.2, A4; RUY-1783): one per QML engine, following the
// process's KitUiReader. Each change of ui.json sets all six fields from the document: `theme`, `tier`,
// `uiScale`, `reducedMotion`, `safeArea` and `language`; a field that is missing or of the wrong type gives
// the setter a value it refuses, so it falls back to the kit's default, and the setters clamp the rest
// (ThemeSource.h). Before the reader has a good document every value is the kit's default. A change of `theme`
// logs one line, "ruya-apphost: theme <key>" (scripts/vm-kit-check.sh reads it).
class RUYAAPPHOST_EXPORT UiThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    explicit UiThemeSource(KitUiReader *reader, QObject *parent = nullptr);

private:
    void apply();

    QPointer<KitUiReader> m_reader;
};
