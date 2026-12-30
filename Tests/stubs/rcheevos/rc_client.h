/* SPDX-License-Identifier: MIT
 * Copyright (c) 2018 RetroAchievements.org
 * The few rc_client.h declarations the achievement list uses, from rcheevos
 * 1433173220a7eaede6a9ed7a18e94117be1821e0. Only for host tests on machines
 * without the Swift package; CI compiles the same tests with the real header. */
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <time.h>
#define RC_CCONV
#ifdef __cplusplus
extern "C" {
#endif
enum { RC_OK = 0, RC_INSUFFICIENT_BUFFER = -21 };
typedef struct rc_client_t rc_client_t;
enum { RC_CLIENT_ACHIEVEMENT_STATE_ACTIVE = 1, RC_CLIENT_ACHIEVEMENT_STATE_UNLOCKED = 2 };
enum { RC_CLIENT_ACHIEVEMENT_CATEGORY_CORE = 1 };
enum {
  RC_CLIENT_ACHIEVEMENT_BUCKET_LOCKED = 1,
  RC_CLIENT_ACHIEVEMENT_BUCKET_UNLOCKED = 2,
  RC_CLIENT_ACHIEVEMENT_BUCKET_UNSUPPORTED = 3,
  RC_CLIENT_ACHIEVEMENT_BUCKET_ALMOST_THERE = 7
};
enum {
  RC_CLIENT_ACHIEVEMENT_UNLOCKED_NONE = 0,
  RC_CLIENT_ACHIEVEMENT_UNLOCKED_SOFTCORE = 1,
  RC_CLIENT_ACHIEVEMENT_UNLOCKED_HARDCORE = 2,
  RC_CLIENT_ACHIEVEMENT_UNLOCKED_BOTH = 3
};
typedef struct rc_client_achievement_t {
  const char* title;
  const char* description;
  char badge_name[8];
  char measured_progress[24];
  float measured_percent;
  uint32_t id;
  uint32_t points;
  time_t unlock_time;
  uint8_t state;
  uint8_t category;
  uint8_t bucket;
  uint8_t unlocked;
  float rarity;
  float rarity_hardcore;
  uint8_t type;
  const char* badge_url;
  const char* badge_locked_url;
} rc_client_achievement_t;
typedef struct rc_client_achievement_bucket_t {
  const rc_client_achievement_t** achievements;
  uint32_t num_achievements;
  const char* label;
  uint32_t subset_id;
  uint8_t bucket_type;
} rc_client_achievement_bucket_t;
typedef struct rc_client_achievement_list_t {
  const rc_client_achievement_bucket_t* buckets;
  uint32_t num_buckets;
} rc_client_achievement_list_t;
enum { RC_CLIENT_ACHIEVEMENT_LIST_GROUPING_LOCK_STATE = 0 };
int RC_CCONV rc_client_achievement_get_image_url(const rc_client_achievement_t* achievement, int state, char buffer[], size_t buffer_size);
rc_client_achievement_list_t* RC_CCONV rc_client_create_achievement_list(rc_client_t* client, int category, int grouping);
void RC_CCONV rc_client_destroy_achievement_list(rc_client_achievement_list_t* list);
#ifdef __cplusplus
}
#endif
