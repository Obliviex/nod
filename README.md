# Nod

Unlocks your Mac when it sees you. Nod knows your face, checks that you're real, and types your password at the lock screen.

**Website:** https://obliviex.github.io/nod/

**Mac app:** [Nod.dmg](https://github.com/Obliviex/nod/releases/latest/download/Nod.dmg) (Apple Silicon, macOS 26 or later)

It's handy, not extra safe: a good video of you, or someone who looks a lot like you, could get in.

```bash
./build.sh        # makes build/Nod.app and build/Nod.dmg
```

- `Unlock.swift`: when to look, and typing at the lock screen
- `Faces.swift`: finding and comparing faces, and telling a face from a photo
- `Vault.swift`: keeps faces and the password encrypted
- `Camera.swift`, `Places.swift`: the camera, and trusted places
- `Chime.swift`, `sound.swift`: playing the unlock sound, and making it
- `Pill.swift`, `Windows.swift`, `Style.swift`: everything you see
- `Update.swift`: finding, checking and installing updates
- `site/`: the website, published by GitHub when `main` changes

To release a version, raise `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`, run `./build.sh`, and
attach `Nod.dmg` to a GitHub release tagged like `v1.0.1`. Lines starting with `- ` in the notes show up in the app,
except those under "Good to know".

Nod is inspired by [Glance](https://github.com/jonnyoo/glance) by Jonathan Zhou and recognizes faces with
[AuraFace](https://huggingface.co/fal/AuraFace-v1) by fal. See `THIRD-PARTY.md`.
