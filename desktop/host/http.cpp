#include <QCoreApplication>
#include <QHash>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QUrl>
#include <memory>

#include "HttpBridge.h"
#include "host.h"

// Send a request on the Qt thread. Qt keeps connections for later requests. If
// the server closes one just when we use it, we send the request again. Qt
// doesn't do that for a POST, but browsers do.
static void send(void *ctx, int32_t requestId, const QNetworkRequest &request, const QByteArray &verb,
                 const QByteArray &content)
{
    static auto *network = new QNetworkAccessManager(qApp);
    QNetworkReply *reply = network->sendCustomRequest(request, verb, content);
    const auto kept = std::make_shared<bool>(true);
    QObject::connect(reply, &QNetworkReply::socketStartedConnecting, [kept] { *kept = false; });
    QObject::connect(reply, &QNetworkReply::finished, [=] {
        reply->deleteLater();
        const QVariant status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
        if (!status.isValid()) {
            if (*kept && reply->error() == QNetworkReply::RemoteHostClosedError) {
                send(ctx, requestId, request, verb, content);
                return;
            }
            const bool late = reply->error() == QNetworkReply::TimeoutError
                              || reply->error() == QNetworkReply::OperationCanceledError;
            const QByteArray why = reply->errorString().toUtf8();
            host->app.http(ctx, requestId, late ? HTTP_RESULT_TIMEOUT : HTTP_RESULT_NETWORK_ERROR, 0,
                           why.constData(), nullptr, 0);
            return;
        }
        QByteArray headers;
        for (const auto &[name, value] : reply->rawHeaderPairs()) {
            headers += name + ": " + value + '\n';
        }
        const QByteArray answer = reply->readAll();
        host->app.http(ctx, requestId, HTTP_RESULT_SUCCESS, status.toInt(), headers.constData(),
                       reinterpret_cast<const uint8_t *>(answer.constData()), int32_t(answer.size()));
    });
}

extern "C" void hatter_qt_http_request(void *ctx, int32_t requestId, int32_t method, const char *url,
                                       const char *headers, const char *body, int32_t length)
{
    QNetworkRequest request(QUrl(QString::fromUtf8(url)));
    // Android waits 30 s too.
    request.setTransferTimeout(30000);
    for (const QByteArray &line : QByteArray(headers != nullptr ? headers : "").split('\n')) {
        const qsizetype colon = line.indexOf(':');
        if (colon > 0) {
            request.setRawHeader(line.left(colon).trimmed(), line.mid(colon + 1).trimmed());
        }
    }
    static const QHash<int32_t, QByteArray> verbs{
        {HTTP_METHOD_GET, "GET"}, {HTTP_METHOD_POST, "POST"}, {HTTP_METHOD_PUT, "PUT"}, {HTTP_METHOD_DELETE, "DELETE"}};
    const QByteArray verb = verbs.value(method, "GET");
    const QByteArray content = body != nullptr ? QByteArray(body, length) : QByteArray();
    // QNetworkAccessManager only works on the Qt thread.
    QMetaObject::invokeMethod(
        qApp, [ctx, requestId, request, verb, content] { send(ctx, requestId, request, verb, content); },
        Qt::QueuedConnection);
}
