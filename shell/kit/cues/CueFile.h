#pragma once

#include <QByteArray>
#include <QList>
#include <QString>

// A UI cue's WAV file: the one reader, and the limits a cue keeps (docs/developers/sound-themes.md). The sound
// theme checker (SoundThemeCheck) judges a theme's cues with it, and CueWorker plays what it reads. The file is
// data only and may be hostile: at most MaxBytes of it are read, and every size in it is checked before use.
namespace CueFile {

constexpr qint64 MaxBytes = 200 * 1024;
constexpr qint64 MaxMs = 1500;
constexpr int SampleRate = 48000;
constexpr double PeakLimit = 0.70794578;   // -3 dBFS

struct Wav
{
    QByteArray data;           // the file
    qsizetype samplesAt = 0;   // its first sample in `data`
    int channels = 0;          // 1 or 2
    int frames = 0;
    qint64 durationMs = 0;
    double peak = 0;           // 0..1
};

// Reads `path` (a file or ":/..."): RIFF/WAVE, 16-bit PCM, mono or stereo, SampleRate, at most MaxBytes. False,
// with `why`, for any other file. Length and level are the caller's to judge (MaxMs, PeakLimit): the checker does.
bool read(const QString &path, Wav *out, QString *why);

// The sound of such a file, for the mixer: interleaved stereo, -1..1, a mono file on both sides.
QList<float> stereo(const Wav &wav);

} // namespace CueFile
