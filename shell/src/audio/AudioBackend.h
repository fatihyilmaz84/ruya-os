#pragma once

#include "RequestSequence.h"

#include <QList>
#include <QObject>
#include <QString>
#include <QVariantMap>

#include <optional>

struct SinkInfo
{
    QString id;
    QString name;
    QString kind; // "hdmi" | "analog" | "usb" | "bluetooth"
    bool isDefault = false;
};

// One output of a sound card (Devices1.Audio ListOutputs, T-322).
struct OutputInfo
{
    QString id;
    QString name;
    QString kind;      // "speaker" | "headphones" | "hdmi" | "usb" | "bluetooth"
    QString card;
    QString port;
    QString available; // "yes" | "no" | "unknown"
    bool active = false; // a sink exists for it (its card profile is the active one)
    bool isDefault = false;
    bool isSaved = false; // the player's choice (KeepOutput)
    bool noSound = false; // the player said that nothing is heard there
};

// A change of output that waits for the player's answer (Devices1.Audio PendingOutput, RUY-1626).
struct PendingOutput
{
    QString output; // empty: nothing waits
    QString name;
    QString beforeName; // what comes back; empty when the automatic choice decides
    int secondsLeft = 0;
};

// One microphone (Devices1.Audio ListInputs, T-449).
struct InputInfo
{
    QString id;
    QString name;
    QString kind;      // "analog" | "usb" | "bluetooth"
    QString available; // "yes" | "no" | "unknown"
    bool isDefault = false;
};

// Transport behind the Audio QML singleton: org.ruyaos.Devices1.Audio over D-Bus
// (api/dbus/org.ruyaos.Devices1.xml), or an in-memory mock. Results arrive asynchronously
// through signals. stateChanged is emitted after every command, even when the state did not
// change (the volume OSD still shows when the user presses Volume Up at 100).
class AudioBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    // The channels of the contract, in order.
    static QStringList channelNames() { return {QStringLiteral("ui"), QStringLiteral("ambient"), QStringLiteral("media")}; }

    virtual bool isMock() const = 0;
    virtual void refresh() = 0;                      // reads everything again
    virtual void setVolume(int volume) = 0;          // 0-100, clamped by the backend
    virtual void setMuted(bool muted) = 0;
    virtual void setChannelVolume(const QString &channel, int value) = 0; // 0-100, clamped
    // Moves the sound to an output on trial: it plays a tone there and goes back by itself unless
    // keepOutput comes in time (pendingReported, outputChangeEnded). A short tone on one output
    // without changing the default, and forgetting the choice. Results: ...Finished.
    virtual void setOutput(const QString &id) = 0;
    virtual void keepOutput() = 0;
    virtual void revertOutput(bool noSound) = 0; // noSound: the player heard nothing
    virtual void testOutput(const QString &id) = 0;
    virtual void resetOutputChoice() = 0;
    // Microphones (T-449): make a listed one the default; mute the default one. Results:
    // setInputFinished, a new inputsListed, and inputMutedReported with the next state report.
    virtual void setInput(const QString &id) = 0;
    virtual void setInputMuted(bool muted) = 0;

signals:
    // channels: channel name -> 0-100, all channels of channelNames().
    void stateChanged(int volume, bool muted, const QVariantMap &channels);
    // Something plays through an output (Devices1.Audio Playing, T-202). Sent with every accepted
    // state report that carries it.
    void playingReported(bool playing);
    void sinksListed(const QList<SinkInfo> &sinks);
    void outputsListed(const QList<OutputInfo> &outputs);
    // Sent with every accepted state report, before the lists that belong to it.
    void pendingReported(const PendingOutput &pending);
    // result: "kept", "reverted", "timeout", "replaced"; name: the output in use now.
    void outputChangeEnded(const QString &result, const QString &name);
    // status: "ok", "unknown-output", "inactive", "busy", "failed" (see the XML).
    void setOutputFinished(const QString &id, const QString &status);
    // status: "ok", "no-pending", "failed" (a revert: not yet, the service goes on trying), "no-answer".
    void keepOutputFinished(const QString &status);
    void revertOutputFinished(const QString &status);
    void testOutputFinished(const QString &id, const QString &status);
    void inputsListed(const QList<InputInfo> &inputs);
    // Mute of the default microphone (Devices1.Audio InputMuted); sent with every accepted state report.
    void inputMutedReported(bool muted);
    // status: "ok", "unknown-input", "failed" (see the XML).
    void setInputFinished(const QString &id, const QString &status);

protected:
    // Replies can arrive out of order: number each request when it is sent and report a reply only
    // if no newer one of the same kind has been reported already (the state and the output list
    // are two kinds). RequestSequence.h.
    quint64 beginStateRequest() { return m_stateSeq.begin(); }
    bool deliverState(quint64 request, int volume, bool muted, const QVariantMap &channels)
    {
        if (!m_stateSeq.accept(request))
            return false;
        emit stateChanged(volume, muted, channels);
        return true;
    }

    // The sinks, outputs and inputs belong to a revision that every state report carries (Devices1.Audio
    // OutputsRevision). They are asked for whenever it is not the one they were last asked for, so
    // a missed signal or a failed call lasts until the next report, not for ever (RUY-1626).
    virtual void requestLists() = 0;
    void reportRevision(uint revision)
    {
        if (m_listsRevision == revision)
            return;
        m_listsRevision = revision;
        requestLists();
    }
    // A list could not be read, or the service is a new one: the next report asks again.
    void forgetLists() { m_listsRevision.reset(); }

    quint64 beginSinksRequest() { return m_sinksSeq.begin(); }
    void deliverSinks(quint64 request, const QList<SinkInfo> &sinks)
    {
        if (m_sinksSeq.accept(request))
            emit sinksListed(sinks);
    }

    quint64 beginOutputsRequest() { return m_outputsSeq.begin(); }
    void deliverOutputs(quint64 request, const QList<OutputInfo> &outputs)
    {
        if (m_outputsSeq.accept(request))
            emit outputsListed(outputs);
    }

    quint64 beginInputsRequest() { return m_inputsSeq.begin(); }
    void deliverInputs(quint64 request, const QList<InputInfo> &inputs)
    {
        if (m_inputsSeq.accept(request))
            emit inputsListed(inputs);
    }

private:
    std::optional<uint> m_listsRevision;
    RequestSequence m_inputsSeq;
    RequestSequence m_outputsSeq;
    RequestSequence m_stateSeq;
    RequestSequence m_sinksSeq;
};
