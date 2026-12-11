# Folio signed candidate and physical iPad acceptance

## Local preflight on a release Mac

Use Python 3.11+ and the private [device handoff](device-ipa.md). Obtain the original
IPA SHA-256 from the builder, the candidate SHA-256 from the signing handoff, and
the approved App Store profile SHA-256 independently from the Apple portal copy.
Use the intended team, marketing version and build from the release record.
Keep the files and command inputs private. No signing identity or key is required.

```bash
python3 -B scripts/check-signed-ipa.py "$SOURCE_IPA" "$SIGNED_IPA" \
  --source-sha256 "$SOURCE_SHA" --candidate-sha256 "$SIGNED_SHA" \
  --profile-sha256 "$APPROVED_PROFILE_SHA" --team "$TEAM_ID" \
  --version "$VERSION" --build "$BUILD"
```

Exit 0 records a local preflight only. The checker works on temporary private copies.
It expects the same Exact payload re-signed in place, a team-based App ID prefix,
and Folio's minimal App Store entitlements. It checks app and framework bytes
apart from the trailing Mach-O signature and its size fields, and permits replacement
of CodeResources and addition of the pinned profile. Rebuilt or repackaged variants
with changed assets, plists, extra files or different layouts require separate review.
The profile digest is a trust input. Never derive it from the candidate itself.
Apple tools decode the profile and check signatures against an Apple anchor, the
team and a profile-listed Apple Distribution leaf. Keep Apple validation, processing
and installation as separate evidence. A failure or missing input stops acceptance.
Portable replay uses synthetic files and mocked Apple commands.

```bash
python3 -B -m unittest discover -s tests -p 'test_*ipa.py' -v
```

## Physical smoke protocol

Use a tester iPad with a paired compatible Pencil, a fresh test notebook and synthetic
marks. Record the candidate SHA-256, version/build, installation channel, iPad model,
iPadOS, Pencil model and orientation. Confirm the installed build in TestFlight.
Record each row as pass, fail or blocked, with the observed result and private clip
time. Stop on data loss. Avoid capturing personal pages or account screens.

| Action | Required observation |
| --- | --- |
| Launch from the Home Screen, then go offline. | Writable blank page appears and the opening indicator clears. |
| Draw a loop on page 1 with Pencil. Let saving finish. | Continuous ink follows the tip and stays visible without an unsaved warning. |
| Change color and width. Add a thick diagonal. | Only the new stroke uses both new settings. |
| Create page 2, draw a triangle, rotate, then switch 2 → 1 → 2. | Each page retains only its own marks. Rotation preserves ink and usable controls. |
| Wait for saving to finish, force-quit and reopen offline. | Page 2 reopens with the triangle. Page 1 still shows its two original strokes. |
| Add a fresh dot to page 1. Undo, redo, undo, then reopen after saving. | Only the dot changes. Both pages reopen with their earlier marks intact. |
| Rest a palm on the paper while writing, lift Pencil and drag a finger. | No stray ink, lost Pencil strokes or unintended page or toolbar actions. Record the exact device pairing tested. |
