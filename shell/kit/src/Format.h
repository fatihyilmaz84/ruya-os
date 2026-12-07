#pragma once

#include "RuyaKitGlobal.h"

#include <QObject>
#include <QQmlEngine>
#include <QString>

// How the console writes values for the player (RUY-1568): one formatter per kind, in the UI language
// (LanguageLoader sets the default QLocale to it, so not the system's). QML: `Format.bytes(n)`; C++:
// `Format::bytes(n)` (the shell's Storage.formatBytes is this one).
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT Format : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    explicit Format(QObject *parent = nullptr)
        : QObject(parent)
    {
    }

    // A size in SI units (1 GB = 10^9 bytes, as disk makers and TVs count), one decimal, a trailing zero
    // decimal dropped, the decimal sign and unit names of the default locale: "1.5 GB", "32 GB", "1,5 GB"
    // in Turkish. A negative size is shown as 0 ("0 bytes").
    Q_INVOKABLE static QString bytes(qint64 bytes);
};
