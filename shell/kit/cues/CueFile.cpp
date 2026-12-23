#include "CueFile.h"

#include <QFile>
#include <QtEndian>

#include <cstdlib>

namespace CueFile {
namespace {

quint16 le16(const QByteArray &d, qint64 at)
{
    return qFromLittleEndian<quint16>(d.constData() + at);
}

quint32 le32(const QByteArray &d, qint64 at)
{
    return qFromLittleEndian<quint32>(d.constData() + at);
}

qint16 sampleAt(const char *p, int i)
{
    return qFromLittleEndian<qint16>(p + 2 * qsizetype(i));
}

// RIFF/WAVE, PCM 16-bit, of `out->data`.
bool parse(Wav *out, QString *why)
{
    const QByteArray &data = out->data;
    if (data.size() < 44 || data.left(4) != "RIFF" || data.mid(8, 4) != "WAVE") {
        *why = QStringLiteral("not a WAV file");
        return false;
    }
    // Offsets are qint64 and every chunk must lie inside the file before it is looked at: a hostile
    // size (0xFFFFFFF8, 0x80000000) must end in a refusal, never in a loop or an out-of-range read.
    qint64 at = 12;
    int channels = 0, rate = 0, bits = 0, format = 0;
    bool haveFmt = false;
    while (at + 8 <= data.size()) {
        const QByteArray id = data.mid(int(at), 4);
        const qint64 size = qint64(le32(data, at + 4));
        const qint64 body = at + 8;
        if (size > data.size() - body) {
            *why = QStringLiteral("a chunk is cut short");
            return false;
        }
        if (id == "fmt ") {
            if (size < 16) {
                *why = QStringLiteral("the fmt chunk is cut short");
                return false;
            }
            format = le16(data, body);
            channels = le16(data, body + 2);
            rate = int(qMin<quint32>(le32(data, body + 4), 1000000));
            bits = le16(data, body + 14);
            haveFmt = true;
        } else if (id == "data") {
            if (!haveFmt) {
                *why = QStringLiteral("the data chunk comes before the fmt chunk");
                return false;
            }
            if (format != 1 || bits != 16) {
                *why = QStringLiteral("only 16-bit PCM is accepted (format %1, %2 bits)").arg(format).arg(bits);
                return false;
            }
            if (channels < 1 || channels > 2) {
                *why = QStringLiteral("%1 channels (mono or stereo)").arg(channels);
                return false;
            }
            if (rate != SampleRate) {
                *why = QStringLiteral("sample rate %1 Hz (48000 Hz)").arg(rate);
                return false;
            }
            const int frames = int(size / (2 * channels));
            if (frames <= 0) {
                *why = QStringLiteral("no audio data");
                return false;
            }
            int peak = 0;
            const char *p = data.constData() + body;
            for (int i = 0; i < frames * channels; ++i) {
                const int v = std::abs(int(sampleAt(p, i)));
                peak = qMax(peak, v);
            }
            out->channels = channels;
            out->durationMs = qint64(frames) * 1000 / rate;
            out->peak = peak / 32768.0;
            out->samplesAt = body;
            out->frames = frames;
            return true;
        }
        at = body + size + (size & 1);      // never moves back: size is >= 0 and inside the file
    }
    *why = QStringLiteral("no audio data");
    return false;
}

} // namespace

bool read(const QString &path, Wav *out, QString *why)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        *why = QStringLiteral("the file cannot be read");
        return false;
    }
    out->data = file.read(MaxBytes + 1);        // never more than the limit, whatever the file's size says
    if (out->data.size() > MaxBytes) {
        *why = QStringLiteral("the file is larger than %1 KB").arg(MaxBytes / 1024);
        return false;
    }
    return parse(out, why);
}

QList<float> stereo(const Wav &wav)
{
    const char *samples = wav.data.constData() + wav.samplesAt;
    QList<float> out;
    out.reserve(qsizetype(wav.frames) * 2);
    for (int frame = 0; frame < wav.frames; ++frame) {
        for (int side = 0; side < 2; ++side)
            out.append(sampleAt(samples, frame * wav.channels + (wav.channels == 2 ? side : 0)) / 32768.0f);
    }
    return out;
}

} // namespace CueFile
