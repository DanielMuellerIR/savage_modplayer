#pragma once

#include <algorithm>
#include <cstdint>
#include <memory>
#include <new>

// Gehört zur Quelle und überlebt das Schließen des Geräts. Speicher wächst
// ausschließlich beim Öffnen, niemals zwischen GetBuffer und ReleaseBuffer.
class PendingAudio {
public:
    bool prepare(uint32_t capacity, uint16_t channels) {
        const auto size = static_cast<size_t>(capacity) * channels;
        if (size <= allocated) return true;
        std::unique_ptr<float[]> next(new (std::nothrow) float[size]);
        if (!next) return false;
        if (count) std::copy_n(samples.get(), static_cast<size_t>(offset + count) * channels, next.get());
        samples = std::move(next);
        allocated = size;
        return true;
    }

    uint32_t request(uint32_t available) const {
        return count ? std::min(count, available) : available;
    }

    template<typename Render>
    uint32_t fill(float *packet, uint32_t frames, uint16_t channels, Render render) {
        if (!count && !last) {
            offset = 0;
            count = render(samples.get(), frames);
            last = count < frames;
        }
        const auto written = std::min(count, frames);
        const auto values = static_cast<size_t>(written) * channels;
        std::copy_n(samples.get() + static_cast<size_t>(offset) * channels, values, packet);
        std::fill(packet + values, packet + static_cast<size_t>(frames) * channels, 0.f);
        return written;
    }

    bool accepted(uint32_t frames) {
        offset += frames;
        count -= frames;
        return last && !count;
    }

private:
    std::unique_ptr<float[]> samples;
    size_t allocated = 0;
    uint32_t offset = 0, count = 0;
    bool last = false;
};
