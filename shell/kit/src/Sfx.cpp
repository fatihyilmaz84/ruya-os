#include "Sfx.h"

#include "HostHooks_p.h"

Sfx::Sfx(QObject *parent)
    : QObject(parent)
{
}

Sfx *Sfx::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    return RuyaKit::Hooks::create<Sfx>(qmlEngine, "sound", [] { return new Sfx; });
}

void Sfx::play(Cue)
{
}
