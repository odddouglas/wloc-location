import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HARNESS = r"""
#include "coords.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static int approx(double a, double b, double eps) {
    return fabs(a - b) < eps;
}

int main(void) {
    wloc_coord_hit_t hit;
    double wlat = 0.0, wlon = 0.0;

    /* 1. Apple Maps mainland China (GCJ-02 -> WGS-84) */
    const char *apple_sz = "https://maps.apple.com/?address=%E6%B7%B1%E5%9C%B3&coordinate=22.544577,113.941140&name=Tencent";
    assert(wloc_extract_from_string(apple_sz, true, &hit));
    assert(hit.src == WLOC_SRC_APPLE);
    assert(approx(hit.lat, 22.544577, 1e-6) && approx(hit.lon, 113.941140, 1e-6));
    assert(strcmp(hit.name, "Tencent") == 0);
    assert(!wloc_uses_wgs84_locally(hit.lat, hit.lon, hit.src));
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    /* Shenzhen GCJ->WGS shift is ~500m west/north */
    assert(wlat > 22.545 && wlon < 113.938);

    /* Round-trip accuracy WGS -> GCJ -> WGS < 1e-6 deg (~0.1m) */
    double glat = 0.0, glon = 0.0, back_lat = 0.0, back_lon = 0.0;
    wloc_wgs84_to_gcj02(22.544577, 113.941140, &glat, &glon);
    wloc_gcj02_to_wgs84(glat, glon, &back_lat, &back_lon);
    assert(approx(back_lat, 22.544577, 1e-6) && approx(back_lon, 113.941140, 1e-6));

    /* 2. Apple Maps Hong Kong (ifc mall -> already WGS-84, unchanged) */
    const char *apple_hk = "https://maps.apple.com/?coordinate=22.284774,114.159437&name=ifc%20mall";
    assert(wloc_extract_from_string(apple_hk, true, &hit));
    assert(hit.src == WLOC_SRC_APPLE);
    assert(strcmp(hit.name, "ifc mall") == 0);
    assert(wloc_uses_wgs84_locally(hit.lat, hit.lon, hit.src));
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(approx(wlat, 22.284774, 1e-9) && approx(wlon, 114.159437, 1e-9));

    /* 3. Apple Maps Macau (Galaxy Macau -> WGS-84 unchanged) */
    const char *apple_mo = "https://maps.apple.com/?coordinate=22.148148,113.555399&name=Galaxy";
    assert(wloc_extract_from_string(apple_mo, true, &hit));
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(approx(wlat, 22.148148, 1e-9) && approx(wlon, 113.555399, 1e-9));

    /* 4. Apple Maps Taiwan (Taipei 101 -> WGS-84 unchanged) */
    const char *apple_tw = "https://maps.apple.com/?ll=25.033626%2C121.564215&name=Taipei+101";
    assert(wloc_extract_from_string(apple_tw, true, &hit));
    assert(strcmp(hit.name, "Taipei 101") == 0);
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(approx(wlat, 25.033626, 1e-9) && approx(wlon, 121.564215, 1e-9));

    /* 5. Apple Maps overseas (Cupertino -> unchanged) */
    const char *apple_us = "https://maps.apple.com/?coordinate=37.334606,-122.009102&name=Apple%20Park";
    assert(wloc_extract_from_string(apple_us, true, &hit));
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(approx(wlat, 37.334606, 1e-9) && approx(wlon, -122.009102, 1e-9));

    /* 6. Amap ?p= and ?q= (even in HK, Amap stays GCJ-02 -> MUST convert!) */
    const char *amap_p = "https://uri.amap.com/marker?p=B0FF,22.284774,114.159437,IFC,HK";
    assert(wloc_extract_from_string(amap_p, true, &hit));
    assert(hit.src == WLOC_SRC_AMAP);
    assert(strcmp(hit.name, "IFC") == 0);
    assert(!wloc_uses_wgs84_locally(hit.lat, hit.lon, hit.src));
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(fabs(wlat - 22.284774) > 0.001 || fabs(wlon - 114.159437) > 0.001);

    const char *amap_q = "https://www.amap.com/?q=39.908722%2C116.397496%2CTiananmen";
    assert(wloc_extract_from_string(amap_q, true, &hit));
    assert(hit.src == WLOC_SRC_AMAP && approx(hit.lat, 39.908722, 1e-6) && approx(hit.lon, 116.397496, 1e-6));
    assert(strcmp(hit.name, "Tiananmen") == 0);

    /* 7. Amap lnglat= / position= (lon,lat order) */
    const char *amap_lnglat = "https://uri.amap.com/marker?position=113.941140,22.544577&name=SZ";
    assert(wloc_extract_from_string(amap_lnglat, true, &hit));
    assert(hit.src == WLOC_SRC_AMAP && approx(hit.lat, 22.544577, 1e-6) && approx(hit.lon, 113.941140, 1e-6));

    /* 8. Google !3d!4d takes priority over @viewport */
    const char *google_pin = "https://www.google.com/maps/place/Apple+Park/@37.0,-122.0,12z/data=!3d37.334606!4d-122.009102";
    assert(wloc_extract_from_string(google_pin, true, &hit));
    assert(hit.src == WLOC_SRC_GOOGLE);
    assert(approx(hit.lat, 37.334606, 1e-6) && approx(hit.lon, -122.009102, 1e-6));
    assert(strcmp(hit.name, "Apple Park") == 0);

    /* 9. Google viewport fallback when no !3d!4d */
    const char *google_vp = "https://www.google.com/maps/@35.681236,139.767125,15z";
    assert(wloc_extract_from_string(google_vp, true, &hit));
    assert(hit.src == WLOC_SRC_GOOGLE && approx(hit.lat, 35.681236, 1e-6) && approx(hit.lon, 139.767125, 1e-6));

    /* 10. Baidu web URL BD09MC */
    const char *baidu_url = "https://map.baidu.com/poi/Taipei101/@13532494.1,2862091.2,19z";
    assert(wloc_extract_from_string(baidu_url, true, &hit));
    assert(hit.src == WLOC_SRC_BAIDU);
    assert(strcmp(hit.name, "Taipei101") == 0);
    wloc_to_wgs84(hit.lat, hit.lon, hit.src, &wlat, &wlon);
    assert(wlat > 24.9 && wlat < 25.2 && wlon > 121.4 && wlon < 121.7);

    /* 11. Baidu body JSON extraction */
    const char *baidu_body = "<title>百度地图【深圳湾】</title><script>var pt={\"x\":\"12686385.66\",\"y\":\"2560876.53\"};</script>";
    assert(wloc_extract_baidu_from_body(baidu_body, &hit));
    assert(hit.src == WLOC_SRC_BAIDU);
    assert(hit.lat > 22.4 && hit.lat < 22.7 && hit.lon > 113.8 && hit.lon < 114.2);

    /* 12. Bare coords gated by allow_bare */
    assert(wloc_extract_from_string("22.544577, 113.941140", true, &hit));
    assert(hit.src == WLOC_SRC_TEXT && approx(hit.lat, 22.544577, 1e-6));
    assert(!wloc_extract_from_string("{\"view_dir\":\"-0.8477,0.0000\"}", false, &hit));

    /* 13. Out-of-range rejected & parameter boundary respected */
    assert(!wloc_extract_from_string("https://maps.apple.com/?coordinate=113.941140,22.544577", true, &hit));
    assert(!wloc_extract_from_string("scroll=22.544577,113.941140", false, &hit));
    assert(wloc_extract_from_string("scroll=22.544577,113.941140", true, &hit));
    assert(hit.src == WLOC_SRC_TEXT);
    assert(!wloc_in_range(91.0, 0.0));
    assert(!wloc_in_range(0.0, 181.0));

    puts("PASS all coords.c tests");
    return 0;
}
"""


def main():
    root = Path(__file__).resolve().parents[1]
    src = root / 'src'
    cc = os.environ.get('CC') or shutil.which('gcc') or shutil.which('cc')
    if not cc:
        raise SystemExit('No C compiler found (gcc/cc)')
    with tempfile.TemporaryDirectory(prefix='wloc-coords-test-') as tmp:
        tmp_path = Path(tmp)
        harness = tmp_path / 'harness.c'
        harness.write_text(HARNESS, encoding='utf-8')
        exe = tmp_path / ('test_coords.exe' if os.name == 'nt' else 'test_coords')
        cmd = [cc, '-std=gnu11', '-Wall', '-Wextra', '-Werror', f'-I{src}',
               str(harness), str(src / 'coords.c'), '-o', str(exe)]
        if os.name != 'nt':
            cmd.append('-lm')
        subprocess.run(cmd, check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
