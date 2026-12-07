#pragma once

#include "RuyaKitGlobal.h"

#include <QObject>
#include <QString>
#include <QTranslator>

class QQmlEngine;

// The UI language of a host (RUY-1568): one place that switches it, for the shell and every app. For a
// language ("en", "tr"; ThemeSource.language holds the same keys) apply() sets the default QLocale (so
// numbers and sizes follow the UI language, not the system's: Format.bytes), installs the host's catalogue
// `<hostCatalogue>_<language>.qm` and the kit's own (`ruyakit_<language>.qm`, the theme and pad button
// names), both from the resource folder `:/i18n` (where qt_add_translations' RESOURCE_PREFIX /i18n puts
// them), and retranslates the engine it is given, so the UI changes live. English is the source language;
// its catalogue only adds the plural forms, so it is installed too.
//
// The host owns one loader for the process (the translators are application-wide) and keeps it alive while
// its UI runs; destroying it removes both catalogues. The shell applies DeviceSettings.language
// (shell/src/settings); an app follows its engine's ThemeSource with follow().
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT LanguageLoader : public QObject
{
    Q_OBJECT

public:
    // `hostCatalogue` is the base name of the host's .qm files ("ruyashell" for ruyashell_tr.qm).
    explicit LanguageLoader(const QString &hostCatalogue, QObject *parent = nullptr);
    ~LanguageLoader() override;

    // Applies `language` as above; `engine`, when given, is retranslated afterwards (an engine that already
    // evaluated its bindings shows the old strings until then). Returns false, with a warning, when the host
    // or the kit has no catalogue for it (the source strings show where one is missing).
    bool apply(const QString &language, QQmlEngine *engine = nullptr);

    // Applies the language of `engine`'s ThemeSource now and again on each change, retranslating `engine`.
    // Call it once the engine has loaded a file that imports RuyaKit (the singleton resolves from then on).
    void follow(QQmlEngine *engine);

    QString language() const { return m_language; }

private:
    QString m_hostCatalogue;
    QString m_language;
    QTranslator m_host;
    QTranslator m_kit;
    QMetaObject::Connection m_following;
};
