// The sound server over libpulse (Linux; ADR-015 A4.3, second amendment). In the shell that is the console's
// pipewire-pulse, whose socket systemd holds: a connection made while the server is down is answered when it is up.
#include "SoundServer.h"

#include "SoundQueue.h"

#include <QCoreApplication>

#include <pulse/pulseaudio.h>

namespace {
class Locked
{
public:
    explicit Locked(pa_threaded_mainloop *loop) : m_loop(loop) { pa_threaded_mainloop_lock(loop); }
    ~Locked() { pa_threaded_mainloop_unlock(m_loop); }

private:
    Q_DISABLE_COPY(Locked)
    pa_threaded_mainloop *const m_loop;
};

class PulseServer;

class PulseStream : public SoundServer::Stream
{
public:
    PulseStream(PulseServer *server, pa_threaded_mainloop *loop, pa_context *context, const QString &name,
                const std::shared_ptr<SoundQueue> &queue);
    ~PulseStream() override;

private:
    void write(size_t bytes);               // on libpulse's thread

    PulseServer *const m_server;
    pa_threaded_mainloop *const m_loop;
    const std::shared_ptr<SoundQueue> m_queue;
    pa_stream *m_stream = nullptr;
};

// libpulse calls back on a thread of its own; report() brings its answers to this object's thread. An answer about a
// connection that has ended since is dropped (m_number).
class PulseServer : public SoundServer
{
public:
    ~PulseServer() override
    {
        disconnectFromServer();
        if (m_loop) {
            pa_threaded_mainloop_stop(m_loop);
            pa_threaded_mainloop_free(m_loop);
        }
    }

    void connectToServer() override
    {
        disconnectFromServer();
        if (!m_loop) {
            m_loop = pa_threaded_mainloop_new();
            pa_threaded_mainloop_set_name(m_loop, "ruya-sound");
            pa_threaded_mainloop_start(m_loop);
        }
        const Locked locked(m_loop);
        ++m_number;
        m_context = pa_context_new(pa_threaded_mainloop_get_api(m_loop), qUtf8Printable(QCoreApplication::applicationName()));
        pa_context_set_state_callback(m_context, [](pa_context *context, void *self) {
            const pa_context_state_t state = pa_context_get_state(context);
            if (state == PA_CONTEXT_READY || !PA_CONTEXT_IS_GOOD(state))
                static_cast<PulseServer *>(self)->report(state == PA_CONTEXT_READY);
        }, this);
        if (pa_context_connect(m_context, nullptr, PA_CONTEXT_NOAUTOSPAWN, nullptr) < 0)
            report(false);
    }

    void disconnectFromServer() override
    {
        if (!m_context)
            return;
        const Locked locked(m_loop);
        ++m_number;
        pa_context_set_state_callback(m_context, nullptr, nullptr);
        pa_context_disconnect(m_context);
        pa_context_unref(m_context);
        m_context = nullptr;
    }

    std::unique_ptr<Stream> open(const QString &name, const std::shared_ptr<SoundQueue> &queue) override
    {
        return std::make_unique<PulseStream>(this, m_loop, m_context, name, queue);
    }

    // Under the loop's lock, on any thread.
    void report(bool isReady)
    {
        const QString why = isReady ? QString() : QString::fromUtf8(pa_strerror(pa_context_errno(m_context)));
        QMetaObject::invokeMethod(this, [this, isReady, why, number = m_number] {
            if (number != m_number)
                return;
            if (isReady)
                emit ready();
            else
                emit failed(why);
        }, Qt::QueuedConnection);
    }

private:
    pa_threaded_mainloop *m_loop = nullptr;     // its thread runs from the first connection on
    pa_context *m_context = nullptr;
    int m_number = 0;                           // of the connection; written on this object's thread, under the lock
};

PulseStream::PulseStream(PulseServer *server, pa_threaded_mainloop *loop, pa_context *context, const QString &name,
                         const std::shared_ptr<SoundQueue> &queue)
    : m_server(server)
    , m_loop(loop)
    , m_queue(queue)
{
    const Locked locked(m_loop);
    const pa_sample_spec spec{PA_SAMPLE_FLOAT32NE, SoundQueue::SampleRate, SoundQueue::Channels};
    m_stream = pa_stream_new(context, qUtf8Printable(name), &spec, nullptr);
    if (!m_stream) {
        m_server->report(false);
        return;
    }
    pa_stream_set_state_callback(m_stream, [](pa_stream *stream, void *self) {
        if (pa_stream_get_state(stream) == PA_STREAM_FAILED)
            static_cast<PulseStream *>(self)->m_server->report(false);
    }, this);
    pa_stream_set_write_callback(m_stream, [](pa_stream *, size_t bytes, void *self) {
        static_cast<PulseStream *>(self)->write(bytes);
    }, this);
    // The server's buffer is part of how late the sound is: as small as Qt's own sink has it.
    constexpr uint32_t whatTheServerLikes = uint32_t(-1);
    const pa_buffer_attr buffer{uint32_t(1024 * pa_frame_size(&spec)), whatTheServerLikes, whatTheServerLikes,
                                whatTheServerLikes, whatTheServerLikes};
    if (pa_stream_connect_playback(m_stream, nullptr, &buffer, PA_STREAM_ADJUST_LATENCY, nullptr, nullptr) < 0)
        m_server->report(false);
}

PulseStream::~PulseStream()
{
    if (!m_stream)
        return;
    const Locked locked(m_loop);
    pa_stream_set_write_callback(m_stream, nullptr, nullptr);
    if (pa_stream_get_state(m_stream) == PA_STREAM_CREATING) {
        // libpulse cannot end a stream the server has not answered for yet, so the answer ends it. This object is gone
        // by then: the callback has nothing of ours. The context holds the stream until it has ended, or has failed, or
        // the connection is over.
        pa_stream_set_state_callback(m_stream, [](pa_stream *stream, void *) {
            if (pa_stream_get_state(stream) == PA_STREAM_READY)
                pa_stream_disconnect(stream);
        }, nullptr);
    } else {
        pa_stream_set_state_callback(m_stream, nullptr, nullptr);
        pa_stream_disconnect(m_stream);
    }
    pa_stream_unref(m_stream);
}

void PulseStream::write(size_t bytes)
{
    void *block = nullptr;
    if (pa_stream_begin_write(m_stream, &block, &bytes) < 0 || !block)
        return;                             // the stream is over; its state says so
    const qint64 frames = qint64(bytes / (sizeof(float) * SoundQueue::Channels));
    m_queue->read(static_cast<float *>(block), frames, std::chrono::steady_clock::now());
    pa_stream_write(m_stream, block, size_t(frames) * sizeof(float) * SoundQueue::Channels, nullptr, 0, PA_SEEK_RELATIVE);
}
} // namespace

std::unique_ptr<SoundServer> openSoundServer()
{
    return std::make_unique<PulseServer>();
}
