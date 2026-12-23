#include "CuePlayer.h"

#include "CueOutput.h"

#include <QCoreApplication>

MixedCuePlayer::MixedCuePlayer(QObject *parent)
    : CuePlayer(parent)
{
    connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, this, [this] {
        m_ended = true;
        m_output.reset();
    });
}

MixedCuePlayer::~MixedCuePlayer() = default;

void MixedCuePlayer::preload(const QUrl &file)
{
    if (m_ended || !file.isLocalFile() || m_cues.contains(file))
        return;
    if (!m_output)
        m_output = CueOutput::shared();
    m_cues.insert(file, m_output->addCue(file.toLocalFile()));
}

void MixedCuePlayer::play(const QUrl &file, qreal gain)
{
    preload(file);
    if (m_output)
        m_output->play(m_cues.value(file), float(gain));
}

QObject *MixedCuePlayer::worker() const
{
    return m_output ? m_output->worker() : nullptr;
}
