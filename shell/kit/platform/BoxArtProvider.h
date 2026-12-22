#pragma once

#include "BoxArtLoader.h"

#include <QPointer>
#include <QQuickAsyncImageProvider>

namespace ruya::boxart {

// The URL of a cover, "" for an id or a token that is none (RomsManage.artUrl()). `turn` (Loader::turn()) only makes
// it another URL: Qt Quick never loads one twice.
QString urlOf(const QString &id, const QString &token, int turn);

// The engine's image provider behind those URLs: a cover in the cache is decoded at once, any other is the loader's
// to get. An answer without a picture is an image error, and the card keeps its tint and initial.
class Provider final : public QQuickAsyncImageProvider
{
public:
    explicit Provider(Loader *loader);

    // Any thread (Qt Quick's image thread).
    QQuickImageResponse *requestImageResponse(const QString &id, const QSize &requestedSize) override;

private:
    CachePtr m_cache;
    QPointer<Loader> m_loader;   // looked at on the GUI thread only
};

} // namespace ruya::boxart
