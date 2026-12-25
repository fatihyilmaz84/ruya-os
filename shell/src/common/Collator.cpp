#include "Collator.h"

#include <QCollator>
#include <QLocale>

#include <algorithm>
#include <numeric>
#include <vector>

namespace {

// Kept between calls (the GUI thread's only): a comparison of two titles does not open a collator of its own.
const QCollator &current()
{
    static QCollator collator = [] {
        QCollator made{QLocale()};
        made.setCaseSensitivity(Qt::CaseInsensitive);
        return made;
    }();
    if (const QLocale ui; collator.locale() != ui)
        collator.setLocale(ui);
    return collator;
}

}

int Collator::compare(const QString &a, const QString &b)
{
    return current().compare(a, b);
}

QList<int> Collator::ranks(const QStringList &texts)
{
    const QCollator &collator = current();
    std::vector<QCollatorSortKey> keys;
    keys.reserve(texts.size());
    for (const QString &text : texts)
        keys.push_back(collator.sortKey(text));

    std::vector<int> order(texts.size());
    std::iota(order.begin(), order.end(), 0);
    std::sort(order.begin(), order.end(), [&](int a, int b) { return keys[a].compare(keys[b]) < 0; });

    QList<int> out(texts.size());
    int rank = 0;
    for (size_t i = 0; i < order.size(); ++i) {
        if (i > 0 && keys[order[i - 1]].compare(keys[order[i]]) != 0)
            ++rank;
        out[order[i]] = rank;
    }
    return out;
}
