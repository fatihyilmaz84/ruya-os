#include "BoxArtProvider.h"

#include <QCoreApplication>
#include <QQuickTextureFactory>

namespace ruya::boxart {

namespace {

// Qt Quick's side of one Request. The engine deletes it after finished(), a cancelled one too.
class Response final : public QQuickImageResponse
{
public:
    Response(const QString &id, const QString &token, const QSize &size)
        : request(std::make_shared<Request>(id, token, size, [this](const QImage &image) {
            m_image = image;
            // Queued: the answer may come before the engine listens, from any thread.
            QMetaObject::invokeMethod(this, &QQuickImageResponse::finished, Qt::QueuedConnection);
        }))
    {
    }
    ~Response() override { request->detach(); }

    QQuickTextureFactory *textureFactory() const override { return QQuickTextureFactory::textureFactoryForImage(m_image); }
    QString errorString() const override { return m_image.isNull() ? QStringLiteral("no box art") : QString(); }
    void cancel() override { request->cancel(); }

    const RequestPtr request;

private:
    QImage m_image;
};

} // namespace

QString urlOf(const QString &id, const QString &token, int turn)
{
    if (!isEntryId(id) || !isArtToken(token))
        return {};
    const QString url = QStringLiteral("image://%1/%2/%3").arg(QLatin1String(ProviderName), id, token);
    return turn > 0 ? url + QLatin1Char('/') + QString::number(turn) : url;
}

Provider::Provider(Loader *loader)
    : m_cache(loader->cache())
    , m_loader(loader)
{
}

QQuickImageResponse *Provider::requestImageResponse(const QString &id, const QSize &requestedSize)
{
    const QString entry = id.section(QLatin1Char('/'), 0, 0);
    const QString token = id.section(QLatin1Char('/'), 1, 1);
    auto *response = new Response(entry, token, requestedSize);
    const RequestPtr request = response->request;
    if (!isEntryId(entry) || !isArtToken(token) || !qApp) {
        request->finish(QImage());
    } else if (const Picture picture = m_cache->find(entry, token); !picture.bytes.isEmpty()) {
        decodeFor(request, picture);
    } else {
        QMetaObject::invokeMethod(qApp, [loader = m_loader, request] {
            if (loader)
                loader->want(request);
            else
                request->finish(QImage());
        }, Qt::QueuedConnection);
    }
    return response;
}

} // namespace ruya::boxart
