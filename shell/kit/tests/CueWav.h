#pragma once

#include <QByteArray>
#include <QDataStream>
#include <QIODevice>
#include <QList>

// A 16-bit PCM WAV file of these samples (interleaved).
inline QByteArray cueWav(const QList<qint16> &samples, quint16 channels, quint32 rate)
{
    QByteArray wav;
    QDataStream out(&wav, QIODevice::WriteOnly);
    out.setByteOrder(QDataStream::LittleEndian);
    const quint32 bytes = quint32(samples.size() * 2);
    out.writeRawData("RIFF", 4);
    out << quint32(36 + bytes);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << channels << rate << quint32(rate * channels * 2) << quint16(channels * 2) << quint16(16);
    out.writeRawData("data", 4);
    out << bytes;
    for (qint16 sample : samples)
        out << sample;
    return wav;
}
