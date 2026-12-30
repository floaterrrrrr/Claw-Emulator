// test_guest_ram_state.py replaces the marker below with MemorySystem::Impl::serialize from
// core/memory.cpp and passes the real region sizes from core/memory.h.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <vector>

#include "common/common_types.h"
#include "common/lazy_zeroed_memory.h"
#include "core/guest_ram_state.h"

namespace Memory {
constexpr u32 VRAM_SIZE = CLAW_VRAM_SIZE;
constexpr u32 FCRAM_SIZE = CLAW_FCRAM_SIZE;
constexpr u32 FCRAM_N3DS_SIZE = CLAW_FCRAM_N3DS_SIZE;
constexpr u32 N3DS_EXTRA_RAM_SIZE = CLAW_N3DS_EXTRA_RAM_SIZE;
constexpr u32 DSP_RAM_SIZE = CLAW_DSP_RAM_SIZE;
} // namespace Memory

namespace Settings {
struct Flag {
    bool value{};
    bool GetValue() const {
        return value;
    }
};
struct {
    Flag is_new_3ds;
} values;
} // namespace Settings

namespace boost::serialization {
struct BinaryObject {
    void* data;
    std::size_t size;
};
inline BinaryObject make_binary_object(void* data, std::size_t size) {
    return {data, size};
}
} // namespace boost::serialization

namespace {
#define CHECK(condition)                                                                           \
    do {                                                                                           \
        if (!(condition)) {                                                                        \
            std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #condition);                      \
            std::exit(1);                                                                          \
        }                                                                                          \
    } while (0)

// boost's binary archives write a bool as one byte and a binary object as its bare bytes.
struct Saver {
    std::vector<u8> bytes;
    void Raw(const void* data, std::size_t size) {
        const u8* const first = static_cast<const u8*>(data);
        bytes.insert(bytes.end(), first, first + size);
    }
    template <typename T>
    Saver& operator&(T&& value) {
        if constexpr (requires { value.data; }) {
            Raw(value.data, value.size);
        } else {
            Raw(&value, sizeof(value));
        }
        return *this;
    }
};

struct Loader {
    const std::vector<u8>& bytes;
    std::size_t position{};
    void Raw(void* data, std::size_t size) {
        if (size > bytes.size() - position) {
            throw std::runtime_error("input stream error");
        }
        std::memcpy(data, bytes.data() + position, size);
        position += size;
    }
    template <typename T>
    Loader& operator&(T&& value) {
        if constexpr (requires { value.data; }) {
            Raw(value.data, value.size);
        } else {
            Raw(&value, sizeof(value));
        }
        return *this;
    }
};

using namespace Memory;

struct Ram {
    Common::LazyZeroedMemory fcram{Memory::FCRAM_N3DS_SIZE};
    Common::LazyZeroedMemory n3ds_extra_ram{Memory::N3DS_EXTRA_RAM_SIZE};
    std::unique_ptr<u8[]> vram = std::make_unique<u8[]>(Memory::VRAM_SIZE);
    std::unique_ptr<u8[]> dsp_ram = std::make_unique<u8[]>(Memory::DSP_RAM_SIZE);
    // Stand-ins for the objects that follow the RAM blocks. Wrong stream alignment changes them.
    u32 cache_marker{}, page_table_list{}, current_page_table{}, fcram_mem{}, vram_mem{},
        n3ds_extra_ram_mem{}, dsp_mem{}, plugin_fb_address{};

    using Impl = Ram;
#include "guest_ram_state_method.inc"
};

u8 Pattern(std::size_t index, u32 seed) {
    return static_cast<u8>((index * 2654435761u + seed) >> 11);
}

void Fill(u8* data, std::size_t size, u32 seed) {
    for (std::size_t i = 0; i < size; ++i) {
        data[i] = Pattern(i, seed);
    }
}

bool Matches(const u8* data, std::size_t size, u32 seed) {
    for (std::size_t i = 0; i < size; ++i) {
        if (data[i] != Pattern(i, seed)) {
            return false;
        }
    }
    return true;
}

bool IsZero(const u8* data, std::size_t size) {
    return size == 0 || (data[0] == 0 && std::memcmp(data, data + 1, size - 1) == 0);
}

void AppendPattern(std::vector<u8>& bytes, std::size_t size, u32 seed) {
    const std::size_t start = bytes.size();
    bytes.resize(start + size);
    Fill(bytes.data() + start, size, seed);
}

constexpr u32 kTail[8] = {0x11111111, 0x22222222, 0x33333333, 0x44444444,
                          0x55555555, 0x66666666, 0x77777777, 0x88888888};

// Written out by hand from Claw 1.3.0 (64b7fe7), so a change to the format cannot change both sides.
std::vector<u8> State130(bool new_3ds) {
    std::vector<u8> bytes{static_cast<u8>(new_3ds)};
    AppendPattern(bytes, 0x600000, 1);
    AppendPattern(bytes, new_3ds ? 0x10000000 : 0x08000000, 2);
    AppendPattern(bytes, new_3ds ? 0x400000 : 0, 3);
    AppendPattern(bytes, 0x80000, 4);
    const std::size_t start = bytes.size();
    bytes.resize(start + sizeof(kTail));
    std::memcpy(bytes.data() + start, kTail, sizeof(kTail));
    return bytes;
}

void CheckTail(const Ram& ram) {
    CHECK(Matches(ram.dsp_ram.get(), DSP_RAM_SIZE, 4));
    CHECK(ram.cache_marker == kTail[0] && ram.page_table_list == kTail[1]);
    CHECK(ram.current_page_table == kTail[2] && ram.fcram_mem == kTail[3]);
    CHECK(ram.vram_mem == kTail[4] && ram.n3ds_extra_ram_mem == kTail[5]);
    CHECK(ram.dsp_mem == kTail[6] && ram.plugin_fb_address == kTail[7]);
}

std::vector<u8> Save(Ram& ram) {
    Saver saver;
    ram.serialize(saver, 0);
    return std::move(saver.bytes);
}

void Load(Ram& ram, const std::vector<u8>& state) {
    Loader loader{state};
    ram.serialize(loader, 0);
    CHECK(loader.position == state.size());
}

void TestSameConsole(bool new_3ds) {
    Settings::values.is_new_3ds.value = new_3ds;
    const std::size_t fcram_size = new_3ds ? FCRAM_N3DS_SIZE : FCRAM_SIZE;
    const auto state = State130(new_3ds);
    Ram ram;
    CHECK(IsZero(ram.fcram.get(), FCRAM_N3DS_SIZE));
    CHECK(IsZero(ram.n3ds_extra_ram.get(), N3DS_EXTRA_RAM_SIZE));
    Load(ram, state);
    CHECK(Matches(ram.vram.get(), VRAM_SIZE, 1));
    CHECK(Matches(ram.fcram.get(), fcram_size, 2));
    CHECK(IsZero(ram.fcram.get() + fcram_size, FCRAM_N3DS_SIZE - fcram_size));
    CheckTail(ram);
    // The bytes are the same as those 1.3.0 wrote, so 1.3.0 can load new states too.
    CHECK(Save(ram) == state);
}

void TestNew3dsStateOnOld3ds() {
    Settings::values.is_new_3ds.value = false;
    Ram ram;
    Load(ram, State130(true));
    CHECK(Matches(ram.vram.get(), VRAM_SIZE, 1));
    CHECK(Matches(ram.fcram.get(), FCRAM_SIZE, 2));
    CHECK(IsZero(ram.fcram.get() + FCRAM_SIZE, FCRAM_N3DS_SIZE - FCRAM_SIZE));
    CHECK(IsZero(ram.n3ds_extra_ram.get(), N3DS_EXTRA_RAM_SIZE));
    CheckTail(ram);
}

void TestOld3dsStateOnNew3ds() {
    Settings::values.is_new_3ds.value = true;
    Ram ram;
    Load(ram, State130(false));
    CHECK(Matches(ram.fcram.get(), FCRAM_SIZE, 2));
    CHECK(IsZero(ram.fcram.get() + FCRAM_SIZE, FCRAM_N3DS_SIZE - FCRAM_SIZE));
    CheckTail(ram);
}

void TestTruncatedState() {
    Settings::values.is_new_3ds.value = false;
    // Cut inside the part that is dropped: the error must still be reported.
    auto state = State130(true);
    state.resize(1 + VRAM_SIZE + FCRAM_SIZE + 12345);
    Ram ram;
    bool threw = false;
    try {
        Loader loader{state};
        ram.serialize(loader, 0);
    } catch (const std::runtime_error&) {
        threw = true;
    }
    CHECK(threw);
}
} // namespace

int main() {
    TestSameConsole(false);
    TestSameConsole(true);
    TestNew3dsStateOnOld3ds();
    TestOld3dsStateOnNew3ds();
    TestTruncatedState();
    std::puts("PASS: 1.3.0 save-state RAM layout, New 3DS states on Old 3DS, and truncated states");
}
