#include "CuePlayer.h"

#include <QSoundEffect>

void EffectCuePlayer::preload(const QUrl &file)
{
    if (file.isEmpty() || m_effects.contains(file))
        return;
    auto *effect = new QSoundEffect(this);
    effect->setSource(file);
    m_effects.insert(file, effect);
}

void EffectCuePlayer::play(const QUrl &file, qreal gain)
{
    preload(file);
    QSoundEffect *effect = m_effects.value(file);
    if (!effect)
        return;
    effect->setVolume(float(gain));
    effect->play();
}
