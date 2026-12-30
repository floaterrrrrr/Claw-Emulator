// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "CacheIdentity.hpp"
#include <algorithm>
#include <array>
#include <cstdio>
#include <string>
#include <vector>

namespace Claw::ShaderCache {

// Only the render thread updates the model. A snapshot contains no code,
// handles or game data. Keys must resolve to validated pipelines in this title.
class Predictions {
public:
    static constexpr unsigned Capacity = 2048;
    static constexpr unsigned BootCount = 16;

    struct Record {
        uint64_t key{}, successor{};
        uint32_t uses{}, first{}, votes{}, reserved{};
    };
    struct Header {
        uint64_t magic{}, title{}, version{}, checksum{};
    };
    static_assert(sizeof(Header) == 32 && sizeof(Record) == 32);
    static constexpr uint64_t Magic = 0x434c415750530001ULL;
    static constexpr auto MaxBytes = sizeof(Header) + Capacity * sizeof(Record);

    Predictions(const Predictions&) = delete;
    Predictions& operator=(const Predictions&) = delete;
    Predictions(uint64_t title, uint64_t version) : title{title}, version{version} {}

    // Fixed storage, no file access, allocations or locks on a bind. The
    // steady-state path for consecutive draws is a single counter update.
    void Observe(uint64_t key) {
        if (!key) return;
        if (last && last->key == key) {
            dirty = true;
            Increment(last->uses);
            return;
        }
        Record* current = Lookup(key);
        if (!current) { last = nullptr; return; }
        if (last) {
            // Weighted majority candidate for the next distinct render state.
            if (!last->votes) last->successor = key;
            if (last->successor == key) Increment(last->votes);
            else --last->votes;
        }
        if (!current->first) {
            current->first = ++order;
            // Look ahead in the last session's first-use sequence too. A
            // doorway/battle pipeline may be rare and have no majority edge.
            const size_t index = current - records.data();
            if (index < lookahead.size() && lookahead[index]) upcoming = lookahead[index];
        }
        Increment(current->uses);
        if (current->votes >= 2) hint = current->successor;
        last = current;
        dirty = true;
    }

    // Try one predicted transition before resuming first-scene/frequency order.
    // Stale or already-built keys are skipped in bounded batches by the caller.
    uint64_t Next(bool allowRanked = true) {
        if (hint) {
            const auto key = hint;
            hint = 0;
            return key;
        }
        if (upcoming) {
            const auto key = upcoming;
            upcoming = 0;
            return key;
        }
        return allowRanked && cursor < ranked.size() ? ranked[cursor++] : 0;
    }

    std::vector<uint8_t> Snapshot() const {
        std::vector<uint8_t> bytes(sizeof(Header) + count * sizeof(Record));
        std::memcpy(bytes.data() + sizeof(Header), records.data(), count * sizeof(Record));
        const Header header{Magic, title, version,
            Digest(std::span<const uint8_t>(bytes).subspan(sizeof(Header)))};
        std::memcpy(bytes.data(), &header, sizeof(header));
        return bytes;
    }

    // Load only into an empty model. Reject the complete file on any error.
    bool Restore(std::span<const uint8_t> bytes) {
        if (count || bytes.size() <= sizeof(Header) || bytes.size() > MaxBytes ||
            (bytes.size() - sizeof(Header)) % sizeof(Record)) return false;
        Header header{};
        std::memcpy(&header, bytes.data(), sizeof(header));
        bytes = bytes.subspan(sizeof(header));
        if (header.magic != Magic || header.title != title || header.version != version ||
            header.checksum != Digest(bytes)) return false;
        std::vector<Record> sorted(bytes.size() / sizeof(Record));
        std::memcpy(sorted.data(), bytes.data(), bytes.size());
        std::sort(sorted.begin(), sorted.end(), [](const Record& a, const Record& b) {
            return a.key < b.key;
        });
        std::vector<uint64_t> sequence(Capacity + 1);
        uint64_t prior = 0;
        for (const Record& r : sorted) {
            if (r.key == prior || !r.uses || r.first > Capacity || r.reserved ||
                (r.votes && (!r.successor || r.key == r.successor))) return false;
            if (r.first) {
                if (sequence[r.first]) return false;
                sequence[r.first] = r.key;
            }
            prior = r.key;
        }
        std::sort(sorted.begin(), sorted.end(), [](const Record& a, const Record& b) {
            const auto rank = [](const Record& r) {
                return r.first && r.first <= BootCount ? r.first : BootCount + 1;
            };
            if (rank(a) != rank(b)) return rank(a) < rank(b);
            if (a.uses != b.uses) return a.uses > b.uses;
            return a.key < b.key;
        });
        // Leave room for unseen states even after a long playthrough.
        if (sorted.size() > Capacity * 3 / 4) sorted.resize(Capacity * 3 / 4);
        ranked.reserve(sorted.size());
        lookahead.reserve(sorted.size());
        for (auto r : sorted) {
            ranked.push_back(r.key);
            constexpr unsigned distance = 4;
            lookahead.push_back(r.first && r.first + distance <= Capacity
                                    ? sequence[r.first + distance] : 0);
            // Decay old popularity and learn this run's actual startup order.
            r.uses = r.uses / 2 + r.uses % 2;
            r.votes = r.votes / 2 + r.votes % 2;
            r.first = 0;
            *Lookup(r.key) = r;
        }
        return true;
    }

    bool Load(const std::string& path) {
        std::vector<uint8_t> bytes(MaxBytes + 1);
        auto* file = std::fopen(path.c_str(), "rb");
        if (!file) return false;
        const auto size = std::fread(bytes.data(), 1, bytes.size(), file);
        const bool complete = std::feof(file) && !std::ferror(file);
        std::fclose(file);
        return complete && Restore({bytes.data(), size});
    }

    bool Dirty() const { return dirty; }
    // Called only while the owner is quiescent (background snapshot or
    // teardown). A failed write leaves the last complete file untouched.
    bool Save(const std::string& path) {
        if (!dirty) return true;
        const auto bytes = Snapshot();
        const auto temp = path + ".tmp";
        auto* file = std::fopen(temp.c_str(), "wb");
        if (!file) return false;
        const bool written = std::fwrite(bytes.data(), 1, bytes.size(), file) == bytes.size();
        if (std::fclose(file) || !written || std::rename(temp.c_str(), path.c_str())) {
            std::remove(temp.c_str());
            return false;
        }
        dirty = false;
        return true;
    }

private:
    static void Increment(uint32_t& value) {
        if (value < UINT32_MAX) ++value;
    }

    Record* Lookup(uint64_t key) {
        auto index = key % slots.size();
        while (slots[index]) {
            auto& r = records[slots[index] - 1];
            if (r.key == key) return &r;
            index = (index + 1) % slots.size();
        }
        if (count == Capacity) return nullptr;
        records[count].key = key;
        slots[index] = ++count;
        return &records[count - 1];
    }

    const uint64_t title, version;
    std::array<Record, Capacity> records{};
    std::array<uint16_t, Capacity * 2> slots{};
    std::vector<uint64_t> ranked, lookahead;
    Record* last{};
    unsigned count{}, cursor{}, order{};
    uint64_t hint{}, upcoming{};
    bool dirty{};
};

// One speculative job at a time on the existing serial MoltenVK worker.
// A driver call cannot be preempted, so charge overruns against future frames.
class WarmBudget {
public:
    bool Allow(bool boot, bool pressure, bool idle) {
        if (pressure) cooldown = std::max(cooldown, 30u);
        if (cooldown) { quiet = 0; --cooldown; return false; }
        if (!idle || issued >= 128) { quiet = 0; return false; }
        if (boot) return issued == 0;
        const unsigned limit = issued < Predictions::BootCount ? 3u : 8u;
        quiet = std::min(quiet + 1, limit);
        return quiet == limit;
    }
    // Reserve the last 32 slots for in-session transitions, so the startup
    // ranking cannot exhaust the whole budget before later scenes.
    bool AllowRanked() const { return issued < 96; }
    void Issued() { ++issued; quiet = 0; }
    void Completed(double milliseconds) {
        if (milliseconds > 8) cooldown = 120;
        else if (milliseconds > 3) cooldown = std::max(cooldown, 30u);
    }
private:
    unsigned quiet{}, issued{}, cooldown{};
};
} // namespace Claw::ShaderCache
