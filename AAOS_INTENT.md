# Moonfin AAOS

This fork is for the separate `com.blazelink.moonfin.aaos` Play listing. It
preserves Moonfin branding, artwork and the complete upstream icon-switcher;
there are no Android resources overriding the icon. It does not replace the
existing `com.blazelink.mossyfin.aaos` Mossyfin listing.

## Invariants

- Android flavor: `aaos`; upstream mobile/TV flavors remain unchanged.
- The app targets Automotive (`android.hardware.type.automotive` required),
  with a dedicated Play `automotive:internal` track. Do not upload to a
  standard, TV, beta or production track. The listing is `Moonfin AAOS`.
- `com.android.automotive.application.DISTRACTION_OPTIMIZED` and MainActivity's
  `distractionOptimized` are both true. No parked-only UI restriction is added.
  A manifest declaration is not proof of vehicle behavior or Play approval.
- The existing launcher icon aliases are preserved and all are discoverable
  through `CAR_MODE` and `APP_MUSIC`. The Android car launcher uses the active
  icon, including alternate icons. Upstream icon resources are not modified.
- PiP is not advertised as supported on the AAOS flavor; native PiP entry and
  auto-PiP params are feature-gated. The upstream service remains exported as
  `android.media.browse.MediaBrowserService`; it is not manually unbound.
- The upstream media/TV features not required by AAOS remain optional. The
  dedicated package does not use upstream Firebase client configuration.
- The upstream version is preserved (`3.2.0+30000170` at fork baseline).
- Weekly upstream sync uses `tools/moonfin_weekly_sync.sh` and only published,
  non-prerelease GitHub tags. Keep feature code in new AAOS/driver-display files
  with small upstream hooks so merges preserve the overlay without large rewrites.
- Driver-display video remains owned when Home/Recents or another center app
  takes foreground; explicit player Stop/exit restores center. The native media
  session is the foreground-service owner for video; physical OEM behavior is
  verified separately.
- The Jellyfin AAOS weekly job is paused separately; Moonfin has its own weekly
  job and never reuses or resumes the Jellyfin job.
- Play Console listing: `4972242000285129154`; dedicated internal track:
  `4699523013417436052` (`automotive:internal`).

## Build and verify

Use Flutter 3.47.2 stable and JDK 17 on the host. The shared Android SDK
needs API 36, NDK 28.2.13676358 and CMake 3.22.1. Build an AAB with:

```
MOONFIN_AAOS=true flutter build appbundle --release --flavor aaos \
  --build-name 3.2.0 --build-number 30000170
python3 tools/verify_aaos.py
```

Inject the existing shared upload key with Android Gradle's signing properties
rather than committing signing secrets. Verify the merged manifest and exact
bundle package/version/signature, then use the dedicated Play track. A clean
source/build alone is not proof that a vehicle can install or play media.
