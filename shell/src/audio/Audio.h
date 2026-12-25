#pragma once

#include "AudioBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.Devices1.Audio: master volume and mute, the channel volumes and the
// outputs (sinks). Backend: RUYA_SERVICES picks it (ServicesChoice.h).
class Audio : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(int volume READ volume NOTIFY volumeChanged)
    Q_PROPERTY(bool muted READ isMuted NOTIFY mutedChanged)
    // Something plays through an output (T-202): the idle clock does not count that as idle.
    Q_PROPERTY(bool playing READ isPlaying NOTIFY playingChanged)
    // channel name ("ui", "ambient", "media") -> 0-100
    Q_PROPERTY(QVariantMap channelVolumes READ channelVolumes NOTIFY channelVolumesChanged)
    // The "UI sounds" channel as a gain, 0..1 (1 while it is unset): the one place that turns `ui` / 100 into
    // what SoundPlayer applies to every cue and what the kit's ui.json carries as uiSoundGain (RUY-1794).
    Q_PROPERTY(double uiSoundGain READ uiSoundGain NOTIFY channelVolumesChanged)
    // [{ id, name, kind, isDefault }]
    Q_PROPERTY(QVariantList sinks READ sinks NOTIFY sinksChanged)
    // Every output of the cards (T-322): [{ id, name, kind, card, port, available, active, isDefault, isSaved, noSound }]
    Q_PROPERTY(QVariantList outputs READ outputs NOTIFY outputsChanged)
    // The microphones (T-449): [{ id, name, kind, available, isDefault }]; empty without one.
    Q_PROPERTY(QVariantList inputs READ inputs NOTIFY inputsChanged)
    Q_PROPERTY(QString defaultInput READ defaultInput NOTIFY inputsChanged)
    // Mute of the default microphone; false while there is none.
    Q_PROPERTY(bool inputMuted READ isInputMuted NOTIFY inputMutedChanged)
    // The output in use now, by the list above: its id and name ("" without one).
    Q_PROPERTY(QString output READ output NOTIFY outputsChanged)
    Q_PROPERTY(QString outputName READ outputName NOTIFY outputsChanged)
    // Nothing can be heard: muted, or the volume is 0. False until the first report.
    Q_PROPERTY(bool silent READ isSilent NOTIFY silentChanged)
    // The list was read and none is in use: no sound card, or one that is starting again.
    Q_PROPERTY(bool noOutput READ hasNoOutput NOTIFY outputsChanged)
    // A change of output that waits for "Do you hear the sound?" (RUY-1626): the names of the output on
    // trial and of the one that comes back ("" when the automatic choice decides), and the seconds left when it
    // was last reported.
    Q_PROPERTY(bool outputPending READ isOutputPending NOTIFY pendingOutputChanged)
    Q_PROPERTY(QString pendingOutputName READ pendingOutputName NOTIFY pendingOutputChanged)
    Q_PROPERTY(QString pendingBeforeName READ pendingBeforeName NOTIFY pendingOutputChanged)
    Q_PROPERTY(int pendingSecondsLeft READ pendingSecondsLeft NOTIFY pendingOutputChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Audio(std::unique_ptr<AudioBackend> backend, QObject *parent = nullptr);
    ~Audio() override;

    static Audio *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    int volume() const { return m_volume; }
    bool isMuted() const { return m_muted; }
    bool isPlaying() const { return m_playing; }
    QVariantMap channelVolumes() const { return m_channels; }
    double uiSoundGain() const { return uiGainOf(m_channels); }
    // `ui` / 100 of a channel map, clamped to 0..1; 1 when `ui` is missing or not a number.
    static double uiGainOf(const QVariantMap &channels);
    QVariantList sinks() const { return m_sinks; }
    QVariantList outputs() const { return m_outputs; }
    QVariantList inputs() const { return m_inputs; }
    QString defaultInput() const { return m_defaultInput; }
    bool isInputMuted() const { return m_inputMuted; }
    QString output() const { return m_output; }
    QString outputName() const { return m_outputName; }
    bool isSilent() const { return m_silent; }
    bool hasNoOutput() const { return m_noOutput; }
    bool isOutputPending() const { return !m_pending.output.isEmpty(); }
    QString pendingOutputName() const { return m_pending.name; }
    QString pendingBeforeName() const { return m_pending.beforeName; }
    int pendingSecondsLeft() const { return m_pending.secondsLeft; }
    bool isMock() const { return m_backend->isMock(); }

    Q_INVOKABLE void setVolume(int volume);
    // Volume keys. Up while muted unmutes and raises; Down while muted changes nothing (it
    // stays muted) but still reports, so the OSD shows "Muted".
    Q_INVOKABLE void stepVolume(int delta);
    Q_INVOKABLE void toggleMute();
    Q_INVOKABLE void setMuted(bool muted);
    // channel: "ui" | "ambient" | "media"; value is clamped to 0-100. An unknown channel is ignored.
    Q_INVOKABLE void setChannelVolume(const QString &channel, int value);
    // Reads the state and the lists again (a screen that shows them opens).
    Q_INVOKABLE void refresh();
    // Moves the sound to an output on trial; keepOutput makes it the player's choice, revertOutput
    // brings the one before back (noSound: nothing was heard). A test sound on one output (the default is not changed);
    // forgetting the choice. Results: ...Finished, outputChangeEnded, outputWentBack.
    Q_INVOKABLE void setOutput(const QString &id);
    Q_INVOKABLE void keepOutput();
    Q_INVOKABLE void revertOutput(bool noSound);
    Q_INVOKABLE void testOutput(const QString &id);
    Q_INVOKABLE void resetOutputChoice();
    // Microphones (T-449): make a listed one the default (result: setInputFinished); mute the
    // default one. Both are no-ops for the player when the service refuses; the properties follow
    // what the service reports.
    Q_INVOKABLE void setInput(const QString &id);
    Q_INVOKABLE void setInputMuted(bool muted);
    Q_INVOKABLE void toggleInputMute();

    // Tests only, and only with the mock backend (otherwise no-ops; mockPlug returns false):
    // plug in / remove "usb-headset" or "bt-headphones", or restore the initial state.
    Q_INVOKABLE bool mockPlug(const QString &id);
    Q_INVOKABLE void mockUnplug(const QString &id);
    Q_INVOKABLE void mockReset();
    // Tests only, mock backend only: plug in / remove "mic-0", "usb-mic" or "bt-mic" (see MockAudioBackend).
    Q_INVOKABLE bool mockPlugInput(const QString &id);
    Q_INVOKABLE void mockUnplugInput(const QString &id);
    // The mock's `playing` flag (tests); a no-op against the service.
    Q_INVOKABLE void mockSetPlaying(bool playing);
    // The mock's headphones jack: plugged but on an inactive card profile (tests); a no-op against the service.
    Q_INVOKABLE void mockSetJackPlugged(bool plugged);
    // The mock's time for the question is up.
    Q_INVOKABLE void mockExpireOutput();
    // The mock moves the sound to `id` as a card reset does, and no report of it arrives: a missed signal.
    Q_INVOKABLE void mockMoveUnseen(const QString &id);
    Q_INVOKABLE void mockPlugInputUnseen(const QString &id);
    // The mock's switch back to the output before is refused until this is called with false.
    Q_INVOKABLE void mockRefuseReturn(bool refuse);
    // The mock's next list calls fail.
    Q_INVOKABLE void mockFailLists(int calls);
    // The mock's saved mute and volume of an output, as an old route has them.
    Q_INVOKABLE void mockSilenceOutput(const QString &id, bool muted, int volume);
    // Asks the backend for the state and the outputs; the replies arrive after `ms` and show them
    // as they are now. mockPendingReplies: how many are still on their way.
    Q_INVOKABLE void mockRefreshDelayed(int ms);
    Q_INVOKABLE int mockPendingReplies() const;

signals:
    void volumeChanged();
    void mutedChanged();
    void playingChanged();
    void channelVolumesChanged();
    void sinksChanged();
    void outputsChanged();
    void silentChanged();
    void pendingOutputChanged();
    void inputsChanged();
    void inputMutedChanged();
    // The master volume or mute was reported after a command or from outside (not the initial
    // read): what the volume OSD listens to. Also fires when a master command changed nothing
    // (e.g. Up at 100); a channel volume alone does not.
    void adjusted();
    // The sound moved after the initial read without the player asking (a headset, a card that came or went): what
    // the "Sound moved to ..." toast listens to.
    void outputSwitched();
    // The output on trial was not kept: the sound is back on `name`.
    void outputWentBack(const QString &name);
    // status: "ok", "unknown-output", "inactive", "busy", "failed"
    void setOutputFinished(const QString &id, const QString &status);
    // status: "ok", "no-pending", "failed", "no-answer"
    void keepOutputFinished(const QString &status);
    // status: "ok", "no-pending", "failed" (refused for now, the service goes on trying), "no-answer"
    void revertOutputFinished(const QString &status);
    void testOutputFinished(const QString &id, const QString &status);
    // status: "ok", "unknown-input", "failed"
    void setInputFinished(const QString &id, const QString &status);

private:
    void updateSilent();
    void takeOutputs(const QList<OutputInfo> &list);
    void setPending(const PendingOutput &pending);

    std::unique_ptr<AudioBackend> m_backend;
    int m_volume = 0;
    int m_wanted = 0; // last requested level, so rapid steps accumulate before results arrive
    bool m_muted = false;
    bool m_playing = false;
    bool m_wantedMuted = false;
    bool m_ready = false;
    bool m_masterPending = false; // a master command is waiting for its report
    QVariantMap m_channels;
    QVariantList m_sinks;
    QVariantList m_outputs;
    QVariantList m_inputs;
    QString m_defaultInput;
    bool m_inputMuted = false;
    bool m_wantedInputMuted = false;
    QString m_output;
    QString m_outputName;
    QString m_lastOutput; // the last one that was not "none": a card reset is no move
    bool m_noOutput = false;
    bool m_silent = false;
    PendingOutput m_pending;
    QString m_wentBackTo; // the output of the last return: the player knows of it, no second toast
};
