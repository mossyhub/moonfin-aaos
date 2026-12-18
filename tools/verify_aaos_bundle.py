#!/usr/bin/env python3
"""Verify the actual signed Moonfin AAOS base bundle before uploading."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = Path(sys.argv[1]).resolve()
VERSION = sys.argv[2]
CODE = sys.argv[3]
JAR = ROOT.parent / '_signing' / 'bundletool-all-1.18.3.jar'
assert hashlib.sha256(JAR.read_bytes()).hexdigest() == 'a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29', 'unverified bundletool'
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java')
text = subprocess.check_output([java, '-jar', str(JAR), 'dump', 'manifest', '--bundle=' + str(BUNDLE), '--module=base'], text=True)
root = ET.fromstring(text)
a = '{http://schemas.android.com/apk/res/android}'
assert root.get('package') == 'com.blazelink.moonfin.aaos', 'wrong package'
assert root.get(a + 'versionCode') == CODE, 'wrong version code'
assert root.get(a + 'versionName') == VERSION + '-aaos', 'wrong version name'
sdk = root.find('uses-sdk')
assert sdk is not None
minimum = sdk.get(a + 'minSdkVersion')
assert minimum is not None and int(minimum) >= 24, 'wrong minimum SDK'
features = {n.get(a + 'name'): n.get(a + 'required') for n in root.findall('uses-feature')}
assert features.get('android.hardware.type.automotive') == 'true', 'automotive not required'
assert features.get('android.software.leanback') == 'false', 'leanback should stay optional'
app = root.find('application')
assert app is not None, 'application missing'
assert app.get(a + 'appCategory') in {'video', '2'}, 'wrong app category'  # Android ApplicationInfo.CATEGORY_VIDEO
assert app.get(a + 'label') == 'Moonfin', 'wrong label'
assert app.get(a + 'icon', '').startswith('@'), 'missing icon'
assert any(n.get(a + 'name') == 'com.android.automotive.application.DISTRACTION_OPTIMIZED' and n.get(a + 'value') == 'true' for n in app.findall('meta-data')), 'distraction metadata missing'
activity = next(n for n in app.findall('activity') if n.get(a + 'name') == 'org.moonfin.androidtv.MainActivity')
assert activity.get(a + 'supportsPictureInPicture') == 'false', 'PiP not disabled for AAOS'
assert any(n.get(a + 'name') == 'distractionOptimized' and n.get(a + 'value') == 'true' for n in activity.findall('meta-data')), 'activity distraction metadata missing'
driver = next(n for n in app.findall('activity') if n.get(a + 'name') == 'org.moonfin.nativevideo.DriverDisplayActivity')
assert driver.get(a + 'exported') == 'false', 'driver Activity exported'
assert driver.get(a + 'launchMode') in {None, '0', 'standard'}, 'driver Activity launch mode changed'
assert any(n.get(a + 'name') == 'distractionOptimized' and n.get(a + 'value') == 'true' for n in driver.findall('meta-data')), 'driver Activity distraction metadata missing'
assert sum(n.get(a + 'name', '').endswith('.AppIconClassic') for n in app.findall('activity-alias')) == 1, 'icon alias missing'
assert len([n for n in app.findall('activity-alias') if '.AppIcon' in n.get(a + 'name', '')]) == 12, 'icon switcher aliases missing'
assert any(n.get(a + 'name') == 'android.media.browse.MediaBrowserService' for n in app.findall('service/intent-filter/action')), 'media service missing'
receipt = ROOT / 'build' / 'moonfin-aaos-verified-manifest.xml'
receipt.parent.mkdir(exist_ok=True)
receipt.write_text(text)
print(f'BUNDLE_PREFLIGHT_OK package={root.get("package")} versionCode={CODE} versionName={VERSION}-aaos minSdk={minimum} automotive=true icons=12')
print('AAB_SHA256', hashlib.sha256(BUNDLE.read_bytes()).hexdigest())
