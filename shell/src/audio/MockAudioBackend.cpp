#include "MockAudioBackend.h"

#include <algorithm>

namespace {
constexpr int ConfirmMs = 15000;   // Devices1's CONFIRM
constexpr int AudibleVolume = 30;  // Devices1's AUDIBLE_VOLUME
SinkInfo hdmi()
{
    return {QStringLiteral("hdmi-0"), QStringLiteral("TV (HDMI)"), QStringLiteral("hdmi"), true};
}
SinkInfo analog()
{
    return {QStringLiteral("analog-0"), QStringLiteral("Analog output"), QStringLiteral("analog"), false};
}
// The devices the tests can plug in.
bool pluggable(const QString &id, SinkInfo *out)
{
    if (id == QLatin1String("usb-headset")) {
        *out = {id, QStringLiteral("USB headset"), QStringLiteral("usb"), false};
        return true;
    }
    if (id == QLatin1String("bt-headphones")) {
        *out = {id, QStringLiteral("BT headphones"), QStringLiteral("bluetooth"), false};
        return true;
    }
    if (id == QLatin1String("long-device")) {
        *out = {id, QStringLiteral("Studio Reference Monitor Pro Wireless Surround Soundbar (Living room, 5.1)"), QStringLiteral("usb"), false};
        return true;
    }
    return false;
}
bool pluggableInput(const QString &id, InputInfo *out)
{
    if (id == QLatin1String("mic-0")) {
        *out = {id, QStringLiteral("Built-in microphone"), QStringLiteral("analog"), QStringLiteral("unknown"), false};
        return true;
    }
    if (id == QLatin1String("usb-mic")) {
        *out = {id, QStringLiteral("USB headset microphone"), QStringLiteral("usb"), QStringLiteral("unknown"), false};
        return true;
    }
    if (id == QLatin1String("bt-mic")) {
        *out = {id, QStringLiteral("BT headset microphone"), QStringLiteral("bluetooth"), QStringLiteral("unknown"), false};
        return true;
    }
    return false;
}
} // namespace

MockAudioBackend::MockAudioBackend(QObject *parent)
    : AudioBackend(parent)
{
    m_trialTimer.setSingleShot(true);
    m_trialTimer.setInterval(ConfirmMs);
    m_trialTimer.setTimerType(Qt::PreciseTimer);    // a coarse one may run 5 % late: 15 s would be shown as 16
    connect(&m_trialTimer, &QTimer::timeout, this, &MockAudioBackend::expireOutput);
    initState();
}

void MockAudioBackend::refresh()
{
    forgetLists();
    publishState(m_delay);
    if (m_delay > 0)
        publishLists(m_delay); // answers of an older read: they arrive after what changes meanwhile
}

void MockAudioBackend::publishLists(int delayMs)
{
    if (m_failingLists > 0) {
        --m_failingLists;
        forgetLists();
        return;
    }
    publishSinks(delayMs);
    publishOutputs(delayMs);
    publishInputs(delayMs);
}

void MockAudioBackend::listsChanged()
{
    ++m_revision;
    publishState();
}

void MockAudioBackend::setVolume(int volume)
{
    m_volume = std::clamp(volume, 0, 100);
    publishState();
}

void MockAudioBackend::setMuted(bool muted)
{
    m_muted = muted;
    publishState();
}

void MockAudioBackend::setChannelVolume(const QString &channel, int value)
{
    if (channelNames().contains(channel))
        m_channels[channel] = std::clamp(value, 0, 100);
    publishState();
}

// The mock's outputs: one per connected sink (the analog one is the speaker), plus the headphones
// jack of the card, which is empty and has no sink.
QList<OutputInfo> MockAudioBackend::outputs() const
{
    QList<OutputInfo> out;
    for (const SinkInfo &s : m_sinks) {
        OutputInfo o;
        o.id = s.id;
        o.name = s.name;
        o.kind = s.kind == QLatin1String("analog") ? QStringLiteral("speaker") : s.kind;
        o.available = s.kind == QLatin1String("analog") ? QStringLiteral("unknown") : QStringLiteral("yes");
        o.active = true;
        o.isDefault = s.isDefault;
        o.isSaved = s.id == m_saved;
        o.noSound = m_silent.contains(s.id);
        out.append(o);
    }
    OutputInfo jack;
    jack.id = QStringLiteral("headphones-0");
    jack.name = QStringLiteral("Headphones");
    jack.kind = QStringLiteral("headphones");
    jack.available = m_jackPlugged ? QStringLiteral("yes") : QStringLiteral("no");
    jack.isSaved = jack.id == m_saved;
    out.append(jack);
    return out;
}

void MockAudioBackend::setOutput(const QString &id)
{
    QString status = m_trial.isEmpty() ? QStringLiteral("unknown-output") : QStringLiteral("busy");
    if (m_trial.isEmpty()) {
        for (const OutputInfo &o : outputs()) {
            if (o.id != id)
                continue;
            status = o.active ? QStringLiteral("ok") : QStringLiteral("inactive");
            if (o.active && o.isDefault) {
                m_saved = id;
                m_silent.remove(id);
            } else if (o.active) {
                m_before = currentSink();
                m_trial = id;
                makeDefault(id);
                m_muted = false;
                m_volume = std::max(m_volume, AudibleVolume);
                m_tested.append(id);
                m_trialTimer.start();
            }
        }
    }
    QTimer::singleShot(0, this, [this, id, status] { emit setOutputFinished(id, status); });
    if (status == QLatin1String("ok"))
        listsChanged();
}

void MockAudioBackend::keepOutput()
{
    const bool waits = !m_trial.isEmpty();
    if (waits) {
        m_saved = m_trial;
        m_silent.remove(m_trial);
        m_trial.clear();
        m_trialTimer.stop();
    }
    QTimer::singleShot(0, this, [this, waits] {
        emit keepOutputFinished(waits ? QStringLiteral("ok") : QStringLiteral("no-pending"));
    });
    if (waits) {
        emit outputChangeEnded(QStringLiteral("kept"), pendingOutput().name);
        listsChanged();
    }
}

void MockAudioBackend::revertOutput(bool noSound)
{
    const QString status = m_trial.isEmpty() ? QStringLiteral("no-pending")
        : m_returnRefused                    ? QStringLiteral("failed")
                                             : QStringLiteral("ok");
    QTimer::singleShot(0, this, [this, status] { emit revertOutputFinished(status); });
    endTrial(QStringLiteral("reverted"), noSound);
}

void MockAudioBackend::endTrial(const QString &result, bool noSound)
{
    if (m_trial.isEmpty())
        return;
    m_trialTimer.stop();
    if (m_returnRefused) {
        m_leaving = {result, noSound};
        publishState(); // it waits on, with no time left
        return;
    }
    const QString trial = std::exchange(m_trial, QString());
    const int at = indexOf(trial);
    if (noSound && at >= 0 && m_sinks.at(at).kind == QLatin1String("hdmi")) {
        m_silent.insert(trial);
        if (m_saved == trial)
            m_saved.clear();
    }
    // The output before; when it went meanwhile, the first one there is.
    makeDefault(indexOf(m_before) >= 0 ? m_before : m_sinks.constFirst().id);
    m_previous.removeAll(trial);
    emit outputChangeEnded(result, m_sinks.at(indexOf(currentSink())).name);
    listsChanged();
}

void MockAudioBackend::refuseReturn(bool refuse)
{
    m_returnRefused = refuse;
    if (!refuse && !m_leaving.first.isEmpty())
        endTrial(m_leaving.first, m_leaving.second);
    m_leaving = {};
}

void MockAudioBackend::moveUnseen(const QString &id)
{
    if (indexOf(id) < 0)
        return;
    makeDefault(id);
    ++m_revision;
}

void MockAudioBackend::plugInputUnseen(const QString &id)
{
    InputInfo input;
    if (!pluggableInput(id, &input))
        return;
    m_inputs.append(input);
    ++m_revision;
}

QString MockAudioBackend::currentSink() const
{
    for (const SinkInfo &s : m_sinks) {
        if (s.isDefault)
            return s.id;
    }
    return {};
}

PendingOutput MockAudioBackend::pendingOutput() const
{
    PendingOutput p;
    if (m_trial.isEmpty())
        return p;
    p.output = m_trial;
    p.name = m_sinks.at(indexOf(m_trial)).name;
    if (const int at = indexOf(m_before); at >= 0)
        p.beforeName = m_sinks.at(at).name;
    p.secondsLeft = (m_trialTimer.remainingTime() + 999) / 1000;
    return p;
}

void MockAudioBackend::testOutput(const QString &id)
{
    QString status = QStringLiteral("unknown-output");
    for (const OutputInfo &o : outputs()) {
        if (o.id == id) {
            status = o.active ? QStringLiteral("ok") : QStringLiteral("inactive");
            if (o.active)
                m_tested.append(id);
        }
    }
    QTimer::singleShot(0, this, [this, id, status] { emit testOutputFinished(id, status); });
}

void MockAudioBackend::resetOutputChoice()
{
    m_saved.clear();
    m_silent.clear();
    listsChanged();
}

QString MockAudioBackend::defaultInput() const
{
    for (const InputInfo &i : m_inputs) {
        if (i.isDefault)
            return i.id;
    }
    return {};
}

void MockAudioBackend::setInput(const QString &id)
{
    bool known = false;
    for (const InputInfo &i : std::as_const(m_inputs))
        known = known || i.id == id;
    if (known) {
        for (InputInfo &i : m_inputs)
            i.isDefault = i.id == id;
    }
    QTimer::singleShot(0, this, [this, id, known] {
        emit setInputFinished(id, known ? QStringLiteral("ok") : QStringLiteral("unknown-input"));
    });
    if (known) {
        listsChanged(); // the mute is the new default's
    }
}

void MockAudioBackend::setInputMuted(bool muted)
{
    const QString current = defaultInput();
    if (!current.isEmpty())
        m_inputMuted[current] = muted; // with no microphone a write changes nothing, like the service
    publishState();
}

bool MockAudioBackend::plugInput(const QString &id)
{
    InputInfo input;
    if (!pluggableInput(id, &input))
        return false;
    for (const InputInfo &i : std::as_const(m_inputs)) {
        if (i.id == id)
            return true;
    }
    input.isDefault = m_inputs.isEmpty();
    m_inputs.append(input);
    listsChanged();
    return true;
}

void MockAudioBackend::unplugInput(const QString &id)
{
    for (int at = 0; at < m_inputs.size(); ++at) {
        if (m_inputs.at(at).id != id)
            continue;
        const bool wasDefault = m_inputs.at(at).isDefault;
        m_inputs.removeAt(at);
        m_inputMuted.remove(id);
        if (wasDefault && !m_inputs.isEmpty())
            m_inputs.first().isDefault = true;
        listsChanged();
        return;
    }
}

bool MockAudioBackend::plug(const QString &id)
{
    SinkInfo sink;
    if (!pluggable(id, &sink))
        return false;
    if (indexOf(id) < 0) {
        m_sinks.append(sink);
        makeDefault(id); // a new headset becomes the default
        dropTrial();
        listsChanged();
    }
    return true;
}

void MockAudioBackend::unplug(const QString &id)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    const bool wasDefault = m_sinks.at(at).isDefault;
    m_sinks.removeAt(at);
    m_previous.removeAll(id);
    if (wasDefault) {
        dropTrial();
        // Back to the most recent earlier default that is still connected, else the first output.
        QString next;
        while (!m_previous.isEmpty() && next.isEmpty()) {
            const QString candidate = m_previous.takeLast();
            if (indexOf(candidate) >= 0)
                next = candidate;
        }
        if (next.isEmpty() && !m_sinks.isEmpty())
            next = m_sinks.constFirst().id;
        for (SinkInfo &s : m_sinks)
            s.isDefault = s.id == next;
    }
    listsChanged();
}

// The sound left the output on trial by itself: nothing to ask any more.
void MockAudioBackend::dropTrial()
{
    if (m_trial.isEmpty())
        return;
    m_previous.removeAll(m_trial);
    m_trial.clear();
    m_trialTimer.stop();
    emit outputChangeEnded(QStringLiteral("replaced"), QString());
}

void MockAudioBackend::reset()
{
    initState();
    listsChanged();
}

// No publishing here: the constructor runs before anybody listens.
void MockAudioBackend::initState()
{
    m_volume = 50;
    m_muted = false;
    m_playing = false;
    m_channels.clear();
    for (const QString &name : channelNames())
        m_channels.insert(name, 100);
    m_sinks = {hdmi(), analog()};
    m_previous.clear();
    m_saved.clear();
    m_tested.clear();
    m_jackPlugged = false;
    m_trial.clear();
    m_before.clear();
    m_trialTimer.stop();
    m_returnRefused = false;
    m_leaving = {};
    m_silent.clear();
    m_levels.clear();
    m_failingLists = 0;
    m_inputs.clear();
    m_inputMuted.clear();
    InputInfo mic;
    pluggableInput(QStringLiteral("mic-0"), &mic);
    mic.isDefault = true;
    m_inputs.append(mic);
}

int MockAudioBackend::indexOf(const QString &id) const
{
    for (int i = 0; i < m_sinks.size(); ++i) {
        if (m_sinks.at(i).id == id)
            return i;
    }
    return -1;
}

// Remember the old default as "previous", then switch.
void MockAudioBackend::makeDefault(const QString &id)
{
    for (const SinkInfo &s : std::as_const(m_sinks)) {
        if (s.isDefault && s.id != id) {
            m_previous.removeAll(s.id);
            m_previous.append(s.id);
        }
    }
    m_previous.removeAll(id);
    for (SinkInfo &s : m_sinks)
        s.isDefault = s.id == id;
    if (m_levels.contains(id)) {
        m_muted = m_levels.value(id).muted;
        m_volume = m_levels.value(id).volume;
    }
}

// Asynchronous like the real service, so QML behaves the same with either backend.
void MockAudioBackend::publishState(int delayMs)
{
    const int volume = m_volume;
    const bool muted = m_muted;
    const bool playing = m_playing;
    const QVariantMap channels = m_channels;
    const bool inputMuted = m_inputMuted.value(defaultInput(), false);
    const PendingOutput pending = pendingOutput();
    const uint revision = m_revision;
    const quint64 request = beginStateRequest();
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, volume, muted, playing, channels, inputMuted, pending, revision, delayMs] {
        if (delayMs > 0)
            --m_pending;
        if (deliverState(request, volume, muted, channels)) {
            emit playingReported(playing);
            emit inputMutedReported(inputMuted);
            emit pendingReported(pending);
            reportRevision(revision);
        }
    });
}

void MockAudioBackend::publishInputs(int delayMs)
{
    const QList<InputInfo> list = m_inputs;
    const quint64 request = beginInputsRequest();
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, list, delayMs] {
        if (delayMs > 0)
            --m_pending;
        deliverInputs(request, list);
    });
}

void MockAudioBackend::publishSinks(int delayMs)
{
    const QList<SinkInfo> sinks = m_sinks;
    const quint64 request = beginSinksRequest();
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, sinks, delayMs] {
        if (delayMs > 0)
            --m_pending;
        deliverSinks(request, sinks);
    });
}

void MockAudioBackend::publishOutputs(int delayMs)
{
    const QList<OutputInfo> list = outputs();
    const quint64 request = beginOutputsRequest();
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, list, delayMs] {
        if (delayMs > 0)
            --m_pending;
        deliverOutputs(request, list);
    });
}
