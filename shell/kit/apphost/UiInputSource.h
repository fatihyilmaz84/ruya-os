#pragma once

#include "InputSource.h"
#include "RuyaAppHostGlobal.h"

#include <QPointer>

class KitUiReader;

// The app host's InputSource provider (ADR-015 A3.3, A4; RUY-1788): one per QML engine, following the process's
// KitUiReader, the same one UiThemeSource follows (one reader of ui.json, never two). Each change of ui.json sets
// the glyphs' two values from the document: `padFamily` (activeFamily) and `confirmButton` ("family", "south"
// or "east"; anything else is "family"). Before the reader has a good document both are the kit's defaults.
class RUYAAPPHOST_EXPORT UiInputSource : public InputSource
{
    Q_OBJECT

public:
    explicit UiInputSource(KitUiReader *reader, QObject *parent = nullptr);

private:
    void apply();

    QPointer<KitUiReader> m_reader;
};
