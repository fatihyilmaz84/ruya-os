#include "CueOutput.h"

#include "CueWorker.h"

#include <QDeadlineTimer>

std::shared_ptr<CueOutput> CueOutput::shared(const CueStream::Opener &opener)
{
    static std::weak_ptr<CueOutput> current;
    std::shared_ptr<CueOutput> output = current.lock();
    if (!output) {
        output = std::make_shared<CueOutput>(opener);
        current = output;
    }
    return output;
}

CueOutput::CueOutput(const CueStream::Opener &opener)
    : m_worker(new CueWorker(opener))
{
    m_thread.setObjectName(QStringLiteral("ruya-cues"));
    m_worker->moveToThread(&m_thread);
    connect(&m_thread, &QThread::finished, m_worker, &QObject::deleteLater);
    m_thread.start();

    const auto followDefault = [this] {
        QMetaObject::invokeMethod(m_worker, [worker = m_worker, device = QMediaDevices::defaultAudioOutput()] {
            worker->setDevice(device);
        });
    };
    connect(&m_devices, &QMediaDevices::audioOutputsChanged, this, followDefault);
    followDefault();
}

CueOutput::~CueOutput()
{
    m_thread.quit();
    m_thread.wait();
}

int CueOutput::addCue(const QString &path)
{
    const int id = ++m_lastId;
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, path] { worker->addCue(id, path); });
    return id;
}

void CueOutput::removeCue(int id)
{
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id] { worker->removeCue(id); });
}

QObject *CueOutput::worker() const
{
    return m_worker;
}

void CueOutput::play(int id, float gain)
{
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, gain, startBy = QDeadlineTimer(LateMs)] {
        worker->play(id, gain, startBy);
    });
}
