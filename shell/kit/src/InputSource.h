#pragma once

#include "RuyaKitGlobal.h"

#include <QObject>
#include <QQmlEngine>
#include <QString>

#include <functional>

// The input RuyaKit's glyphs follow (ADR-015 A2, 06 §11.1 and §11.4): which controller family the
// player last pressed and which button confirms on it. ButtonGlyph and HintBar draw the hint bar's
// glyphs from these, never from a host's own input service.
//
// Each QML engine gets one instance from `create()`: the host's subclass when the host registered a
// provider with `RuyaKit::setInputProvider()` before the first engine reads it, else this class with
// the defaults below (no press yet: the generic glyphs). Read-only for QML and app code; the provider
// keeps the values current through the protected setters. The shell's is `ShellInputSource`
// (shell/src/kithost), over its Input.
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT InputSource : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // The family of the device of the last press: "xbox", "playstation", "nintendo", "generic", ...,
    // or "keyboard"; "" until the first press.
    Q_PROPERTY(QString activeFamily READ activeFamily NOTIFY activeFamilyChanged)
    // The Confirm button on that device: "family" (as on the controller), "south" or "east".
    Q_PROPERTY(QString confirmButton READ confirmButton NOTIFY confirmButtonChanged)

public:
    // Called once per QML engine, on the engine's thread; the engine owns what it returns.
    using Provider = std::function<InputSource *(QQmlEngine *)>;

    // Asks the provider registered with RuyaKit::setInputProvider(), else the defaults.
    static InputSource *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QString activeFamily() const { return m_activeFamily; }
    QString confirmButton() const { return m_confirmButton; }

signals:
    void activeFamilyChanged();
    void confirmButtonChanged();

protected:
    // Protected on purpose, as ThemeSource's: a default-constructible singleton would be built by QML
    // directly, and the host's provider would never run.
    explicit InputSource(QObject *parent = nullptr);

    // The provider's: it keeps the values current with its host.
    void setActiveFamily(const QString &family);
    void setConfirmButton(const QString &mode);

private:
    QString m_activeFamily;
    QString m_confirmButton = QStringLiteral("family");
};
