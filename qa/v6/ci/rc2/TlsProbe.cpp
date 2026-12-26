// RC2 QA probe; AI-assisted implementation, no WSJT-Z application code modified.
// Tests a loopback HTTPS exchange with an ephemeral trusted CA and rejects a wrong host.
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHostAddress>
#include <QRegularExpression>
#include <QSslCertificate>
#include <QSslError>
#include <QSslKey>
#include <QSslSocket>
#include <QSslConfiguration>
#include <QTcpServer>
#include <QTimer>
#include <iostream>

static bool localModule(const QString &name) {
    const HMODULE module = GetModuleHandleW(reinterpret_cast<LPCWSTR>(name.utf16()));
    if (!module) { std::cerr << "Not loaded: " << name.toStdString() << '\n'; return false; }
    wchar_t path[32768] = {};
    DWORD n = GetModuleFileNameW(module, path, static_cast<DWORD>(sizeof(path)/sizeof(path[0])));
    if (!n || n >= sizeof(path)/sizeof(path[0])) return false;
    const QFileInfo info(QString::fromWCharArray(path, static_cast<int>(n)));
    std::cout << "Loaded TLS module: " << info.absoluteFilePath().toStdString() << '\n';
    return info.canonicalPath().compare(QFileInfo(QCoreApplication::applicationFilePath()).canonicalPath(),
                                       Qt::CaseInsensitive) == 0;
}
static QByteArray bytes(const QString &path) {
    QFile f(path); if (!f.open(QIODevice::ReadOnly)) return {}; return f.readAll();
}
class LoopbackServer final : public QTcpServer {
public:
    LoopbackServer(const QSslCertificate &certificate, const QSslKey &key)
        : certificate_(certificate), key_(key) {}
protected:
    void incomingConnection(qintptr descriptor) override {
        auto *socket = new QSslSocket(this);
        if (!socket->setSocketDescriptor(descriptor)) { socket->deleteLater(); return; }
        socket->setLocalCertificate(certificate_);
        socket->setPrivateKey(key_);
        // Server does not require client certificates. Client always verifies server.
        socket->setPeerVerifyMode(QSslSocket::VerifyNone);
        connect(socket, &QSslSocket::readyRead, socket, [socket, request=QByteArray{}]() mutable {
            request += socket->readAll();
            if (!request.contains("\r\n\r\n")) return;
            socket->write("HTTP/1.0 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nrc2-tls-ok\n");
            socket->disconnectFromHost();
        });
        connect(socket, &QSslSocket::disconnected, socket, &QObject::deleteLater);
        socket->startServerEncryption();
    }
private:
    QSslCertificate certificate_;
    QSslKey key_;
};

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    const auto args = app.arguments();
    if (args.size() != 7) {
        std::cerr << "Usage: probe ssl-dll crypto-dll ca.pem leaf.pem leaf.key positive|wrong-host\n"; return 2;
    }
    if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32)) {
        std::cerr << "Could not restrict DLL search\n"; return 2;
    }
    const bool wrongHost = args[6] == "wrong-host";
    if (!wrongHost && args[6] != "positive") return 2;
    const bool supported = QSslSocket::supportsSsl();
    const QString build = QSslSocket::sslLibraryBuildVersionString();
    const QString runtime = QSslSocket::sslLibraryVersionString();
    std::cout << "SSL supported: " << supported << "\nQt SSL build: " << build.toStdString()
              << "\nQt SSL runtime: " << runtime.toStdString() << std::endl;
    const auto fileMajor = QRegularExpression("^libssl-([3-9][0-9]*)(-x64)?[.]dll$", QRegularExpression::CaseInsensitiveOption).match(args[1]);
    const auto runMajor = QRegularExpression("^OpenSSL ([0-9]+)[.]").match(runtime);
    if (!supported || !fileMajor.hasMatch() || !runMajor.hasMatch() ||
        fileMajor.captured(1) != runMajor.captured(1) || !localModule(args[1]) || !localModule(args[2])) {
        std::cerr << "Expected supported matching local TLS modules were not loaded\n"; return 3;
    }
    const QSslCertificate ca(bytes(args[3]), QSsl::Pem);
    const QSslCertificate leaf(bytes(args[4]), QSsl::Pem);
    const QSslKey key(bytes(args[5]), QSsl::Rsa, QSsl::Pem, QSsl::PrivateKey);
    if (ca.isNull() || leaf.isNull() || key.isNull()) { std::cerr << "Invalid test certificate/key\n"; return 4; }
    LoopbackServer server(leaf, key);
    if (!server.listen(QHostAddress::LocalHost, 0)) { std::cerr << "Cannot bind loopback\n"; return 4; }
    QSslSocket client;
    QSslConfiguration config = client.sslConfiguration();
    config.setCaCertificates(QList<QSslCertificate>{ca});
    config.setPeerVerifyMode(QSslSocket::VerifyPeer);
    client.setSslConfiguration(config);
    client.setPeerVerifyMode(QSslSocket::VerifyPeer);
    bool mismatch = false, encrypted = false, done = false;
    QByteArray response;
    auto finish = [&](bool pass, const char *msg) {
        if (done) return;
        done = true;
        std::cout << (pass ? "PASS: " : "FAIL: ") << msg << std::endl;
        app.exit(pass ? 0 : 5);
    };
    QObject::connect(&client, static_cast<void (QSslSocket::*)(const QList<QSslError>&)>(&QSslSocket::sslErrors),
                     &app, [&](const QList<QSslError> &errors) {
        for (const auto &e : errors) {
            std::cout << "TLS validation error: " << e.errorString().toStdString() << std::endl;
            if (e.error() == QSslError::HostNameMismatch) mismatch = true;
        }
        if (!wrongHost) finish(false, "unexpected certificate validation error");
        // Do not ignore errors. Negative case must terminate without encryption.
    });
    QObject::connect(&client, &QSslSocket::encrypted, &app, [&] {
        encrypted = true;
        if (wrongHost) { finish(false, "wrong hostname was accepted"); return; }
        if (client.peerCertificate() != leaf) { finish(false, "unexpected peer certificate"); return; }
        client.write("GET / HTTP/1.0\r\nHost: localhost\r\n\r\n");
    });
    QObject::connect(&client, &QSslSocket::readyRead, &app, [&] {
        response += client.readAll();
        if (!wrongHost && encrypted && response.startsWith("HTTP/1.0 200 OK\r\n") &&
            response.contains("\r\n\r\nrc2-tls-ok\n")) finish(true, "trusted loopback HTTPS response");
    });
    QObject::connect(&client, &QSslSocket::errorOccurred, &app, [&](QAbstractSocket::SocketError) {
        if (wrongHost) finish(mismatch && !encrypted, "wrong hostname rejected before encryption");
        else if (!done && client.error() != QAbstractSocket::RemoteHostClosedError)
            finish(false, "unexpected socket error");
    });
    QObject::connect(&client, &QSslSocket::disconnected, &app, [&] {
        if (wrongHost) finish(mismatch && !encrypted, "wrong hostname rejected before encryption");
        else if (!done) {
            response += client.readAll();
            finish(encrypted && response.startsWith("HTTP/1.0 200 OK\r\n") &&
                   response.contains("\r\n\r\nrc2-tls-ok\n"), "loopback HTTP exchange");
        }
    });
    QTimer::singleShot(15000, &app, [&] { finish(false, "TLS test timed out"); });
    QTimer::singleShot(0, &app, [&] {
        client.connectToHostEncrypted("127.0.0.1", server.serverPort(),
                                      wrongHost ? "wrong-host.invalid" : "localhost");
    });
    return app.exec();
}
