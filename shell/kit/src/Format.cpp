#include "Format.h"

#include <QLocale>

QString Format::bytes(qint64 bytes)
{
    const QLocale locale;
    QString text = locale.formattedDataSize(bytes < 0 ? 0 : bytes, 1, QLocale::DataSizeSIFormat);
    const QString zero = locale.decimalPoint() + QLatin1Char('0');
    const int at = text.indexOf(zero);
    if (at >= 0 && (at + zero.size() == text.size() || !text.at(at + zero.size()).isDigit()))
        text.remove(at, zero.size());
    return text;
}
