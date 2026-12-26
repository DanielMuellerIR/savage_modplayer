#pragma once
#include <QObject>
#include <QVariantMap>
#include <functional>
#include <memory>

class QWindow;

class MediaControls final : public QObject {
    Q_OBJECT
public:
    explicit MediaControls(std::function<void(QString,QVariantMap)> command, QObject *parent = nullptr);
    ~MediaControls() override;
#ifdef Q_OS_WIN
    void attachWindow(QWindow &window);
#endif
    QVariantMap state, module, preferences;
    std::function<void(QString,QVariantMap)> command;
    void update(const QString &event, const QVariantMap &values);
signals:
    void raiseRequested();
private:
#ifdef Q_OS_WIN
    struct WindowsState;
    std::unique_ptr<WindowsState> windowsState;
#else
    QString serviceName;
#endif
};
