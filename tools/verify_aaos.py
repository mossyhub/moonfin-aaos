#!/usr/bin/env python3
"""Fast source contract for the Moonfin AAOS fork; no Flutter/Android SDK needed."""
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
ANDROID = '{http://schemas.android.com/apk/res/android}'
TOOLS = '{http://schemas.android.com/tools}'


def manifest(path):
    return ET.parse(ROOT / path).getroot()


def attr(node, name):
    return node.get(ANDROID + name)


def main():
    base = manifest('android/app/src/main/AndroidManifest.xml')
    aaos = manifest('android/app/src/aaos/AndroidManifest.xml')
    app = aaos.find('application')
    base_app = base.find('application')
    assert attr(app, 'appCategory') == 'video'
    assert attr(base_app, 'label') == '${appName}'
    assert attr(base_app, 'icon') == '@mipmap/ic_launcher'
    assert {attr(n, 'name'): attr(n, 'required') for n in aaos.findall('uses-feature')}[
        'android.hardware.type.automotive'] == 'true'
    metadata = {attr(n, 'name'): attr(n, 'value') for n in app.findall('meta-data')}
    assert metadata['com.android.automotive.application.DISTRACTION_OPTIMIZED'] == 'true'
    assert app.find("meta-data[@android:name='com.google.android.gms.car.application']", {'android': ANDROID[1:-1]}).get(TOOLS + 'node') == 'remove'
    activity = app.find('activity')
    assert attr(activity, 'name') == 'org.moonfin.androidtv.MainActivity'
    assert attr(activity, 'supportsPictureInPicture') == 'false'
    assert activity.get(TOOLS + 'replace') == 'android:supportsPictureInPicture'
    assert attr(activity.find('meta-data'), 'value') == 'true'
    assert attr(activity.find('meta-data'), 'name') == 'distractionOptimized'
    driver = next(n for n in app.findall('activity') if attr(n, 'name') == 'org.moonfin.nativevideo.DriverDisplayActivity')
    assert attr(driver, 'exported') == 'false'
    assert attr(driver, 'launchMode') == 'standard'
    assert attr(driver.find('meta-data'), 'name') == 'distractionOptimized'
    plugin = (ROOT / 'packages/moonfin_native_video/android/src/main/kotlin/org/moonfin/nativevideo/NativeVideoPlugin.kt').read_text()
    assert 'ActivityAware' in plugin and 'onAttachedToActivity' in plugin
    aliases = {attr(n, 'name').removeprefix('.').removeprefix('org.moonfin.androidtv.') for n in base_app.findall('activity-alias')}
    aaos_aliases = {attr(n, 'name').removeprefix('.').removeprefix('org.moonfin.androidtv.'): n for n in app.findall('activity-alias')}
    assert aliases == set(aaos_aliases) and len(aliases) == 12
    for alias in aaos_aliases.values():
        assert attr(alias, 'targetActivity') == 'org.moonfin.androidtv.MainActivity'
        assert {attr(n, 'name') for n in alias.findall('intent-filter/category')} == {
            'android.intent.category.CAR_MODE', 'android.intent.category.APP_MUSIC'}
    assert any(attr(n, 'name') == 'android.media.browse.MediaBrowserService'
               for n in base_app.findall('service/intent-filter/action'))
    assert (ROOT / 'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml').is_file()
    gradle = (ROOT / 'android/app/build.gradle.kts').read_text()
    assert re.search(r'create\("aaos"\).*?"com\.blazelink\.moonfin\.aaos"', gradle, re.S)
    assert re.search(r'create\("mobile"\).*?applicationId = baseAppId', gradle, re.S)
    assert 'System.getenv("MOONFIN_AAOS") != "true"' in gradle
    assert 'manifestPlaceholders["appName"] = baseAppName' in gradle
    native = (ROOT / 'android/app/src/main/kotlin/org/moonfin/androidtv/MainActivity.kt').read_text()
    assert 'hasPiPFeature() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S' in native
    assert 'if (!hasPiPFeature()) return false' in native
    assert 'FEATURE_PICTURE_IN_PICTURE' in native
    assert 'ParkedModeFragment' not in native and 'CarUxRestrictions' not in native
    push = (ROOT / 'lib/data/services/push_messaging_service.dart').read_text()
    assert "'com.blazelink.moonfin.aaos'" in push
    assert 'PackageInfo.fromPlatform()' in push
    print('PASS: package, flavors, automotive/distraction, all 12 icon aliases, PiP and media service')


if __name__ == '__main__':
    main()
