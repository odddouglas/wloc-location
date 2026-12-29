#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

if [[ "$(uname -s)" == "Darwin" ]]; then
    sdk="${WLOC_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
    clang="${WLOC_CLANG:-$(xcrun --sdk iphoneos --find clang)}"
    swiftc="${WLOC_SWIFTC:-$(xcrun --sdk iphoneos --find swiftc)}"
    use_macos_toolchain=1
else
    sdk="${WLOC_SDK:-../ios-sdks/iPhoneOS15.6.sdk}"
    clang="${WLOC_CLANG:-clang-18}"
    linker="${WLOC_LD:-ld64.lld-18}"
    use_macos_toolchain=0
fi

if [[ ! -f "$sdk/SDKSettings.plist" ]]; then
    printf 'iOS SDK not found at %s. Set WLOC_SDK to the SDK directory.\n' "$sdk" >&2
    exit 1
fi

rm -rf package
bundle="package/Payload/wloc.app"
widget_bundle="$bundle/PlugIns/wlocWidget.appex"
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
    WLOCWidgetSync.m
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

if [[ "$use_macos_toolchain" -eq 1 ]]; then
    swift_lib_dir="$(dirname "$swiftc")/../lib/swift/iphoneos"
    "$swiftc" -parse-as-library -target arm64-apple-ios15.0 -sdk "$sdk" -O \
        -emit-object "src/WLOCWidgetBridge.swift" -o "package/obj/app_WLOCWidgetBridge.o"
    app_objects+=("package/obj/app_WLOCWidgetBridge.o")

    "$clang" -target arm64-apple-ios15.0 -isysroot "$sdk" \
        -o "$bundle/wloc" "${app_objects[@]}" \
        -L"$sdk/usr/lib/swift" -L"$swift_lib_dir" -Xlinker -rpath -Xlinker /usr/lib/swift \
        -framework UIKit -framework Foundation -framework CoreGraphics -framework MapKit \
        -framework CoreLocation -framework Security -framework CoreFoundation \
        -framework AVKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
        -framework WidgetKit -lsqlite3 -lobjc
else
    "$linker" -arch arm64 -platform_version ios 15.0 15.6 \
        -syslibroot "$sdk" -o "$bundle/wloc" "${app_objects[@]}" \
        -framework UIKit -framework Foundation -framework CoreGraphics -framework MapKit \
        -framework CoreLocation -framework Security -framework CoreFoundation \
        -framework AVKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
        -lsqlite3 -lSystem -lobjc
fi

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

if [[ "$use_macos_toolchain" -eq 1 ]]; then
    "$clang" -target arm64-apple-ios15.0 -isysroot "$sdk" \
        -o "$bundle/wloc-helper" "${helper_objects[@]}" \
        -framework Foundation -framework Security -framework CoreFoundation \
        -lsqlite3 -lobjc
else
    "$linker" -arch arm64 -platform_version ios 15.0 15.6 \
        -syslibroot "$sdk" -o "$bundle/wloc-helper" "${helper_objects[@]}" \
        -framework Foundation -framework Security -framework CoreFoundation \
        -lsqlite3 -lSystem -lobjc
fi

# Build WidgetKit extension (.appex) on macOS Xcode toolchain
if [[ "$use_macos_toolchain" -eq 1 ]]; then
    mkdir -p "$widget_bundle"
    "$swiftc" -parse-as-library -application-extension -target arm64-apple-ios15.0 -sdk "$sdk" -O \
        -Xlinker -application_extension \
        -Xlinker -e -Xlinker _NSExtensionMain \
        -Xlinker -rpath -Xlinker /usr/lib/swift \
        -Xlinker -rpath -Xlinker @executable_path/Frameworks \
        -Xlinker -rpath -Xlinker @executable_path/../../Frameworks \
        -framework WidgetKit -framework SwiftUI -framework Foundation -framework UIKit \
        "widget/WLOCWidget.swift" -o "$widget_bundle/wlocWidget"
    cp widget/Info.plist "$widget_bundle/Info.plist"
    file "$bundle/wloc" "$bundle/wloc-helper" "$widget_bundle/wlocWidget"
else
    file "$bundle/wloc" "$bundle/wloc-helper"
fi

cp Info.plist "$bundle/Info.plist"
cp AppIcon60x60@2x.png "$bundle/AppIcon60x60@2x.png"
cp AppIcon60x60@3x.png "$bundle/AppIcon60x60@3x.png"

for language in en zh-Hans; do
    mkdir -p "$bundle/$language.lproj"
    cp "$language.lproj/InfoPlist.strings" "$bundle/$language.lproj/InfoPlist.strings"
done
