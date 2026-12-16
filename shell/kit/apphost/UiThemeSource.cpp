#include "UiThemeSource.h"

#include "KitUiReader.h"

#include <QJsonObject>
#include <QJsonValue>

#include <limits>

UiThemeSource::UiThemeSource(KitUiReader *reader, QObject *parent)
    : ThemeSource(parent)
    , m_reader(reader)
{
    if (reader)
        connect(reader, &KitUiReader::changed, this, &UiThemeSource::apply);
    apply();
}

void UiThemeSource::apply()
{
    // No good document yet (an empty object): every field is missing, so every value is the default.
    const QJsonObject ui = m_reader ? m_reader->values() : QJsonObject();
    // ui-v1's theme fields (docs/specs/schemas/ui-v1.json). A missing or mistyped string is "" and a number
    // NaN: values the setters refuse, so they take the default.
    constexpr double none = std::numeric_limits<double>::quiet_NaN();
    const QString before = theme();
    setTheme(ui.value(QLatin1String("theme")).toString());
    // One line per change of the colour theme: what a VM check reads to see a change reach a running app.
    if (theme() != before)
        qInfo("ruya-apphost: theme %s", qPrintable(theme()));
    setTier(ui.value(QLatin1String("tier")).toString());
    setUiScale(ui.value(QLatin1String("uiScale")).toDouble(none));
    setReducedMotion(ui.value(QLatin1String("reducedMotion")).toBool(false));   // ThemeSource's default
    setSafeArea(ui.value(QLatin1String("safeArea")).toDouble(none));
    setLanguage(ui.value(QLatin1String("language")).toString());
}
