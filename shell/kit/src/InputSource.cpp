#include "InputSource.h"

#include "HostHooks_p.h"

InputSource::InputSource(QObject *parent)
    : QObject(parent)
{
}

InputSource *InputSource::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    return RuyaKit::Hooks::create<InputSource>(qmlEngine, "input", [] { return new InputSource; });
}

void InputSource::setActiveFamily(const QString &family)
{
    if (family == m_activeFamily)
        return;
    m_activeFamily = family;
    emit activeFamilyChanged();
}

void InputSource::setConfirmButton(const QString &mode)
{
    if (mode == m_confirmButton)
        return;
    m_confirmButton = mode;
    emit confirmButtonChanged();
}
