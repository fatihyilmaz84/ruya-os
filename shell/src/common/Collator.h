#pragma once

#include <QList>
#include <QObject>
#include <QQmlEngine>
#include <QString>
#include <QStringList>

// The alphabetical order of the UI language (RUY-1913): "Çay" stands between "Cep" and "Dama" in Turkish and before "Cep" in
// English. QML's `localeCompare` cannot be used for it: it follows the system's locale. LanguageLoader sets the default
// QLocale to the UI language, so a binding that calls this reads `DeviceSettings.language` too, or it keeps the old order.
class Collator : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    explicit Collator(QObject *parent = nullptr)
        : QObject(parent)
    {
    }

    // The place of each text among all of them, for a sort by plain numbers: texts that differ in upper and lower case only
    // have the same place.
    Q_INVOKABLE static QList<int> ranks(const QStringList &texts);
    // Below, at or above 0 as `a` stands before, with or after `b`: the comparison of a short list's sort.
    Q_INVOKABLE static int compare(const QString &a, const QString &b);
};
