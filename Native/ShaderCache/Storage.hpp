// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "Control.hpp"
#include <filesystem>
#include <string_view>

namespace Claw::ShaderCache {
namespace fs = std::filesystem;

struct Storage {
    fs::path caches, support, documents;
    enum class Kind { Driver, Presentation, Transferable };

    static bool Owned(std::string_view name, Kind kind) {
        if (kind == Kind::Driver && (name == "vulkan_pipelines.bin" ||
                                     name == "vulkan_pipelines.bin.tmp")) return true;
        if (kind == Kind::Presentation) {
            if (!name.starts_with("presentation-")) return false;
            name.remove_prefix(13);
        }
        if (name.size() < 16 ||
            name.substr(0, 16).find_first_not_of("0123456789ABCDEFabcdef") != name.npos) return false;
        name.remove_prefix(16);
        if (kind == Kind::Presentation) return name == ".bin";
        if (kind == Kind::Driver) return name == ".warm" || name == ".warm.tmp";
        for (auto stage : {"_vs", "_fs", "_gs", "_pl"}) {
            if (name.starts_with(stage)) {
                name.remove_prefix(3);
                return name == ".vkch" || name == "_temp.vkch";
            }
        }
        return false;
    }

    // Fixed, nonrecursive directories only. Never follow cache directory
    // symlinks or remove a directory, even if it has a shader filename.
    struct Result { uint64_t bytes{}; bool ok{true}; };
    Result Scan(bool erase = false) const {
        Result result;
        auto visit = [&](fs::path root, const fs::path& subpath, Kind kind) {
            std::error_code ec;
            auto directory = [&] {
                const auto status = fs::symlink_status(root, ec);
                if (ec && ec != std::errc::no_such_file_or_directory) result.ok = false;
                return !ec && fs::is_directory(status);
            };
            if (!root.is_absolute() || !directory()) return;
            for (const auto& part : subpath) {
                root /= part;
                if (!directory()) return;
            }
            fs::directory_iterator item(root, ec), end;
            for (; !ec && item != end; item.increment(ec)) {
                const auto& path = item->path();
                if (!Owned(path.filename().string(), kind)) continue;
                std::error_code error;
                const auto status = item->symlink_status(error);
                if (error && error != std::errc::no_such_file_or_directory) result.ok = false;
                if (!fs::is_regular_file(status)) continue;
                if (erase) {
                    fs::remove(path, error);
                } else {
                    const auto size = item->file_size(error);
                    if (!error) result.bytes += size;
                }
                if (error && error != std::errc::no_such_file_or_directory) result.ok = false;
            }
            if (ec) result.ok = false;
        };
        visit(caches, {}, Kind::Driver);
        visit(caches, "ClawMetal", Kind::Presentation);
        visit(support, "ShaderCache/vulkan/transferable", Kind::Transferable);
        visit(documents, "EmulationData/shaders/vulkan/transferable", Kind::Transferable);
        return result;
    }

    bool Clear(Control& gate) const {
        return gate.Clear([&] { return Scan(true).ok; });
    }
};
} // namespace Claw::ShaderCache
