#pragma once

#include "AudioBackend.h"

#include <QHash>
#include <QSet>
#include <QStringList>
#include <QTimer>

// In-memory audio: master volume 50, unmuted, every channel at 100; outputs "TV (HDMI)"
// (default) and "Analog output". The policy of spec 03 §2.3 is mirrored: a plugged-in headset
// (usb or bluetooth) becomes the default, and when the default goes away the previous default
// comes back. A chosen output is on trial for 15 s, as in the service.
class MockAudioBackend final : public AudioBackend
{
    Q_OBJECT

public:
    explicit MockAudioBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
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

    // Tests only: the microphones. The mock starts with "mic-0" ("Built-in microphone", the
    // default); plugInput accepts "mic-0", "usb-mic" ("USB headset microphone") and "bt-mic"
    // ("BT headset microphone") and returns false for another id. A plugged microphone does not
    // take the default; unplugging the default hands it to the first one left (none: no default).
    // The mute belongs to the microphone, as in PipeWire.
    bool plugInput(const QString &id);
    void unplugInput(const QString &id);

    // Tests only: "usb-headset" ("USB headset") "bt-headphones" ("BT headphones") and "long-device" (a 75-character name).
    // Returns false for an unknown id; plugging a connected device in again does nothing.
    bool plug(const QString &id);
    void unplug(const QString &id);
    // The outputs a test sound was asked for, in order (tests).
    QStringList testedOutputs() const { return m_tested; }
    void reset();
    // Tests only: the headphones jack's route says a plug is in (available "yes") while its card
    // profile is not the active one, so it has no sink: listed, usable, and setOutput answers "inactive".
    void setJackPlugged(bool plugged)
    {
        m_jackPlugged = plugged;
        listsChanged();
    }
    // Tests only: the question's time is up; the sound moves without a report; the next `calls` of the lists fail; the
    // mute and volume an output had when it was last used.
    void expireOutput() { endTrial(QStringLiteral("timeout"), false); }
    void moveUnseen(const QString &id);
    void plugInputUnseen(const QString &id);
    // While set, the switch back to the output before is refused: the change waits on until it is allowed.
    void refuseReturn(bool refuse);
    void failLists(int calls) { m_failingLists = calls; }
    void silenceOutput(const QString &id, bool muted, int volume) { m_levels[id] = {muted, volume}; }
    void setPlaying(bool playing)
    {
        m_playing = playing;
        publishState();
    }
    // Replies to refresh() arrive after `ms` (0: at once), with the state as it was when asked;
    // the number of replies still on their way. Lets a test play an old reply landing after a
    // new one.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }

protected:
    void requestLists() override { publishLists(0); }

private:
    struct Level
    {
        bool muted = false;
        int volume = 50;
    };
    void initState();
    void publishLists(int delayMs);
    // Something in the sinks, outputs or inputs changed: the state says so, and the lists are read again.
    void listsChanged();
    void endTrial(const QString &result, bool noSound);
    void dropTrial();
    QString currentSink() const;
    PendingOutput pendingOutput() const;
    void publishState(int delayMs = 0);
    void publishSinks(int delayMs = 0);
    void publishOutputs(int delayMs = 0);
    void publishInputs(int delayMs = 0);
    QString defaultInput() const;
    QList<OutputInfo> outputs() const;
    int indexOf(const QString &id) const;
    void makeDefault(const QString &id);

    int m_volume = 50;
    bool m_muted = false;
    bool m_playing = false;
    QVariantMap m_channels;
    QList<SinkInfo> m_sinks;
    QString m_saved; // the player's choice (an output id)
    QString m_trial; // the output that waits for an answer, and the one before it
    QString m_before;
    QTimer m_trialTimer;
    bool m_returnRefused = false;
    std::pair<QString, bool> m_leaving; // how the change ends once it may, and "no sound"
    QSet<QString> m_silent; // outputs the player heard nothing on
    QHash<QString, Level> m_levels;
    uint m_revision = 1;
    int m_failingLists = 0;
    QStringList m_tested;
    QList<InputInfo> m_inputs; // isDefault marks the default; kept in plug order
    QHash<QString, bool> m_inputMuted; // per microphone id
    bool m_jackPlugged = false;
    QStringList m_previous; // earlier defaults, most recent last
    int m_delay = 0;
    int m_pending = 0;
};
