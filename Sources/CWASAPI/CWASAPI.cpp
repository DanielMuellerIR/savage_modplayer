#include "CWASAPI.h"

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmreg.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <avrt.h>
#include <process.h>
#include <wrl/client.h>

#include <atomic>
#include <cstring>
#include <new>

namespace {

using Microsoft::WRL::ComPtr;

constexpr auto endpointRole = eMultimedia;
constexpr DWORD renderTimeout = 2000;
constexpr DWORD deviceRetryDelay = 100;
constexpr unsigned deviceRetryCount = 25;

static_assert(ATOMIC_INT_LOCK_FREE == 2, "WASAPI requires lock-free 32-bit atomics");

HRESULT lastWindowsError() {
    const auto error = GetLastError();
    return error == ERROR_SUCCESS ? E_FAIL : HRESULT_FROM_WIN32(error);
}

class Handle {
public:
    Handle() = default;
    explicit Handle(HANDLE value) : value(value) {}
    ~Handle() { reset(); }
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;

    HANDLE get() const { return value; }

    void reset(HANDLE newValue = nullptr) {
        if (value) CloseHandle(value);
        value = newValue;
    }

private:
    HANDLE value = nullptr;
};

class Apartment {
public:
    ~Apartment() { if (SUCCEEDED(result)) CoUninitialize(); }
    const HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
};

HRESULT makeEnumerator(ComPtr<IMMDeviceEnumerator> &enumerator) {
    return CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                            IID_PPV_ARGS(enumerator.GetAddressOf()));
}

HRESULT activateDefault(IMMDeviceEnumerator *enumerator, ComPtr<IAudioClient> &client) {
    ComPtr<IMMDevice> device;
    auto result = enumerator->GetDefaultAudioEndpoint(eRender, endpointRole, device.GetAddressOf());
    if (FAILED(result)) return result;
    return device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                            reinterpret_cast<void **>(client.GetAddressOf()));
}

class MultimediaPriority {
public:
    MultimediaPriority() {
        DWORD task = 0;
        handle = AvSetMmThreadCharacteristicsW(L"Audio", &task);
    }

    ~MultimediaPriority() {
        if (handle) AvRevertMmThreadCharacteristics(handle);
    }

private:
    HANDLE handle = nullptr;
};

class EndpointNotification final : public IMMNotificationClient {
public:
    EndpointNotification() : signal(CreateEventW(nullptr, FALSE, FALSE, nullptr)) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **output) override {
        if (!output) return E_POINTER;
        *output = nullptr;
        if (!IsEqualIID(iid, __uuidof(IUnknown)) && !IsEqualIID(iid, __uuidof(IMMNotificationClient))) {
            return E_NOINTERFACE;
        }
        *output = static_cast<IMMNotificationClient *>(this);
        AddRef();
        return S_OK;
    }

    ULONG STDMETHODCALLTYPE AddRef() override { return ++references; }

    ULONG STDMETHODCALLTYPE Release() override {
        const auto remaining = --references;
        if (remaining == 0) delete this;
        return remaining;
    }

    HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role, LPCWSTR) override {
        // MMDevice ruft hier auf einem fremden Thread auf. Die Neuöffnung
        // übernimmt ausschließlich der Wiedergabethread.
        if (flow == eRender && role == endpointRole) SetEvent(signal.get());
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY) override { return S_OK; }

    const Handle signal;

private:
    std::atomic<ULONG> references{1};
};

class EndpointSubscription {
public:
    explicit EndpointSubscription(IMMDeviceEnumerator *enumerator) : enumerator(enumerator) {}

    ~EndpointSubscription() {
        if (registered) enumerator->UnregisterEndpointNotificationCallback(notification.Get());
    }

    HRESULT subscribe() {
        notification.Attach(new (std::nothrow) EndpointNotification());
        if (!notification) return E_OUTOFMEMORY;
        if (!notification->signal.get()) return lastWindowsError();
        const auto result = enumerator->RegisterEndpointNotificationCallback(notification.Get());
        registered = SUCCEEDED(result);
        return result;
    }

    HANDLE event() const { return notification->signal.get(); }

private:
    IMMDeviceEnumerator *const enumerator;
    ComPtr<EndpointNotification> notification;
    bool registered = false;
};

class Stream {
public:
    ~Stream() { close(); }

    HRESULT open(IMMDeviceEnumerator *enumerator, uint32_t rate, uint16_t channels) {
        close();
        event.reset(CreateEventW(nullptr, FALSE, FALSE, nullptr));
        if (!event.get()) return lastWindowsError();

        auto result = activateDefault(enumerator, client);
        if (FAILED(result)) return result;

        WAVEFORMATEX format{};
        format.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
        format.nChannels = channels;
        format.nSamplesPerSec = rate;
        format.wBitsPerSample = sizeof(float) * 8;
        format.nBlockAlign = channels * sizeof(float);
        format.nAvgBytesPerSec = rate * format.nBlockAlign;

        // Das Audio-System passt Rate und Kanalbelegung an das Standardgerät an.
        // Ein Gerätewechsel ändert deshalb den Zeitmaßstab der Quelle nicht.
        constexpr DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK
                              | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
                              | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
        result = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, &format, nullptr);
        if (FAILED(result)) return result;
        result = client->GetBufferSize(&capacity);
        if (FAILED(result)) return result;
        if (capacity == 0) return E_UNEXPECTED;
        result = client->SetEventHandle(event.get());
        if (FAILED(result)) return result;
        return client->GetService(IID_PPV_ARGS(renderer.GetAddressOf()));
    }

    void close() {
        if (running) (void)client->Stop();
        running = false;
        started = false;
        renderer.Reset();
        client.Reset();
        event.reset();
    }

    HRESULT setRunning(bool shouldRun) {
        if (shouldRun && !ResetEvent(event.get())) return lastWindowsError();
        const auto result = shouldRun ? client->Start() : client->Stop();
        if (SUCCEEDED(result)) {
            running = shouldRun;
            started = started || running;
        }
        return result;
    }

    HRESULT padding(UINT32 &frames) {
        return client->GetCurrentPadding(&frames);
    }

    HRESULT write(UINT32 available, SavageWASAPIRender render, void *context, uint16_t channels,
                  bool &exhausted, bool &empty) {
        if (available == 0) return S_OK;
        BYTE *packet = nullptr;
        auto result = renderer->GetBuffer(available, &packet);
        if (FAILED(result)) return result;

        // Der Swift-Block schreibt direkt in den interleavten Float-Gerätepuffer.
        // Zwischen GetBuffer und ReleaseBuffer bleiben alle Daten voralloziert.
        const auto written = render(context, reinterpret_cast<float *>(packet), available);
        if (written == 0) {
            result = renderer->ReleaseBuffer(0, 0);
        } else {
            // WASAPI erwartet die angeforderte Paketlänge. Der letzte Teilblock
            // erhält hinter dem Quellenende Stille.
            if (written < available) {
                const auto bytesPerFrame = channels * sizeof(float);
                std::memset(packet + written * bytesPerFrame, 0,
                            (available - written) * bytesPerFrame);
            }
            result = renderer->ReleaseBuffer(available, 0);
        }
        if (SUCCEEDED(result)) {
            exhausted = written < available;
            empty = written == 0;
        }
        return result;
    }

    Handle event;
    UINT32 capacity = 0;
    bool running = false;
    bool started = false;

private:
    ComPtr<IAudioClient> client;
    ComPtr<IAudioRenderClient> renderer;
};

bool recoverableDeviceError(HRESULT result) {
    return result == AUDCLNT_E_DEVICE_INVALIDATED || result == AUDCLNT_E_RESOURCES_INVALIDATED
        || result == AUDCLNT_E_SERVICE_NOT_RUNNING || result == HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
}

enum class Control : uint32_t { running, paused, stopping };

} // namespace

struct SavageWASAPI {
    SavageWASAPI(uint32_t rate, uint16_t channels, SavageWASAPIRender render,
                 void *context, SavageWASAPIRelease release)
        : rate(rate), channels(channels), render(render), context(context), release(release) {}

    void releaseReference() {
        if (--references == 0) delete this;
    }

    bool onWorker() const {
        return GetCurrentThreadId() == GetThreadId(thread.get());
    }

    void publishStartup(HRESULT result) {
        if (startupPublished) return;
        startupPublished = true;
        startupResult.store(result, std::memory_order_release);
        SetEvent(startup.get());
    }

    void settle(SavageWASAPIFinish reason) {
        auto expected = SavageWASAPINotFinished;
        finish.compare_exchange_strong(expected, reason);
    }

    void requestStop() {
        settle(SavageWASAPIStopped);
        control.store(Control::stopping, std::memory_order_release);
        SetEvent(command.get());
    }

    HRESULT pump(Stream &stream, bool &exhausted, bool &drained) {
        UINT32 padding = 0;
        const auto result = stream.padding(padding);
        if (FAILED(result)) return result;
        if (padding > stream.capacity) return E_UNEXPECTED;

        if (exhausted) {
            drained = padding == 0;
            return S_OK;
        }
        bool empty = false;
        const auto written = stream.write(stream.capacity - padding, render, context, channels,
                                          exhausted, empty);
        drained = exhausted && empty && padding == 0;
        return written;
    }

    // S_FALSE fordert einen Wechsel zum aktuellen Standardgerät an. Nach dem
    // letzten Quellenblock bleibt der alte Stream bis zum Ende geöffnet.
    HRESULT play(Stream &stream, HANDLE route, bool &exhausted, unsigned &recoveries) {
        const MultimediaPriority priority;
        const HANDLE events[] = {command.get(), route, stream.event.get()};
        while (true) {
            const auto desired = control.load(std::memory_order_acquire);
            if (desired == Control::stopping) return S_OK;

            if (desired == Control::running && !stream.running && !stream.started) {
                bool drained = false;
                const auto result = pump(stream, exhausted, drained);
                if (FAILED(result) || drained) return result;
                if (control.load(std::memory_order_acquire) != Control::running) continue;
            }

            const bool shouldRun = desired == Control::running;
            if (shouldRun != stream.running) {
                // Stop friert den WASAPI-Stream samt gepuffertem Audio ein.
                const auto result = stream.setRunning(shouldRun);
                if (FAILED(result)) return result;
            }
            publishStartup(S_OK);

            const auto wake = WaitForMultipleObjects(shouldRun ? 3 : 2, events, FALSE,
                                                     shouldRun ? renderTimeout : INFINITE);
            if (wake == WAIT_OBJECT_0) continue;
            if (wake == WAIT_OBJECT_0 + 1) {
                if (exhausted) continue;
                return S_FALSE;
            }
            if (wake == WAIT_TIMEOUT) {
                // Der Treiber kann sein Event bei Verlust des Geräts einstellen.
                UINT32 padding = 0;
                const auto result = stream.padding(padding);
                if (FAILED(result)) return result;
                if (exhausted && padding == 0) return S_OK;
                return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
            }
            if (wake != WAIT_OBJECT_0 + 2) return lastWindowsError();
            if (control.load(std::memory_order_acquire) != Control::running) continue;

            bool drained = false;
            const auto result = pump(stream, exhausted, drained);
            if (FAILED(result) || drained) return result;
            recoveries = 0;
        }
    }

    HRESULT run() {
        const Apartment apartment;
        if (FAILED(apartment.result)) return apartment.result;
        ComPtr<IMMDeviceEnumerator> enumerator;
        auto result = makeEnumerator(enumerator);
        if (FAILED(result)) return result;
        EndpointSubscription subscription(enumerator.Get());
        result = subscription.subscribe();
        if (FAILED(result)) return result;

        Stream stream;
        bool exhausted = false;
        unsigned recoveries = 0;
        unsigned retries = 0;
        while (control.load(std::memory_order_acquire) != Control::stopping) {
            result = stream.open(enumerator.Get(), rate, channels);
            if (FAILED(result)) {
                if (retries == 0 || !recoverableDeviceError(result)) return result;
                --retries;
                const HANDLE events[] = {command.get(), subscription.event()};
                const auto wake = WaitForMultipleObjects(2, events, FALSE, deviceRetryDelay);
                if (wake == WAIT_FAILED) return lastWindowsError();
                continue;
            }

            result = play(stream, subscription.event(), exhausted, recoveries);
            if (result == S_OK) return result;
            if (exhausted) return result;
            if (FAILED(result) && (!recoverableDeviceError(result) || ++recoveries > 3)) {
                return result;
            }

            // Bei einem neuen Gerät lässt sich der bereits im alten Gerät
            // liegende Rest nicht übertragen. Weitere Frames bleiben in der Quelle.
            stream.close();
            retries = deviceRetryCount;
        }
        return S_OK;
    }

    static unsigned __stdcall worker(void *context) {
        auto *sink = static_cast<SavageWASAPI *>(context);
        const auto result = sink->run();
        sink->failure.store(result, std::memory_order_release);
        sink->settle(FAILED(result) ? SavageWASAPIFailed : SavageWASAPISourceFinished);
        sink->publishStartup(result);
        sink->release(sink->context);
        sink->releaseReference();
        return 0;
    }

    const uint32_t rate;
    const uint16_t channels;
    const SavageWASAPIRender render;
    void *const context;
    const SavageWASAPIRelease release;

    Handle command;
    Handle startup;
    Handle thread;
    std::atomic<unsigned> references{2}; // Swift und Wiedergabethread
    std::atomic<Control> control{Control::running};
    std::atomic<HRESULT> startupResult{E_PENDING};
    std::atomic<HRESULT> failure{S_OK};
    std::atomic<SavageWASAPIFinish> finish{SavageWASAPINotFinished};
    bool startupPublished = false; // ausschließlich im Worker
};

extern "C" SavageWASAPI *savage_wasapi_create(uint32_t rate, uint16_t channels,
                                           SavageWASAPIRender render, void *context,
                                           SavageWASAPIRelease release, int32_t *error) {
    auto *sink = new (std::nothrow) SavageWASAPI(rate, channels, render, context, release);
    if (!sink) {
        *error = E_OUTOFMEMORY;
        return nullptr;
    }
    sink->command.reset(CreateEventW(nullptr, FALSE, FALSE, nullptr));
    if (!sink->command.get()) {
        *error = lastWindowsError();
        delete sink;
        return nullptr;
    }
    sink->startup.reset(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (!sink->startup.get()) {
        *error = lastWindowsError();
        delete sink;
        return nullptr;
    }
    const auto worker = _beginthreadex(nullptr, 0, SavageWASAPI::worker, sink, 0, nullptr);
    if (worker == 0) {
        *error = E_FAIL;
        delete sink;
        return nullptr;
    }
    sink->thread.reset(reinterpret_cast<HANDLE>(worker));
    *error = S_OK;
    return sink;
}

extern "C" int32_t savage_wasapi_wait_start(SavageWASAPI *sink) {
    const auto result = WaitForSingleObject(sink->startup.get(), INFINITE);
    return result == WAIT_OBJECT_0 ? sink->startupResult.load(std::memory_order_acquire)
                                   : lastWindowsError();
}

extern "C" int32_t savage_wasapi_is_running(const SavageWASAPI *sink) {
    return sink->control.load(std::memory_order_acquire) == Control::running
        && sink->startupResult.load(std::memory_order_acquire) == S_OK
        && sink->finish.load(std::memory_order_acquire) == SavageWASAPINotFinished;
}

extern "C" void savage_wasapi_set_paused(SavageWASAPI *sink, int32_t paused) {
    const auto desired = paused ? Control::paused : Control::running;
    auto expected = paused ? Control::running : Control::paused;
    if (sink->control.compare_exchange_strong(expected, desired)) SetEvent(sink->command.get());
}

extern "C" void savage_wasapi_stop(SavageWASAPI *sink) {
    sink->requestStop();
    if (!sink->onWorker()) WaitForSingleObject(sink->thread.get(), INFINITE);
}

extern "C" SavageWASAPIFinish savage_wasapi_wait(SavageWASAPI *sink, int32_t *error) {
    if (!sink->onWorker() && WaitForSingleObject(sink->thread.get(), INFINITE) != WAIT_OBJECT_0) {
        *error = lastWindowsError();
        return SavageWASAPIFailed;
    }
    *error = sink->failure.load(std::memory_order_acquire);
    return sink->finish.load(std::memory_order_acquire);
}

extern "C" void savage_wasapi_destroy(SavageWASAPI *sink) {
    savage_wasapi_stop(sink);
    sink->releaseReference();
}

extern "C" uint32_t savage_wasapi_mix_rate() {
    const Apartment apartment;
    // Eine GUI kann den aufrufenden Thread bereits als STA initialisiert haben.
    if (FAILED(apartment.result) && apartment.result != RPC_E_CHANGED_MODE) return 0;

    ComPtr<IMMDeviceEnumerator> enumerator;
    if (FAILED(makeEnumerator(enumerator))) return 0;
    ComPtr<IAudioClient> client;
    if (FAILED(activateDefault(enumerator.Get(), client))) return 0;
    WAVEFORMATEX *mix = nullptr;
    if (FAILED(client->GetMixFormat(&mix))) return 0;
    const auto rate = mix->nSamplesPerSec;
    CoTaskMemFree(mix);
    return rate;
}

extern "C" int32_t savage_wasapi_is_unsupported_format(int32_t error) {
    return error == AUDCLNT_E_UNSUPPORTED_FORMAT;
}
