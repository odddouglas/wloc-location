import argparse
from hashlib import sha256
from io import BytesIO
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_macho(binary, require_app_extension=False):
    magic, cpu, _, filetype, count, _, flags = struct.unpack_from('<7I', binary)
    require((magic, cpu, filetype) == (0xfeedfacf, 0x0100000c, 2), 'Expected an arm64 Mach-O executable')
    if require_app_extension:
        require((flags & 0x04000000) != 0,
                f'Widget extension missing MH_APP_EXTENSION_SAFE flag (flags={hex(flags)})')
    offset = 32
    platform = signature = None
    for _ in range(count):
        command, length = struct.unpack_from('<II', binary, offset)
        if command == 0x32:
            platform = struct.unpack_from('<II', binary, offset + 8)
        if command == 0x1d:
            signature = struct.unpack_from('<II', binary, offset + 8)
        offset += length
    require(platform == (2, 0x000f0000), f'Expected an iOS executable with deployment target 15.0, got {platform}')
    require(signature and signature[1] and sum(signature) <= len(binary), 'Code signature missing or invalid')
    return binary[signature[0]:sum(signature)]


def verify_entitlements(signature, expected):
    magic, size, count = struct.unpack_from('>III', signature)
    require(magic == 0xfade0cc0 and size <= len(signature), 'Invalid code signature')
    slots = dict(struct.unpack_from('>II', signature, 12 + 8 * i) for i in range(count))
    require(5 in slots and 7 in slots, 'Code signature must include XML and DER entitlements')
    xml_offset = slots[5]
    magic, size = struct.unpack_from('>II', signature, xml_offset)
    require(magic == 0xfade7171 and plistlib.loads(signature[xml_offset + 8:xml_offset + size]) == expected,
            'Signed XML entitlements differ from expected plist')


def sign_and_verify(ldid, executable, entitlements_path, require_app_extension=False):
    with tempfile.TemporaryDirectory(prefix='wloc-sign-') as directory:
        signed = Path(directory) / executable.name
        signing_entitlements = signed.with_name(entitlements_path.name)
        shutil.copyfile(executable, signed)
        shutil.copyfile(entitlements_path, signing_entitlements)
        subprocess.run([ldid, f'-S{signing_entitlements}', str(signed)], check=True)
        binary = signed.read_bytes()
    verify_entitlements(verify_macho(binary, require_app_extension=require_app_extension),
                        plistlib.loads(entitlements_path.read_bytes()))
    return binary


def build_package(ldid):
    root = Path(__file__).resolve().parent
    app = root / 'package/Payload/wloc.app'
    executable = app / 'wloc'
    helper = app / 'wloc-helper'
    widget_dir = app / 'PlugIns/wlocWidget.appex'
    widget_bin = widget_dir / 'wlocWidget'
    widget_info_path = widget_dir / 'Info.plist'

    entitlements = root / 'entitlements.plist'
    helper_entitlements = root / 'entitlements-helper.plist'
    widget_entitlements = root / 'entitlements-widget.plist'

    info = (app / 'Info.plist').read_bytes()
    manifest = plistlib.loads(info)
    require(manifest['CFBundleExecutable'] == executable.name and manifest['MinimumOSVersion'] == '15.0',
            'Unexpected app bundle metadata')
    require(helper.is_file(), 'Missing wloc-helper binary')

    # Sign inside-out: extension -> helper -> main app
    entries = []
    has_widget = widget_bin.is_file() and widget_info_path.is_file()
    if has_widget:
        widget_info = widget_info_path.read_bytes()
        widget_manifest = plistlib.loads(widget_info)
        require(widget_manifest['CFBundleShortVersionString'] == manifest['CFBundleShortVersionString'],
                'Widget version must match main app version')
        require(widget_manifest.get('CFBundleSupportedPlatforms') == ['iPhoneOS'],
                'Widget Info.plist missing CFBundleSupportedPlatforms=[iPhoneOS]')
        require(widget_manifest.get('UIDeviceFamily') == [1, 2],
                'Widget Info.plist missing UIDeviceFamily=[1, 2]')
        require(widget_manifest.get('NSExtension', {}).get('NSExtensionPointIdentifier') == 'com.apple.widgetkit-extension',
                'Widget Info.plist missing com.apple.widgetkit-extension')
        widget_signed = sign_and_verify(ldid, widget_bin, widget_entitlements, require_app_extension=True)
        entries.append(('PlugIns/wlocWidget.appex/wlocWidget', widget_signed, 0o100755))
        entries.append(('PlugIns/wlocWidget.appex/Info.plist', widget_info, 0o100644))

    helper_binary = sign_and_verify(ldid, helper, helper_entitlements)
    app_binary = sign_and_verify(ldid, executable, entitlements)

    prefix = 'Payload/wloc.app/'
    entries.extend([
        ('wloc', app_binary, 0o100755),
        ('wloc-helper', helper_binary, 0o100755),
        ('Info.plist', info, 0o100644),
        ('AppIcon60x60@2x.png', (app / 'AppIcon60x60@2x.png').read_bytes(), 0o100644),
        ('AppIcon60x60@3x.png', (app / 'AppIcon60x60@3x.png').read_bytes(), 0o100644),
    ])
    for language in ('en', 'zh-Hans'):
        resource = f'{language}.lproj/InfoPlist.strings'
        entries.append((resource, (app / resource).read_bytes(), 0o100644))

    output = BytesIO()
    with zipfile.ZipFile(output, 'w') as archive:
        for name, data, mode in entries:
            entry = zipfile.ZipInfo(prefix + name)
            entry.create_system = 3
            entry.external_attr = mode << 16
            archive.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
    with zipfile.ZipFile(output) as archive:
        require(archive.testzip() is None and archive.read(prefix + 'wloc') == app_binary,
                'Package verification failed for wloc')
        require(archive.read(prefix + 'wloc-helper') == helper_binary,
                'Package verification failed for wloc-helper')
        require(archive.getinfo(prefix + 'wloc').external_attr >> 16 == 0o100755,
                'Package executable permissions are missing for wloc')
        require(archive.getinfo(prefix + 'wloc-helper').external_attr >> 16 == 0o100755,
                'Package executable permissions are missing for wloc-helper')
        if has_widget:
            require(archive.getinfo(prefix + 'PlugIns/wlocWidget.appex/wlocWidget').external_attr >> 16 == 0o100755,
                    'Package executable permissions are missing for wlocWidget')
    return output.getvalue(), has_widget


def main():
    parser = argparse.ArgumentParser(description='Sign and package built wloc app for TrollStore.')
    parser.add_argument('destinations', nargs='+', type=Path, help='One or more output .ipa paths')
    parser.add_argument('--ldid', default=os.environ.get('WLOC_LDID', 'ldid'),
                        help='Path to ldid (default: WLOC_LDID or ldid on PATH)')
    args = parser.parse_args()
    ldid = shutil.which(args.ldid)
    if not ldid:
        parser.error('ldid not found. Pass --ldid or set WLOC_LDID.')
    try:
        package, has_widget = build_package(str(Path(ldid).resolve()))
        digest = sha256(package).hexdigest()
        for dest in args.destinations:
            resolved = dest.resolve()
            resolved.parent.mkdir(parents=True, exist_ok=True)
            with resolved.open('wb') as file:
                file.write(package)
            print(f'{resolved}  SHA-256={digest}')
    except (OSError, ValueError, struct.error, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Packaging failed: {error}\n')
    label = 'app + root helper + WidgetKit extension' if has_widget else 'app + root helper'
    print(f'Verified arm64 iOS 15.0 {label}, XML/DER entitlements and IPA contents')


if __name__ == '__main__':
    main()
