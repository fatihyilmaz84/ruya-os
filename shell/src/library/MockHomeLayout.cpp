#include "MockHomeLayout.h"

#include <QRegularExpression>
#include <QSet>

#include <algorithm>

namespace {
constexpr int MaxItems = 1024; // as Library1: pins, and hidden items

const QString Ok = QStringLiteral("ok");
const QString Unknown = QStringLiteral("unknown");
const QString Invalid = QStringLiteral("invalid");

// The item id grammar of ruya-ids (parse_item).
bool validItem(const QString &item)
{
    static const QRegularExpression id(
        QRegularExpression::anchoredPattern(QStringLiteral("flatpak:.+|steam:[0-9]{1,10}|rom:[0-9a-f]{32}")));
    return id.match(item).hasMatch();
}

// The place in list of item: the entry itself, or the one of the same game; -1 when there is none.
int position(const QStringList &list, const QString &item, const MockHomeLayout::Holders &holders)
{
    const QString game = holders.value(item).game;
    for (int n = 0; n < list.size(); ++n) {
        if (list.at(n) == item || (!game.isEmpty() && holders.value(list.at(n)).game == game))
            return n;
    }
    return -1;
}

QStringList served(const QStringList &list, const MockHomeLayout::Holders &holders)
{
    QStringList out;
    for (const QString &entry : list) {
        if (holders.contains(entry))
            out.append(holders.value(entry).game);
    }
    out.removeDuplicates();
    return out;
}

template <typename List>
void moveTo(List &list, int from, uint to)
{
    list.move(from, int(std::min<uint>(to, uint(list.size() - 1))));
}
} // namespace

LibraryHome MockHomeLayout::home(const Holders &holders) const
{
    LibraryHome h;
    h.rows = m_rows;
    h.pinned = served(m_pinned, holders);
    h.hidden = served(m_hidden, holders);
    return h;
}

void MockHomeLayout::settle(const Holders &holders)
{
    for (QStringList *list : {&m_pinned, &m_hidden}) {
        QStringList kept;
        QSet<QString> games;
        for (const QString &entry : std::as_const(*list)) {
            const auto holder = holders.constFind(entry);
            if (holder == holders.cend() || games.contains(holder->game))
                continue;
            games.insert(holder->game);
            kept.append(holder->listed ? entry : holder->preferred);
        }
        *list = kept;
    }
}

int MockHomeLayout::rowAt(const QString &row, QString *status) const
{
    static const QRegularExpression grammar(QRegularExpression::anchoredPattern(
        QStringLiteral("continue|pinned|added|app:[A-Za-z_-][A-Za-z0-9_-]*(\\.[A-Za-z_-][A-Za-z0-9_-]*){2,}")));
    const auto at = std::find_if(m_rows.cbegin(), m_rows.cend(), [&](const LibraryHomeRow &r) { return r.id == row; });
    *status = at != m_rows.cend() ? Ok : grammar.match(row).hasMatch() ? Unknown : Invalid;
    return at != m_rows.cend() ? int(at - m_rows.cbegin()) : -1;
}

QString MockHomeLayout::setRowHidden(const QString &row, bool hidden)
{
    QString status;
    const int at = rowAt(row, &status);
    if (at >= 0)
        m_rows[at].hidden = hidden;
    return status;
}

QString MockHomeLayout::moveRow(const QString &row, uint index)
{
    QString status;
    const int at = rowAt(row, &status);
    if (at >= 0)
        moveTo(m_rows, at, index);
    return status;
}

QString MockHomeLayout::add(QStringList &list, const QString &item, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    if (!holders.value(item).listed)
        return Unknown;
    if (position(list, item, holders) >= 0)
        return Ok;
    if (list.size() >= MaxItems)
        return QStringLiteral("failed");
    list.append(item);
    return Ok;
}

QString MockHomeLayout::unpin(const QString &item, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    const int at = position(m_pinned, item, holders);
    if (at < 0)
        return Unknown;
    m_pinned.removeAt(at);
    return Ok;
}

QString MockHomeLayout::movePin(const QString &item, uint index, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    // Every pin of a settled layout is served (the mock's reads are complete), so index is the stored place.
    const int at = position(m_pinned, item, holders);
    if (at < 0)
        return Unknown;
    moveTo(m_pinned, at, index);
    return Ok;
}

QString MockHomeLayout::setItemHidden(const QString &item, bool hidden, const Holders &holders)
{
    if (hidden)
        return add(m_hidden, item, holders);
    if (!validItem(item))
        return Invalid;
    const int at = position(m_hidden, item, holders);
    if (at < 0)
        return holders.contains(item) ? Ok : Unknown;
    m_hidden.removeAt(at);
    return Ok;
}
