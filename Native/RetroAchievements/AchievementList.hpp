// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "../ClawCore.h"
#include <rc_client.h>
#include <cstddef>
#include <cstdint>
#include <memory>

// Turns the rc_client list into the values the app shows. Kept apart from the
// Objective-C++ bridge so it can be tested on the build machine.
namespace claw::achievements {

// Warnings ("Unknown Emulator", "Unsupported Game Version") arrive as
// achievements with reserved IDs; unsupported ones cannot be earned.
inline bool IsNotice(const rc_client_achievement_t& ach) {
    constexpr uint32_t kFirstPseudoID = 101000000;
    return ach.id >= kFirstPseudoID || ach.bucket == RC_CLIENT_ACHIEVEMENT_BUCKET_UNSUPPORTED;
}

inline ClawRAUnlockState UnlockState(const rc_client_achievement_t& ach) {
    if (ach.unlocked & RC_CLIENT_ACHIEVEMENT_UNLOCKED_HARDCORE) return ClawRAUnlockStateHardcore;
    if (ach.unlocked & RC_CLIENT_ACHIEVEMENT_UNLOCKED_SOFTCORE) return ClawRAUnlockStateSoftcore;
    return ClawRAUnlockStateLocked;
}

// The strings belong to the client, and the badge URL to `badgeURL`, so the
// result is only good until the visitor returns.
inline ClawRAAchievement Describe(const rc_client_achievement_t& ach, bool hardcoreSession,
                                  char* badgeURL, size_t badgeURLSize) {
    ClawRAAchievement item{};
    item.achievementID = ach.id;
    item.title = ach.title ? ach.title : "";
    item.description = ach.description ? ach.description : "";
    item.points = ach.points;
    item.unlockState = UnlockState(ach);
    // A Softcore unlock can still be earned again in Hardcore, and the summary
    // counts it as locked there.
    item.earned = hardcoreSession ? item.unlockState == ClawRAUnlockStateHardcore
                                  : item.unlockState != ClawRAUnlockStateLocked;
    item.category = ach.category;
    item.bucket = ach.bucket;
    item.measuredPercent = ach.measured_percent;
    item.measuredProgress = ach.measured_progress;
    item.unlockTime = static_cast<int64_t>(ach.unlock_time);
    // Always the colour badge: the app dims it while locked, so one download
    // serves the list and the unlock banner.
    if (badgeURLSize) badgeURL[0] = '\0';
    if (rc_client_achievement_get_image_url(&ach, RC_CLIENT_ACHIEVEMENT_STATE_UNLOCKED,
                                            badgeURL, badgeURLSize) != RC_OK && badgeURLSize) {
        badgeURL[0] = '\0';
    }
    item.badgeURL = badgeURL;
    return item;
}

// Visits every earnable achievement of the game's main set, in its own order.
// A game can also have bonus sets. rc_client lists the main set first and only
// counts that one in the game summary, so the list leaves the others out too.
// Buckets carry no set ID when there is a single set.
template <typename Visitor>
bool ForEach(rc_client_t* client, bool hardcoreSession, Visitor&& visit) {
    const std::unique_ptr<rc_client_achievement_list_t, void (*)(rc_client_achievement_list_t*)> list(
        rc_client_create_achievement_list(client, RC_CLIENT_ACHIEVEMENT_CATEGORY_CORE,
                                          RC_CLIENT_ACHIEVEMENT_LIST_GROUPING_LOCK_STATE),
        [](rc_client_achievement_list_t* owned) { rc_client_destroy_achievement_list(owned); });
    if (!list) return false;
    char badgeURL[512];
    uint32_t mainSet = 0;
    for (uint32_t i = 0; i < list->num_buckets; ++i) {
        const rc_client_achievement_bucket_t& bucket = list->buckets[i];
        if (!mainSet) mainSet = bucket.subset_id;
        if (bucket.subset_id != mainSet) continue;
        for (uint32_t j = 0; j < bucket.num_achievements; ++j) {
            const rc_client_achievement_t* ach = bucket.achievements[j];
            if (!ach || IsNotice(*ach)) continue;
            const ClawRAAchievement item = Describe(*ach, hardcoreSession, badgeURL, sizeof(badgeURL));
            visit(item);
        }
    }
    return true;
}

} // namespace claw::achievements
