#pragma once

#include "AudioBackend.h"

#include <QDBusConnection>
#include <QDBusServiceWatcher>

#include <functional>

// Client of org.ruyaos.Devices1.Audio (api/dbus/org.ruyaos.Devices1.xml) on the system bus,
// or the session bus when RUYA_DBUS=session. The service starts after the shell, so the state
// is read again whenever the name appears.
class DBusAudioBackend final : public AudioBackend
{
    Q_OBJECT

public:
    explicit DBusAudioBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void refresh() override;
    void setVolume(int volume) override;
    void setMuted(bool muted) override;
    void setChannelVolume(const QString &channel, int value) override;
    void setOutput(const QString &id) override;
    void keepOutput() override;
    void revertOutput(bool noSound) override;
    void testOutput(const QString &id) override;
    void resetOutputChoice() override;
    void setInput(const QString &id) override;
    void setInputMuted(bool muted) override;

protected:
    void requestLists() override;

private slots:
    void onOutputChangeEnded(const QString &result, const QString &name);
    void onInputsChanged();
    void onPropertiesChanged(const QString &interface, const QVariantMap &changed, const QStringList &invalidated);

private:
    void refreshState();
    void refreshSinks();
    void refreshOutputs();
    void refreshInputs();
    // Calls a method that answers with a status and hands that to `done` ("failed" for no answer).
    void callStatus(const QString &method, const QVariantList &args, const std::function<void(const QString &)> &done);
    void setProperty(const QString &name, const QVariant &value);

    QDBusConnection m_bus;
    QDBusServiceWatcher m_watcher;
    bool m_stateAsked = false; // a GetAll is on its way
    bool m_stateAgain = false; // something changed since it was sent
};
