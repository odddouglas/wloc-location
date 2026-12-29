#include "coords.h"
#include <ctype.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static const double GCJ_A = 6378245.0;
static const double GCJ_EE = 0.00669342162296594323;
static const double X_PI = (3.14159265358979323846 * 3000.0) / 180.0;

static const double MCBAND[6] = {
    12890594.86, 8362377.87, 5591021.0, 3481989.83, 1678043.12, 0.0
};

static const double MC2LL[6][10] = {
    {1.410526172116255e-8, 8.98305509648872e-6, -1.9939833816331, 200.9824383106796, -187.2403703815547, 91.6087516669843, -23.38765649603339, 2.57121317296198, -0.03801003308653, 1.73379812e7},
    {-7.435856389565537e-9, 8.983055097726239e-6, -0.78625201886289, 96.32687599759846, -1.85204757529826, -59.36935905485877, 47.40033549296737, -16.50741931063887, 2.28786674699375, 1.026014486e7},
    {-3.030883460898826e-8, 8.98305509983578e-6, 0.30071316287616, 59.74293618442277, 7.357984074871, -25.38371002664745, 13.45380521110908, -3.29883767235584, 0.32710905363475, 6.85681737e6},
    {-1.981981304930552e-8, 8.983055099779535e-6, 0.03278182852591, 40.31678527705744, 0.65659298677277, -4.44255534477492, 0.85341911805263, 0.12923347998204, -0.04625736007561, 4.48277706e6},
    {3.09191371068437e-9, 8.983055096812155e-6, 6.995724062e-5, 23.10934304144901, -0.00023663490511, -0.6321817810242, -0.00663494467273, 0.03430082397953, -0.00466043876332, 2.5551644e6},
    {2.890871144776878e-9, 8.983055095805407e-6, -3.068298e-8, 7.47137025468032, -3.53937994e-6, -0.02145144861037, -1.234426596e-5, 0.00010322952773, -3.23890364e-6, 8.260885e5},
};

static const double HK_POLY[11][2] = {
    {113.8, 22.1},
    {113.8, 22.43},
    {113.9, 22.455},
    {113.98, 22.487},
    {114.05, 22.507},
    {114.11, 22.527},
    {114.17, 22.543},
    {114.24, 22.552},
    {114.32, 22.545},
    {114.5, 22.45},
    {114.5, 22.1},
};

bool wloc_in_range(double lat, double lon) {
    return isfinite(lat) && isfinite(lon) && fabs(lat) <= 90.0 && fabs(lon) <= 180.0;
}

static bool gcj_out_of_china(double lng, double la) {
    return lng < 72.004 || lng > 137.8347 || la < 0.8293 || la > 55.8271;
}

static double gcj_delta_lat(double x, double y) {
    double r = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(fabs(x));
    r += ((20.0 * sin(6.0 * x * M_PI) + 20.0 * sin(2.0 * x * M_PI)) * 2.0) / 3.0;
    r += ((20.0 * sin(y * M_PI) + 40.0 * sin((y / 3.0) * M_PI)) * 2.0) / 3.0;
    r += ((160.0 * sin((y / 12.0) * M_PI) + 320.0 * sin((y * M_PI) / 30.0)) * 2.0) / 3.0;
    return r;
}

static double gcj_delta_lon(double x, double y) {
    double r = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(fabs(x));
    r += ((20.0 * sin(6.0 * x * M_PI) + 20.0 * sin(2.0 * x * M_PI)) * 2.0) / 3.0;
    r += ((20.0 * sin(x * M_PI) + 40.0 * sin((x / 3.0) * M_PI)) * 2.0) / 3.0;
    r += ((150.0 * sin((x / 12.0) * M_PI) + 300.0 * sin((x / 30.0) * M_PI)) * 2.0) / 3.0;
    return r;
}

void wloc_wgs84_to_gcj02(double lat, double lon, double *out_lat, double *out_lon) {
    if (gcj_out_of_china(lon, lat)) {
        *out_lat = lat;
        *out_lon = lon;
        return;
    }
    double d_lat = gcj_delta_lat(lon - 105.0, lat - 35.0);
    double d_lon = gcj_delta_lon(lon - 105.0, lat - 35.0);
    double rad_lat = (lat / 180.0) * M_PI;
    double magic = sin(rad_lat);
    magic = 1.0 - GCJ_EE * magic * magic;
    double sqrt_magic = sqrt(magic);
    d_lat = (d_lat * 180.0) / (((GCJ_A * (1.0 - GCJ_EE)) / (magic * sqrt_magic)) * M_PI);
    d_lon = (d_lon * 180.0) / ((GCJ_A / sqrt_magic) * cos(rad_lat) * M_PI);
    *out_lat = lat + d_lat;
    *out_lon = lon + d_lon;
}

void wloc_gcj02_to_wgs84(double lat, double lon, double *out_lat, double *out_lon) {
    if (gcj_out_of_china(lon, lat)) {
        *out_lat = lat;
        *out_lon = lon;
        return;
    }
    double wgs_lat = lat;
    double wgs_lon = lon;
    for (int i = 0; i < 6; i++) {
        double g_lat = 0.0, g_lon = 0.0;
        wloc_wgs84_to_gcj02(wgs_lat, wgs_lon, &g_lat, &g_lon);
        double err_lat = g_lat - lat;
        double err_lon = g_lon - lon;
        if (fabs(err_lat) < 1e-9 && fabs(err_lon) < 1e-9) break;
        wgs_lat -= err_lat;
        wgs_lon -= err_lon;
    }
    *out_lat = wgs_lat;
    *out_lon = wgs_lon;
}

bool wloc_bd09mc_to_bd09(double x, double y, double *out_lat, double *out_lon) {
    double ax = fabs(x);
    double ay = fabs(y);
    const double *f = NULL;
    for (int i = 0; i < 6; i++) {
        if (ay >= MCBAND[i]) {
            f = MC2LL[i];
            break;
        }
    }
    if (!f) return false;
    double c = ay / f[9];
    double c2 = c * c;
    double c3 = c2 * c;
    double c4 = c3 * c;
    double c5 = c4 * c;
    double c6 = c5 * c;
    double lon = f[0] + f[1] * ax;
    double lat = f[2] + f[3] * c + f[4] * c2 + f[5] * c3 + f[6] * c4 + f[7] * c5 + f[8] * c6;
    if (x < 0.0) lon = -lon;
    if (y < 0.0) lat = -lat;
    *out_lat = lat;
    *out_lon = lon;
    return wloc_in_range(lat, lon);
}

void wloc_bd09_to_gcj02(double lat, double lon, double *out_lat, double *out_lon) {
    double x = lon - 0.0065;
    double y = lat - 0.006;
    double z = sqrt(x * x + y * y) - 0.00002 * sin(y * X_PI);
    double t = atan2(y, x) - 0.000003 * cos(x * X_PI);
    *out_lat = z * sin(t);
    *out_lon = z * cos(t);
}

static bool point_in_hk(double lat, double lon) {
    bool inside = false;
    for (int i = 0, j = 10; i < 11; j = i++) {
        double xi = HK_POLY[i][0], yi = HK_POLY[i][1];
        double xj = HK_POLY[j][0], yj = HK_POLY[j][1];
        if (((yi > lat) != (yj > lat)) &&
            (lon < ((xj - xi) * (lat - yi)) / (yj - yi) + xi)) {
            inside = !inside;
        }
    }
    return inside;
}

static bool in_macau(double lat, double lon) {
    return lat >= 22.1 && lat <= 22.215 && lon >= 113.525 && lon <= 113.605;
}

static bool in_taiwan(double lat, double lon) {
    return lat >= 21.85 && lat <= 25.35 && lon >= 119.3 && lon <= 122.1;
}

bool wloc_uses_wgs84_locally(double lat, double lon, wloc_coord_src_t src) {
    if (src != WLOC_SRC_APPLE && src != WLOC_SRC_GOOGLE) return false;
    return in_macau(lat, lon) || in_taiwan(lat, lon) || point_in_hk(lat, lon);
}

void wloc_to_wgs84(double lat, double lon, wloc_coord_src_t src, double *out_lat, double *out_lon) {
    if (src == WLOC_SRC_BAIDU) {
        double g_lat = 0.0, g_lon = 0.0;
        wloc_bd09_to_gcj02(lat, lon, &g_lat, &g_lon);
        wloc_gcj02_to_wgs84(g_lat, g_lon, out_lat, out_lon);
        return;
    }
    if (src == WLOC_SRC_AMAP || src == WLOC_SRC_APPLE || src == WLOC_SRC_GOOGLE) {
        if (wloc_uses_wgs84_locally(lat, lon, src)) {
            *out_lat = lat;
            *out_lon = lon;
            return;
        }
        wloc_gcj02_to_wgs84(lat, lon, out_lat, out_lon);
        return;
    }
    *out_lat = lat;
    *out_lon = lon;
}

/* ---- Pure-C string helpers (no POSIX regex.h needed) ---- */

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static void safe_decode_copy(const char *src, size_t len, char *dst, size_t dst_size) {
    if (dst_size == 0) return;
    size_t i = 0, o = 0;
    while (i < len && o + 1 < dst_size) {
        char c = src[i];
        if (c == '+') {
            dst[o++] = ' ';
            i++;
        } else if (c == '%' && i + 2 < len) {
            int hi = hex_val(src[i + 1]);
            int lo = hex_val(src[i + 2]);
            if (hi >= 0 && lo >= 0) {
                dst[o++] = (char)((hi << 4) | lo);
                i += 3;
            } else {
                dst[o++] = c;
                i++;
            }
        } else {
            dst[o++] = c;
            i++;
        }
    }
    dst[o] = '\0';
}

static void trim_inplace(char *s) {
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) s[--len] = '\0';
    size_t start = 0;
    while (s[start] && isspace((unsigned char)s[start])) start++;
    if (start > 0) memmove(s, s + start, len - start + 1);
}

static const char *str_casestr(const char *hay, const char *needle) {
    size_t nlen = strlen(needle);
    if (nlen == 0) return hay;
    for (const char *p = hay; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return p;
    }
    return NULL;
}

static bool match_param_boundary(const char *start, const char *pos) {
    return pos == start || pos[-1] == '?' || pos[-1] == '&';
}

static bool parse_decimal(const char *p, int min_int, int max_int, int min_frac,
                          double *out, const char **endp) {
    const char *cur = p;
    if (*cur == '-') cur++;
    int int_digits = 0;
    while (isdigit((unsigned char)*cur)) {
        int_digits++;
        cur++;
    }
    if (int_digits < min_int || int_digits > max_int) return false;
    if (min_frac > 0) {
        if (*cur != '.') return false;
        cur++;
        int frac_digits = 0;
        while (isdigit((unsigned char)*cur)) {
            frac_digits++;
            cur++;
        }
        if (frac_digits < min_frac) return false;
    } else if (*cur == '.') {
        cur++;
        while (isdigit((unsigned char)*cur)) cur++;
    }
    char buf[64];
    size_t len = (size_t)(cur - p);
    if (len == 0 || len >= sizeof(buf)) return false;
    memcpy(buf, p, len);
    buf[len] = '\0';
    char *ep = NULL;
    double v = strtod(buf, &ep);
    if (ep != buf + len || !isfinite(v)) return false;
    *out = v;
    if (endp) *endp = cur;
    return true;
}

static bool parse_comma_sep(const char *p, const char **endp) {
    if (*p == ',') {
        *endp = p + 1;
        return true;
    }
    if (p[0] == '%' && p[1] == '2' && (p[2] == 'C' || p[2] == 'c')) {
        *endp = p + 3;
        return true;
    }
    return false;
}

static void extract_query_name(const char *str, char *out, size_t out_size) {
    out[0] = '\0';
    const char *p = str;
    while ((p = str_casestr(p, "name=")) != NULL) {
        if (match_param_boundary(str, p)) {
            const char *val = p + 5;
            size_t len = 0;
            while (val[len] && val[len] != '&' && val[len] != '#' &&
                   !isspace((unsigned char)val[len]) && val[len] != '"' && val[len] != '\'') {
                len++;
            }
            safe_decode_copy(val, len, out, out_size);
            trim_inplace(out);
            return;
        }
        p += 5;
    }
}

static void extract_google_name(const char *str, char *out, size_t out_size) {
    out[0] = '\0';
    const char *p = str_casestr(str, "/maps/place/");
    if (!p) return;
    const char *val = p + strlen("/maps/place/");
    size_t len = 0;
    while (val[len] && val[len] != '/' && val[len] != '@' && val[len] != '?' &&
           !isspace((unsigned char)val[len]) && val[len] != '"' && val[len] != '\'') {
        len++;
    }
    safe_decode_copy(val, len, out, out_size);
    trim_inplace(out);
}

static void extract_baidu_path_name(const char *str, char *out, size_t out_size) {
    out[0] = '\0';
    const char *p = strstr(str, "/poi/");
    if (!p) return;
    const char *val = p + 5;
    size_t len = 0;
    while (val[len] && val[len] != '/' && val[len] != '@' && val[len] != '?' &&
           !isspace((unsigned char)val[len]) && val[len] != '"' && val[len] != '\'') {
        len++;
    }
    safe_decode_copy(val, len, out, out_size);
    trim_inplace(out);
}

static bool match_key_lat_lon(const char *str, const char *key, double *lat, double *lon) {
    size_t klen = strlen(key);
    const char *p = str;
    while ((p = str_casestr(p, key)) != NULL) {
        if (match_param_boundary(str, p)) {
            const char *cur = p + klen;
            double a = 0.0, b = 0.0;
            const char *after_a = NULL, *after_sep = NULL, *after_b = NULL;
            if (parse_decimal(cur, 1, 3, 1, &a, &after_a) &&
                parse_comma_sep(after_a, &after_sep) &&
                parse_decimal(after_sep, 1, 3, 1, &b, &after_b)) {
                *lat = a;
                *lon = b;
                return true;
            }
        }
        p += klen;
    }
    return false;
}

static bool match_google_pin(const char *str, double *lat, double *lon) {
    const char *p = str;
    while ((p = strstr(p, "!3d")) != NULL) {
        double a = 0.0, b = 0.0;
        const char *after_a = NULL, *after_b = NULL;
        if (parse_decimal(p + 3, 1, 3, 1, &a, &after_a) &&
            strncmp(after_a, "!4d", 3) == 0 &&
            parse_decimal(after_a + 3, 1, 3, 1, &b, &after_b)) {
            *lat = a;
            *lon = b;
            return true;
        }
        p += 3;
    }
    return false;
}

static bool match_amap_p_or_q(const char *str, bool is_p, double *lat, double *lon,
                              char *name_out, size_t name_size) {
    const char *key = is_p ? "p=" : "q=";
    const char *p = str;
    while ((p = str_casestr(p, key)) != NULL) {
        if (match_param_boundary(str, p)) {
            const char *cur = p + 2;
            if (is_p) {
                /* Skip POIID up to first comma or %2C */
                while (*cur && *cur != '&' && *cur != ',' &&
                       !(cur[0] == '%' && cur[1] == '2' && (cur[2] == 'C' || cur[2] == 'c'))) {
                    cur++;
                }
                const char *after_sep0 = NULL;
                if (!parse_comma_sep(cur, &after_sep0)) {
                    p += 2;
                    continue;
                }
                cur = after_sep0;
            }
            double a = 0.0, b = 0.0;
            const char *after_a = NULL, *after_sep = NULL, *after_b = NULL;
            if (parse_decimal(cur, 1, 3, 1, &a, &after_a) &&
                parse_comma_sep(after_a, &after_sep) &&
                parse_decimal(after_sep, 1, 3, 1, &b, &after_b)) {
                *lat = a;
                *lon = b;
                name_out[0] = '\0';
                const char *after_name_sep = NULL;
                if (parse_comma_sep(after_b, &after_name_sep)) {
                    const char *nv = after_name_sep;
                    size_t nlen = 0;
                    while (nv[nlen] && nv[nlen] != '&' && nv[nlen] != ',' &&
                           !(nv[nlen] == '%' && nv[nlen + 1] == '2' &&
                             (nv[nlen + 2] == 'C' || nv[nlen + 2] == 'c'))) {
                        nlen++;
                    }
                    safe_decode_copy(nv, nlen, name_out, name_size);
                    trim_inplace(name_out);
                }
                return true;
            }
        }
        p += 2;
    }
    return false;
}

static bool match_baidu_url_mc(const char *str, double *lat, double *lon) {
    const char *p = str;
    while ((p = str_casestr(p, "baidu.com/")) != NULL) {
        const char *at = p + 10;
        while (*at && !isspace((unsigned char)*at) && *at != '"' && *at != '\'') {
            if (*at == '@') {
                double x = 0.0, y = 0.0;
                const char *after_x = NULL, *after_sep = NULL, *after_y = NULL;
                if (parse_decimal(at + 1, 6, 9, 0, &x, &after_x) &&
                    parse_comma_sep(after_x, &after_sep) &&
                    parse_decimal(after_sep, 6, 9, 0, &y, &after_y)) {
                    if (wloc_bd09mc_to_bd09(x, y, lat, lon)) return true;
                }
            }
            at++;
        }
        p += 10;
    }
    return false;
}

static bool match_google_viewport(const char *str, double *lat, double *lon) {
    const char *p = str;
    while ((p = str_casestr(p, "/maps/")) != NULL) {
        const char *at = p + 6;
        while (*at && !isspace((unsigned char)*at) && *at != '"' && *at != '\'') {
            if (*at == '@') {
                double a = 0.0, b = 0.0;
                const char *after_a = NULL, *after_b = NULL;
                if (parse_decimal(at + 1, 1, 3, 1, &a, &after_a) &&
                    *after_a == ',' &&
                    parse_decimal(after_a + 1, 1, 3, 1, &b, &after_b)) {
                    *lat = a;
                    *lon = b;
                    return true;
                }
            }
            at++;
        }
        p += 6;
    }
    return false;
}

static bool match_bare_coords(const char *str, double *lat, double *lon) {
    for (const char *p = str; *p; p++) {
        if (*p == '-' || isdigit((unsigned char)*p)) {
            if (p > str && (isdigit((unsigned char)p[-1]) || p[-1] == '.')) continue;
            double a = 0.0, b = 0.0;
            const char *after_a = NULL, *cur = NULL, *after_b = NULL;
            if (!parse_decimal(p, 1, 3, 4, &a, &after_a)) continue;
            cur = after_a;
            while (*cur == ' ' || *cur == '\t') cur++;
            const char *after_sep = NULL;
            if (!parse_comma_sep(cur, &after_sep)) continue;
            cur = after_sep;
            while (*cur == ' ' || *cur == '\t') cur++;
            if (!parse_decimal(cur, 1, 3, 4, &b, &after_b)) continue;
            *lat = a;
            *lon = b;
            return true;
        }
    }
    return false;
}

bool wloc_extract_from_string(const char *str, bool allow_bare, wloc_coord_hit_t *out) {
    if (!str || !out) return false;
    memset(out, 0, sizeof(*out));
    double lat = 0.0, lon = 0.0;

    /* 1. Apple Maps: coordinate= / ll= / sll= (lat,lon) */
    if (match_key_lat_lon(str, "coordinate=", &lat, &lon) ||
        match_key_lat_lon(str, "ll=", &lat, &lon) ||
        match_key_lat_lon(str, "sll=", &lat, &lon)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_APPLE;
            extract_query_name(str, out->name, sizeof(out->name));
            return true;
        }
        return false;
    }

    /* 2. Google pin: !3d<lat>!4d<lon> */
    if (match_google_pin(str, &lat, &lon)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_GOOGLE;
            extract_google_name(str, out->name, sizeof(out->name));
            return true;
        }
        return false;
    }

    /* 3. Amap ?p=POIID,lat,lon,name and ?q=lat,lon,name */
    if (match_amap_p_or_q(str, true, &lat, &lon, out->name, sizeof(out->name)) ||
        match_amap_p_or_q(str, false, &lat, &lon, out->name, sizeof(out->name))) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_AMAP;
            return true;
        }
        return false;
    }

    /* 4. Amap URI: lnglat= / position= (lon,lat — reversed!) */
    if (match_key_lat_lon(str, "lnglat=", &lon, &lat) ||
        match_key_lat_lon(str, "position=", &lon, &lat)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_AMAP;
            extract_query_name(str, out->name, sizeof(out->name));
            return true;
        }
        return false;
    }

    /* 5. Baidu web URL BD09MC: baidu.com/.../@x,y */
    if (match_baidu_url_mc(str, &lat, &lon)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_BAIDU;
            extract_baidu_path_name(str, out->name, sizeof(out->name));
            return true;
        }
        return false;
    }

    /* 6. Google viewport fallback: /maps/...@lat,lon */
    if (match_google_viewport(str, &lat, &lon)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_GOOGLE;
            extract_google_name(str, out->name, sizeof(out->name));
            return true;
        }
        return false;
    }

    /* 7. Bare text lat,lon */
    if (allow_bare && match_bare_coords(str, &lat, &lon)) {
        if (wloc_in_range(lat, lon)) {
            out->lat = lat;
            out->lon = lon;
            out->src = WLOC_SRC_TEXT;
            return true;
        }
        return false;
    }

    return false;
}

static bool parse_json_number_field(const char *p, double *out, const char **endp) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != ':') return false;
    p++;
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    bool quoted = false;
    if (*p == '"') {
        quoted = true;
        p++;
    }
    const char *after = NULL;
    if (!parse_decimal(p, 1, 12, 0, out, &after)) return false;
    if (quoted) {
        if (*after != '"') return false;
        after++;
    }
    *endp = after;
    return true;
}

bool wloc_extract_baidu_from_body(const char *body, wloc_coord_hit_t *out) {
    if (!body || !out) return false;
    memset(out, 0, sizeof(*out));
    const char *p = body;
    while ((p = strstr(p, "\"x\"")) != NULL) {
        double x = 0.0, y = 0.0;
        const char *after_x = NULL, *after_y = NULL;
        if (parse_json_number_field(p + 3, &x, &after_x)) {
            const char *q = after_x;
            while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') q++;
            if (*q == ',') {
                q++;
                while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') q++;
                if (strncmp(q, "\"y\"", 3) == 0 &&
                    parse_json_number_field(q + 3, &y, &after_y)) {
                    if (fabs(x) > 1e5 && fabs(y) > 1e5) {
                        double lat = 0.0, lon = 0.0;
                        if (wloc_bd09mc_to_bd09(x, y, &lat, &lon)) {
                            out->lat = lat;
                            out->lon = lon;
                            out->src = WLOC_SRC_BAIDU;
                            /* Optional title extraction: <title>...【name】 */
                            const char *t = str_casestr(body, "<title>");
                            if (t) {
                                const char *end_t = str_casestr(t, "</title>");
                                const char *open_b = strstr(t, "\xE3\x80\x90"); /* 【 */
                                if (open_b && (!end_t || open_b < end_t)) {
                                    open_b += 3;
                                    const char *close_b = strstr(open_b, "\xE3\x80\x91"); /* 】 */
                                    if (close_b && (!end_t || close_b < end_t)) {
                                        size_t nlen = (size_t)(close_b - open_b);
                                        if (nlen > 0 && nlen < sizeof(out->name)) {
                                            memcpy(out->name, open_b, nlen);
                                            out->name[nlen] = '\0';
                                        }
                                    }
                                }
                            }
                            return true;
                        }
                    }
                }
            }
        }
        p += 3;
    }
    return false;
}
