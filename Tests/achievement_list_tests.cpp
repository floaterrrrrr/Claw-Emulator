// SPDX-License-Identifier: GPL-3.0-or-later
// Runs the bridge's list mapping against a fake rc_client.
#include "AchievementList.hpp"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#define CHECK(condition) \
    do { \
        if (!(condition)) { std::fprintf(stderr, "line %d: %s\n", __LINE__, #condition); std::exit(1); } \
    } while (0)

namespace {
std::vector<rc_client_achievement_bucket_t> g_buckets;
rc_client_achievement_list_t g_list{};
bool g_available = true;
int g_created = 0, g_destroyed = 0, g_category = 0, g_grouping = -1;
int g_urlResult = RC_OK;

rc_client_achievement_t Make(uint32_t id, const char* title, uint32_t points, uint8_t bucket, uint8_t unlocked) {
    rc_client_achievement_t ach{};
    ach.id = id;
    ach.title = title;
    ach.description = "Do it.";
    ach.points = points;
    ach.bucket = bucket;
    ach.unlocked = unlocked;
    ach.category = RC_CLIENT_ACHIEVEMENT_CATEGORY_CORE;
    std::snprintf(ach.badge_name, sizeof(ach.badge_name), "%05u", static_cast<unsigned>(id % 100000));
    return ach;
}
} // namespace

extern "C" {
rc_client_achievement_list_t* RC_CCONV rc_client_create_achievement_list(rc_client_t*, int category, int grouping) {
    g_category = category;
    g_grouping = grouping;
    if (!g_available) return nullptr;
    ++g_created;
    g_list.buckets = g_buckets.data();
    g_list.num_buckets = static_cast<uint32_t>(g_buckets.size());
    return &g_list;
}
void RC_CCONV rc_client_destroy_achievement_list(rc_client_achievement_list_t* list) {
    CHECK(list == &g_list);
    ++g_destroyed;
}
int RC_CCONV rc_client_achievement_get_image_url(const rc_client_achievement_t* ach, int state,
                                                 char buffer[], size_t size) {
    // rcheevos can leave a cut-off URL behind when it reports an error.
    std::snprintf(buffer, size, "https://badges.test/%s%s.png", ach->badge_name,
                  state == RC_CLIENT_ACHIEVEMENT_STATE_UNLOCKED ? "" : "_lock");
    return g_urlResult;
}
}

struct Copy {
    ClawRAAchievement item;
    std::string title, description, badge, progress;
};

static std::vector<Copy> Read(bool hardcore) {
    std::vector<Copy> out;
    const bool ok = claw::achievements::ForEach(nullptr, hardcore, [&](const ClawRAAchievement& item) {
        out.push_back({item, item.title, item.description, item.badgeURL, item.measuredProgress});
    });
    CHECK(ok);
    return out;
}

int main() {
    auto plain = Make(1, "Plain", 5, RC_CLIENT_ACHIEVEMENT_BUCKET_LOCKED, RC_CLIENT_ACHIEVEMENT_UNLOCKED_NONE);
    auto measured = Make(2, "Collector", 10, RC_CLIENT_ACHIEVEMENT_BUCKET_ALMOST_THERE, RC_CLIENT_ACHIEVEMENT_UNLOCKED_NONE);
    std::strcpy(measured.measured_progress, "40/50");
    measured.measured_percent = 80.0f;
    auto softcore = Make(3, "Soft", 25, RC_CLIENT_ACHIEVEMENT_BUCKET_UNLOCKED, RC_CLIENT_ACHIEVEMENT_UNLOCKED_SOFTCORE);
    softcore.unlock_time = 1700000000;
    auto hardcore = Make(4, "Hard", 50, RC_CLIENT_ACHIEVEMENT_BUCKET_UNLOCKED, RC_CLIENT_ACHIEVEMENT_UNLOCKED_BOTH);
    auto warning = Make(101000001, "Warning: Unknown Emulator", 0, RC_CLIENT_ACHIEVEMENT_BUCKET_LOCKED, 0);
    auto unsupported = Make(6, "Cannot run", 5, RC_CLIENT_ACHIEVEMENT_BUCKET_UNSUPPORTED, 0);
    auto untitled = Make(7, nullptr, 1, RC_CLIENT_ACHIEVEMENT_BUCKET_LOCKED, 0);
    untitled.description = nullptr;

    const rc_client_achievement_t* locked[] = {&warning, &plain, nullptr, &measured, &untitled};
    const rc_client_achievement_t* unlocked[] = {&softcore, &hardcore};
    const rc_client_achievement_t* broken[] = {&unsupported};
    g_buckets.resize(3);
    g_buckets[0].achievements = locked;
    g_buckets[0].num_achievements = 5;
    g_buckets[1].achievements = unlocked;
    g_buckets[1].num_achievements = 2;
    g_buckets[2].achievements = broken;
    g_buckets[2].num_achievements = 1;

    auto items = Read(false);
    CHECK(g_category == RC_CLIENT_ACHIEVEMENT_CATEGORY_CORE);
    CHECK(g_grouping == RC_CLIENT_ACHIEVEMENT_LIST_GROUPING_LOCK_STATE);
    CHECK(items.size() == 5); // no warning, unsupported or null entries
    CHECK(items[0].item.achievementID == 1 && items[0].title == "Plain" && items[0].description == "Do it.");
    CHECK(items[0].item.points == 5 && items[0].item.unlockState == ClawRAUnlockStateLocked && !items[0].item.earned);
    CHECK(items[0].progress.empty());
    CHECK(items[0].badge == "https://badges.test/00001.png"); // the colour badge, even while locked
    CHECK(items[1].progress == "40/50" && items[1].item.measuredPercent == 80.0f);
    CHECK(items[1].item.bucket == RC_CLIENT_ACHIEVEMENT_BUCKET_ALMOST_THERE);
    CHECK(items[1].item.category == RC_CLIENT_ACHIEVEMENT_CATEGORY_CORE);
    CHECK(items[2].item.achievementID == 7 && items[2].title.empty() && items[2].description.empty());
    CHECK(items[3].item.unlockState == ClawRAUnlockStateSoftcore && items[3].item.earned);
    CHECK(items[3].item.unlockTime == 1700000000);
    CHECK(items[4].item.unlockState == ClawRAUnlockStateHardcore && items[4].item.earned);

    // A Softcore unlock does not count in a Hardcore session.
    items = Read(true);
    CHECK(items[3].item.unlockState == ClawRAUnlockStateSoftcore && !items[3].item.earned);
    CHECK(items[4].item.earned);

    // Bonus sets are left out, as they are from the game summary.
    auto bonus = Make(8, "Bonus", 5, RC_CLIENT_ACHIEVEMENT_BUCKET_LOCKED, 0);
    auto bonusUnlocked = Make(9, "Bonus done", 5, RC_CLIENT_ACHIEVEMENT_BUCKET_UNLOCKED, RC_CLIENT_ACHIEVEMENT_UNLOCKED_BOTH);
    const rc_client_achievement_t* bonusLockedList[] = {&bonus};
    const rc_client_achievement_t* bonusUnlockedList[] = {&bonusUnlocked};
    const auto singleSet = g_buckets;
    for (auto& bucket : g_buckets) bucket.subset_id = 500;
    rc_client_achievement_bucket_t extra{};
    extra.subset_id = 501;
    extra.num_achievements = 1;
    extra.achievements = bonusLockedList;
    g_buckets.push_back(extra);
    extra.achievements = bonusUnlockedList;
    g_buckets.push_back(extra);
    items = Read(false);
    CHECK(items.size() == 5);
    for (const auto& entry : items) CHECK(entry.item.achievementID < 8);
    g_buckets = singleSet;

    // A failed URL is empty, never cut off.
    g_urlResult = -1;
    CHECK(Read(false)[0].badge.empty());
    g_urlResult = RC_OK;

    // Every list is freed, also when a visitor throws, and none when there is no list.
    try {
        claw::achievements::ForEach(nullptr, false, [](const ClawRAAchievement&) { throw 1; });
        CHECK(false);
    } catch (int) {}
    CHECK(g_created == 5 && g_destroyed == g_created);
    g_available = false;
    CHECK(!claw::achievements::ForEach(nullptr, false, [](const ClawRAAchievement&) { CHECK(false); }));
    CHECK(g_destroyed == 5);

    std::puts("Achievement list mapping tests passed.");
}
