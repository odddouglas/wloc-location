#pragma once

#include <stdbool.h>

typedef enum {
    WLOC_SRC_UNKNOWN = 0,
    WLOC_SRC_APPLE,
    WLOC_SRC_AMAP,
    WLOC_SRC_GOOGLE,
    WLOC_SRC_BAIDU,
    WLOC_SRC_TEXT
} wloc_coord_src_t;

typedef struct {
    double lat;
    double lon;
    wloc_coord_src_t src;
    char name[256];
} wloc_coord_hit_t;

bool wloc_in_range(double lat, double lon);
void wloc_wgs84_to_gcj02(double lat, double lon, double *out_lat, double *out_lon);
void wloc_gcj02_to_wgs84(double lat, double lon, double *out_lat, double *out_lon);
bool wloc_bd09mc_to_bd09(double x, double y, double *out_lat, double *out_lon);
void wloc_bd09_to_gcj02(double lat, double lon, double *out_lat, double *out_lon);
bool wloc_uses_wgs84_locally(double lat, double lon, wloc_coord_src_t src);
void wloc_to_wgs84(double lat, double lon, wloc_coord_src_t src, double *out_lat, double *out_lon);
bool wloc_extract_from_string(const char *str, bool allow_bare, wloc_coord_hit_t *out);
bool wloc_extract_baidu_from_body(const char *body, wloc_coord_hit_t *out);
