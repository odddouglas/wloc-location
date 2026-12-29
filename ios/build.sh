#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

sdk="${WLOC_SDK:-../ios-sdks/iPhoneOS15.6.sdk}"
clang="${WLOC_CLANG:-clang-18}"
linker="${WLOC_LD:-ld64.lld-18}"

if [[ ! -f "$sdk/SDKSettings.plist" ]]; then
    printf 'iOS SDK not found at %s. Set WLOC_SDK to the SDK directory.\n' "$sdk" >&2
    exit 1
fi

rm -rf package
bundle="package/Payload/wloc.app"
mkdir -p "$bundle" package/obj

c_flags=(-target arm64-apple-ios15.0 -isysroot "$sdk" -std=gnu11 -Os -Wall -Wextra -Werror -Isrc)
objc_flags=(-target arm64-apple-ios15.0 -isysroot "$sdk" -Os -Wall -Wextra -Werror -fobjc-arc -fblocks -Isrc)

app_c_sources=(
    localization.c
    coords.c
)

app_objc_sources=(
    WLOCRootRunner.m
    WLOCStorage.m
    WLOCBridgeClient.m
    WLOCPiPGuideManager.m
    WLOCMapViewController.m
    WLOCSetupViewController.m
    main.m
)

app_objects=()
for src in "${app_c_sources[@]}"; do
    obj="package/obj/app_${src}.o"
    "$clang" "${c_flags[@]}" -c "src/$src" -o "$obj"
    app_objects+=("$obj")
done

for src in "${app_objc_sources[@]}"; do
    obj="package/obj/app_${src}.o"
    "$clang" "${objc_flags[@]}" -c "src/$src" -o "$obj"
    app_objects+=("$obj")
done

"$linker" -arch arm64 -platform_version ios 15.0 15.6 \
    -syslibroot "$sdk" -o "$bundle/wloc" "${app_objects[@]}" \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework MapKit \
    -framework CoreLocation -framework Security -framework CoreFoundation \
    -framework AVKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -lsqlite3 -lSystem -lobjc

helper_c_sources=(
    localization.c
    helper.c
    rules.c
)

helper_objc_sources=(
    helper_main.m
)

helper_objects=()
for src in "${helper_c_sources[@]}"; do
    obj="package/obj/helper_${src}.o"
    "$clang" "${c_flags[@]}" -c "src/$src" -o "$obj"
    helper_objects+=("$obj")
done

for src in "${helper_objc_sources[@]}"; do
    obj="package/obj/helper_${src}.o"
    "$clang" "${objc_flags[@]}" -c "src/$src" -o "$obj"
    helper_objects+=("$obj")
done

"$linker" -arch arm64 -platform_version ios 15.0 15.6 \
    -syslibroot "$sdk" -o "$bundle/wloc-helper" "${helper_objects[@]}" \
    -framework Foundation -framework Security -framework CoreFoundation \
    -lsqlite3 -lSystem -lobjc

cp Info.plist "$bundle/Info.plist"
cp AppIcon60x60@2x.png "$bundle/AppIcon60x60@2x.png"
cp AppIcon60x60@3x.png "$bundle/AppIcon60x60@3x.png"

for language in en zh-Hans; do
    mkdir -p "$bundle/$language.lproj"
    cp "$language.lproj/InfoPlist.strings" "$bundle/$language.lproj/InfoPlist.strings"
done

file "$bundle/wloc" "$bundle/wloc-helper"
