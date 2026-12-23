#include "SoundThemeCheck.h"

#include <QDir>
#include <QFile>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QThread>
#include <QtMath>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <functional>
#include <limits>
#include <memory>
#include <vector>

namespace SoundTheme {

const QStringList &cueNames()
{
    static const QStringList names = {
        QStringLiteral("navigate"), QStringLiteral("select"), QStringLiteral("back"), QStringLiteral("error"),
        QStringLiteral("notification"), QStringLiteral("warning"), QStringLiteral("open"), QStringLiteral("close"),
        QStringLiteral("page"), QStringLiteral("volume"), QStringLiteral("startup"), QStringLiteral("toggle-on"),
        QStringLiteral("toggle-off"),
    };
    return names;
}

namespace {

bool isResource(const QString &dir)
{
    return dir.startsWith(QLatin1Char(':'));
}

quint16 le16(const QByteArray &d, int at)
{
    return quint16(quint8(d[at])) | (quint16(quint8(d[at + 1])) << 8);
}

quint32 le32(const QByteArray &d, int at)
{
    return quint32(le16(d, at)) | (quint32(le16(d, at + 2)) << 16);
}

qint64 le64(const QByteArray &d, int at)
{
    return qint64(quint64(le32(d, at)) | (quint64(le32(d, at + 4)) << 32));
}

QString kib(qint64 bytes)
{
    return QStringLiteral("%1 KB").arg((bytes + 1023) / 1024);
}

// A path from the manifest: relative, forward slashes, no `..`, no drive letter. Returns the file's
// path inside `dir`, or "" with `why` set.
QString resolve(const QString &dir, const QString &relative, QString *why)
{
    if (relative.isEmpty()) {
        *why = QStringLiteral("the file name is empty");
        return {};
    }
    if (relative.startsWith(QLatin1Char('/')) || relative.contains(QLatin1Char('\\')) || relative.contains(QLatin1Char(':'))
        || relative.contains(QChar(0))) {
        *why = QStringLiteral("'%1' is not a plain relative path").arg(relative);
        return {};
    }
    const QStringList parts = relative.split(QLatin1Char('/'));
    for (const QString &part : parts) {
        if (part.isEmpty() || part == QLatin1String(".") || part == QLatin1String("..")) {
            *why = QStringLiteral("'%1' leaves the theme folder or is not a plain path").arg(relative);
            return {};
        }
    }
    const QString path = dir + QLatin1Char('/') + relative;
    if (!isResource(dir)) {
        const QFileInfo info(path);
        if (info.isSymLink()) {
            *why = QStringLiteral("'%1' is a link").arg(relative);
            return {};
        }
        const QString real = info.canonicalFilePath();
        const QString root = QFileInfo(dir).canonicalFilePath();
        if (!real.isEmpty() && !real.startsWith(root + QLatin1Char('/'))) {
            *why = QStringLiteral("'%1' leaves the theme folder").arg(relative);
            return {};
        }
    }
    return path;
}

struct Audio
{
    int channels = 0;
    int rate = 0;
    qint64 durationMs = 0;
    double peak = 0;
    qint64 dataAt = 0;       // a WAV's first sample in the file, and its frames
    int frames = 0;
};

qint16 sampleAt(const char *p, int i)
{
    return qint16(quint8(p[2 * i]) | (quint8(p[2 * i + 1]) << 8));
}

// RIFF/WAVE, PCM 16-bit. Everything is read from `data` (at most MaxCueBytes).
bool parseWav(const QByteArray &data, Audio *out, QString *why)
{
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
        const qint64 size = qint64(le32(data, int(at) + 4));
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
            format = le16(data, int(body));
            channels = le16(data, int(body) + 2);
            rate = int(qMin<quint32>(le32(data, int(body) + 4), 1000000));
            bits = le16(data, int(body) + 14);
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
            if (rate != CueSampleRate) {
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
            out->rate = rate;
            out->durationMs = qint64(frames) * 1000 / rate;
            out->peak = peak / 32768.0;
            out->dataAt = body;
            out->frames = frames;
            return true;
        }
        at = body + size + (size & 1);      // never moves back: size is >= 0 and inside the file
    }
    *why = QStringLiteral("no audio data");
    return false;
}

// FLAC: the STREAMINFO block at the head, then the header of the first audio frame, found by walking the
// metadata blocks in the file (an encoder's PADDING block often puts it past `head`). Every frame must name
// its sample rate: rate code 0 ("as in STREAMINFO") is valid FLAC, but Qt 6.11's FFmpeg player then opens its
// output at 0 Hz, never sounds and retries several times a second (T-321, "QAudioSink::start: QAudioFormat
// not valid"). Common encoders (flac, ffmpeg) always write the code for the rates a theme may use.
bool parseFlac(const QString &path, const QByteArray &head, Audio *out, QString *why)
{
    if (head.size() < 42 || head.left(4) != "fLaC" || (quint8(head[4]) & 0x7F) != 0 || head.mid(5, 3) != QByteArray("\0\0\x22", 3)) {
        *why = QStringLiteral("not a FLAC file");
        return false;
    }
    const quint64 packed = (quint64(quint8(head[18])) << 56) | (quint64(quint8(head[19])) << 48) | (quint64(quint8(head[20])) << 40)
        | (quint64(quint8(head[21])) << 32) | (quint64(quint8(head[22])) << 24) | (quint64(quint8(head[23])) << 16)
        | (quint64(quint8(head[24])) << 8) | quint64(quint8(head[25]));
    const quint64 rate = packed >> 44;
    const int channels = int((packed >> 41) & 7) + 1;
    const quint64 total = packed & ((quint64(1) << 36) - 1);
    if (rate == 0 || total == 0) {
        *why = QStringLiteral("the FLAC header does not give a sample rate and length");
        return false;
    }
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        *why = QStringLiteral("the file cannot be read");
        return false;
    }
    const qint64 size = file.size();
    qint64 at = 4;                              // after "fLaC"
    for (;;) {                                  // ends: `at` grows by at least 4 each turn and stops at the file size
        QByteArray block;
        if (at + 4 > size || !file.seek(at) || (block = file.read(4)).size() != 4) {
            *why = QStringLiteral("the FLAC file has no audio frames");
            return false;
        }
        const qint64 length = (qint64(quint8(block[1])) << 16) | (qint64(quint8(block[2])) << 8) | qint64(quint8(block[3]));
        at += 4 + length;
        if (quint8(block[0]) & 0x80)            // the last metadata block
            break;
    }
    QByteArray frame;
    if (at + 4 > size || !file.seek(at) || (frame = file.read(4)).size() != 4
        || quint8(frame[0]) != 0xFF || (quint8(frame[1]) & 0xFE) != 0xF8) {
        *why = QStringLiteral("the FLAC file has no audio frames");
        return false;
    }
    const int rateCode = quint8(frame[2]) & 0x0F;
    if (rateCode == 0 || rateCode == 15) {
        *why = QStringLiteral("the FLAC frames do not name their sample rate (encode it again with flac or ffmpeg)");
        return false;
    }
    out->rate = int(rate);
    out->channels = channels;
    out->durationMs = qint64(total * 1000 / rate);
    return true;
}

// Ogg Vorbis or Ogg Opus: the identification header of the first page, the granule position of the last.
bool parseOgg(const QByteArray &head, const QByteArray &tail, Audio *out, QString *why)
{
    if (head.size() < 27 || head.left(4) != "OggS") {
        *why = QStringLiteral("not an Ogg file");
        return false;
    }
    const int segments = quint8(head[26]);
    const int packet = 27 + segments;
    if (head.size() < packet + 19) {
        *why = QStringLiteral("the Ogg header is cut short");
        return false;
    }
    int rate = 0, channels = 0;
    qint64 skip = 0;
    if (head.mid(packet, 7) == "\x01vorbis") {
        if (le32(head, packet + 7) != 0) {
            *why = QStringLiteral("unknown Vorbis version");
            return false;
        }
        channels = quint8(head[packet + 11]);
        rate = int(qMin<quint32>(le32(head, packet + 12), 1000000));
    } else if (head.mid(packet, 8) == "OpusHead") {
        channels = quint8(head[packet + 9]);
        skip = le16(head, packet + 10);
        rate = 48000;      // Opus always decodes at 48 kHz; the field in the header is only the source rate
    } else {
        *why = QStringLiteral("the Ogg stream is neither Vorbis nor Opus");
        return false;
    }
    const int last = int(tail.lastIndexOf("OggS"));
    if (last < 0 || tail.size() < last + 14) {
        *why = QStringLiteral("no Ogg page with a length at the end");
        return false;
    }
    const qint64 granule = le64(tail, last + 6);
    // A day of audio is far more than any theme may hold; anything bigger (or negative) is a damaged
    // header, and this also keeps the arithmetic below inside 64 bits.
    if (granule <= skip || rate <= 0 || granule > qint64(rate) * 86400) {
        *why = QStringLiteral("the Ogg stream has no usable length");
        return false;
    }
    out->rate = rate;
    out->channels = channels;
    out->durationMs = (granule - skip) * 1000 / rate;
    return true;
}

// ---------------------------------------------------------------------------------------------
// The FLAC decoder of the level check (T-330). It follows RFC 9639 (every subframe type, Rice and
// escaped residuals, wasted bits, the stereo decorrelations) and trusts nothing in the file: every
// read is inside the buffer, the frame's CRC-8 and CRC-16 must match, every count and shift is
// checked before it is used, and a decoded sample must fit its bit depth, so the arithmetic stays
// far inside 64 bits. Work is bounded by the caller: it decodes frames only until it has the
// samples it measures.
// ---------------------------------------------------------------------------------------------
quint8 crc8(const uchar *p, qint64 n)
{
    static const auto table = [] {
        std::array<quint8, 256> t{};
        for (int i = 0; i < 256; ++i) {
            quint8 c = quint8(i);
            for (int b = 0; b < 8; ++b)
                c = quint8((c & 0x80) ? (c << 1) ^ 0x07 : c << 1);
            t[size_t(i)] = c;
        }
        return t;
    }();
    quint8 c = 0;
    for (qint64 i = 0; i < n; ++i)
        c = table[c ^ p[i]];
    return c;
}

quint16 crc16(const uchar *p, qint64 n)
{
    static const auto table = [] {
        std::array<quint16, 256> t{};
        for (int i = 0; i < 256; ++i) {
            quint16 c = quint16(i << 8);
            for (int b = 0; b < 8; ++b)
                c = quint16((c & 0x8000) ? (c << 1) ^ 0x8005 : c << 1);
            t[size_t(i)] = c;
        }
        return t;
    }();
    quint16 c = 0;
    for (qint64 i = 0; i < n; ++i)
        c = quint16((c << 8) ^ table[(c >> 8) ^ p[i]]);
    return c;
}

class BitReader
{
public:
    BitReader(const uchar *data, qint64 size, qint64 bytePos) : m_data(data), m_end(size * 8), m_bit(bytePos * 8) {}
    bool ok() const { return m_ok; }
    qint64 bytePos() const { return (m_bit + 7) / 8; }
    void align() { m_bit = (m_bit + 7) / 8 * 8; }

    // `n` bits (0..40) as an unsigned number; past the end: 0 and ok() turns false.
    quint64 bits(int n)
    {
        if (!m_ok || n < 0 || n > 40 || m_bit + n > m_end) {
            m_ok = false;
            return 0;
        }
        if (n == 0)
            return 0;
        // The bytes that hold the n bits: at most 6, and the last one is inside the buffer (m_bit + n <= m_end).
        const int at = int(m_bit & 7);
        const int count = (at + n + 7) / 8;
        const uchar *p = m_data + (m_bit >> 3);
        quint64 word = 0;
        for (int i = 0; i < count; ++i)
            word = (word << 8) | p[i];
        m_bit += n;
        return (word >> (count * 8 - at - n)) & ((quint64(1) << n) - 1);
    }
    // `n` bits (1..40) as a two's complement number.
    qint64 sbits(int n)
    {
        const quint64 v = bits(n);
        if (n <= 0)
            return 0;
        return (v & (quint64(1) << (n - 1))) ? qint64(v) - (qint64(1) << n) : qint64(v);
    }
    // The number of 0 bits before the next 1 bit (which is consumed); more than `limit` is a failure.
    quint32 unary(quint32 limit)
    {
        quint32 count = 0;
        while (m_ok) {
            if (m_bit >= m_end || count > limit) {
                m_ok = false;
                break;
            }
            const int at = int(m_bit & 7);
            quint8 rest = quint8(m_data[m_bit >> 3] << at);    // the byte's bits from m_bit on, at the top
            if (rest == 0) {                                    // no 1 in the rest of this byte
                count += quint32(8 - at);
                m_bit += 8 - at;
                continue;
            }
            int zeros = 0;
            while (!(rest & 0x80)) {
                rest = quint8(rest << 1);
                ++zeros;
            }
            count += quint32(zeros);
            m_bit += zeros + 1;
            if (count > limit) {
                m_ok = false;
                break;
            }
            return count;
        }
        return 0;
    }

private:
    const uchar *m_data;
    qint64 m_end;
    qint64 m_bit;
    bool m_ok = true;
};

constexpr int FlacMaxBlock = 65535;
constexpr qint64 MaxDecodedMs = 600000;          // 10 minutes of audio at most, whatever the file claims
constexpr quint32 MaxRiceQuotient = 1u << 20;   // with a parameter of at most 30: below 2^51

// The residual of a subframe into `out[order..blockSize)`.
bool flacResidual(BitReader &in, int blockSize, int order, qint64 *out)
{
    const int method = int(in.bits(2));
    if (method > 1)
        return false;
    const int paramBits = method == 0 ? 4 : 5;
    const int escape = method == 0 ? 15 : 31;
    const int partitionOrder = int(in.bits(4));
    const int partitions = 1 << partitionOrder;
    if (!in.ok() || blockSize % partitions != 0 || (blockSize >> partitionOrder) < order)
        return false;
    const int size = blockSize >> partitionOrder;
    int at = order;
    for (int p = 0; p < partitions; ++p) {
        const int param = int(in.bits(paramBits));
        const int count = size - (p == 0 ? order : 0);
        if (!in.ok())
            return false;
        if (param == escape) {
            const int raw = int(in.bits(5));
            for (int i = 0; i < count; ++i)
                out[at++] = raw ? in.sbits(raw) : 0;
        } else {
            for (int i = 0; i < count; ++i) {
                const quint64 q = in.unary(MaxRiceQuotient);
                const quint64 u = (q << param) | in.bits(param);
                out[at++] = (u & 1) ? -qint64(u >> 1) - 1 : qint64(u >> 1);
            }
        }
        if (!in.ok())
            return false;
    }
    return true;
}

// One subframe of `bits` bits per sample into `out[0..blockSize)`.
bool flacSubframe(BitReader &in, int blockSize, int bits, qint64 *out)
{
    if (in.bits(1) != 0)
        return false;
    const int type = int(in.bits(6));
    int wasted = 0;
    if (in.bits(1))
        wasted = int(in.unary(32)) + 1;
    if (!in.ok() || wasted >= bits)
        return false;
    bits -= wasted;
    if (type == 0) {                                    // CONSTANT
        const qint64 v = in.sbits(bits);
        for (int i = 0; i < blockSize; ++i)
            out[i] = v;
    } else if (type == 1) {                             // VERBATIM
        for (int i = 0; i < blockSize; ++i)
            out[i] = in.sbits(bits);
    } else if (type >= 8 && type <= 12) {               // FIXED, order 0..4
        const int order = type - 8;
        if (order > blockSize)
            return false;
        for (int i = 0; i < order; ++i)
            out[i] = in.sbits(bits);
        if (!flacResidual(in, blockSize, order, out))
            return false;
        for (int i = order; i < blockSize; ++i) {
            switch (order) {
            case 1: out[i] += out[i - 1]; break;
            case 2: out[i] += 2 * out[i - 1] - out[i - 2]; break;
            case 3: out[i] += 3 * out[i - 1] - 3 * out[i - 2] + out[i - 3]; break;
            case 4: out[i] += 4 * out[i - 1] - 6 * out[i - 2] + 4 * out[i - 3] - out[i - 4]; break;
            default: break;
            }
            if (out[i] >= (qint64(1) << (bits - 1)) || out[i] < -(qint64(1) << (bits - 1)))
                return false;                           // a damaged residual; also keeps the next sums small
        }
    } else if (type >= 32) {                            // LPC, order 1..32
        const int order = type - 31;
        if (order > blockSize)
            return false;
        for (int i = 0; i < order; ++i)
            out[i] = in.sbits(bits);
        const int precision = int(in.bits(4)) + 1;
        const qint64 shift = in.sbits(5);
        if (!in.ok() || precision == 16 || shift < 0)
            return false;
        qint64 coefficients[32];
        for (int i = 0; i < order; ++i)
            coefficients[i] = in.sbits(precision);
        if (!flacResidual(in, blockSize, order, out))
            return false;
        for (int i = order; i < blockSize; ++i) {
            qint64 sum = 0;                             // |coefficient| < 2^15, |sample| < 2^32, 32 terms: < 2^52
            for (int j = 0; j < order; ++j)
                sum += coefficients[j] * out[i - 1 - j];
            out[i] += sum >> shift;
            if (out[i] >= (qint64(1) << (bits - 1)) || out[i] < -(qint64(1) << (bits - 1)))
                return false;
        }
    } else {
        return false;                                   // a reserved type
    }
    if (!in.ok())
        return false;
    if (wasted) {
        for (int i = 0; i < blockSize; ++i)
            out[i] *= qint64(1) << wasted;
    }
    return true;
}

struct FlacStream
{
    int channels = 0;
    int bits = 0;                                       // from STREAMINFO
    QByteArray data;                                    // the whole file
    qint64 pos = 0;                                     // the next frame
    std::vector<qint64> samples[2];                     // the last frame, per channel
    int blockSize = 0;
    int frameBits = 16;                                 // the last frame's bit depth (its header or STREAMINFO)
};

// The frame at `s.pos` into `s.samples`; false when it is damaged or the file ends.
bool flacFrame(FlacStream &s)
{
    const uchar *d = reinterpret_cast<const uchar *>(s.data.constData());
    const qint64 size = s.data.size();
    const qint64 start = s.pos;
    BitReader in(d, size, start);
    if (in.bits(15) != 0x7FFC)                          // sync code and a reserved 0
        return false;
    in.bits(1);                                         // blocking strategy
    const int blockCode = int(in.bits(4));
    const int rateCode = int(in.bits(4));
    const int assignment = int(in.bits(4));
    const int bitsCode = int(in.bits(3));
    if (in.bits(1) != 0 || !in.ok() || blockCode == 0 || rateCode == 15 || assignment > 10 || bitsCode == 3)
        return false;
    // The coded frame or sample number: UTF-8 style, 1 to 7 bytes.
    const quint64 lead = in.bits(8);
    int more = 0;
    if (lead >= 0xFE)
        more = 6;
    else if (lead >= 0xFC)
        more = 5;
    else if (lead >= 0xF8)
        more = 4;
    else if (lead >= 0xF0)
        more = 3;
    else if (lead >= 0xE0)
        more = 2;
    else if (lead >= 0xC0)
        more = 1;
    else if (lead >= 0x80)
        return false;
    for (int i = 0; i < more; ++i) {
        if ((in.bits(8) & 0xC0) != 0x80)
            return false;
    }
    int blockSize = 0;
    if (blockCode == 1)
        blockSize = 192;
    else if (blockCode <= 5)
        blockSize = 576 << (blockCode - 2);
    else if (blockCode == 6)
        blockSize = int(in.bits(8)) + 1;
    else if (blockCode == 7)
        blockSize = int(in.bits(16)) + 1;
    else
        blockSize = 256 << (blockCode - 8);
    if (rateCode == 12)
        in.bits(8);
    else if (rateCode == 13 || rateCode == 14)
        in.bits(16);
    if (!in.ok())
        return false;
    const qint64 headerEnd = in.bytePos();
    if (headerEnd >= size || d[headerEnd] != crc8(d + start, headerEnd - start))
        return false;
    in.bits(8);
    static const int bitsTable[8] = {0, 8, 12, 0, 16, 20, 24, 32};
    const int bits = bitsCode ? bitsTable[bitsCode] : s.bits;
    const int channels = assignment < 8 ? assignment + 1 : 2;
    if (channels != s.channels || bits < 4 || bits > 32 || blockSize > FlacMaxBlock)
        return false;
    for (int c = 0; c < channels; ++c) {
        s.samples[c].resize(size_t(blockSize));
        const bool side = (assignment == 8 && c == 1) || (assignment == 9 && c == 0) || (assignment == 10 && c == 1);
        if (!flacSubframe(in, blockSize, bits + (side ? 1 : 0), s.samples[c].data()))
            return false;
    }
    in.align();
    const qint64 end = in.bytePos();
    if (!in.ok() || end + 2 > size || ((quint16(d[end]) << 8) | d[end + 1]) != crc16(d + start, end - start))
        return false;
    qint64 *a = s.samples[0].data();
    qint64 *b = channels > 1 ? s.samples[1].data() : nullptr;
    for (int i = 0; i < blockSize && assignment >= 8; ++i) {
        if (assignment == 8) {                          // left, side
            b[i] = a[i] - b[i];
        } else if (assignment == 9) {                   // side, right
            a[i] += b[i];
        } else {                                        // mid, side
            const qint64 mid = a[i] * 2 + (b[i] & 1);
            a[i] = (mid + b[i]) >> 1;
            b[i] = (mid - b[i]) >> 1;
        }
    }
    s.blockSize = blockSize;
    s.frameBits = bits;
    s.pos = end + 2;
    return true;
}

// A two-pole low-pass (RBJ, bilinear with the cutoff prewarped); two in a row make a 4th-order
// Butterworth with Q 0.5412 and 1.3066.
struct Biquad
{
    double b0 = 0, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
    double x1 = 0, x2 = 0, y1 = 0, y2 = 0;
    Biquad(double cutoff, double rate, double q)
    {
        const double w = 2 * M_PI * cutoff / rate;
        const double alpha = std::sin(w) / (2 * q);
        const double a0 = 1 + alpha;
        b0 = (1 - std::cos(w)) / 2 / a0;
        b1 = (1 - std::cos(w)) / a0;
        b2 = b0;
        a1 = -2 * std::cos(w) / a0;
        a2 = (1 - alpha) / a0;
    }
    double operator()(double x)
    {
        const double y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2;
        x2 = x1;
        x1 = x;
        y2 = y1;
        y1 = y;
        return y;
    }
};

// Decodes the FLAC ambient at `path` from its first frame and measures the samples in
// [fromMs, toMs): the median RMS of its 1 s windows (dBFS) and the share of its energy below
// LowCutHz. False with `why` when the audio is damaged or ends early.
bool measureFlac(const QString &path, const Audio &audio, qint64 fromMs, qint64 toMs, double *levelDbfs, double *lowShare, QString *why)
{
    // Frames are decoded from the start of the file. STREAMINFO may claim hours of audio in 3 MB of
    // CONSTANT frames, so nothing past MaxDecodedMs is decoded; a loop that starts later is not measured.
    toMs = qMin(qMin(toMs, fromMs + MaxMeasuredMs), MaxDecodedMs);
    if (fromMs >= toMs) {
        *why = QString();
        return false;
    }
    FlacStream s;
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly) || (s.data = file.read(MaxAmbientBytes + 1)).size() > MaxAmbientBytes) {
        *why = QStringLiteral("the file cannot be read");
        return false;
    }
    const QByteArray &data = s.data;
    if (data.size() < 42) {
        *why = QStringLiteral("not a FLAC file");
        return false;
    }
    s.channels = audio.channels;
    s.bits = int((quint8(data[20]) & 1) << 4 | quint8(data[21]) >> 4) + 1;
    qint64 at = 4;                                      // the metadata blocks, as in parseFlac
    for (;;) {
        if (at + 4 > data.size()) {
            *why = QStringLiteral("the FLAC file has no audio frames");
            return false;
        }
        const quint8 type = quint8(data[int(at)]);
        at += 4 + ((qint64(quint8(data[int(at) + 1])) << 16) | (qint64(quint8(data[int(at) + 2])) << 8) | qint64(quint8(data[int(at) + 3])));
        if (type & 0x80)
            break;
    }
    s.pos = at;
    const qint64 from = fromMs * audio.rate / 1000;
    const qint64 to = toMs * audio.rate / 1000;
    const qint64 window = audio.rate;                   // 1 s
    std::vector<Biquad> low;
    for (int c = 0; c < s.channels; ++c) {
        low.emplace_back(LowCutHz, audio.rate, 0.54119610);
        low.emplace_back(LowCutHz, audio.rate, 1.30656296);
    }
    double total = 0, below = 0, windowSum = 0;
    qint64 inWindow = 0;
    std::vector<double> windows;
    qint64 done = 0;                                    // samples per channel decoded so far
    while (done < to) {
        if (!flacFrame(s)) {
            *why = QStringLiteral("the FLAC audio is damaged or ends before the loop does (at %1 ms)").arg(done * 1000 / audio.rate);
            return false;
        }
        const double scale = 1.0 / double(qint64(1) << (s.frameBits - 1));     // full scale is 1.0
        for (int i = 0; i < s.blockSize && done < to; ++i, ++done) {
            if (done < from)
                continue;
            double square = 0;
            for (int c = 0; c < s.channels; ++c) {
                const double x = double(s.samples[c][size_t(i)]) * scale;
                const double y = low[size_t(2 * c + 1)](low[size_t(2 * c)](x));
                square += x * x;
                below += y * y;
            }
            total += square;
            windowSum += square / s.channels;
            if (++inWindow == window) {
                windows.push_back(windowSum / window);
                windowSum = 0;
                inWindow = 0;
            }
        }
    }
    if (windows.empty())
        windows.push_back(inWindow ? windowSum / inWindow : 0.0);
    std::sort(windows.begin(), windows.end());
    const double median = windows[windows.size() / 2];
    *levelDbfs = median > 1e-12 ? 10 * std::log10(median) : -120.0;
    *lowShare = total > 0 ? qBound(0.0, below / total, 1.0) : 0.0;
    return true;
}

// A number from the manifest as whole milliseconds. Converting a double that does not fit into 64 bits is
// undefined behaviour, so it is clamped first (to far more than any file's length: the verdict stays "not
// inside the file", and the message names a number that can be printed).
constexpr double MaxManifestMs = 1e15;
qint64 clampedMs(double value)
{
    if (!(value == value))
        return 0;
    return qint64(qBound(-MaxManifestMs, value, MaxManifestMs));
}

bool hasExtension(const QString &path, const QStringList &allowed)
{
    const QString lower = path.toLower();
    for (const QString &ext : allowed) {
        if (lower.endsWith(QLatin1Char('.') + ext))
            return true;
    }
    return false;
}

bool readHeadAndTail(const QString &path, QByteArray *head, QByteArray *tail)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    *head = file.read(4096);
    const qint64 size = file.size();
    const qint64 from = qMax<qint64>(0, size - 65536);
    if (!file.seek(from))
        return false;
    *tail = file.read(65536);
    return true;
}

} // namespace

QList<float> readCue(const QString &path, QString *why)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        *why = QStringLiteral("the file cannot be read");
        return {};
    }
    const QByteArray wav = file.read(MaxCueBytes + 1);
    Audio audio;
    if (wav.size() > MaxCueBytes) {
        *why = QStringLiteral("the file is larger than %1").arg(kib(MaxCueBytes));
        return {};
    }
    if (!parseWav(wav, &audio, why))
        return {};
    const char *data = wav.constData() + audio.dataAt;
    QList<float> stereo;
    stereo.reserve(qsizetype(audio.frames) * 2);
    for (int frame = 0; frame < audio.frames; ++frame) {
        for (int side = 0; side < 2; ++side)
            stereo.append(sampleAt(data, frame * audio.channels + (audio.channels == 2 ? side : 0)) / 32768.0f);
    }
    return stereo;
}

Result check(const QString &dir)
{
    Result r;
    const auto fail = [&r](const QString &message) { r.problems.append(message); };

    if (dir.isEmpty() || !QFileInfo(dir).isDir()) {
        fail(QStringLiteral("the folder does not exist"));
        return r;
    }
    const QString manifestPath = dir + QStringLiteral("/theme.json");
    const QFileInfo manifestInfo(manifestPath);
    if (!manifestInfo.isFile()) {
        fail(QStringLiteral("theme.json is missing"));
        return r;
    }
    if (manifestInfo.size() > MaxManifestBytes) {
        fail(QStringLiteral("theme.json is larger than %1").arg(kib(MaxManifestBytes)));
        return r;
    }
    QFile manifestFile(manifestPath);
    if (!manifestFile.open(QIODevice::ReadOnly)) {
        fail(QStringLiteral("theme.json cannot be read"));
        return r;
    }
    QJsonParseError parseError;
    const QByteArray manifestBytes = manifestFile.read(MaxManifestBytes + 1);       // never more than the limit, whatever the size said
    if (manifestBytes.size() > MaxManifestBytes) {
        fail(QStringLiteral("theme.json is larger than %1").arg(kib(MaxManifestBytes)));
        return r;
    }
    const QJsonDocument doc = QJsonDocument::fromJson(manifestBytes, &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        fail(QStringLiteral("theme.json is not a JSON object"));
        return r;
    }
    const QJsonObject root = doc.object();

    const auto text = [&](const char *key, int maxLength, bool required) {
        const QJsonValue v = root.value(QLatin1String(key));
        if (!v.isString() || v.toString().trimmed().isEmpty() || v.toString().size() > maxLength) {
            if (required || !v.isUndefined())
                fail(QStringLiteral("'%1' must be a text of 1 to %2 characters").arg(QLatin1String(key)).arg(maxLength));
            return QString();
        }
        return v.toString().trimmed();
    };
    Manifest &m = r.manifest;
    m.name = text("name", 48, true);
    m.author = text("author", 80, true);
    m.licence = text("licence", 96, true);
    m.version = text("version", 32, true);
    static const QRegularExpression spdx(QRegularExpression::anchoredPattern(QStringLiteral("[A-Za-z0-9.+-]{2,40}( (AND|OR|WITH) [A-Za-z0-9.+-]{2,40})*")));
    if (!m.licence.isEmpty() && !spdx.match(m.licence).hasMatch())
        fail(QStringLiteral("'licence' must be an SPDX identifier such as CC0-1.0 or CC-BY-4.0"));
    static const QRegularExpression semver(QRegularExpression::anchoredPattern(QStringLiteral("\\d+\\.\\d+\\.\\d+([-+][0-9A-Za-z.-]+)?")));
    if (!m.version.isEmpty() && !semver.match(m.version).hasMatch())
        fail(QStringLiteral("'version' must look like 1.0.0"));

    // ---- cues ----
    const QJsonValue cuesValue = root.value(QStringLiteral("cues"));
    if (!cuesValue.isObject()) {
        fail(QStringLiteral("'cues' must be an object of cue name to file"));
    } else {
        const QJsonObject cues = cuesValue.toObject();
        if (cues.size() > MaxCues)
            fail(QStringLiteral("more than %1 cues").arg(MaxCues));
        for (auto it = cues.begin(); it != cues.end() && cues.size() <= MaxCues; ++it) {
            const QString cue = it.key();
            const QString label = QStringLiteral("cue '%1': ").arg(cue);
            if (!cueNames().contains(cue)) {
                r.warnings.append(QStringLiteral("'%1' is not a cue name this version of RuyaOS plays").arg(cue));
                continue;
            }
            if (!it.value().isString()) {
                fail(label + QStringLiteral("the value must be a file name"));
                continue;
            }
            QString why;
            const QString path = resolve(dir, it.value().toString(), &why);
            if (path.isEmpty()) {
                fail(label + why);
                continue;
            }
            if (!hasExtension(path, {QStringLiteral("wav")})) {
                fail(label + QStringLiteral("unknown extension (cues are .wav)"));
                continue;
            }
            const QFileInfo info(path);
            if (!info.isFile()) {
                fail(label + QStringLiteral("the file '%1' is missing").arg(it.value().toString()));
                continue;
            }
            if (info.size() > MaxCueBytes) {
                fail(label + QStringLiteral("the file is larger than %1 (%2)").arg(kib(MaxCueBytes), kib(info.size())));
                continue;
            }
            QFile file(path);
            if (!file.open(QIODevice::ReadOnly)) {
                fail(label + QStringLiteral("the file cannot be read"));
                continue;
            }
            Audio audio;
            const QByteArray wav = file.read(MaxCueBytes + 1);
            if (wav.size() > MaxCueBytes) {
                fail(label + QStringLiteral("the file is larger than %1").arg(kib(MaxCueBytes)));
                continue;
            }
            if (!parseWav(wav, &audio, &why)) {
                fail(label + why);
                continue;
            }
            if (audio.durationMs > MaxCueMs) {
                fail(label + QStringLiteral("longer than 1.5 s (%1 ms)").arg(audio.durationMs));
                continue;
            }
            if (audio.peak > PeakLimit) {
                fail(label + QStringLiteral("peak above -3 dBFS"));
                continue;
            }
            m.cues.insert(cue, path);
            m.cueMs.insert(cue, audio.durationMs);
        }
    }

    // ---- ambient ----
    const QJsonValue ambientValue = root.value(QStringLiteral("ambient"));
    if (!ambientValue.isUndefined()) {
        const QString label = QStringLiteral("ambient: ");
        if (!ambientValue.isObject()) {
            fail(label + QStringLiteral("must be an object with a file"));
        } else {
            const QJsonObject ambient = ambientValue.toObject();
            QString why;
            const QJsonValue fileValue = ambient.value(QStringLiteral("file"));
            const QString path = fileValue.isString() ? resolve(dir, fileValue.toString(), &why) : QString();
            double gain = 1.0;
            if (ambient.contains(QStringLiteral("gain"))) {
                gain = ambient.value(QStringLiteral("gain")).toDouble(-1);
                if (!(gain >= 0.0 && gain <= 1.0))
                    fail(label + QStringLiteral("'gain' must be between 0 and 1"));
            }
            if (!fileValue.isString()) {
                fail(label + QStringLiteral("'file' must be a file name"));
            } else if (path.isEmpty()) {
                fail(label + why);
            } else if (!hasExtension(path, {QStringLiteral("ogg"), QStringLiteral("opus"), QStringLiteral("flac")})) {
                fail(label + QStringLiteral("unknown extension (.ogg, .opus or .flac)"));
            } else if (!QFileInfo(path).isFile()) {
                fail(label + QStringLiteral("the file '%1' is missing").arg(fileValue.toString()));
            } else if (QFileInfo(path).size() > MaxAmbientBytes) {
                fail(label + QStringLiteral("the file is larger than 3 MB"));
            } else {
                QByteArray head, tail;
                Audio audio;
                bool parsed = false;
                if (!readHeadAndTail(path, &head, &tail)) {
                    fail(label + QStringLiteral("the file cannot be read"));
                } else if (hasExtension(path, {QStringLiteral("flac")})) {
                    parsed = parseFlac(path, head, &audio, &why);
                } else {
                    parsed = parseOgg(head, tail, &audio, &why);
                }
                if (!parsed && !why.isEmpty()) {
                    fail(label + why);
                } else if (parsed) {
                    if (audio.channels < 1 || audio.channels > 2 || audio.rate < 8000 || audio.rate > 96000) {
                        fail(label + QStringLiteral("%1 channels at %2 Hz (mono or stereo, 8 to 96 kHz)").arg(audio.channels).arg(audio.rate));
                    } else {
                        qint64 start = 0, end = audio.durationMs;
                        const QJsonValue loop = ambient.value(QStringLiteral("loop"));
                        bool loopOk = true;
                        if (!loop.isUndefined()) {
                            const QJsonObject o = loop.toObject();
                            if (!loop.isObject() || !o.value(QStringLiteral("start")).isDouble() || !o.value(QStringLiteral("end")).isDouble()) {
                                fail(label + QStringLiteral("'loop' needs a numeric start and end in ms"));
                                loopOk = false;
                            } else {
                                start = clampedMs(o.value(QStringLiteral("start")).toDouble());
                                end = clampedMs(o.value(QStringLiteral("end")).toDouble());
                            }
                        }
                        if (loopOk && (start < 0 || end > audio.durationMs || end <= start)) {
                            fail(label + QStringLiteral("the loop (%1 to %2 ms) is not inside the file (%3 ms)").arg(start).arg(end).arg(audio.durationMs));
                            loopOk = false;
                        }
                        if (loopOk && end - start < MinLoopMs) {
                            fail(label + QStringLiteral("the loop is shorter than 5 s"));
                            loopOk = false;
                        }
                        bool audible = true, measured = false;
                        double level = 0, lowShare = 0;
                        const bool flac = hasExtension(path, {QStringLiteral("flac")});
                        if (loopOk && flac) {
                            // T-330: a bed must be heard on a TV and a 5 cm speaker.
                            measured = measureFlac(path, audio, start, end, &level, &lowShare, &why);
                            if (!measured) {
                                if (!why.isEmpty()) {
                                    fail(label + why);
                                    audible = false;
                                } else {
                                    r.warnings.append(label + QStringLiteral("the loop starts after 10 minutes; its level was not measured"));
                                }
                            } else if (lowShare > MaxLowShare) {
                                fail(label + QStringLiteral("%1 % of its energy is below 150 Hz (at most %2 %): a TV or a small speaker hardly plays it")
                                                 .arg(qRound(lowShare * 100)).arg(qRound(MaxLowShare * 100)));
                                audible = false;
                            } else if (level < MinAmbientDbfs) {
                                fail(label + QStringLiteral("nearly silent: the loop's median 1 s level is %1 dBFS (at least %2 dBFS)")
                                                 .arg(qRound(level)).arg(qRound(MinAmbientDbfs)));
                                audible = false;
                            }
                        } else if (loopOk) {
                            r.warnings.append(label + QStringLiteral("an Ogg ambient is not decoded, so its level and its share below 150 Hz were not checked"));
                        }
                        if (loopOk && audible && gain >= 0.0 && gain <= 1.0) {
                            m.hasAmbient = true;
                            m.ambient.measured = measured;
                            m.ambient.levelDbfs = level;
                            m.ambient.lowShare = lowShare;
                            m.ambient.file = path;
                            m.ambient.loopStartMs = start;
                            m.ambient.loopEndMs = end;
                            m.ambient.gain = gain;
                            m.ambient.durationMs = audio.durationMs;
                        }
                    }
                }
            }
        }
    }

    if (!QFileInfo::exists(dir + QStringLiteral("/README.md")) && !QFileInfo::exists(dir + QStringLiteral("/README.txt"))
        && !QFileInfo::exists(dir + QStringLiteral("/README")))
        r.warnings.append(QStringLiteral("there is no README"));

    r.ok = r.problems.isEmpty();
    if (!r.ok)
        m = Manifest();
    return r;
}

// ---------------------------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------------------------
namespace {

void put16(QByteArray &b, quint16 v)
{
    b.append(char(v & 0xFF));
    b.append(char(v >> 8));
}

void put32(QByteArray &b, quint32 v)
{
    put16(b, quint16(v & 0xFFFF));
    put16(b, quint16(v >> 16));
}

QByteArray makeWav(int ms, int rate, int channels, double amplitude)
{
    const int frames = int(qint64(ms) * rate / 1000);
    QByteArray data;
    for (int i = 0; i < frames; ++i) {
        const qint16 v = qint16(qRound(amplitude * 32767.0 * qSin(2 * M_PI * 440.0 * i / rate)));
        for (int c = 0; c < channels; ++c)
            put16(data, quint16(v));
    }
    QByteArray b("RIFF");
    put32(b, quint32(36 + data.size()));
    b.append("WAVEfmt ");
    put32(b, 16);
    put16(b, 1);
    put16(b, quint16(channels));
    put32(b, quint32(rate));
    put32(b, quint32(rate * channels * 2));
    put16(b, quint16(channels * 2));
    put16(b, 16);
    b.append("data");
    put32(b, quint32(data.size()));
    return b + data;
}

// A valid WAV with one more chunk (id, a declared size that need not be true, a payload) between the fmt and
// the data chunk, where a hostile file hides its trick (offset 36).
QByteArray wavWithChunk(const QByteArray &wav, const QByteArray &id, quint32 declared, const QByteArray &payload)
{
    QByteArray chunk = id;
    put32(chunk, declared);
    chunk.append(payload);
    return wav.left(36) + chunk + wav.mid(36);
}

// A sine mix in 16-bit samples: `partials` are (frequency Hz, amplitude 0..1).
QVector<qint16> toneSamples(int rate, int count, const QList<QPair<double, double>> &partials)
{
    QVector<qint16> out(count);
    for (int i = 0; i < count; ++i) {
        double v = 0;
        for (const auto &p : partials)
            v += p.second * qSin(2 * M_PI * p.first * i / rate);
        out[i] = qint16(qBound(-32768, qRound(v * 32767.0), 32767));
    }
    return out;
}

class BitWriter
{
public:
    void put(quint64 value, int bits)
    {
        for (int i = bits - 1; i >= 0; --i) {
            m_byte = quint8((m_byte << 1) | ((value >> i) & 1));
            if (++m_count == 8) {
                m_bytes.append(char(m_byte));
                m_byte = 0;
                m_count = 0;
            }
        }
    }
    void putSigned(qint64 value, int bits) { put(quint64(value) & ((quint64(1) << bits) - 1), bits); }
    void align()
    {
        while (m_count)
            put(0, 1);
    }
    const QByteArray &bytes() const { return m_bytes; }

private:
    QByteArray m_bytes;
    quint8 m_byte = 0;
    int m_count = 0;
};

// A FIXED order-2 subframe, Rice coded in one partition with the best parameter.
void flacFixedSubframe(BitWriter &w, const qint64 *x, int n, int bits)
{
    w.put(0, 1);
    w.put(8 + 2, 6);
    w.put(0, 1);
    w.putSigned(x[0], bits);
    w.putSigned(x[1], bits);
    std::vector<quint64> u;
    for (int i = 2; i < n; ++i) {
        const qint64 r = x[i] - 2 * x[i - 1] + x[i - 2];
        u.push_back(r >= 0 ? quint64(r) * 2 : quint64(-r) * 2 - 1);
    }
    int best = 0;
    quint64 bestCost = std::numeric_limits<quint64>::max();
    for (int k = 0; k < 15; ++k) {
        quint64 cost = 0;
        for (quint64 v : u)
            cost += (v >> k) + 1 + quint64(k);
        if (cost < bestCost) {
            bestCost = cost;
            best = k;
        }
    }
    w.put(0, 2);                                        // Rice, 4-bit parameters
    w.put(0, 4);                                        // partition order 0
    w.put(quint64(best), 4);
    for (quint64 v : u) {
        for (quint64 q = v >> best; q > 0; --q)
            w.put(0, 1);
        w.put(1, 1);
        w.put(v & ((quint64(1) << best) - 1), best);
    }
}

// A real FLAC file (16-bit, frames of 4096 samples, FIXED order-2 subframes, the CRCs right) that the
// checker's decoder reads like one from an encoder. `channels` holds one or two channels of the same
// length, a multiple of 4096. `assignment` is the frame's channel assignment for stereo (1 = left and
// right, 8 = left and side, 9 = side and right, 10 = mid and side); `rateCode` the frame header's sample
// rate code (-1: the code of `rate`; 0 = "as in STREAMINFO", which the checker refuses); `paddingBytes`
// puts a PADDING block between STREAMINFO and the first frame, as the flac encoder does (8 KB, past the
// checker's 4 KB head); `padTo` appends zeros up to that size.
QByteArray makeFlac(int rate, const QList<QVector<qint16>> &channels, int assignment = 1, int rateCode = -1, int paddingBytes = 0,
                    qint64 padTo = 0)
{
    static const QMap<int, int> rateCodes{{8000, 4}, {16000, 5}, {22050, 6}, {24000, 7}, {32000, 8}, {44100, 9}, {48000, 10}, {96000, 11}};
    const int count = int(channels.first().size());
    const int frames = count / 4096;
    QByteArray b("fLaC");
    b.append(char(paddingBytes > 0 ? 0x00 : 0x80));  // STREAMINFO, the last metadata block unless padding follows
    b.append(QByteArray("\0\0\x22", 3));
    b.append(QByteArray("\x10\x00\x10\x00", 4));    // block size 4096
    b.append(QByteArray(6, '\0'));                  // frame sizes unknown
    const quint64 packed = (quint64(rate) << 44) | (quint64(channels.size() - 1) << 41) | (quint64(15) << 36) | quint64(count);
    for (int shift = 56; shift >= 0; shift -= 8)
        b.append(char((packed >> shift) & 0xFF));
    b.append(QByteArray(16, '\0'));                 // MD5 unknown
    if (paddingBytes > 0) {
        b.append(char(0x81));                       // PADDING, the last metadata block
        b.append(char((paddingBytes >> 16) & 0xFF));
        b.append(char((paddingBytes >> 8) & 0xFF));
        b.append(char(paddingBytes & 0xFF));
        b.append(QByteArray(paddingBytes, '\0'));
    }
    const int code = rateCode >= 0 ? rateCode : rateCodes.value(rate, 0);
    const int stereo = channels.size() > 1 ? assignment : 0;
    std::vector<qint64> first(4096), second(4096);
    for (int f = 0; f < frames; ++f) {
        BitWriter w;
        w.put(0xFFF8, 16);                          // sync, fixed block size
        w.put(0xC, 4);                              // 4096 samples
        w.put(quint64(code), 4);
        w.put(quint64(stereo), 4);
        w.put(4, 3);                                // 16-bit
        w.put(0, 1);
        if (f < 0x80) {                             // the frame number, UTF-8 style
            w.put(quint64(f), 8);
        } else {
            w.put(0xC0 | quint64(f >> 6), 8);
            w.put(0x80 | quint64(f & 0x3F), 8);
        }
        const QByteArray head = w.bytes();
        w.put(crc8(reinterpret_cast<const uchar *>(head.constData()), head.size()), 8);
        for (int i = 0; i < 4096; ++i) {
            const qint64 l = channels.first()[f * 4096 + i];
            const qint64 r = channels.size() > 1 ? channels.last()[f * 4096 + i] : 0;
            switch (stereo) {
            case 8: first[size_t(i)] = l; second[size_t(i)] = l - r; break;
            case 9: first[size_t(i)] = l - r; second[size_t(i)] = r; break;
            case 10: first[size_t(i)] = (l + r) >> 1; second[size_t(i)] = l - r; break;
            default: first[size_t(i)] = l; second[size_t(i)] = r; break;
            }
        }
        flacFixedSubframe(w, first.data(), 4096, 16 + (stereo == 9 ? 1 : 0));
        if (channels.size() > 1)
            flacFixedSubframe(w, second.data(), 4096, 16 + (stereo == 8 || stereo == 10 ? 1 : 0));
        w.align();
        const QByteArray frame = w.bytes();
        const quint16 crc = crc16(reinterpret_cast<const uchar *>(frame.constData()), frame.size());
        b.append(frame);
        b.append(char(crc >> 8));
        b.append(char(crc & 0xFF));
    }
    if (padTo > b.size())
        b.append(QByteArray(int(padTo - b.size()), '\0'));
    return b;
}

// The fixtures' ambient: 20 frames of 4096 samples at 8 kHz (10.24 s), so a loop of 0 to 10 000 ms fits.
constexpr int FixtureRate = 8000;
constexpr int FixtureSamples = 20 * 4096;

// An audible bed: A4 and E5 at about -22 dBFS, nothing below 150 Hz.
QVector<qint16> fixtureBed()
{
    return toneSamples(FixtureRate, FixtureSamples, {{440.0, 0.08}, {660.0, 0.04}});
}

QByteArray oggPage(quint8 type, qint64 granule, const QByteArray &packet)
{
    QByteArray b("OggS");
    b.append(char(0));
    b.append(char(type));
    for (int i = 0; i < 8; ++i)
        b.append(char((granule >> (8 * i)) & 0xFF));
    b.append(QByteArray(12, '\0'));                 // serial, sequence, checksum (not checked: data only)
    if (packet.isEmpty()) {
        b.append(char(0));
    } else {
        b.append(char(1));
        b.append(char(packet.size()));
        b.append(packet);
    }
    return b;
}

QByteArray makeOgg(int rate, int channels, qint64 granule)
{
    QByteArray ident("\x01vorbis");
    put32(ident, 0);
    ident.append(char(channels));
    put32(ident, quint32(rate));
    ident.append(QByteArray(10, '\0'));
    return oggPage(2, 0, ident) + oggPage(4, granule, QByteArray());
}

bool writeFile(const QString &path, const QByteArray &data)
{
    QDir().mkpath(QFileInfo(path).path());
    QFile f(path);
    return f.open(QIODevice::WriteOnly) && f.write(data) == data.size();
}

// A manifest with the given cue map and ambient; `extra` replaces whole keys.
QByteArray manifest(const QJsonObject &cues, const QJsonObject &ambient, const QJsonObject &override = {})
{
    QJsonObject o{{QStringLiteral("name"), QStringLiteral("Fixture")}, {QStringLiteral("author"), QStringLiteral("Tests")},
                  {QStringLiteral("licence"), QStringLiteral("CC0-1.0")}, {QStringLiteral("version"), QStringLiteral("1.0.0")},
                  {QStringLiteral("cues"), cues}};
    if (!ambient.isEmpty())
        o.insert(QStringLiteral("ambient"), ambient);
    for (auto it = override.begin(); it != override.end(); ++it)
        o.insert(it.key(), it.value());
    return QJsonDocument(o).toJson();
}

QJsonObject ambientOf(const QString &file, qint64 start, qint64 end, double gain = 0.5)
{
    return {{QStringLiteral("file"), file}, {QStringLiteral("gain"), gain},
            {QStringLiteral("loop"), QJsonObject{{QStringLiteral("start"), double(start)}, {QStringLiteral("end"), double(end)}}}};
}

} // namespace

QList<FixtureCase> fixtureCases()
{
    return {
        {QStringLiteral("ok-full"), true, {}},
        {QStringLiteral("ok-partial"), true, {}},
        {QStringLiteral("ok-ogg"), true, {}},
        {QStringLiteral("ok-unknown-cue"), true, {}},
        {QStringLiteral("bad-no-manifest"), false, QStringLiteral("theme.json is missing")},
        {QStringLiteral("bad-json"), false, QStringLiteral("not a JSON object")},
        {QStringLiteral("bad-no-name"), false, QStringLiteral("'name'")},
        {QStringLiteral("bad-licence"), false, QStringLiteral("SPDX")},
        {QStringLiteral("bad-oversize-cue"), false, QStringLiteral("larger than 200 KB")},
        {QStringLiteral("bad-long-cue"), false, QStringLiteral("longer than 1.5 s")},
        {QStringLiteral("bad-loud-cue"), false, QStringLiteral("peak above -3 dBFS")},
        {QStringLiteral("bad-cue-rate"), false, QStringLiteral("sample rate 44100")},
        {QStringLiteral("bad-cue-extension"), false, QStringLiteral("unknown extension")},
        {QStringLiteral("bad-cue-missing"), false, QStringLiteral("is missing")},
        {QStringLiteral("bad-cue-not-wav"), false, QStringLiteral("not a WAV file")},
        {QStringLiteral("bad-escape"), false, QStringLiteral("leaves the theme folder")},
        {QStringLiteral("bad-absolute"), false, QStringLiteral("not a plain relative path")},
        {QStringLiteral("bad-loop-outside"), false, QStringLiteral("not inside the file")},
        {QStringLiteral("bad-loop-short"), false, QStringLiteral("shorter than 5 s")},
        {QStringLiteral("bad-ambient-oversize"), false, QStringLiteral("larger than 3 MB")},
        {QStringLiteral("bad-ambient-extension"), false, QStringLiteral("unknown extension")},
        {QStringLiteral("bad-ambient-not-audio"), false, QStringLiteral("not a FLAC file")},
        {QStringLiteral("bad-ambient-gain"), false, QStringLiteral("'gain'")},
        {QStringLiteral("bad-wav-chunk-loop"), false, QStringLiteral("a chunk is cut short")},       // size 0xFFFFFFF8 once looped forever
        {QStringLiteral("bad-wav-chunk-negative"), false, QStringLiteral("a chunk is cut short")},   // size 0x80000000 once read out of range
        {QStringLiteral("ok-wav-extra-chunk"), true, {}},
        {QStringLiteral("bad-granule-overflow"), false, QStringLiteral("no usable length")},          // an Ogg granule of 2^63 - 1
        {QStringLiteral("bad-loop-overflow"), false, QStringLiteral("0 to 1000000000000000 ms")},   // a loop end of 1e300, clamped before the cast
        {QStringLiteral("bad-flac-frame-rate"), false, QStringLiteral("do not name their sample rate")}, // T-321: Qt plays it at 0 Hz
        {QStringLiteral("bad-flac-no-frames"), false, QStringLiteral("has no audio frames")},
        {QStringLiteral("ok-flac-padding"), true, {}},                                               // the first frame past the 4 KB head
        // T-330: the bed must be heard on a TV and a 5 cm speaker; the decoder reads every stereo layout.
        {QStringLiteral("bad-ambient-sub-bass"), false, QStringLiteral("of its energy is below 150 Hz")},
        {QStringLiteral("bad-ambient-silent"), false, QStringLiteral("nearly silent")},
        {QStringLiteral("ok-ambient-some-bass"), true, {}},                                          // 38 % below 150 Hz
        {QStringLiteral("bad-flac-damaged"), false, QStringLiteral("the FLAC audio is damaged")},    // one byte changed in frame 5
        {QStringLiteral("bad-flac-cut-short"), false, QStringLiteral("ends before the loop does")},
        {QStringLiteral("ok-flac-left-right"), true, {}},
        {QStringLiteral("ok-flac-left-side"), true, {}},
        {QStringLiteral("ok-flac-side-right"), true, {}},
        {QStringLiteral("ok-flac-mid-side"), true, {}},
    };
}

bool writeFixtures(const QString &root)
{
    bool ok = true;
    const auto put = [&](const QString &theme, const QString &file, const QByteArray &data) {
        ok = writeFile(root + QLatin1Char('/') + theme + QLatin1Char('/') + file, data) && ok;
    };
    const QByteArray tone = makeWav(120, CueSampleRate, 1, 0.4);
    QJsonObject allCues;
    for (const QString &cue : cueNames())
        allCues.insert(cue, cue + QStringLiteral(".wav"));
    const auto putAllCues = [&](const QString &theme) {
        for (const QString &cue : cueNames())
            put(theme, cue + QStringLiteral(".wav"), tone);
        put(theme, QStringLiteral("README.md"), "fixture");
    };
    const QVector<qint16> bed = fixtureBed();
    const QByteArray flac = makeFlac(FixtureRate, {bed});               // 10.24 s, audible

    putAllCues(QStringLiteral("ok-full"));
    put(QStringLiteral("ok-full"), QStringLiteral("ambient.flac"), flac);
    put(QStringLiteral("ok-full"), QStringLiteral("theme.json"), manifest(allCues, ambientOf(QStringLiteral("ambient.flac"), 0, 10000)));

    put(QStringLiteral("ok-partial"), QStringLiteral("select.wav"), tone);
    put(QStringLiteral("ok-partial"), QStringLiteral("sub/back.wav"), makeWav(200, CueSampleRate, 2, 0.5));
    put(QStringLiteral("ok-partial"), QStringLiteral("theme.json"),
        manifest({{QStringLiteral("select"), QStringLiteral("select.wav")}, {QStringLiteral("back"), QStringLiteral("sub/back.wav")}}, {}));

    put(QStringLiteral("ok-ogg"), QStringLiteral("select.wav"), tone);
    put(QStringLiteral("ok-ogg"), QStringLiteral("pad.ogg"), makeOgg(48000, 2, 48000LL * 20));
    put(QStringLiteral("ok-ogg"), QStringLiteral("theme.json"),
        manifest({{QStringLiteral("select"), QStringLiteral("select.wav")}}, ambientOf(QStringLiteral("pad.ogg"), 1000, 19000)));

    put(QStringLiteral("ok-unknown-cue"), QStringLiteral("select.wav"), tone);
    put(QStringLiteral("ok-unknown-cue"), QStringLiteral("theme.json"),
        manifest({{QStringLiteral("select"), QStringLiteral("select.wav")}, {QStringLiteral("fanfare"), QStringLiteral("select.wav")}}, {}));

    const QJsonObject selectOnly{{QStringLiteral("select"), QStringLiteral("select.wav")}};
    const auto simple = [&](const QString &theme, const QByteArray &wav, const QJsonObject &override = {}) {
        put(theme, QStringLiteral("select.wav"), wav);
        put(theme, QStringLiteral("theme.json"), manifest(selectOnly, {}, override));
    };

    put(QStringLiteral("bad-json"), QStringLiteral("theme.json"), "{ not json");
    ok = QDir().mkpath(root + QStringLiteral("/bad-no-manifest")) && ok;
    simple(QStringLiteral("bad-no-name"), tone, {{QStringLiteral("name"), QString()}});
    simple(QStringLiteral("bad-licence"), tone, {{QStringLiteral("licence"), QStringLiteral("free to use!")}});
    simple(QStringLiteral("bad-oversize-cue"), makeWav(1400, CueSampleRate, 2, 0.4));       // 268 KB
    simple(QStringLiteral("bad-long-cue"), makeWav(1600, CueSampleRate, 1, 0.4));           // 1.6 s
    simple(QStringLiteral("bad-loud-cue"), makeWav(100, CueSampleRate, 1, 0.99));
    simple(QStringLiteral("bad-cue-rate"), makeWav(100, 44100, 1, 0.4));
    simple(QStringLiteral("bad-cue-not-wav"), "this is not audio at all, only text, long enough to look like a header....");
    put(QStringLiteral("bad-cue-extension"), QStringLiteral("select.mp3"), tone);
    put(QStringLiteral("bad-cue-extension"), QStringLiteral("theme.json"), manifest({{QStringLiteral("select"), QStringLiteral("select.mp3")}}, {}));
    put(QStringLiteral("bad-cue-missing"), QStringLiteral("theme.json"), manifest(selectOnly, {}));
    put(QStringLiteral("bad-escape"), QStringLiteral("outside.wav"), tone);       // next to the theme folder, not in it
    ok = writeFile(root + QStringLiteral("/outside.wav"), tone) && ok;
    put(QStringLiteral("bad-escape"), QStringLiteral("theme.json"), manifest({{QStringLiteral("select"), QStringLiteral("../outside.wav")}}, {}));
    put(QStringLiteral("bad-absolute"), QStringLiteral("theme.json"), manifest({{QStringLiteral("select"), root + QStringLiteral("/outside.wav")}}, {}));
    const auto withAmbient = [&](const QString &theme, const QString &file, const QByteArray &audio, const QJsonObject &ambient) {
        put(theme, QStringLiteral("select.wav"), tone);
        put(theme, file, audio);
        put(theme, QStringLiteral("theme.json"), manifest(selectOnly, ambient));
    };
    withAmbient(QStringLiteral("bad-loop-outside"), QStringLiteral("ambient.flac"), flac, ambientOf(QStringLiteral("ambient.flac"), 0, 12000));
    withAmbient(QStringLiteral("bad-loop-short"), QStringLiteral("ambient.flac"), flac, ambientOf(QStringLiteral("ambient.flac"), 2000, 4000));
    withAmbient(QStringLiteral("bad-ambient-oversize"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, {bed}, 1, -1, 0, MaxAmbientBytes + 1),
                ambientOf(QStringLiteral("ambient.flac"), 0, 10000));
    withAmbient(QStringLiteral("bad-ambient-extension"), QStringLiteral("ambient.mp3"), flac, ambientOf(QStringLiteral("ambient.mp3"), 0, 10000));
    withAmbient(QStringLiteral("bad-ambient-not-audio"), QStringLiteral("ambient.flac"), QByteArray(100, 'x'),
                ambientOf(QStringLiteral("ambient.flac"), 0, 10000));
    simple(QStringLiteral("bad-wav-chunk-loop"), wavWithChunk(tone, "LIST", 0xFFFFFFF8u, QByteArray(4, 'x')));
    simple(QStringLiteral("bad-wav-chunk-negative"), wavWithChunk(tone, "LIST", 0x80000000u, QByteArray(4, 'x')));
    simple(QStringLiteral("ok-wav-extra-chunk"), wavWithChunk(tone, "LIST", 4, QByteArray(4, 'x')));
    withAmbient(QStringLiteral("bad-ambient-gain"), QStringLiteral("ambient.flac"), flac, ambientOf(QStringLiteral("ambient.flac"), 0, 10000, 3.0));
    withAmbient(QStringLiteral("bad-granule-overflow"), QStringLiteral("pad.ogg"), makeOgg(48000, 2, std::numeric_limits<qint64>::max()),
                ambientOf(QStringLiteral("pad.ogg"), 0, 10000));
    QJsonObject huge = ambientOf(QStringLiteral("ambient.flac"), 0, 10000);
    huge.insert(QStringLiteral("loop"), QJsonObject{{QStringLiteral("start"), 0.0}, {QStringLiteral("end"), 1e300}});
    withAmbient(QStringLiteral("bad-loop-overflow"), QStringLiteral("ambient.flac"), flac, huge);
    const QJsonObject whole = ambientOf(QStringLiteral("ambient.flac"), 0, 10000);
    withAmbient(QStringLiteral("bad-flac-frame-rate"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, {bed}, 1, 0), whole);
    withAmbient(QStringLiteral("bad-flac-no-frames"), QStringLiteral("ambient.flac"), flac.left(42), whole);
    withAmbient(QStringLiteral("ok-flac-padding"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, {bed}, 1, -1, 8192), whole);

    // T-330: the level and band rules, and the decoder on what real encoders write.
    withAmbient(QStringLiteral("bad-ambient-sub-bass"), QStringLiteral("ambient.flac"),
                makeFlac(FixtureRate, {toneSamples(FixtureRate, FixtureSamples, {{55.0, 0.25}, {82.5, 0.25}})}), whole);
    withAmbient(QStringLiteral("bad-ambient-silent"), QStringLiteral("ambient.flac"),
                makeFlac(FixtureRate, {toneSamples(FixtureRate, FixtureSamples, {{440.0, 0.004}})}), whole);
    withAmbient(QStringLiteral("ok-ambient-some-bass"), QStringLiteral("ambient.flac"),
                makeFlac(FixtureRate, {toneSamples(FixtureRate, FixtureSamples, {{100.0, 0.2}, {440.0, 0.245}})}), whole);
    QByteArray damaged = flac;
    damaged[damaged.size() / 4] = char(damaged[damaged.size() / 4] ^ 0x10);     // inside frame 5 of 20
    withAmbient(QStringLiteral("bad-flac-damaged"), QStringLiteral("ambient.flac"), damaged, whole);
    withAmbient(QStringLiteral("bad-flac-cut-short"), QStringLiteral("ambient.flac"), flac.left(flac.size() / 2), whole);
    // Stereo: left 440 Hz at 0.3, right 100 Hz at 0.1 (median level -16.0 dBFS, 9.6 % below 150 Hz), in
    // each channel layout of the format.
    const QList<QVector<qint16>> stereo{toneSamples(FixtureRate, FixtureSamples, {{440.0, 0.3}}),
                                        toneSamples(FixtureRate, FixtureSamples, {{100.0, 0.1}})};
    withAmbient(QStringLiteral("ok-flac-left-right"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, stereo, 1), whole);
    withAmbient(QStringLiteral("ok-flac-left-side"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, stereo, 8), whole);
    withAmbient(QStringLiteral("ok-flac-side-right"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, stereo, 9), whole);
    withAmbient(QStringLiteral("ok-flac-mid-side"), QStringLiteral("ambient.flac"), makeFlac(FixtureRate, stereo, 10), whole);
    return ok;
}

// ---------------------------------------------------------------------------------------------
// Fuzzing the parsers (T-227 round 2): a hostile file must always end in a verdict.
// ---------------------------------------------------------------------------------------------
namespace {

// Every mutation of the first 128 bytes of `seed`: cut at each length, one byte set to 0x00 and 0xFF, and
// each 4-byte field (at every offset, little- and big-endian) set to 0, 1, 0x7fffffff, 0x80000000, 0xfffffff8.
// `run` gets each mutated file; the count of files tried is returned.
template<typename Run>
int mutations(const QByteArray &seed, Run run)
{
    int cases = 0;
    const int limit = qMin<int>(seed.size(), 128);
    for (int n = 0; n <= limit; ++n) {
        run(seed.left(n));
        ++cases;
    }
    for (int o = 0; o < limit; ++o) {
        for (char v : {char(0x00), char(0xFF)}) {
            QByteArray b = seed;
            b[o] = v;
            run(b);
            ++cases;
        }
    }
    static const quint32 values[] = {0u, 1u, 0x7fffffffu, 0x80000000u, 0xfffffff8u};
    for (int o = 0; o + 4 <= limit; ++o) {
        for (quint32 v : values) {
            for (bool bigEndian : {false, true}) {
                QByteArray b = seed;
                for (int i = 0; i < 4; ++i)
                    b[o + i] = char((v >> (bigEndian ? 8 * (3 - i) : 8 * i)) & 0xFF);
                run(b);
                ++cases;
            }
        }
    }
    return cases;
}

} // namespace

bool fuzz(QString *problem, int *cases, FuzzReport *report, int hangGuardMs, int totalMs, bool stallFirstCase)
{
    // The worker publishes which case it is in and when it started (milliseconds on `clock`, -1 between
    // cases); the waiting side reads them. The clock is only a hang guard: a loaded machine makes each case
    // slower and never fails it; a case still in flight after `hangGuardMs` is a checker that does not return.
    struct State
    {
        std::atomic<bool> done{false};
        std::atomic<int> cases{0};
        std::atomic<int> series{0};
        std::atomic<qint64> caseStart{-1};
        std::atomic<qint64> slowestMs{0};
        std::atomic<int> slowestCase{0};
        std::atomic<int> slowestSeries{0};
        QString problem;
        QElapsedTimer clock;
    };
    static const char *const seriesNames[] = {"wav", "ogg", "flac"};
    const auto caseName = [](int series, int number) { return QStringLiteral("%1 file, case %2").arg(QLatin1String(seriesNames[series])).arg(number); };
    auto state = std::make_shared<State>();
    state->clock.start();
    // Runs one mutated file: times it, and keeps the slowest.
    const auto timed = [state, stallFirstCase](int series, const std::function<void()> &run) {
        state->series = series;
        state->caseStart = state->clock.elapsed();
        const qint64 start = state->caseStart;
        if (stallFirstCase && state->cases == 0)
            QThread::sleep(3600);                 // a test of the hang guard: this case never returns
        run();
        const qint64 took = state->clock.elapsed() - start;
        state->caseStart = -1;
        if (took > state->slowestMs) {
            state->slowestMs = took;
            state->slowestCase = state->cases.load();
            state->slowestSeries = series;
        }
        ++state->cases;
    };
    QThread *thread = QThread::create([state, timed] {
        QTemporaryDir dir;
        if (!dir.isValid()) {
            state->problem = QStringLiteral("no temporary directory");
            state->done = true;
            return;
        }
        const QString folder = dir.path();
        const QByteArray plain = makeWav(10, CueSampleRate, 1, 0.4);
        const QByteArray wav = wavWithChunk(plain, "LIST", 4, QByteArray(4, 'x'));
        const QByteArray ogg = makeOgg(48000, 2, 48000LL * 20);
        // A real FLAC file (T-330: the checker decodes it): the first 128 bytes are STREAMINFO, the first
        // frame's header, its subframe header, the warm-up samples, the Rice parameter and residuals. It is
        // 5.12 s long (the shortest loop is 5 s) to keep the 1 600 decodes quick. The stereo layouts are
        // fixtures (ok-flac-*); a channel assignment set by a mutation of this file is refused as a mismatch.
        const QVector<qint16> bed = fixtureBed().mid(0, FixtureSamples / 2);
        const QByteArray flac = makeFlac(FixtureRate, {bed});
        // A file is written only when its bytes change (the cue and the manifest stay the same over a whole
        // series of ambient mutations): the file system, not the checker, is what takes the time here.
        QByteArray lastCue, lastManifest;
        const auto writeTheme = [&](const QByteArray &cue, const QByteArray &ambient, const QString &ambientName, qint64 loopEnd = 10000) {
            if (cue != lastCue || lastCue.isNull()) {
                writeFile(folder + QStringLiteral("/select.wav"), cue);
                lastCue = cue;
            }
            QJsonObject cues{{QStringLiteral("select"), QStringLiteral("select.wav")}};
            QJsonObject amb;
            if (!ambientName.isEmpty()) {
                writeFile(folder + QLatin1Char('/') + ambientName, ambient);
                amb = ambientOf(ambientName, 0, loopEnd);
            }
            const QByteArray json = manifest(cues, amb);
            if (json != lastManifest) {
                writeFile(folder + QStringLiteral("/theme.json"), json);
                lastManifest = json;
            }
        };
        // The file under test is rewritten for each mutation; the verdict is not looked at, only that one comes.
        mutations(wav, [&](const QByteArray &b) { timed(0, [&] { writeTheme(b, QByteArray(), QString()); (void)check(folder); }); });
        mutations(ogg, [&](const QByteArray &b) { timed(1, [&] { writeTheme(plain, b, QStringLiteral("pad.ogg")); (void)check(folder); }); });
        mutations(flac, [&](const QByteArray &b) { timed(2, [&] { writeTheme(plain, b, QStringLiteral("pad.flac"), 5000); (void)check(folder); }); });
        state->done = true;
    });
    thread->start();
    // Every case of the fixed set runs to the end. One case in flight for more than `hangGuardMs` is a hang
    // (the thread is abandoned); `totalMs` only catches a runaway of the whole run.
    QString failure;
    while (!thread->wait(20)) {
        const int series = state->series;
        const int number = state->cases;
        const qint64 start = state->caseStart;
        const qint64 now = state->clock.elapsed();
        const bool sameCase = start >= 0 && number == state->cases && series == state->series && start == state->caseStart;
        if (sameCase && now - start > hangGuardMs)
            failure = QStringLiteral("%1 took more than %2 ms: the checker does not return").arg(caseName(series, number)).arg(hangGuardMs);
        else if (now > totalMs)
            failure = QStringLiteral("the checker did not finish within %1 ms in total").arg(totalMs);
        if (!failure.isEmpty()) {
            thread->terminate();                  // a hang is the failure being looked for; do not wait for it
            thread->wait(2000);
            break;
        }
    }
    *cases = state->cases;
    FuzzReport local;
    local.slowestMs = state->slowestMs;
    local.slowestCase = caseName(state->slowestSeries, state->slowestCase);
    if (report)
        *report = local;
    if (!failure.isEmpty()) {
        *problem = failure;
        return false;
    }
    delete thread;
    *problem = state->problem;
    return state->done && state->problem.isEmpty();
}

} // namespace SoundTheme
