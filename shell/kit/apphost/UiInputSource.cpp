#include "UiInputSource.h"

#include "KitUiReader.h"

#include <QJsonObject>
#include <QJsonValue>

UiInputSource::UiInputSource(KitUiReader *reader, QObject *parent)
    : InputSource(parent)
    , m_reader(reader)
{
    if (reader)
        connect(reader, &KitUiReader::changed, this, &UiInputSource::apply);
    apply();
}

void UiInputSource::apply()
{
    // No good document yet (an empty object): both fields are missing, so both are the defaults.
    const QJsonObject ui = m_reader ? m_reader->values() : QJsonObject();
    // ui-v1's input fields (docs/specs/schemas/ui-v1.json); a missing or mistyped one is the default.
    setActiveFamily(ui.value(QLatin1String("padFamily")).toString());
    const QString mode = ui.value(QLatin1String("confirmButton")).toString();
    const bool known = mode == QLatin1String("south") || mode == QLatin1String("east");
    setConfirmButton(known ? mode : QStringLiteral("family"));
}
