#include "CueOutput.h"

#include "CueWorker.h"

#include <QDeadlineTimer>

std::shared_ptr<CueOutput> CueOutput::shared()
{
    static std::weak_ptr<CueOutput> current;
    std::shared_ptr<CueOutput> output = current.lock();
    if (!output) {
        output = std::make_shared<CueOutput>();
        current = output;
    }
    return output;
}

CueOutput::CueOutput()
    : m_worker(new CueWorker)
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

void CueOutput::setCue(int id, const QString &path)
{
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, path] { worker->setCue(id, path); });
}

void CueOutput::play(int id, float gain)
{
    QMetaObject::invokeMethod(m_worker, [worker = m_worker, id, gain, startBy = QDeadlineTimer(LateMs)] {
        worker->play(id, gain, startBy);
    });
}
